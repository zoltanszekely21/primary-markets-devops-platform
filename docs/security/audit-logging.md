# Audit Logging Strategy — Primary Markets DevOps Platform

**Version:** 1.1
**Last Reviewed:** 2026-05-01
**Owner:** Platform Engineering / Security / Compliance
**Review Cadence:** Quarterly, or when a new service emits auditable events

---

## 1. Purpose

The Primary Markets platform processes bond and equity issuance lifecycle events. Regulatory and operational requirements demand an immutable, complete audit trail of:

- All issuance state transitions
- All authenticated API requests
- All administrative actions (kubectl, AWS console, CI/CD)
- All authentication and authorisation events (successful and failed)

This document defines what is logged, where it goes, how long it is retained, and how it is protected.

---

## 2. What is Logged

### 2.1 API Request Logs (api-gateway)

Every inbound HTTP request to the api-gateway emits a structured JSON log line at the point of response. This includes requests that result in 4xx or 5xx responses.

**Mandatory fields:**

| Field | Type | Example | Notes |
|-------|------|---------|-------|
| `timestamp` | ISO 8601 UTC | `2026-03-15T09:14:32.441Z` | Millisecond precision |
| `service` | string | `api-gateway` | |
| `env` | string | `prod` | |
| `trace_id` | string | `4f3a2b1c...` | Datadog trace ID; correlates APM spans |
| `span_id` | string | `8e7f6d5c...` | |
| `request_id` | UUID | `a1b2c3d4-...` | X-Request-ID header; returned to client |
| `method` | string | `POST` | |
| `path` | string | `/issuances` | No query string with PII |
| `status_code` | int | `201` | |
| `duration_ms` | int | `143` | Latency in milliseconds |
| `user_id` | string (hashed) | `sha256:3f7a...` | SHA-256 of authenticated user identifier; see PII policy |
| `client_ip` | string | `10.30.0.44` | Source IP (internal network only in prod) |
| `user_agent` | string | `primary-markets-ui/2.1.0` | |
| `result` | string | `success` / `error` | Top-level outcome |

### 2.2 Issuance State Transition Events (issuance-service)

Every state machine transition emits an audit event:

| Field | Type | Example |
|-------|------|---------|
| `timestamp` | ISO 8601 UTC | `2026-03-15T09:14:35.001Z` |
| `service` | string | `issuance-service` |
| `trace_id` | string | `4f3a2b1c...` (same as triggering API request) |
| `event_type` | string | `ISSUANCE_STATE_TRANSITION` |
| `issuance_id` | UUID | `7c8d9e0f-...` |
| `from_state` | string | `PENDING` |
| `to_state` | string | `BOOK_BUILDING` |
| `triggered_by` | string (hashed user_id) | `sha256:3f7a...` |
| `action` | string | `OPEN_BOOK` |
| `result` | string | `success` |
| `metadata` | object | `{"issuer_id": "CORP-001", "instrument_type": "BOND"}` |

### 2.3 Authentication and Authorisation Events

Auth events (JWT validation, RBAC denial, session creation) are emitted by the api-gateway auth middleware:

| Field | Example Value |
|-------|--------------|
| `event_type` | `AUTH_SUCCESS`, `AUTH_FAILURE`, `AUTHZ_DENIED` |
| `user_id` | Hashed |
| `reason` | `INVALID_TOKEN`, `EXPIRED_TOKEN`, `INSUFFICIENT_ROLE` |
| `path` | Requested endpoint |
| `source_ip` | Client IP |

### 2.4 Administrative / kubectl Actions

All `kubectl exec`, `kubectl port-forward`, and `kubectl delete` operations on production are captured via:
- Kubernetes API server audit policy (`/etc/kubernetes/audit-policy.yaml` on EKS) — logs to CloudWatch Logs group `pm-{env}-eks-audit`
- AWS CloudTrail — captures the underlying EKS API calls

