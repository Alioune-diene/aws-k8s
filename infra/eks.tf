module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.29.0"

  # Same name as the VPC so every resource of the project is easy to find and attribute.
  name = var.cluster_name

  # 1.36: in standard support until Aug 2027 ($0.10/h; extended support is $0.60/h) and mature
  # enough for the module and Helm charts. Pinned in a variable so upgrades are deliberate.
  kubernetes_version = var.kubernetes_version

  # Plug the cluster into the VPC from vpc.tf (also creates the implicit dependency VPC -> EKS).
  vpc_id = module.vpc.vpc_id

  # Public subnets in 2 AZs: EKS needs >= 2 AZs for the control-plane ENIs, and with no NAT
  # the nodes must live in public subnets to reach the internet (ECR, EKS API).
  subnet_ids = module.vpc.public_subnets

  # true: the default (false) makes the API private-only, unreachable from my laptop without a VPN.
  endpoint_public_access = true
  # Only my IP may reach the public API endpoint; nodes use the private endpoint (on by default).
  endpoint_public_access_cidrs = [var.my_ip_cidr]

  # Creates an access entry giving my IAM role cluster-admin; without it kubectl gets "Unauthorized".
  enable_cluster_creator_admin_permissions = true

  # Access entries only (EKS API), no legacy aws-auth ConfigMap that can lock everyone out.
  authentication_mode = "API"
  # false: IRSA needs an IAM OIDC provider, which my account's SCP denies (iam:*Provider*).
  # Pod Identity (eks-pod-identity-agent add-on) is used instead if a pod needs AWS permissions.
  enable_irsa = false

  # No customer-managed KMS key: ~$1/month and each rebuild would leave a key pending deletion.
  # EKS already envelope-encrypts all Kubernetes API data by default with an AWS-owned key.
  create_kms_key    = false
  encryption_config = null

  # No control-plane logs to CloudWatch (billed per GB, audit logs are chatty).
  # In production I would keep at least "audit".
  enabled_log_types           = []
  create_cloudwatch_log_group = false

  # Cluster components installed and kept up to date by EKS. Keys = exact EKS add-on names.
  # most_recent = false: install the default version tested for this Kubernetes version
  # instead of "newest that day", so rebuilds are reproducible.
  addons = {
    # vpc-cni: gives every pod a real VPC IP; must exist BEFORE the nodes or they never become Ready.
    vpc-cni = {
      before_compute = true
      most_recent    = false
    }

    # eks-pod-identity-agent: Pod Identity, my replacement for IRSA; installed before the nodes too.
    eks-pod-identity-agent = {
      before_compute = true
      most_recent    = false
    }

    # kube-proxy: implements Services on each node (routes Service IPs to pods).
    kube-proxy = {
      most_recent = false
    }

    # coredns: in-cluster DNS (myapp.app.svc.cluster.local); runs as pods, so needs nodes first.
    coredns = {
      most_recent = false
    }
  }

  eks_managed_node_groups = {
    default = {
      # Amazon Linux 2023 EKS-optimized image (default and recommended since K8s 1.30).
      ami_type = "AL2023_x86_64_STANDARD"
      # c7i-flex.large (2 vCPU, 4 GiB, max 29 pods): the Free Plan only allows free-tier-eligible
      # types (t3.medium was refused by RunInstances), and t3.small (2 GiB, 11 pods) is too small
      # for kube-prometheus-stack + system pods in Phase 5.
      instance_types = ["c7i-flex.large"]
      # 2 nodes (one per AZ) for the demo; max 3 leaves room for a rolling node update.
      min_size     = 1
      max_size     = 3
      desired_size = 2
    }
  }
}
