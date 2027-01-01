variable "project" {
  description = "Project name used for resource naming and tagging."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, uat, prod)."
  type        = string
}

variable "vpc_id" {
  description = "ID of the VPC in which to place the RDS instance."
  type        = string
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs for the DB subnet group."
  type        = list(string)
}

variable "eks_security_group_id" {
  description = "Security group ID of the EKS node group; granted ingress on port 5432."
  type        = string
}

variable "engine_version" {
  description = "PostgreSQL engine version."
  type        = string
  default     = "15.4"
}

variable "instance_class" {
  description = "RDS instance class."
  type        = string
  default     = "db.t3.micro"
}

variable "allocated_storage" {
  description = "Allocated storage in GiB."
  type        = number
  default     = 20
}

variable "db_username" {
  description = "Master database username."
  type        = string
  default     = "pmadmin"
}

variable "db_password" {
  description = "Master database password. Provide via SSM Parameter Store or Secrets Manager in production; never hard-code."
  type        = string
  sensitive   = true
}

variable "multi_az" {
  description = "Enable Multi-AZ deployment for high availability. Should be true in UAT and prod."
  type        = bool
  default     = false
}

variable "backup_retention_period" {
  description = "Number of days to retain automated backups. Default 7 days; use 1 in dev to reduce costs and 35 in prod for compliance."
  type        = number
  default     = 7
}

variable "deletion_protection" {
  description = "Enable deletion protection. Should be true in prod to prevent accidental data loss."
  type        = bool
  default     = false
}

variable "skip_final_snapshot" {
  description = "Skip the final snapshot when the DB instance is deleted. Set false in prod."
  type        = bool
  default     = true
}

variable "performance_insights_enabled" {
  description = "Enable Performance Insights for query-level monitoring. Recommended in UAT and prod."
  type        = bool
  default     = false
}

variable "tags" {
  description = "Additional tags to merge onto all resources."
  type        = map(string)
  default     = {}
}
