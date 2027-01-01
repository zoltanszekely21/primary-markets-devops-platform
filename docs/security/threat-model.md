# Threat Model — Primary Markets DevOps Platform

**Version:** 1.1
**Last Reviewed:** 2026-05-01
**Owner:** Platform Engineering / Security
**Review Cadence:** Quarterly, after any significant architectural change, or after a security incident
**Framework:** STRIDE (Spoofing, Tampering, Repudiation, Information Disclosure, Denial of Service, Elevation of Privilege)

---

## 1. Scope

This threat model covers the Production deployment of the Primary Markets platform on AWS EKS, including:
- The three application services: api-gateway, issuance-service, order-book-service
- The underlying infrastructure: EKS cluster, RDS PostgreSQL, S3 audit bucket, ALB
- The CI/CD pipeline: GitLab CI, ECR image registry, Helm deployment
- The observability stack: Datadog agent, CloudWatch, CloudTrail

Out of scope: end-user client devices, corporate network infrastructure, Datadog's own SaaS infrastructure.

---

## 2. Key Assets

| Asset | Value / Sensitivity | Current Controls |
|-------|--------------------|--------------------|
| Issuance records (RDS) | High — financial transaction data; regulatory requirement | RDS encrypted at rest (KMS), private subnet, SG restricts to EKS node CIDRs |
| Audit logs (S3) | High — tamper evidence for regulatory compliance | S3 Object Lock COMPLIANCE, KMS encryption, write-only IAM for apps |
| AWS credentials / IRSA tokens | Critical — can access all platform resources if stolen | IRSA (no long-lived keys), IMDSv2 hop-limit=1, OIDC expiry |
| Kubernetes secrets (etcd) | High — DB credentials, Datadog API keys | EKS etcd encrypted with KMS, External Secrets Operator limits direct secret creation |
| Container images (ECR) | Medium — supply chain risk | Trivy scanning in CI, ECR image scanning, image signing planned |
| Platform infrastructure access (AWS console, kubectl) | Critical — can destroy environment | MFA required, IAM role-based access, CloudTrail, break-glass auditing |

---

## 3. Threat Actors

| Actor | Motivation | Capability | Likely Entry Point |
|-------|-----------|------------|-------------------|
| **External attacker** | Financial data theft, service disruption | Low to medium (opportunistic) | Public ALB endpoint, supply chain compromise |
| **Malicious insider** | Data exfiltration, sabotage | High (existing access) | kubectl, AWS console, CI/CD pipeline |
| **Supply chain attacker** | Persistent access, cryptomining, data exfiltration | Medium | Compromised container base image, npm/pip dependency, Helm chart |
| **Accidental insider** | Misconfiguration, data loss | Low intent, high impact potential | Terraform apply with overly broad policy, kubectl delete in prod |

---

## 4. Threats by STRIDE Category

### S — Spoofing (Authentication)

**Threat S1: Pod impersonates another service**
- **Description:** A compromised pod attempts to call Secrets Manager or S3 using another service's IRSA role.
- **Current mitigation:** IRSA trust policy uses `StringEquals` on `serviceaccount:sub` — an IRSA token issued for `issuance-service` cannot be used to assume the `api-gateway` IRSA role. Tokens are short-lived (1-hour expiry).
- **Gap:** No mutual TLS between services. A compromised api-gateway pod can make HTTP calls to issuance-service's internal endpoint. **Planned mitigation:** Service mesh (Istio or Linkerd) with mTLS for inter-service communication (target Q4 2026).
- **Residual risk:** Medium.

**Threat S2: Attacker forges Kubernetes ServiceAccount tokens**
- **Description:** An attacker who has compromised a node tries to forge ServiceAccount tokens.
- **Current mitigation:** EKS uses projected service account tokens with OIDC; tokens are signed by the EKS OIDC provider and verified by AWS STS. Node-level access does not provide the OIDC signing key.
- **Residual risk:** Low.

---

### T — Tampering (Integrity)

**Threat T1: Attacker modifies audit logs**
- **Description:** An attacker with S3 access attempts to delete or modify audit records to cover their tracks.
- **Current mitigation:** S3 Object Lock in COMPLIANCE mode with 365-day retention period. No principal (including root) can delete objects within the retention window. Bucket policy includes an explicit `Deny` on `s3:DeleteObject`.
- **Residual risk:** Very low.

