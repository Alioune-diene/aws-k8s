output "vpc_id" {
  description = "ID of the VPC."
  value       = module.vpc.vpc_id
}

output "public_subnet_ids" {
  description = "IDs of the public subnets."
  value       = module.vpc.public_subnets
}

output "cluster_name" {
  description = "Name of the EKS cluster (used by aws eks update-kubeconfig)."
  value       = module.eks.cluster_name
}

output "cluster_endpoint" {
  description = "Endpoint of the EKS cluster."
  value       = module.eks.cluster_endpoint
}
output "ecr_repository_url" {
  description = "URL of the app's ECR repository (docker tag/push target, Helm image.repository)."
  value       = aws_ecr_repository.app.repository_url
}