### 2.5 AWS API Calls (CloudTrail)

CloudTrail is enabled for all AWS API calls across all regions, with management events (read + write) and data events for S3 audit bucket access.

---

## 3. Log Destinations and Retention

```
Application Pods (JSON logs → stdout)
         │
         ▼
Datadog Agent (log collection via DaemonSet)
         │
    ┌────┴──────────────────────────────┐
    ▼                                   ▼
Datadog Log Management           AWS CloudWatch Logs
(15-day retention,               (30-day retention,
 full-text search,                structured queries,
 correlation with APM)            metric filters)
                                        │
                           S3 export (daily, Kinesis Firehose)
                                        │
                                        ▼
                              S3 Audit Bucket
                         pm-{env}-audit-logs
                     (Object Lock COMPLIANCE, 365 days)
```

| Destination | Retention | Primary Use |
|-------------|-----------|-------------|
| Datadog Log Management | 15 days | Real-time triage, APM correlation, log search during incidents |
| CloudWatch Logs | 30 days | AWS-native querying, CloudWatch Insights, metric filters for alerting |
| S3 audit bucket | 365 days (minimum) | Compliance, post-incident forensics, regulatory audit trail |

---

## 4. S3 Audit Bucket Controls

The S3 audit bucket (`pm-{env}-audit-logs`) is the long-term immutable store. It uses S3 Object Lock in **COMPLIANCE mode** with a 365-day retention period. COMPLIANCE mode means no user — including the AWS account root — can delete objects within the retention window.

### Bucket Configuration

```json
{
  "ObjectLockConfiguration": {
    "ObjectLockEnabled": "Enabled",
    "Rule": {
      "DefaultRetention": {
        "Mode": "COMPLIANCE",
        "Days": 365
      }
    }
  },
  "ServerSideEncryptionConfiguration": {
    "Rules": [{
      "ApplyServerSideEncryptionByDefault": {
        "SSEAlgorithm": "aws:kms",
        "KMSMasterKeyID": "arn:aws:kms:eu-central-1:{account}:key/{pm-audit-kms-key-id}"
      },
      "BucketKeyEnabled": true
    }]
  },
  "VersioningConfiguration": {
    "Status": "Enabled"
  },
  "PublicAccessBlockConfiguration": {
    "BlockPublicAcls": true,
    "IgnorePublicAcls": true,
    "BlockPublicPolicy": true,
    "RestrictPublicBuckets": true
  }
}
```

### Bucket Policy — Write-Only Access Control

```json
{
  "Statement": [
    {
      "Sid": "AllowAuditWrite",
      "Effect": "Allow",
      "Principal": {
        "AWS": [
          "arn:aws:iam::{account}:role/pm-prod-api-gateway-irsa",
          "arn:aws:iam::{account}:role/pm-prod-issuance-service-irsa"
        ]
      },
      "Action": ["s3:PutObject"],
      "Resource": "arn:aws:s3:::pm-prod-audit-logs/*"
    },
    {
      "Sid": "AllowAuditRead",
      "Effect": "Allow",
      "Principal": {
        "AWS": "arn:aws:iam::{account}:role/pm-sre-readonly"
      },
      "Action": ["s3:GetObject", "s3:ListBucket"],
      "Resource": [
        "arn:aws:s3:::pm-prod-audit-logs",
        "arn:aws:s3:::pm-prod-audit-logs/*"
      ]
    },
    {
      "Sid": "DenyDelete",
      "Effect": "Deny",
      "Principal": "*",
      "Action": ["s3:DeleteObject", "s3:DeleteObjectVersion"],
      "Resource": "arn:aws:s3:::pm-prod-audit-logs/*"
    }
  ]
}
```

**Key controls:**
- Write access: only the application IRSA roles (api-gateway, issuance-service)
- Read access: only the `pm-sre-readonly` role (used for forensic investigation)
- **Delete is denied for all principals** — Object Lock enforces this at the storage layer, but the bucket policy provides defence-in-depth
- No `s3:GetObject` for application roles — applications write audit logs, they never read them back

