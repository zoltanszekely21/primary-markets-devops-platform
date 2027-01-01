output "bucket_id" {
  description = "Name (ID) of the audit log S3 bucket."
  value       = aws_s3_bucket.audit.id
}

output "bucket_arn" {
  description = "ARN of the audit log S3 bucket."
  value       = aws_s3_bucket.audit.arn
}

output "bucket_domain_name" {
  description = "Bucket domain name (e.g. <bucket>.s3.amazonaws.com)."
  value       = aws_s3_bucket.audit.bucket_domain_name
}

output "kms_key_arn" {
  description = "ARN of the KMS key used to encrypt the audit log bucket."
  value       = aws_kms_key.s3.arn
}
