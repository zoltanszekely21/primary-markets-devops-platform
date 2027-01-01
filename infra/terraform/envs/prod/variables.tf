variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "eu-central-1"
}

variable "project" {
  description = "Project identifier"
  type        = string
  default     = "primary-markets"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "prod"
}

variable "vpc_cidr" {
  type    = string
  default = "10.30.0.0/16"
}

variable "public_subnet_cidrs" {
  type    = list(string)
  default = ["10.30.1.0/24", "10.30.2.0/24"]
}

variable "private_subnet_cidrs" {
  type    = list(string)
  default = ["10.30.11.0/24", "10.30.12.0/24"]
}

variable "availability_zones" {
  type    = list(string)
  default = ["eu-central-1a", "eu-central-1b"]
}

variable "kubernetes_version" {
  type    = string
  default = "1.29"
}

variable "db_username" {
  description = "RDS master username"
  type        = string
  default     = "pmadmin"
}

variable "db_password" {
  description = "RDS master password (use SSM or Secrets Manager in practice)"
  type        = string
  sensitive   = true
}
