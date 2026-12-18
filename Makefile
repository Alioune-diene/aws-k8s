# One-command lifecycle for the whole environment.
#   make up      build everything (Terraform -> image -> monitoring -> app), timed
#   make down    tear everything down in the safe order, then `make check`
#   make help    list all targets
#
# Recipes run in bash (not your zsh) with strict mode: any failing command stops make.
SHELL       := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

# ---- Settings (override on the command line: make app RELEASE=foo) ----------------
export AWS_PROFILE ?= aws-k8s
REGION      ?= eu-north-1

# RELEASE  = the name of this installation of the chart. It becomes the name of the
#            Deployment, Service, ServiceMonitor, PrometheusRule, the Prometheus `job`
#            label and the alert's summary. Helm stores its history as Secrets named
#            sh.helm.release.v1.<RELEASE>.v<N> in NAMESPACE.
# NAMESPACE = the folder (in the cluster, not on disk) all of those objects live in.
#            Same release name in another namespace = a second, independent install.
# Chart name (aws-k8s-app) = which package; release = this copy of it. Never put a
# version in the release name: versions are revisions of one release (helm history).
RELEASE     ?= hello
NAMESPACE   ?= web

# Monitoring stack: pinned chart version, fixed release/namespace (Secret kps-grafana etc.
# are named after the release).
KPS_RELEASE := kps
KPS_NS      := monitoring
KPS_VERSION := 94.2.0

CHART       := charts/aws-k8s-app
# Single source of truth for the app version: Chart.yaml appVersion. It is the image tag
# pushed to ECR, the APP_VERSION baked into the image, and the tag the chart deploys.
VERSION     := $(shell sed -n 's/^appVersion: *"\{0,1\}\([^"]*\)"\{0,1\}.*/\1/p' $(CHART)/Chart.yaml)
TFVARS      := infra/terraform.tfvars
CLUSTER     := $(shell sed -n 's/^cluster_name *= *"\([^"]*\)".*/\1/p' $(TFVARS) 2>/dev/null)
MY_IP       := $(shell sed -n 's/^my_ip_cidr *= *"\([^"]*\)".*/\1/p' $(TFVARS) 2>/dev/null)
TF          := terraform -chdir=infra
# Recursive (=) on purpose: only evaluated when a recipe uses it, i.e. after `make infra`.
REPO         = $(shell $(TF) output -raw ecr_repository_url)

.PHONY: help up down preflight infra kubeconfig image monitoring dashboard app \
        url traffic status grafana prometheus uninstall destroy check

help: ## List targets
	@grep -hE '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-12s %s\n", $$1, $$2}'

# ---- Lifecycle --------------------------------------------------------------------
up: ## Build the whole environment from nothing, and time it
	@start=$$(date +%s); \
	$(MAKE) --no-print-directory preflight infra kubeconfig image monitoring dashboard app; \
	s=$$(( $$(date +%s) - start )); \
	echo; echo ">>> make up finished in $$((s / 60)) min $$((s % 60)) s"; \
	$(MAKE) --no-print-directory url

down: uninstall destroy check ## Delete what Helm created, destroy Terraform, check leftovers

# ---- Steps (each can be run alone) ------------------------------------------------
preflight: ## Fail early: AWS session valid, public IP still the one in tfvars
	@aws sts get-caller-identity >/dev/null 2>&1 || { echo "AWS session expired: aws login --profile $(AWS_PROFILE)"; exit 1; }
	@current="$$(curl -fsS https://checkip.amazonaws.com)/32"; \
	if [ "$$current" != "$(MY_IP)" ]; then \
	  echo "Public IP changed: update my_ip_cidr in $(TFVARS) (EKS API + NLB only allow it)"; exit 1; fi
	@echo "preflight ok (profile $(AWS_PROFILE), cluster $(CLUSTER), app $(VERSION))"

infra: ## terraform apply (VPC, EKS, node group, ECR): ~12-15 min
	$(TF) init -input=false
	$(TF) apply -input=false -auto-approve

kubeconfig: ## Point kubectl at the cluster
	aws eks update-kubeconfig --region $(REGION) --name $(CLUSTER)
	kubectl get nodes

image: ## Build the app image and push it to ECR (skipped if the tag already exists)
	@repo="$(REPO)"; \
	if aws ecr describe-images --region $(REGION) --repository-name "$${repo##*/}" \
	     --image-ids imageTag=$(VERSION) >/dev/null 2>&1; then \
	  echo "$${repo##*/}:$(VERSION) already in ECR (tags are IMMUTABLE): skipping build"; exit 0; fi; \
	aws ecr get-login-password --region $(REGION) | docker login --username AWS --password-stdin "$${repo%%/*}"; \
	docker build --build-arg APP_VERSION=$(VERSION) -t "$$repo:$(VERSION)" app; \
	docker push "$$repo:$(VERSION)"

