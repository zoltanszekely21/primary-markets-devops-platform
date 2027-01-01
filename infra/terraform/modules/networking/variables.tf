variable "project" {
  description = "Project name used for resource naming and tagging."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
}

variable "vpc_cidr" {
  description = "CIDR block for the VPC."
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "List of CIDR blocks for public subnets. One per availability zone."
  type        = list(string)
}

variable "private_subnet_cidrs" {
  description = "List of CIDR blocks for private subnets. One per availability zone."
  type        = list(string)
}

variable "availability_zones" {
  description = "List of AWS availability zones to deploy subnets into."
  type        = list(string)
}

variable "single_nat_gateway" {
  description = "When true, provision a single NAT gateway shared across all private subnets. Reduces cost but eliminates AZ-level redundancy."
  type        = bool
  default     = false
}

variable "enable_flow_logs" {
  description = "When true, enable VPC Flow Logs shipped to a CloudWatch log group."
  type        = bool
  default     = true
}

variable "flow_log_retention_days" {
  description = "Number of days to retain VPC Flow Log events in CloudWatch."
  type        = number
  default     = 30
}

variable "tags" {
  description = "Additional tags to merge onto all resources."
  type        = map(string)
  default     = {}
}