**Threat T2: Attacker modifies issuance records in RDS**
- **Description:** An attacker with database access modifies issuance state records.
- **Current mitigation:** RDS is in a private subnet with SG rules restricting access to EKS node CIDRs only. No public endpoint. Access requires valid DB credentials (rotated every 30 days). All state changes are recorded in the S3 audit log with the user_id and trace_id.
- **Gap:** No row-level change data capture (CDC). A direct SQL UPDATE by a compromised issuance-service pod would not generate an audit event above the application layer. **Planned mitigation:** PostgreSQL logical replication / CDC to emit DB-level change events (target Q3 2026).
- **Residual risk:** Medium.

**Threat T3: Attacker modifies container images in ECR**
- **Description:** An attacker who has obtained ECR push credentials replaces a production image.
- **Current mitigation:** ECR push credentials use IRSA (CI/CD pipeline role); CI pipeline runs Trivy scanning before push. Production deployments use immutable image tags (`{service}:{git-sha}`) — no `latest` tag in production.
- **Gap:** Container image signing not yet implemented. A replaced image with the same SHA would not be detected. **Planned mitigation:** AWS Signer / cosign image signing (target Q4 2026).
- **Residual risk:** Medium.

---

### R — Repudiation (Non-repudiation)

**Threat R1: User denies performing a critical action**
- **Description:** A user claims they did not initiate an issuance state transition or an administrative action.
- **Current mitigation:** Every API request emits a structured audit log with hashed `user_id`, `trace_id`, `action`, and `result` fields to the immutable S3 audit bucket. CloudTrail captures all AWS API calls. Kubernetes API server audit logs capture `kubectl exec` and other administrative operations.
- **Residual risk:** Low. The hashed user_id means correlation requires the hash salt and raw user ID, providing a level of dispute resolution.

**Threat R2: CI/CD pipeline action is not attributable**
- **Description:** A deployment that causes an outage cannot be traced to the person who approved it.
- **Current mitigation:** GitLab CI pipeline history is retained for 1 year. All production deployments require manual approval (merge request + pipeline approval gate). The approver's identity is captured in the merge request audit log.
- **Residual risk:** Low.

---

### I — Information Disclosure (Confidentiality)

**Threat I1: Secret leakage via logs**
- **Description:** An application accidentally logs a database password, API key, or other secret.
- **Current mitigation:** Structured logging library (`pm-platform-logging`) includes a redaction filter for common secret patterns. Gitleaks runs in CI on application code. CloudWatch Logs Insights queries for common secret patterns are run weekly.
- **Gap:** Redaction is pattern-based and may miss novel secret formats. **Planned mitigation:** Add log anomaly detection in Datadog Security Monitoring for entropy-based secret detection.
- **Residual risk:** Low-medium.

**Threat I2: PII exposure in logs**
- **Description:** An investor's personal data appears in log lines and is accessible to SREs with log access.
- **Current mitigation:** `user_id` is SHA-256 hashed with an environment salt before logging. Email, full name, and national ID fields are never logged (enforced in the logging library by field allowlist). PII policy documented in `docs/security/audit-logging.md`.
- **Residual risk:** Low.

**Threat I3: Direct RDS access from outside VPC**
- **Description:** An attacker directly connects to the RDS instance.
- **Current mitigation:** RDS has no public endpoint. Security group allows inbound 5432 only from EKS node security group. No bastion host with RDS access in production (bastion requires break-glass role activation and is audited).
- **Residual risk:** Very low.

**Threat I4: EC2 Instance Metadata Service (IMDS) credential theft**
- **Description:** A compromised pod calls the IMDS endpoint to obtain the node IAM role credentials.
- **Current mitigation:** IMDSv2 is enforced on all EKS node groups with `HttpPutResponseHopLimit: 1`. This means containers cannot reach the IMDS — only the node OS can. IRSA is used for all pod AWS access; node IAM role has no workload-level permissions.
- **Residual risk:** Very low.

---

### D — Denial of Service (Availability)

**Threat D1: API endpoint overwhelmed by external traffic**
- **Description:** An attacker sends high volume requests to the public ALB, exhausting api-gateway capacity.
- **Current mitigation:** AWS WAF on the ALB with rate limiting rules (1000 requests/5min per IP). HPA scales api-gateway up to `maxReplicas` based on CPU. Resource quotas in `primary-markets` namespace prevent runaway pod count.
- **Gap:** WAF rate limits are fixed; no adaptive rate limiting. No shield advanced. **Planned mitigation:** Review WAF rules quarterly; consider AWS Shield Advanced for the ALB.
- **Residual risk:** Medium.

**Threat D2: Pod resource exhaustion causes node eviction cascade**
- **Description:** A single pod consumes unbounded memory or CPU, causing node pressure and cascade evictions.
- **Current mitigation:** All pods in `primary-markets` namespace have CPU and memory `limits` set. DaemonSet pods (Datadog agent) have memory limits set following the 2026-03-15 incident. PodDisruptionBudgets ensure `minAvailable: 1` for all services.
- **Residual risk:** Low (post-postmortem controls applied).

