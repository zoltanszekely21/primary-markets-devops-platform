variable "project" {
  description = "Project name used for resource naming and tagging."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, uat, prod)."
  type        = string
}

variable "repository_names" {
  description = "List of ECR repository short names. Repositories are created as <project>/<name>."
  type        = list(string)
  default     = ["api-gateway", "issuance-service", "order-book-service"]
}

variable "force_delete" {
  description = "If true, delete the repository even if it contains images. Enable only in dev/test environments."
  type        = bool
  default     = false
}

variable "allowed_account_ids" {
  description = "List of AWS account IDs that are granted push/pull access via repository policy. Leave empty to skip policy creation."
  type        = list(string)
  default     = []
}

variable "tags" {
  description = "Additional tags to merge onto all resources."
  type        = map(string)
  default     = {}
}
