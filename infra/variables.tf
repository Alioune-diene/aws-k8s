variable "region" {
  description = "Name of an AWS region."
  type        = string
  default     = "eu-north-1"
}

variable "bucket_name" {
  description = "Globally unique S3 bucket name (3–63 chars, lowercase letters, digits, dots, hyphens)"
  type        = string
}