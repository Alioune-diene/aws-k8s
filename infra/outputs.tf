output "bucket_name" {
  description = "Name of the warm-up S3 bucket."
  value       = aws_s3_bucket.this.bucket
}

output "bucket_arn" {
  description = "ARN of the warm-up S3 bucket."
  value       = aws_s3_bucket.this.arn
}
