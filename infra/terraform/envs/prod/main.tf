# Production applies require manual approval in CI/CD (see pipelines/gitlab/templates/.gitlab-ci.yml)

provider "aws" {
  region = var.aws_region
}

locals {
  project     = var.project
  environment = var.environment
  common_tags = {
    Project     = var.project
    Environment = var.environment
    ManagedBy   = "terraform"
    Team        = "platform-engineering"
  }
}

module "networking" {
  source = "../../modules/networking"

  project     = local.project
  environment = local.environment

  vpc_cidr             = var.vpc_cidr
  public_subnet_cidrs  = var.public_subnet_cidrs
  private_subnet_cidrs = var.private_subnet_cidrs
  availability_zones   = var.availability_zones
  single_nat_gateway   = false # HA NAT gateways in prod
  enable_flow_logs     = true
  tags                 = local.common_tags
}

module "eks" {
  source = "../../modules/eks"

  project     = local.project
  environment = local.environment

  vpc_id             = module.networking.vpc_id
  public_subnet_ids  = module.networking.public_subnet_ids
  private_subnet_ids = module.networking.private_subnet_ids

  kubernetes_version     = var.kubernetes_version
  node_instance_types    = ["m5.xlarge"]
  node_capacity_type     = "ON_DEMAND"
  node_desired_size      = 4
  node_min_size          = 3
  node_max_size          = 12
  node_disk_size         = 100
  endpoint_public_access = false # private-only EKS API in prod
  tags                   = local.common_tags
}

module "ecr" {
  source = "../../modules/ecr"

  project          = local.project
  environment      = local.environment
  repository_names = ["api-gateway", "issuance-service", "order-book-service"]
  force_delete     = false
  tags             = local.common_tags
}

module "rds" {
  source = "../../modules/rds"

  project     = local.project
  environment = local.environment

  vpc_id                = module.networking.vpc_id
  private_subnet_ids    = module.networking.private_subnet_ids
  eks_security_group_id = module.eks.node_group_security_group_id

  instance_class               = "db.r6g.large"
  allocated_storage            = 100
  db_username                  = var.db_username
  db_password                  = var.db_password
  multi_az                     = true
  backup_retention_period      = 35
  deletion_protection          = true
  skip_final_snapshot          = false
  performance_insights_enabled = true
  tags                         = local.common_tags
}

module "s3_audit" {
  source = "../../modules/s3-audit"

  project          = local.project
  environment      = local.environment
  force_destroy    = false
  object_lock_days = 365 # full-year COMPLIANCE retention in prod
  tags             = local.common_tags
}
