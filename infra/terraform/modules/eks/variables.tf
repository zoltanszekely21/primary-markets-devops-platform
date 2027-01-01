variable "project" {
  description = "Project name used for resource naming and tagging."
  type        = string
}

variable "environment" {
  description = "Deployment environment (e.g. dev, staging, prod)."
  type        = string
}

variable "vpc_id" {
  description = "ID of the VPC in which to create the EKS cluster and node group."
  type        = string
}

variable "public_subnet_ids" {
  description = "List of public subnet IDs. Used for the EKS cluster endpoint when public access is enabled."
  type        = list(string)
}

variable "private_subnet_ids" {
  description = "List of private subnet IDs. EKS managed node groups are launched in these subnets."
  type        = list(string)
}

variable "kubernetes_version" {
  description = "Kubernetes version for the EKS cluster."
  type        = string
  default     = "1.29"
}

variable "endpoint_public_access" {
  description = "When true, the EKS API server endpoint is accessible from the public internet."
  type        = bool
  default     = true
}

variable "node_instance_types" {
  description = "List of EC2 instance types for the managed node group."
  type        = list(string)
  default     = ["t3.medium"]
}

variable "node_capacity_type" {
  description = "Capacity type for node group instances. Valid values: ON_DEMAND, SPOT."
  type        = string
  default     = "ON_DEMAND"
}

variable "node_desired_size" {
  description = "Desired number of worker nodes."
  type        = number
  default     = 2
}

variable "node_min_size" {
  description = "Minimum number of worker nodes."
  type        = number
  default     = 1
}

variable "node_max_size" {
  description = "Maximum number of worker nodes."
  type        = number
  default     = 5
}

variable "node_disk_size" {
  description = "Size in GiB of the root EBS volume for each node."
  type        = number
  default     = 50
}

variable "tags" {
  description = "Additional tags to merge onto all resources."
  type        = map(string)
  default     = {}
}
