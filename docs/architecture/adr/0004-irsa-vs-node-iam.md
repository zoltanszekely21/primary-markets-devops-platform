# ADR 0004: IRSA over Node-Level IAM for AWS API Access

**Status:** Accepted
**Date:** 2026-02-10
**Deciders:** Platform Engineering Team
**Supersedes:** None
**Superseded by:** None

---

## Context

Several services in the Primary Markets platform require access to AWS APIs:

- **api-gateway** needs to write to the S3 audit bucket and read from SSM Parameter Store
- **issuance-service** and **order-book-service** need to retrieve database credentials from AWS Secrets Manager and decrypt them using KMS
- **cluster-autoscaler** needs to modify EC2 Auto Scaling Groups
- **ebs-csi-driver** needs to manage EBS volumes
- **external-secrets-operator** needs to read all application secrets from Secrets Manager

Two approaches exist for granting Kubernetes workloads access to AWS APIs:

### Option A: Node-Level IAM Role

In this approach, all pods running on an EKS node inherit the IAM permissions attached to the EC2 node's IAM instance profile. There is no pod-level identity — any pod on the node can call any AWS API that the node role permits.

**Characteristics:**
- Simple to configure — attach policies to the managed node group's IAM role
- Requires a single, shared IAM role for all workloads on the node
- Any pod that can run on the node inherits the union of all services' permissions
- If one service needs S3, Secrets Manager, KMS, and autoscaling access, every pod on the node has those permissions — including potentially compromised pods

### Option B: IRSA (IAM Roles for Service Accounts)

IRSA binds a Kubernetes ServiceAccount to an IAM role via EKS OIDC federation. When a pod using the annotated ServiceAccount calls the AWS STS API, EKS injects a signed OIDC token into the pod, which STS exchanges for temporary AWS credentials scoped to that specific IAM role.

**Characteristics:**
- Pod-level identity — each service has its own IAM role with only the permissions it needs
- Trust policy uses `StringEquals` on the OIDC subject (`system:serviceaccount:{namespace}:{name}`), preventing cross-service credential use
- Tokens are short-lived (1-hour expiry) and automatically rotated by the EKS token projector
- Requires annotation on each ServiceAccount and an OIDC provider configured on the cluster
- IMDSv2 with `HttpPutResponseHopLimit: 1` must be set on node groups to prevent containers from bypassing IRSA and calling the IMDS directly

---

## Decision

**We will use IRSA (Option B) exclusively for all pod-level AWS API access.**

The node IAM role is retained with only the minimum permissions required for EKS node bootstrap (EC2 node registration, ECR image pull for system components). No application-level permissions are placed on the node role.

---

## Rationale

### Security: Principle of Least Privilege

IRSA enforces per-service permission boundaries at the IAM level. If the api-gateway pod is compromised, an attacker can only call `s3:PutObject` on the audit bucket and `ssm:GetParameter` on api-gateway's own parameter path — not access database credentials or modify Auto Scaling Groups.

With node-level IAM, a compromised pod inherits the union of all services' permissions. A node role that must include Secrets Manager access (for issuance-service), S3 write (for api-gateway), and EBS management (for CSI driver) would give every pod on that node access to all of those APIs.

### Blast Radius Containment

In a node-level IAM scenario, a supply chain attack or container escape targeting any pod on the node gains access to all AWS resources that any service on that node needs. With IRSA, the blast radius of a compromised pod is bounded to that service's specific IAM role.

### Auditability

CloudTrail records show the IAM role ARN that made each API call. With IRSA, calls are attributed to `pm-prod-issuance-service-irsa`, `pm-prod-api-gateway-irsa`, etc. With node-level IAM, all calls appear as the node role ARN — it is not possible to determine which pod or service made the call without correlating log timestamps.

### Compliance Alignment

Regulatory frameworks applicable to financial services platforms (FCA, DORA) require demonstrable least-privilege access controls and auditability of privileged operations. IRSA provides both; node-level IAM makes neither easy.

---

## Consequences

### Positive

- Each service has an explicit, auditable IAM role with only the permissions it needs
- CloudTrail calls are attributable to the individual service, not the node
- Blast radius of a compromised pod is bounded to that service's IAM permissions
- Token rotation is automatic (1-hour STS tokens); no credential management overhead
- IRSA is supported natively by EKS without additional infrastructure

### Negative

- More Terraform to maintain: one IAM role and one trust policy per service, per environment
- Onboarding a new service requires creating an IRSA role before the service can access AWS APIs (minor friction)
- Developers must understand IRSA when debugging "access denied" errors — the ServiceAccount annotation and namespace must match the trust policy exactly
- IMDSv2 hop-limit must be enforced on all node groups; misconfigured `HttpPutResponseHopLimit: 2` would allow containers to bypass IRSA and access the node IMDS

### Mitigations for Negatives

- IRSA role creation is templated in `terraform/iam/irsa/modules/irsa-role/` — adding a new service requires ~5 lines of HCL
- OPA admission controller checks that pods in `primary-markets` and `kube-system` namespaces have the correct ServiceAccount IRSA annotation before admitting them
- Node group configuration is managed by Terraform; `HttpPutResponseHopLimit: 1` is enforced in the node group launch template

---

## Implementation Notes

1. **EKS OIDC provider** is created in `terraform/eks/` alongside the cluster
2. **IRSA roles** are defined in `terraform/iam/irsa/` with one `.tf` file per service
3. **ServiceAccount annotations** are set in Helm chart values (`serviceAccount.annotations.eks.amazonaws.com/role-arn`)
4. **IMDSv2 enforcement** is in the EKS managed node group configuration (`metadata_options.http_put_response_hop_limit = 1`)
5. **IAM policy definitions** are documented in `docs/security/iam-least-privilege.md`

---

## Alternatives Considered

### EKS Pod Identity (newer alternative to IRSA)

AWS released EKS Pod Identity in late 2023 as a simpler alternative to IRSA that does not require an OIDC provider. At the time of this decision, EKS Pod Identity was not yet GA for all EKS versions in the team's target version range, and tooling support (Terraform provider, Helm integration) was less mature. This ADR should be revisited when EKS Pod Identity reaches feature parity with IRSA — it may offer a simpler implementation with equivalent security properties.

### AWS Vault / External Credential Injection

Tools such as HashiCorp Vault with the Vault Agent injector can provide dynamic AWS credentials to pods via a sidecar. This was considered but rejected as it adds significant operational complexity (running and maintaining a Vault cluster) for a capability that IRSA provides natively via EKS.

---

## References

- AWS IRSA documentation: https://docs.aws.amazon.com/eks/latest/userguide/iam-roles-for-service-accounts.html
- EKS Pod Identity (alternative): https://docs.aws.amazon.com/eks/latest/userguide/pod-identities.html
- IMDSv2 enforcement: https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/configuring-instance-metadata-service.html
- IAM policy definitions: `docs/security/iam-least-privilege.md`
- Secrets strategy: `docs/security/secrets-strategy.md`
- Terraform IRSA module: `terraform/iam/irsa/`
