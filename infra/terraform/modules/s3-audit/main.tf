locals {
  name_prefix = "${var.project}-${var.environment}"
}

data "aws_caller_identity" "current" {}

# ---------------------------------------------------------------------------
# KMS key for S3 encryption
# ---------------------------------------------------------------------------
resource "aws_kms_key" "s3" {
  description             = "KMS key for ${local.name_prefix} audit log S3 bucket"
  enable_key_rotation     = true
  deletion_window_in_days = 7

  tags = merge(var.tags, {
    Name = "${local.name_prefix}-s3-audit-kms"
  })
}

resource "aws_kms_alias" "s3" {
  name          = "alias/${local.name_prefix}-s3-audit"
  target_key_id = aws_kms_key.s3.key_id
}

# ---------------------------------------------------------------------------
# S3 audit log bucket
# ---------------------------------------------------------------------------
resource "aws_s3_bucket" "audit" {
  # Suffix with account ID to ensure global uniqueness
  bucket        = "${local.name_prefix}-audit-logs-${data.aws_caller_identity.current.account_id}"
  force_destroy = var.force_destroy

  # Object Lock must be enabled at bucket creation time
  object_lock_enabled = true

  tags = merge(var.tags, {
    Name = "${local.name_prefix}-audit-logs"
  })
}

# ---------------------------------------------------------------------------
# Versioning (required for Object Lock)
# ---------------------------------------------------------------------------
resource "aws_s3_bucket_versioning" "audit" {
  bucket = aws_s3_bucket.audit.id
  versioning_configuration {
    status = "Enabled"
  }
}

# ---------------------------------------------------------------------------
# Server-side encryption
# ---------------------------------------------------------------------------
resource "aws_s3_bucket_server_side_encryption_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.s3.arn
    }
    bucket_key_enabled = true
  }
}

# ---------------------------------------------------------------------------
# Object Lock — COMPLIANCE mode for regulatory immutability
# ---------------------------------------------------------------------------
resource "aws_s3_bucket_object_lock_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id

  rule {
    default_retention {
      mode = "COMPLIANCE"
      days = var.object_lock_days
    }
  }

  depends_on = [aws_s3_bucket_versioning.audit]
}

# ---------------------------------------------------------------------------
# Block all public access
# ---------------------------------------------------------------------------
resource "aws_s3_bucket_public_access_block" "audit" {
  bucket = aws_s3_bucket.audit.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# ---------------------------------------------------------------------------
# Lifecycle configuration: tiered storage transitions
# ---------------------------------------------------------------------------
resource "aws_s3_bucket_lifecycle_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id

  rule {
    id     = "tiered-storage-transition"
    status = "Enabled"

    filter {
      prefix = ""
    }

    transition {
      days          = 90
      storage_class = "STANDARD_IA"
    }

    transition {
      days          = 365
      storage_class = "GLACIER"
    }
  }

  depends_on = [aws_s3_bucket_versioning.audit]
}

# ---------------------------------------------------------------------------
# Bucket policy: enforce TLS, deny unencrypted uploads, restrict PutObject
# ---------------------------------------------------------------------------
resource "aws_s3_bucket_policy" "audit" {
  bucket = aws_s3_bucket.audit.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat(
      [
        {
          Sid       = "DenyHTTP"
          Effect    = "Deny"
          Principal = "*"
          Action    = "s3:*"
          Resource = [
            aws_s3_bucket.audit.arn,
            "${aws_s3_bucket.audit.arn}/*"
          ]
          Condition = {
            Bool = {
              "aws:SecureTransport" = "false"
            }
          }
        },
        {
          Sid       = "DenyUnencryptedUploads"
          Effect    = "Deny"
          Principal = "*"
          Action    = "s3:PutObject"
          Resource  = "${aws_s3_bucket.audit.arn}/*"
          Condition = {
            StringNotEquals = {
              "s3:x-amz-server-side-encryption" = "aws:kms"
            }
          }
        }
      ],
      length(var.allowed_principal_arns) > 0 ? [
        {
          Sid    = "AllowAuthorisedPutObject"
          Effect = "Allow"
          Principal = {
            AWS = var.allowed_principal_arns
          }
          Action   = "s3:PutObject"
          Resource = "${aws_s3_bucket.audit.arn}/*"
          Condition = {
            StringEquals = {
              "s3:x-amz-server-side-encryption" = "aws:kms"
            }
          }
        }
      ] : []
    )
  })

  depends_on = [aws_s3_bucket_public_access_block.audit]
}

# ---------------------------------------------------------------------------
# Server access logging (optional, only if access_log_bucket is set)
# ---------------------------------------------------------------------------
resource "aws_s3_bucket_logging" "audit" {
  count = var.access_log_bucket != "" ? 1 : 0

  bucket        = aws_s3_bucket.audit.id
  target_bucket = var.access_log_bucket
  target_prefix = "${local.name_prefix}-audit-logs/"
}