monitoring: ## Install kube-prometheus-stack (CRDs first: the app's ServiceMonitor needs them)
	helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
	helm upgrade --install $(KPS_RELEASE) prometheus-community/kube-prometheus-stack \
	  --version $(KPS_VERSION) -n $(KPS_NS) --create-namespace \
	  -f monitoring/kube-prometheus-stack-values.yaml --wait --timeout 10m

dashboard: ## Load my Grafana dashboard as a ConfigMap (the sidecar picks it up)
	kubectl create configmap aws-k8s-app-dashboard -n $(KPS_NS) \
	  --from-file=monitoring/dashboard/aws-k8s-app.json --dry-run=client -o yaml \
	  | kubectl label --local -f - grafana_dashboard=1 -o yaml \
	  | kubectl apply -f -

app: ## helm install/upgrade the app as release $(RELEASE) in namespace $(NAMESPACE)
	helm upgrade --install $(RELEASE) $(CHART) -n $(NAMESPACE) --create-namespace \
	  -f deploy/app-values.yaml \
	  --set image.repository="$(REPO)" \
	  --set "service.loadBalancerSourceRanges={$(MY_IP)}" \
	  --wait --timeout 5m
	helm list -n $(NAMESPACE)

# ---- Day-to-day -------------------------------------------------------------------
url: ## Print the app's public URL (the NLB's DNS can take ~2-3 min to resolve)
	@host=$$(kubectl get svc $(RELEASE) -n $(NAMESPACE) -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'); \
	echo "App: http://$$host/   (make traffic to generate load, make grafana for dashboards)"

traffic: ## ~2 min of traffic, half errors: makes the dashboard move and AppHighErrorRate fire
	@host=$$(kubectl get svc $(RELEASE) -n $(NAMESPACE) -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'); \
	for i in $$(seq 300); do \
	  curl -s -o /dev/null "http://$$host/" || true; curl -s -o /dev/null "http://$$host/error" || true; sleep 0.4; \
	done; echo "done"

status: ## Nodes, pods (with their node), Helm releases
	kubectl get nodes -o wide
	kubectl get pods -A -o wide --sort-by=.spec.nodeName
	helm list -A

grafana: ## Print the admin password, then port-forward Grafana to http://localhost:3000
	@echo "user admin / password: $$(kubectl get secret kps-grafana -n $(KPS_NS) -o jsonpath='{.data.admin-password}' | base64 -d)"
	kubectl port-forward -n $(KPS_NS) svc/kps-grafana 3000:80

prometheus: ## Port-forward Prometheus to http://localhost:9090
	kubectl port-forward -n $(KPS_NS) svc/kps-kube-prometheus-stack-prometheus 9090:9090

# ---- Teardown (order matters) -----------------------------------------------------
# --wait + --cascade foreground: return only once the Service's finalizer has let the
# controller delete the NLB. Otherwise terraform destroy hangs on its ENIs/SG in the VPC.
uninstall: ## helm uninstall the app (waits until the NLB is gone), then the stack
	helm uninstall $(RELEASE) -n $(NAMESPACE) --ignore-not-found --wait --cascade foreground --timeout 5m
	helm uninstall $(KPS_RELEASE) -n $(KPS_NS) --ignore-not-found --wait --timeout 5m

destroy: ## terraform destroy (asks for confirmation: type yes)
	$(TF) destroy -input=false

check: ## Read-only leftover check: everything below should be empty
	@echo "--- EKS clusters";    aws eks list-clusters --region $(REGION) --query 'clusters' --output text
	@echo "--- EC2 instances";   aws ec2 describe-instances --region $(REGION) --filters Name=instance-state-name,Values=pending,running,stopping,stopped --query 'Reservations[].Instances[].InstanceId' --output text
	@echo "--- Load balancers";  aws elbv2 describe-load-balancers --region $(REGION) --query 'LoadBalancers[].LoadBalancerName' --output text
	@echo "--- Project VPCs";    aws ec2 describe-vpcs --region $(REGION) --filters Name=tag:Project,Values=aws-k8s --query 'Vpcs[].VpcId' --output text
	@echo "--- EBS volumes";     aws ec2 describe-volumes --region $(REGION) --query 'Volumes[].VolumeId' --output text
	@echo "--- Elastic IPs";     aws ec2 describe-addresses --region $(REGION) --query 'Addresses[].PublicIp' --output text
	@echo "--- ECR repos";       aws ecr describe-repositories --region $(REGION) --query 'repositories[].repositoryName' --output text
	@echo "--- Terraform state"; $(TF) state list
	@echo "--- (empty everywhere = nothing left to pay for)"