**Threat D3: RDS connection exhaustion**
- **Description:** Excessive pod replicas or connection pool leaks exhaust PostgreSQL `max_connections`.
- **Current mitigation:** RDS connection count monitored with warning (60) and critical (80) thresholds. HPA `maxReplicas` limits total issuance-service pod count. Runbook RB-004 covers remediation.
- **Planned mitigation:** PgBouncer connection pooler to decouple pod count from DB connection count.
- **Residual risk:** Medium.

---

### E — Elevation of Privilege

**Threat E1: Pod escapes to node and gains node IAM role**
- **Description:** A container escape (e.g., via a kernel vulnerability) grants the attacker access to the node IAM role or other pods' secrets.
- **Current mitigation:** IMDSv2 hop-limit prevents container IMDS access. EKS enforces pod security standards (restricted profile) via OPA admission controller — no privileged containers, no `hostPID`, no `hostNetwork`. Trivy scans images for known CVEs before deployment.
- **Gap:** No runtime threat detection (Falco or similar). **Planned mitigation:** Falco DaemonSet for runtime anomaly detection (target Q4 2026).
- **Residual risk:** Medium (container escape is a sophisticated attack; mitigations significantly reduce exploitability).

**Threat E2: Compromised CI/CD pipeline deploys malicious workload**
- **Description:** An attacker compromises GitLab CI and deploys a pod with elevated privileges or a malicious image.
- **Current mitigation:** OPA admission controller blocks pods requesting `privileged: true`, `hostPID`, or `hostNetwork`. Production deployments require manual approval from a second engineer in GitLab. IRSA role for CI/CD (`pm-{env}-cicd-irsa`) can only push to ECR and run `helm upgrade`; cannot modify IAM or create namespaces.
- **Residual risk:** Low-medium.

**Threat E3: RBAC misconfiguration grants broad cluster access**
- **Description:** A service account is given `cluster-admin` or overly broad RBAC permissions.
- **Current mitigation:** OPA policy blocks creation of ClusterRoleBindings or RoleBindings that bind `cluster-admin` to any service account. All RBAC definitions are in Terraform and go through PR review. Regular audit: `kubectl get clusterrolebindings -o json | jq` reviewed quarterly.
- **Residual risk:** Low.

---

## 5. Accepted Risks

| Risk | Justification | Owner | Review Date |
|------|--------------|-------|-------------|
| No inter-service mTLS | Service mesh adds operational complexity; all services are co-located in a private namespace with network policies restricting inter-pod traffic | Platform Eng | Q4 2026 |
| No container image signing | `cosign` integration requires Sigstore infrastructure; planned for Q4 2026 | Platform Eng | Q4 2026 |
| No Falco runtime detection | Resource-constrained; Trivy CVE scanning is the current control | SRE | Q4 2026 |
| No PgBouncer (connection pooler) | Current connection limits not exceeded under normal load; RB-004 runbook covers response | Platform Eng | Q3 2026 |
| WAF rate limits are static | Dynamic/adaptive rate limiting requires AWS Shield Advanced ($3k/month); justified review at production launch | Platform Eng | Production launch |

---

## 6. Threat Model Review Cadence

| Trigger | Action |
|---------|--------|
| Quarterly (every 3 months) | Full review of all threats; update residual risk ratings; review accepted risks |
| New service added | Add threats relevant to the new service's data access and network exposure |
| Security incident | Post-incident review; add new threat for the attack vector; update controls |
| Major dependency upgrade | Review supply chain threats; re-run Trivy |
| New AWS service integrated | Review IAM permissions and network exposure |

Reviews are documented in version history of this file. The "Last Reviewed" date in the header must be updated at each review.

---

## 7. References

- IAM least privilege: `docs/security/iam-least-privilege.md`
- Secrets strategy: `docs/security/secrets-strategy.md`
- Audit logging: `docs/security/audit-logging.md`
- ADR 0004 (IRSA): `docs/architecture/adr/0004-irsa-vs-node-iam.md`
- Postmortem (node pressure incident): `docs/sre-ops/incident-postmortems/2026-03-15-eks-node-pressure.md`
- STRIDE methodology: https://learn.microsoft.com/en-us/azure/security/develop/threat-modeling-tool-threats
- OWASP Kubernetes Security Cheat Sheet: https://cheatsheetseries.owasp.org/cheatsheets/Kubernetes_Security_Cheat_Sheet.html
