output "cluster_name" {
  description = "Name of the EKS cluster."
  value       = aws_eks_cluster.this.name
}

output "cluster_endpoint" {
  description = "HTTPS endpoint of the EKS API server."
  value       = aws_eks_cluster.this.endpoint
}

output "cluster_ca_certificate" {
  description = "Base64-encoded certificate authority data for the EKS cluster."
  value       = aws_eks_cluster.this.certificate_authority[0].data
  sensitive   = true
}

output "cluster_oidc_issuer_url" {
  description = "Issuer URL of the EKS OIDC provider (with https://)."
  value       = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

output "oidc_provider_arn" {
  description = "ARN of the IAM OIDC provider associated with the EKS cluster."
  value       = aws_iam_openid_connect_provider.this.arn
}

output "node_group_role_arn" {
  description = "ARN of the IAM role attached to the EKS managed node group."
  value       = aws_iam_role.node_group.arn
}

output "cluster_autoscaler_role_arn" {
  description = "ARN of the IRSA IAM role for the cluster-autoscaler service account."
  value       = aws_iam_role.cluster_autoscaler.arn
}

output "kms_key_arn" {
  description = "ARN of the KMS key used to encrypt EKS secrets."
  value       = aws_kms_key.eks.arn
}

output "node_group_security_group_id" {
  description = "Cluster security group ID associated with the EKS control plane and nodes; used to grant RDS ingress access."
  value       = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
}
