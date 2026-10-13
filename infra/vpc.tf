data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "zone-type"
    values = ["availability-zone"]
  }
}

locals {
  # 2 AZs: EKS requires subnets in ≥2 AZs for control-plane HA
  azs = slice(data.aws_availability_zones.available.names, 0, 2)

  # One /24 per AZ, derived from vpc_cidr so they always fit inside the VPC
  # (/16 + 8 bits = /24; numbers 101+ leave 0-100 free for private subnets later)
  public_subnets = [for i in range(length(local.azs)) : cidrsubnet(var.vpc_cidr, 8, i + 101)]
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.7.3"
  # Name to be used on all the resources as identifier
  name = var.cluster_name

  # The IPV4 CIDR block for the VPC.
  cidr = var.vpc_cidr

  azs = local.azs

  # Same order as azs: public_subnets[0] goes in azs[0], etc.
  public_subnets = local.public_subnets

  # False: NAT costs ~$33/month; nodes use public IPs instead.
  enable_nat_gateway = false
  # true: no NAT so we need public IP to reach EKS API/ECR, or they fail to join
  map_public_ip_on_launch = true
  # Set to true to enable DNS hostnames and DNS support in the VPC. This is required for EKS clusters.
  enable_dns_hostnames = true
  enable_dns_support   = true

  # Tags
  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
}   