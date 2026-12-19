output "state_bucket_name" {
  description = "Name of the CloudWalker Terraform state bucket"
  value       = aws_s3_bucket.tfstate.id
}