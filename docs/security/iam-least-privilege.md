# IAM Least-Privilege Strategy — Primary Markets DevOps Platform

**Version:** 1.2
**Last Reviewed:** 2026-05-01
**Owner:** Platform Engineering / Security
**Review Cadence:** Quarterly, or when a new service requires AWS API access

---

## 1. Principle

**No workload receives more AWS permissions than it needs to perform its function.**

All AWS API access from Kubernetes workloads uses **IRSA (IAM Roles for Service Accounts)** — a pod-level identity mechanism that binds a Kubernetes service account to an IAM role via OIDC federation. This replaces node-level IAM roles, where all pods on a node share the same (typically over-permissive) set of AWS permissions.

IRSA is managed through Terraform in `terraform/iam/irsa/`. No IAM role or policy may be created manually; all changes go through pull request review and the GitLab CI pipeline.

---

## 2. IAM Role Inventory

| IAM Role | Kubernetes Service Account | Namespace | AWS Permissions Granted |
|----------|---------------------------|-----------|------------------------|
| `pm-{env}-api-gateway-irsa` | `api-gateway` | `primary-markets` | S3 GetObject/PutObject (audit bucket), SSM GetParameter |
| `pm-{env}-issuance-service-irsa` | `issuance-service` | `primary-markets` | Secrets Manager GetSecretValue (DB creds), KMS Decrypt |
| `pm-{env}-order-book-service-irsa` | `order-book-service` | `primary-markets` | Secrets Manager GetSecretValue (DB creds), KMS Decrypt |
| `pm-{env}-cluster-autoscaler-irsa` | `cluster-autoscaler` | `kube-system` | autoscaling:Describe/SetDesiredCapacity/TerminateInstanceInAutoScalingGroup, ec2:Describe* |
| `pm-{env}-ebs-csi-driver-irsa` | `ebs-csi-controller-sa` | `kube-system` | ec2:CreateVolume/DeleteVolume/AttachVolume/DetachVolume/DescribeVolumes/ModifyVolume, kms:GenerateDataKeyWithoutPlaintext/Decrypt/CreateGrant |
| `pm-{env}-external-secrets-irsa` | `external-secrets` | `external-secrets` | Secrets Manager GetSecretValue (all `pm/{env}/*` paths), KMS Decrypt |
| `pm-{env}-datadog-agent-irsa` | `datadog-agent` | `datadog` | (none — Datadog agent uses API key; no AWS API access required) |

---

## 3. IAM Policy Definitions

### 3.1 api-gateway IRSA Policy

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AuditBucketWrite",
      "Effect": "Allow",
      "Action": [
        "s3:GetObject",
        "s3:PutObject"
      ],
      "Resource": "arn:aws:s3:::pm-{env}-audit-logs/api-gateway/*"
    },
    {
      "Sid": "SSMConfig",
      "Effect": "Allow",
      "Action": [
        "ssm:GetParameter",
        "ssm:GetParameters"
      ],
      "Resource": "arn:aws:ssm:{region}:{account_id}:parameter/pm/{env}/api-gateway/*"
    }
  ]
}
```

**Rationale:** api-gateway writes structured audit events to the S3 audit bucket (partitioned by date/service) and reads runtime configuration from SSM Parameter Store. It does not need database credentials (those are held by issuance-service) and does not need KMS direct access (S3 SSE-KMS is transparent via bucket policy).

---

### 3.2 issuance-service IRSA Policy

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "DBSecretAccess",
      "Effect": "Allow",
      "Action": [
        "secretsmanager:GetSecretValue",
        "secretsmanager:DescribeSecret"
      ],
      "Resource": [
        "arn:aws:secretsmanager:{region}:{account_id}:secret:pm/{env}/issuancedb/credentials-*"
      ]
    },
    {
      "Sid": "KMSDecrypt",
      "Effect": "Allow",
      "Action": [
        "kms:Decrypt",
        "kms:GenerateDataKey"
      ],
      "Resource": "arn:aws:kms:{region}:{account_id}:key/{issuance_kms_key_id}",
      "Condition": {
        "StringEquals": {
          "kms:ViaService": "secretsmanager.{region}.amazonaws.com"
        }
      }
    }
  ]
}
```

**Rationale:** issuance-service is the only service that directly accesses the `issuancedb` PostgreSQL database. It fetches credentials at startup from Secrets Manager (rotated every 30 days). The KMS Decrypt action is constrained via the `kms:ViaService` condition to only allow decryption when the caller is Secrets Manager — preventing the role from being used to decrypt arbitrary data with the key.

---

