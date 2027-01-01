output "repository_urls" {
  description = "Map of repository short name to repository URL."
  value = {
    for name, repo in aws_ecr_repository.main :
    name => repo.repository_url
  }
}

output "repository_arns" {
  description = "Map of repository short name to repository ARN."
  value = {
    for name, repo in aws_ecr_repository.main :
    name => repo.arn
  }
}

output "kms_key_arn" {
  description = "ARN of the KMS key used to encrypt ECR repositories."
  value       = aws_kms_key.ecr.arn
}
