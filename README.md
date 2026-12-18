# AWS Kubernetes Platform Project

Infrastructure from scratch in Terraform: an AWS VPC and an EKS cluster (IAM, node groups), a containerised app deployed with Helm, Prometheus/Grafana monitoring (dashboards, alerting), environment destroyed and recreated reproducibly.

**One command builds everything, one command removes it:** `make up` goes from an empty AWS account to a monitored app behind a public load balancer in **15 min 32 s** (measured). `make down` deletes it all and checks that nothing is left to pay for.

![Grafana dashboard of the app: request rate by status, error ratio, p95 latency](assets/grafana_dashboard.png)

## Contents

- [Architecture](#architecture)
- [What's in the repo](#whats-in-the-repo)
- [Run it](#run-it)
- [Monitoring and alerting](#monitoring-and-alerting)
- [Design decisions](#design-decisions)
- [Cost](#cost)
- [Security](#security)
- [What I learned](#what-i-learned)
- [Next steps](#next-steps)
- [Cheat sheet](#cheat-sheet)

## Architecture

```mermaid
flowchart LR
    me([My laptop<br/>make / kubectl / helm])
    user([Browser])

    subgraph aws[AWS account · eu-north-1]
        ecr[(ECR<br/>aws-k8s-app<br/>immutable tags)]
        cp[EKS control plane<br/>managed by AWS · K8s 1.36]

        subgraph vpc[VPC 10.0.0.0/16 · public subnets only, no NAT]
            nlb[Network Load Balancer<br/>only my IP allowed]

            subgraph a[eu-north-1a · 10.0.101.0/24]
                n1[Node c7i-flex.large]
            end
            subgraph b[eu-north-1b · 10.0.102.0/24]
                n2[Node c7i-flex.large]
            end
        end
    end

    me -- "terraform apply" --> cp
    me -- "docker push" --> ecr
    me -- "kubectl / helm<br/>(API allowed for my IP only)" --> cp
    user -- "HTTP :80" --> nlb
    nlb --> n1 & n2
    cp -. schedules pods .-> n1 & n2
    n1 & n2 -. pull image .-> ecr
```

What runs on the two nodes:

| Namespace | What | Kind |
|---|---|---|
| `web` | the app (`hello` release, 2 replicas, one per node) | Deployment + Service (LoadBalancer) + ServiceMonitor + PrometheusRule |
| `monitoring` | Prometheus, Alertmanager | StatefulSets (created by the Prometheus Operator) |
| `monitoring` | Grafana, Prometheus Operator, kube-state-metrics | Deployments |
| `monitoring` | node-exporter | DaemonSet (one per node) |
| `kube-system` | VPC CNI (`aws-node`), kube-proxy, Pod Identity agent | DaemonSets (EKS add-ons) |
| `kube-system` | CoreDNS | Deployment (EKS add-on) |

![Output of make status: 2 nodes, every pod and the node it runs on, the two Helm releases](assets/make_status_output.png)

How a request becomes a metric, then an alert:

```mermaid
flowchart LR
    req[HTTP request] --> app[FastAPI middleware<br/>http_requests_total<br/>http_request_duration_seconds]
    app -- "/metrics, scraped every 30s<br/>(ServiceMonitor)" --> prom[Prometheus]
    prom --> graf[Grafana dashboard<br/>loaded from a ConfigMap]
    prom -- "AppHighErrorRate<br/>5xx ratio > 5% for 1m<br/>(PrometheusRule)" --> am[Alertmanager]
```

## What's in the repo

```
infra/        Terraform: VPC, EKS cluster + managed node group, ECR repository
app/          FastAPI app (/, /healthz, /metrics, /error) and its Dockerfile
charts/       Hand-written Helm chart for the app (Deployment, Service, ServiceMonitor, PrometheusRule)
deploy/       Values for running the chart on this cluster (NLB, monitoring objects on)
monitoring/   Pinned kube-prometheus-stack values and the Grafana dashboard JSON
Makefile      The whole lifecycle: make up / make down
assets/       Screenshots used in this README
```

| Component | Version (pinned) |
|---|---|
| Terraform | 1.16.5 (providers locked in `.terraform.lock.hcl`) |
| terraform-aws-modules/vpc | 6.7.3 |
| terraform-aws-modules/eks | 21.29.0 |
| Kubernetes (EKS) | 1.36 |
| kube-prometheus-stack chart | 94.2.0 |
| Python base image | 3.13.18-slim-trixie |
| FastAPI / uvicorn / prometheus-client | 0.162.0 / 0.54.0 / 0.26.0 |

## Run it

### Prerequisites

| Tool | Version used |
|---|---|
| aws CLI | 2.37.9 |
| Terraform | 1.16.5 |
| kubectl | 1.36 |
| Helm | 4.3.0 |
| Docker | 29.3 |
| GNU Make | 4.4 |

An AWS profile named `aws-k8s` (override with `AWS_PROFILE=...`), signed in with `aws login`.

### Build, use, destroy

```bash
cp infra/terraform.tfvars.example infra/terraform.tfvars   # set cluster_name and my_ip_cidr
aws login --profile aws-k8s

make up          # ~15 min: Terraform -> image -> monitoring -> dashboard -> app
make url         # public URL of the app (DNS takes ~2-3 min to resolve)
make traffic     # 2 min of load, half of it errors: the dashboard moves, the alert fires
make grafana     # http://localhost:3000 (prints the generated admin password)
make prometheus  # http://localhost:9090

make down        # uninstall (waits for the NLB to be deleted), terraform destroy, leftover check
```

`make help` lists every step. Each step can be run on its own and safely run twice, e.g. `make app` after editing the chart.

What `make up` does, in order:

1. **preflight**: stops early if the AWS session has expired or my public IP no longer matches `my_ip_cidr`.
2. **infra**: `terraform apply`: VPC, subnets, IGW, IAM roles, EKS cluster, add-ons, node group, ECR (about 12 minutes of the total).
3. **kubeconfig**: `aws eks update-kubeconfig`.
4. **image**: `docker build --build-arg APP_VERSION=<version>` then push to ECR (skipped if that tag already exists, since tags are immutable).
5. **monitoring**: `helm install` of kube-prometheus-stack. It goes before the app because it installs the CRDs (ServiceMonitor, PrometheusRule) the app's chart uses.
6. **dashboard**: my dashboard JSON as a ConfigMap labelled `grafana_dashboard=1`; Grafana's sidecar loads it.
7. **app**: `helm install` of the app as release `hello` in namespace `web`.

The app's version has **one source of truth**, `appVersion` in `charts/aws-k8s-app/Chart.yaml`. It is the image tag, the `APP_VERSION` baked into the image and the tag Helm deploys.

## Monitoring and alerting

- The app counts every request in one FastAPI middleware: a **counter** `http_requests_total{method, path, status}` and a **histogram** `http_request_duration_seconds{method, path}`. `path` is the route template, not the raw URL, so the number of series stays bounded.
- A **ServiceMonitor** (part of the chart) tells the Prometheus Operator to scrape the Service's `/metrics`.
- The dashboard shows the golden signals: traffic by status, error ratio and p95 latency. Probes and scrapes are excluded, so they don't dilute the numbers. A `Namespace` dropdown means it doesn't depend on where the app is installed.
- **AppHighErrorRate** fires when more than 5% of user requests return a 5xx for 1 minute. `make traffic` hits `/error` on purpose to trigger it.

| Pending (condition true, waiting for `for: 1m`) | Firing (sent to Alertmanager) |
|---|---|
| ![AppHighErrorRate pending in Prometheus](assets/AppHighErrorRate_prometheus.png) | ![AppHighErrorRate firing in Prometheus](assets/AppHighErrorRate_prometheus_firing.png) |

## Design decisions

| Decision | Why | Trade-off / what production would do |
|---|---|---|
| Public subnets only, **no NAT gateway** | NAT costs ~$33/month | Nodes have public IPs (protected by security groups). Production: private subnets + NAT or VPC endpoints. |
| EKS API public but **restricted to my IP** | kubectl from my laptop without a VPN | `make up` checks the IP first, because a changed home IP locks me out. |
| `c7i-flex.large` nodes (2 vCPU, 4 GiB) × 2 | The Free Plan only allows free-tier-eligible types; `t3.small` is too small for the monitoring stack | Sized by measurement: Grafana was `OOMKilled` at 256 Mi and now has 512 Mi. |
| **Pod Identity**, not IRSA | The account's SCP denies creating IAM OIDC providers | Pod Identity is the newer AWS recommendation anyway. |
| Access entries (`authentication_mode = "API"`) | No legacy `aws-auth` ConfigMap that can lock everyone out | |
| No customer KMS key, no control-plane logs | Each rebuild would leave a key pending deletion; logs are billed per GB | EKS still encrypts secrets with an AWS-owned key. Production keeps at least audit logs. |
| ECR with **immutable tags** and scan on push | A tag always means the same image; a rollback really goes back | Every change needs a new version. |
| Prometheus data in `emptyDir`, 6 h retention | No EBS volume, nothing left behind after destroy | Metrics are lost when the pod restarts. Production: a PersistentVolume or remote storage. |
| Grafana / Prometheus via `kubectl port-forward` | No second load balancer to pay for, nothing exposed | Production: Ingress + SSO. |
| Hand-written Helm chart | To understand every line rather than copy `helm create` | |
| **Destroy after every session** | The real cost protection: budget alerts arrive hours late | Cheap to do because everything rebuilds from code in 15 min. |

## Cost

On-demand prices in eu-north-1 while the environment is up:

| Item | $/hour |
|---|---|
| EKS control plane (standard support) | 0.100 |
| 2 × c7i-flex.large | 0.182 |
| 4 public IPv4 addresses (2 nodes + NLB in 2 AZs) | 0.020 |
| Network Load Balancer | ~0.023 |
| 2 × 20 GiB gp3 root volumes | ~0.005 |
| **Total** | **~$0.33/hour** |

A typical 1–2 hour session costs about $0.35–0.70. With `make down` at the end, nothing keeps running between sessions: the leftover check covers clusters, instances, load balancers, VPCs, EBS volumes, Elastic IPs and ECR. Version 1.36 is in standard support; an old version in extended support would cost $0.60/hour for the control plane alone.

## Security

- **No root user, no long-lived keys**: `aws login` gives temporary credentials that expire on their own.
- **Nothing secret in Git**: `*.tfvars`, state files and kubeconfigs are ignored. Grafana's admin password is generated by the chart into a Kubernetes Secret, never written in a file.
- **Network**: the EKS API and the app's load balancer only accept my IP (`endpoint_public_access_cidrs`, `loadBalancerSourceRanges`).
- **Container**: non-root user (uid 10001), `runAsNonRoot`, read-only root filesystem, all Linux capabilities dropped, no privilege escalation.
- **Least privilege for nodes**: the node role can only *read* from ECR.
- **Supply chain**: every tool, module, provider, chart, base image and Python package is pinned to an exact version; tools were installed from verified sources (GPG/checksums).

## What I learned

Problems I actually hit, and what they taught me:

- **Node group stuck in `CREATING` for 30+ minutes with 0 instances**: EKS reported nothing useful. CloudTrail showed `RunInstances` failing because the Free Plan only accepts free-tier-eligible instance types (`t3.medium` isn't one). Lesson: when a managed service hangs, look one layer down (node group → Auto Scaling group → CloudTrail, which records denied calls too).
- **Grafana in `CrashLoopBackOff`**: `kubectl describe` showed `OOMKilled` (exit code 137). Lesson: memory limits come from measuring, not guessing. A limit too low kills the pod; a request too high wastes the node.
- **The app's ServiceMonitor was silently ignored**: by default the Prometheus Operator only watches objects labelled with its own release. Lesson: "no error" doesn't mean "working"; check the target list.
- **`/metrics` answered 307**: mounting the metrics app redirects to `/metrics/`. A plain route fixed it.
- **Docker `CMD` without commas**: invalid JSON makes Docker fall back to shell form without any warning.
- **A broken release didn't cause downtime**: with 2 replicas the default rolling update means 1 extra pod and 0 unavailable, so the old pods keep serving until a new one passes its readiness probe. A bad image tag just stalls the rollout, and `helm rollback` fixes it by creating a new revision.
- **Destroy order matters**: the NLB is created by Kubernetes, not Terraform. If the cluster is destroyed first, its network interfaces block deleting the VPC. `make down` uninstalls and waits first.

## Next steps

- Private subnets + VPC endpoints for ECR/S3/STS instead of public nodes.
- CI (GitHub Actions with OIDC, no stored keys): `terraform plan` and `helm lint` on pull requests, image build and push on tag.
- Terraform remote state in S3 with locking.
- AWS Load Balancer Controller + Ingress with TLS, instead of a per-Service NLB.
- HorizontalPodAutoscaler for the app; Cluster Autoscaler or Karpenter for nodes.
- Alertmanager routing to email/Slack, plus SLO-based burn-rate alerts.
- Persistent storage for Prometheus (EBS CSI driver) or a managed service (Amazon Managed Prometheus/Grafana).

## Cheat sheet

```bash
# Lifecycle
make up | make down | make check            # build / destroy / leftover check
make app                                    # redeploy the app only (after a chart change)

# Look around
make status                                 # nodes, pods with their node, Helm releases
kubectl get deploy,sts,ds -A                # who manages which pods
kubectl describe pod <pod> -n <ns>          # events, restarts, OOMKilled, probe failures
kubectl logs <pod> -n <ns> [-c <container>] [--previous]

# Helm: a release = (namespace, name); every change is a numbered revision
helm list -A
helm history hello -n web
helm rollback hello <revision> -n web
helm template hello charts/aws-k8s-app -f deploy/app-values.yaml --set image.repository=x   # render locally

# Terraform
terraform -chdir=infra plan
terraform -chdir=infra state list
terraform -chdir=infra output

# PromQL used by the dashboard and the alert
sum by (status) (rate(http_requests_total{namespace="web"}[1m]))
histogram_quantile(0.95, sum by (le) (rate(http_request_duration_seconds_bucket[5m])))
```
