terraform {
  required_version = ">= 1.6.0"
  required_providers {
    aws = { source = "hashicorp/aws", version = ">= 5.0" }
  }
}

provider "aws" {
  region = var.aws_region
}

locals {
  name = "primary-markets-tfstate"
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------
# S3 bucket for Terraform state
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "tfstate" {
  bucket        = "${local.name}-${data.aws_caller_identity.current.account_id}"
  force_destroy = false

  tags = {
    Name      = local.name
    ManagedBy = "terraform"
  }
}

resource "aws_s3_bucket_versioning" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tfstate" {
  bucket = aws_s3_bucket.tfstate.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "tfstate" {
  bucket                  = aws_s3_bucket.tfstate.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------------------------------------------------------------------------
# DynamoDB table for state locking
# ---------------------------------------------------------------------------
resource "aws_dynamodb_table" "tfstate_lock" {
  name         = "${local.name}-lock"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }

  tags = {
    Name      = "${local.name}-lock"
    ManagedBy = "terraform"
  }
}

# ---------------------------------------------------------------------------
# Variables & outputs
# ---------------------------------------------------------------------------
variable "aws_region" {
  description = "AWS region where the Terraform state bucket and lock table are created."
  type        = string
  default     = "eu-central-1"
}

output "tfstate_bucket_name" {
  description = "Name of the S3 bucket used to store Terraform state. Substitute into backend.tf REPLACE_ME_TFSTATE_BUCKET."
  value       = aws_s3_bucket.tfstate.bucket
}

output "tfstate_lock_table" {
  description = "Name of the DynamoDB table used for state locking. Substitute into backend.tf REPLACE_ME_TFSTATE_LOCK_TABLE."
  value       = aws_dynamodb_table.tfstate_lock.name
}
