provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project   = "aws-k8s"
      ManagedBy = "terraform"
    }
  }
}