---

## 5. PII Handling in Logs

The Primary Markets platform handles financial data about issuances. PII rules:

| Data Type | Log Treatment | Rationale |
|-----------|--------------|-----------|
| `investor_id` / `user_id` | SHA-256 hashed with environment-level salt | Enables correlation across log lines without storing the raw identifier |
| Email address | Never logged | |
| Full name | Never logged | |
| National ID / passport number | Never logged | |
| Issuance amounts | Logged (not PII under FCA rules) | Necessary for audit trail |
| Instrument type | Logged | |
| ISIN / CUSIP | Logged | Financial instrument identifiers are not personal data |
| IP address (internal network) | Logged | Internal IP; no direct mapping to natural person |
| IP address (external) | Not logged in application logs | Use ALB access logs (separate, restricted) for external IP analysis |

The log hashing salt is stored in AWS Secrets Manager (`pm/{env}/log-hash-salt`) and is rotated annually. After rotation, historical log correlation across the salt boundary is not possible (by design — this limits the value of a bulk log exfiltration).

---

## 6. CloudTrail Configuration

CloudTrail is configured in `terraform/aws/cloudtrail/` with the following settings:

| Setting | Value |
|---------|-------|
| Trail scope | All regions (global service events included) |
| Management events | Read + Write |
| Data events — S3 | `pm-{env}-audit-logs` bucket (GetObject, PutObject, DeleteObject) |
| Data events — Lambda | All Lambda functions in account |
| Log file validation | Enabled (SHA-256 hash chain) |
| Log destination | S3: `pm-{env}-cloudtrail-logs` (separate from app audit bucket) |
| CloudWatch Logs integration | Enabled — group `pm-{env}-cloudtrail` |
| CloudWatch Logs retention | 90 days |
| S3 retention | 365 days |

CloudTrail log file integrity validation ensures that log files cannot be modified after delivery without detection. This is verified during security audits using:

```bash
aws cloudtrail validate-logs \
  --trail-arn arn:aws:cloudtrail:eu-central-1:{account}:trail/pm-prod-trail \
  --start-time 2026-01-01T00:00:00Z
```

---

## 7. Log Format Standard

All application services must emit logs to `stdout` in the following JSON format. Structured logging is enforced via a shared logging library (`pm-platform-logging`) that wraps the language-native logger:

```json
{
  "timestamp": "2026-03-15T09:14:32.441Z",
  "level": "info",
  "service": "issuance-service",
  "env": "prod",
  "version": "1.3.5",
  "trace_id": "4f3a2b1cde9f0e2a",
  "span_id": "8e7f6d5c3b4a1f0e",
  "request_id": "a1b2c3d4-e5f6-7890-abcd-ef1234567890",
  "event_type": "ISSUANCE_STATE_TRANSITION",
  "issuance_id": "7c8d9e0f-1a2b-3c4d-5e6f-7a8b9c0d1e2f",
  "from_state": "PENDING",
  "to_state": "BOOK_BUILDING",
  "user_id": "sha256:3f7a2b9c...",
  "action": "OPEN_BOOK",
  "result": "success",
  "duration_ms": 12
}
```

Any log line that fails JSON parsing is treated as an error in the Datadog log pipeline and triggers a `log-parsing-error` monitor.

---

## 8. References

- S3 audit bucket Terraform: `terraform/s3/audit-bucket/`
- CloudTrail Terraform: `terraform/aws/cloudtrail/`
- Datadog log pipeline configuration: `platform/observability/datadog/log-pipelines/`
- Shared logging library: `libs/pm-platform-logging/`
- IAM roles with S3 write access: `docs/security/iam-least-privilege.md`
- Secrets strategy (log hash salt): `docs/security/secrets-strategy.md`
