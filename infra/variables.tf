variable "region" {
  description = "Name of an AWS region."
  type        = string
  default     = "eu-north-1"
}

variable "cluster_name" {
  description = "Name of the EKS cluster."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
}

variable "my_ip_cidr" {
  description = "My public IP as /32 (curl -s https://checkip.amazonaws.com); only source allowed on the public EKS API endpoint."
  type        = string

  validation {
    condition     = can(cidrhost(var.my_ip_cidr, 0)) && endswith(var.my_ip_cidr, "/32")
    error_message = "my_ip_cidr must be a single IPv4 address in CIDR form, e.g. 203.0.113.10/32."
  }
}

variable "kubernetes_version" {
  description = "Kubernetes version to use for the EKS cluster."
  type        = string
  default     = "1.36"
}