### 3.3 cluster-autoscaler IRSA Policy

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AutoscalingRead",
      "Effect": "Allow",
      "Action": [
        "autoscaling:DescribeAutoScalingGroups",
        "autoscaling:DescribeAutoScalingInstances",
        "autoscaling:DescribeLaunchConfigurations",
        "autoscaling:DescribeScalingActivities",
        "autoscaling:DescribeTags",
        "ec2:DescribeLaunchTemplateVersions",
        "ec2:DescribeInstanceTypes",
        "ec2:DescribeImages"
      ],
      "Resource": "*"
    },
    {
      "Sid": "AutoscalingWrite",
      "Effect": "Allow",
      "Action": [
        "autoscaling:SetDesiredCapacity",
        "autoscaling:TerminateInstanceInAutoScalingGroup"
      ],
      "Resource": "arn:aws:autoscaling:{region}:{account_id}:autoScalingGroup:*:autoScalingGroupName/pm-{env}-*"
    }
  ]
}
```

**Rationale:** The write actions (`SetDesiredCapacity`, `TerminateInstanceInAutoScalingGroup`) are scoped to ASG names matching the `pm-{env}-*` prefix, preventing the cluster autoscaler from modifying ASGs belonging to other clusters or workloads. Read actions require `Resource: "*"` as EC2 Describe APIs do not support resource-level restrictions.

---

### 3.4 EBS CSI Driver IRSA Policy

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "EBSManagement",
      "Effect": "Allow",
      "Action": [
        "ec2:CreateVolume",
        "ec2:DeleteVolume",
        "ec2:AttachVolume",
        "ec2:DetachVolume",
        "ec2:ModifyVolume",
        "ec2:DescribeVolumes",
        "ec2:DescribeVolumeStatus",
        "ec2:DescribeInstances",
        "ec2:DescribeAvailabilityZones",
        "ec2:CreateTags",
        "ec2:CreateSnapshot",
        "ec2:DeleteSnapshot",
        "ec2:DescribeSnapshots"
      ],
      "Resource": "*"
    },
    {
      "Sid": "KMSForEBSEncryption",
      "Effect": "Allow",
      "Action": [
        "kms:CreateGrant",
        "kms:ListGrants",
        "kms:RevokeGrant",
        "kms:Encrypt",
        "kms:Decrypt",
        "kms:ReEncrypt*",
        "kms:GenerateDataKey*",
        "kms:DescribeKey"
      ],
      "Resource": "arn:aws:kms:{region}:{account_id}:key/{ebs_kms_key_id}"
    }
  ]
}
```

**Rationale:** EBS CSI requires broad EC2 permissions for volume lifecycle management. The KMS grant is scoped to a single dedicated EBS encryption KMS key. The `CreateGrant` permission is required so the CSI driver can delegate decryption rights to EC2 when attaching volumes.

---

## 4. Trust Policy Pattern (IRSA)

All IRSA roles use the following trust policy pattern, which restricts assumption to a specific Kubernetes service account in a specific namespace:

```json
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Effect": "Allow",
      "Principal": {
        "Federated": "arn:aws:iam::{account_id}:oidc-provider/oidc.eks.{region}.amazonaws.com/id/{oidc_id}"
      },
      "Action": "sts:AssumeRoleWithWebIdentity",
      "Condition": {
        "StringEquals": {
          "oidc.eks.{region}.amazonaws.com/id/{oidc_id}:sub": "system:serviceaccount:{namespace}:{service_account_name}",
          "oidc.eks.{region}.amazonaws.com/id/{oidc_id}:aud": "sts.amazonaws.com"
        }
      }
    }
  ]
}
```

---

## 5. Forbidden Patterns

The following patterns are **prohibited** in any IAM policy in this platform and will cause CI pipeline failures via the OPA (Open Policy Agent) IaC scanning step:

| Prohibited Pattern | Reason |
|--------------------|--------|
| `"Resource": "*"` with write actions | Permits acting on any resource in the account; must be scoped to specific ARNs |
| `"Action": "*"` (wildcard action) | Grants all AWS API access; never appropriate for a workload role |
| `"Effect": "Allow", "Action": "*", "Resource": "*"` (AdministratorAccess) | Unconditional full account access; prohibited everywhere |
| Inline user policies | Must use managed policies attached to roles; inline policies bypass standard review |
| Node-level IAM roles with workload permissions | Use IRSA exclusively; node roles must only have permissions for EC2 node bootstrap |
| IAM credentials (access keys) for workloads | Workloads use IRSA token exchange; no long-lived access keys in application secrets |

---

## 6. Audit and Review Process

### Continuous: Terraform Plan + OPA Scanning

All IAM policy changes are submitted via pull request. The GitLab CI pipeline runs:
1. `terraform plan` — generates a diff of IAM policy changes
2. `conftest` with OPA policies from `platform/security/opa-policies/iam/` — fails the pipeline if forbidden patterns are detected
3. Manual approval from a second team member before `terraform apply`

### Quarterly IAM Access Review

Each quarter, the Platform Lead runs:

```bash
# List all IRSA roles and their attached policies
aws iam list-roles --query "Roles[?contains(RoleName,'irsa')]" | \
  jq '.[].RoleName' -r | \
  xargs -I{} aws iam list-attached-role-policies --role-name {}
```

For each role, verify:
- [ ] The service that uses this role still exists
- [ ] The permissions listed match those documented in this file
- [ ] No new `*` wildcards have been added
- [ ] Last-used date (from IAM Access Analyzer) is within the last 90 days; if not, investigate

### IAM Access Analyzer

AWS IAM Access Analyzer is enabled in the `eu-central-1` region for the production account. It alerts on:
- External access to S3 buckets, KMS keys, and IAM roles
- Unused access findings (roles not used in > 90 days)
- Policy validation findings (e.g., unused actions, overly permissive conditions)

Findings are exported to the S3 audit bucket and reviewed during the quarterly IAM review.

---

## 7. References

- ADR 0004: `docs/architecture/adr/0004-irsa-vs-node-iam.md`
- Terraform IAM module: `terraform/iam/irsa/`
- OPA policies: `platform/security/opa-policies/iam/`
- AWS IRSA documentation: https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html
- Secrets strategy: `docs/security/secrets-strategy.md`
