#!/usr/bin/env bash
set -euo pipefail

# Rotate secrets for Primary Markets platform.
# Covers: RDS master password, Datadog API key k8s secret.
# Usage: ./rotate-secrets.sh <env> <secret-type>
# Example: ./rotate-secrets.sh prod datadog

ENV=${1:-dev}
SECRET_TYPE=${2:-all}
AWS_REGION=${AWS_REGION:-eu-central-1}
CLUSTER_NAME="primary-markets-${ENV}-eks"

_log() { echo "[$(date -Iseconds)] $*"; }
_die() { echo "ERROR: $*" >&2; exit 1; }

rotate_datadog_secret() {
  _log "Rotating Datadog API key k8s secret in namespace 'datadog' (${ENV})"
  [[ -z "${DD_API_KEY:-}" ]] && _die "DD_API_KEY must be set"

  aws eks update-kubeconfig --region "${AWS_REGION}" --name "${CLUSTER_NAME}"

  kubectl create secret generic datadog-secret \
    --namespace datadog \
    --from-literal=api-key="${DD_API_KEY}" \
    --dry-run=client -o yaml | kubectl apply -f -

  _log "Restarting Datadog agent pods to pick up new secret..."
  kubectl rollout restart daemonset/datadog -n datadog
  kubectl rollout status daemonset/datadog -n datadog --timeout=5m
  _log "Datadog secret rotated successfully."
}

rotate_rds_password() {
  _log "Rotating RDS master password for ${ENV}..."
  SECRET_ID="primary-markets/${ENV}/rds-password"

  NEW_PASSWORD=$(aws secretsmanager get-random-password \
    --password-length 32 \
    --exclude-characters '"@/\' \
    --query RandomPassword --output text)

  aws secretsmanager put-secret-value \
    --secret-id "${SECRET_ID}" \
    --secret-string "${NEW_PASSWORD}" \
    --region "${AWS_REGION}"

  DB_IDENTIFIER="primary-markets-${ENV}-postgres"
  aws rds modify-db-instance \
    --db-instance-identifier "${DB_IDENTIFIER}" \
    --master-user-password "${NEW_PASSWORD}" \
    --apply-immediately \
    --region "${AWS_REGION}"

  _log "Waiting for RDS to apply password change..."
  aws rds wait db-instance-available \
    --db-instance-identifier "${DB_IDENTIFIER}" \
    --region "${AWS_REGION}"

  _log "RDS password rotated. Update application secrets accordingly."
}

case "${SECRET_TYPE}" in
  datadog)  rotate_datadog_secret ;;
  rds)      rotate_rds_password ;;
  all)
    rotate_datadog_secret
    rotate_rds_password
    ;;
  *)
    _die "Unknown secret type: ${SECRET_TYPE}. Valid: datadog, rds, all"
    ;;
esac
