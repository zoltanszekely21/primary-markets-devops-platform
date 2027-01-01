#!/usr/bin/env bash
set -euo pipefail

# Update local kubeconfig for a Primary Markets EKS cluster.
# Usage: ./eks-kubeconfig.sh <env>

ENV=${1:-dev}
AWS_REGION=${AWS_REGION:-eu-central-1}
CLUSTER_NAME="primary-markets-${ENV}-eks"

echo "Updating kubeconfig for cluster: ${CLUSTER_NAME} (region: ${AWS_REGION})"
aws eks update-kubeconfig \
  --region "${AWS_REGION}" \
  --name "${CLUSTER_NAME}" \
  --alias "primary-markets-${ENV}"

echo "Current context: $(kubectl config current-context)"
echo "Nodes:"
kubectl get nodes -o wide
