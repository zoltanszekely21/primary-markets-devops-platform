variable "project" {
  description = "Project name used for resource naming and tagging."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, uat, prod)."
  type        = string
}

variable "force_destroy" {
  description = "Allow Terraform to destroy the bucket even if it contains objects. Must be false in production (Object Lock prevents deletion anyway)."
  type        = bool
  default     = false
}

variable "object_lock_days" {
  description = "Default Object Lock COMPLIANCE retention period in days. 365 in prod for regulatory compliance; shorter values are acceptable in lower environments."
  type        = number
  default     = 365
}

variable "allowed_principal_arns" {
  description = "List of IAM principal ARNs (roles, users) permitted to write audit events via PutObject. Leave empty to omit the allow statement."
  type        = list(string)
  default     = []
}

variable "access_log_bucket" {
  description = "Name of an existing S3 bucket to receive server access logs. Leave empty to disable access logging."
  type        = string
  default     = ""
}

variable "tags" {
  description = "Additional tags to merge onto all resources."
  type        = map(string)
  default     = {}
}
