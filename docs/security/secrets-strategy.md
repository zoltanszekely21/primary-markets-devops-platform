# Secrets Strategy — Primary Markets DevOps Platform

**Version:** 1.1
**Last Reviewed:** 2026-05-01
**Owner:** Platform Engineering / Security
**Review Cadence:** Quarterly, or after any secret rotation or incident involving credential exposure

---

## 1. Guiding Principles

1. **Secrets never enter source control.** Git history is permanent. A committed secret is a compromised secret regardless of whether it is later deleted.
2. **Secrets are never in plain text in environment variables at build time.** `ENV` directives in Dockerfiles are captured in image layers and visible to anyone with pull access to the registry.
3. **Secrets are never written to logs.** Applications must redact sensitive fields before emitting log lines. Structured JSON logging makes this enforceable via a logging middleware layer.
4. **All secrets are encrypted at rest.** KMS-encrypted at the storage layer (Secrets Manager, Kubernetes `etcd`) and in transit (TLS).
5. **Every secret has an owner, an expiry, and a rotation schedule.** Unowned secrets accumulate and become unmaintainable.

---

## 2. Secret Inventory

| Secret | Type | Owner Service | Storage | Rotation Schedule |
|--------|------|---------------|---------|------------------|
| `issuancedb` PostgreSQL password | Database credential | issuance-service, order-book-service | AWS Secrets Manager | Every 30 days (automated) |
| `orderdb` PostgreSQL password | Database credential | order-book-service | AWS Secrets Manager | Every 30 days (automated) |
| Datadog API key | API key | Datadog agent (DaemonSet) | AWS Secrets Manager → ESO → K8s Secret | Every 90 days (manual) |
| Datadog APP key | API key | Datadog monitors/SLO management | AWS Secrets Manager | Every 90 days (manual) |
| GitLab CI deploy token | Service credential | CI/CD pipeline | GitLab CI variables (masked) | On personnel change |
| ECR push credentials | AWS credential | CI/CD pipeline | IRSA (no long-lived key) | N/A (token exchange) |
| TLS certificates (ALB) | Certificate | ALB / ACM | AWS Certificate Manager | Auto-renewed 60d before expiry |
| Internal service TLS (future) | Certificate | All services | cert-manager (Let's Encrypt / internal CA) | Auto-renewed 30d before expiry |
| Slack webhook (alerts) | Webhook URL | PagerDuty / Datadog | AWS Secrets Manager | On personnel change |

---

## 3. Architecture: External Secrets Operator (ESO)

The platform uses **AWS Secrets Manager** as the single source of truth for all application secrets, delivered to pods via the **External Secrets Operator (ESO)**. ESO runs in the `external-secrets` namespace and uses an IRSA role (`pm-{env}-external-secrets-irsa`) to fetch secrets from AWS Secrets Manager.

### KMS Key Hierarchy

```
AWS KMS — Primary Markets key hierarchy
│
├── pm-{env}-secrets-kms-key
│   ├── Encrypts: all Secrets Manager secrets in pm/{env}/ path
│   ├── Used by: ESO IRSA role (Decrypt), RDS (GenerateDataKey via service)
│   └── Key policy: ESO role allowed Decrypt; no other principals
│
├── pm-{env}-ebs-kms-key
│   ├── Encrypts: all EBS volumes in EKS node groups and PersistentVolumes
│   └── Used by: EBS CSI driver IRSA role
│
├── pm-{env}-s3-audit-kms-key
│   ├── Encrypts: S3 audit bucket (SSE-KMS)
│   └── Used by: api-gateway IRSA role (PutObject), S3 service
│
└── pm-{env}-rds-kms-key
    ├── Encrypts: RDS PostgreSQL storage
    └── Used by: RDS service (transparent to application)
```

### ESO Flow

```
AWS Secrets Manager
  pm/{env}/issuancedb/credentials  (JSON: {"username":"...", "password":"..."})
         │
         │ GetSecretValue (via IRSA)
         ▼
External Secrets Operator
  ExternalSecret CR in primary-markets namespace
         │
         │ Creates/syncs
         ▼
Kubernetes Secret
  name: issuance-db-secret
  namespace: primary-markets
  data:
    username: <base64>
    password: <base64>
         │
         │ envFrom / volumeMount
         ▼
issuance-service Pod
  Environment: DATABASE_URL=postgresql://...
```

### ExternalSecret Resource Definition (example)

```yaml
apiVersion: external-secrets.io/v1beta1
kind: ExternalSecret
metadata:
  name: issuance-db-secret
  namespace: primary-markets
spec:
  refreshInterval: 1h
  secretStoreRef:
    name: pm-aws-secrets-manager
    kind: ClusterSecretStore
  target:
    name: issuance-db-secret
    creationPolicy: Owner
  data:
    - secretKey: username
      remoteRef:
        key: pm/prod/issuancedb/credentials
        property: username
    - secretKey: password
      remoteRef:
        key: pm/prod/issuancedb/credentials
        property: password
```

The `refreshInterval: 1h` ensures that rotated secrets are picked up within one hour. After the Kubernetes Secret is updated, application pods must be restarted to pick up the new credentials (the issuance-service connection pool is rebuilt on pod startup).

---

## 4. Rotation Schedule and Policy

### Automated Rotation (Secrets Manager Lambda Rotator)

PostgreSQL database passwords are rotated automatically by a Secrets Manager rotation Lambda (`pm-rds-rotation-lambda`). The rotation function:

1. Generates a new secure random password (32 characters, mixed case + digits + symbols)
2. Updates the RDS user password via the `ALTER USER` statement
3. Updates the secret value in Secrets Manager
4. Validates the new credentials by performing a test connection
5. Marks the rotation as complete

RDS rotation is configured with `RotationRules.AutomaticallyAfterDays: 30`.

### Manual Rotation Schedule

| Secret | Rotation Trigger | Process |
|--------|-----------------|---------|
| Datadog API key | Every 90 days or on team member departure | See emergency rotation procedure |
| Datadog APP key | Every 90 days | See emergency rotation procedure |
| Slack webhook | On relevant personnel change | Regenerate in Slack, update Secrets Manager |
| GitLab CI deploy tokens | On team member departure | Revoke in GitLab, create new token, update CI variables |

---

## 5. Emergency Rotation Procedure

If a secret is believed to be compromised (e.g., found in logs, git history, or reported by a team member):

**Immediate actions (within 30 minutes of discovery):**

1. **Revoke/rotate the secret immediately.** Do not wait for a full investigation.
   ```bash
   # Manually trigger rotation for an AWS Secrets Manager secret
   aws secretsmanager rotate-secret \
     --secret-id pm/prod/issuancedb/credentials \
     --rotation-immediately
   ```

2. **Invalidate the old credential at the source.** For a database password, immediately change it via the RDS console or `ALTER USER` directly. For an API key, revoke it in the provider's dashboard.

3. **Search for exposure scope.** Use CloudTrail to determine if the old credential was used from unexpected IP addresses or principals:
   ```bash
   # Check CloudTrail for GetSecretValue calls in the last 7 days
   aws cloudtrail lookup-events \
     --lookup-attributes AttributeKey=EventName,AttributeValue=GetSecretValue \
     --start-time $(date -d "7 days ago" --iso-8601) | jq '.Events[] | .Username, .SourceIPAddress'
   ```

4. **Restart affected pods** to ensure they pick up new credentials:
   ```bash
   kubectl -n primary-markets rollout restart deploy/issuance-service
   kubectl -n primary-markets rollout restart deploy/order-book-service
   ```

5. **File a security incident ticket** with timeline, exposure scope, and root cause.

Reference script: `scripts/ops/rotate-secrets.sh` (wraps the above steps with environment variable substitution).

---

## 6. What is Explicitly Prohibited

| Prohibited Action | Consequence |
|------------------|-------------|
| Committing any secret, password, API key, or private key to any git repository | Immediate incident; secret treated as compromised; personnel action |
| Storing credentials in `ENV` Dockerfile directives | Image layer contains secret; all images with the layer must be deleted from ECR |
| Logging a password, token, or full database connection URL | Security incident; log stream must be audited for downstream exposure |
| Passing secrets as plain-text command-line arguments | Visible in `ps aux` output and `kubectl describe pod`; use env vars from secrets only |
| Creating long-lived IAM access keys for workloads | Use IRSA; no exceptions without Security team approval |
| Sharing secrets via Slack, email, or any non-encrypted channel | Use 1Password for one-time sharing; never communicate secrets over unencrypted channels |
| Using `kubectl create secret` with password in the command | Shell history captures the value; use `--from-file` or `--from-env-file` with restricted files |

---

## 7. Secret Detection in CI

The GitLab CI pipeline runs **gitleaks** on every merge request to scan for accidental secret commits:

```yaml
# .gitlab-ci.yml (excerpt)
secret-scan:
  stage: security
  image: zricethezav/gitleaks:v8
  script:
    - gitleaks detect --source . --report-format sarif --report-path gitleaks-report.sarif
  artifacts:
    reports:
      sast: gitleaks-report.sarif
```

If gitleaks finds a match, the pipeline fails and the merge request cannot be merged until the finding is cleared (either confirmed-false-positive with justification, or the secret is removed from history).

---

## 8. References

- IAM / IRSA policy for ESO: `docs/security/iam-least-privilege.md`
- ESO Helm chart configuration: `platform/kubernetes/external-secrets/`
- Rotation Lambda: `terraform/lambdas/rds-rotation/`
- Rotation script: `scripts/ops/rotate-secrets.sh`
- ADR 0004: `docs/architecture/adr/0004-irsa-vs-node-iam.md`
- AWS Secrets Manager rotation docs: https://docs.aws.amazon.com/secretsmanager/latest/userguide/rotating-secrets.html
