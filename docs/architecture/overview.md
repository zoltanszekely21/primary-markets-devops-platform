# Architecture Overview — Primary Markets DevOps Platform

**Version:** 1.2
**Last Updated:** 2026-05-01
**Owner:** Platform Engineering

---

## 1. Purpose

The Primary Markets DevOps Platform is a production-shaped reference implementation of a bond and equity issuance lifecycle system deployed on AWS EKS. It demonstrates how a regulated financial services workload is built, deployed, secured, and operated using modern cloud-native practices.

The platform simulates the full issuance lifecycle from PENDING through to SETTLED, providing a realistic substrate for demonstrating observability, security, reliability engineering, and CI/CD practices that would apply to a production primary markets system.

---

## 2. Component Overview

| Component | Technology | Role |
|-----------|-----------|------|
| **api-gateway** | Node.js / Express (Kubernetes Deployment) | External-facing HTTP API; handles auth, routing, rate limiting |
| **issuance-service** | Python / FastAPI (Kubernetes Deployment) | Manages issuance state machine (PENDING → BOOK_BUILDING → PRICED → SETTLED) |
| **order-book-service** | Python / FastAPI (Kubernetes Deployment) | Manages order book entries for active issuances; serves pricing data |
| **RDS PostgreSQL** | AWS RDS Multi-AZ (db.t3.medium) | Persistent store for issuance records, order book entries, audit events |
| **S3 audit bucket** | AWS S3 + Object Lock (COMPLIANCE) | Immutable long-term audit trail; 365-day retention |
| **EKS cluster** | AWS EKS 1.29, multi-AZ | Kubernetes control plane; hosts all application workloads |
| **ALB Ingress** | AWS ALB + AWS Load Balancer Controller | TLS termination, WAF, external traffic entry point |
| **ECR** | AWS Elastic Container Registry | Private container image registry; Trivy scanning enabled |
| **Datadog** | Datadog Agent DaemonSet + APM libraries | Full-stack observability: metrics, APM traces, logs, SLOs, monitors |
| **External Secrets Operator** | ESO Helm chart | Syncs secrets from AWS Secrets Manager into Kubernetes Secrets |
| **Cluster Autoscaler** | AWS Cluster Autoscaler | Scales EKS node groups based on pending pod resource requirements |

---

## 3. Request Flow

```
Internet
    │
    ▼
AWS WAF
(rate limiting, IP reputation)
    │
    ▼
Application Load Balancer (ALB)
(TLS termination, ACM certificate)
    │
    ▼  [HTTPS → HTTP within VPC]
ALB Ingress (aws-load-balancer-controller)
    │
    ▼
api-gateway pods (3 replicas, HPA)
  ├── JWT validation
  ├── Request routing
  ├── Audit log emission (S3 via IRSA)
  └── Rate limiting
    │
    │  [HTTP/JSON over cluster-internal network]
    ├─────────────────────────────────────────┐
    ▼                                         ▼
issuance-service pods                order-book-service pods
(4 replicas, HPA)                    (2 replicas, HPA)
  ├── Issuance state machine           ├── Order book CRUD
  ├── DB read/write (issuancedb)       ├── Pricing calculation
  └── ESO secret consumption          └── DB read/write (orderdb)
    │                                         │
    └──────────────────────┬──────────────────┘
                           ▼
                 RDS PostgreSQL (Multi-AZ)
                 Primary: eu-central-1a
                 Standby: eu-central-1b
```

---

## 4. Issuance Lifecycle

The platform models the following bond/equity issuance state machine:

```
PENDING
   │
   │  [issuer opens book]
   ▼
BOOK_BUILDING
   │
   │  [book closes / issuer accepts orders]
   ▼
PRICED
   │
   │  [settlement confirmed]
   ▼
SETTLED
```

Additional terminal states: `CANCELLED` (from any non-SETTLED state) and `FAILED` (from PRICED if settlement fails).

State transitions are:
- Enforced by the issuance-service state machine — invalid transitions return HTTP 422
- Recorded as audit events in the S3 audit bucket (immutable)
- Emitted as custom Datadog metrics (`primary_markets.issuance.state_transition`)
- Protected by optimistic locking in RDS to prevent concurrent transition conflicts

---

## 5. Infrastructure

### VPC and Networking

- **Region:** `eu-central-1` (Frankfurt)
- **Availability Zones:** `eu-central-1a`, `eu-central-1b`, `eu-central-1c`
- **VPC CIDR:** `10.30.0.0/16`
- **Subnet layout:**

| Subnet Type | AZs | CIDR Range | Hosts |
|-------------|-----|-----------|-------|
| Public (ALB, NAT) | a, b, c | `10.30.0.0/24` – `/26` | ALB, NAT Gateways |
| Private (EKS nodes) | a, b, c | `10.30.1.0/24` – `/22` | EKS managed node groups |
| Private (RDS) | a, b | `10.30.10.0/24` – `/25` | RDS primary and standby |

- **NAT Gateways:** One per AZ (high-availability egress)
- **VPC Flow Logs:** Enabled, delivered to CloudWatch Logs (`pm-{env}-vpc-flow-logs`) and S3

### EKS Cluster

- **Cluster version:** EKS 1.29
- **Node groups:** `pm-{env}-general` (on-demand, `t3.large`, 3–9 nodes, one per AZ)
- **Control plane logging:** API server, audit, authenticator, controller manager, scheduler — all to CloudWatch
- **EKS add-ons:** CoreDNS, kube-proxy, Amazon VPC CNI, EBS CSI driver, AWS Load Balancer Controller

### RDS PostgreSQL

- **Engine:** PostgreSQL 15.4
- **Instance class:** `db.t3.medium` (dev), `db.r6g.large` (prod recommendation)
- **Multi-AZ:** Enabled (synchronous standby in eu-central-1b)
- **Encryption:** KMS-encrypted at rest (`pm-{env}-rds-kms-key`)
- **Backups:** Automated daily snapshots, 7-day retention; point-in-time recovery enabled
- **Parameter group:** `pm-{env}-pg15` (custom: `max_connections=170`, `log_min_duration_statement=500ms`)

---

## 6. Security Architecture

The platform applies defence-in-depth across multiple layers:

**Identity & Access:**
- **IRSA** for all pod AWS API access — no shared node IAM roles for workloads
- **IMDSv2** enforced on all EKS nodes with hop-limit=1 (prevents container IMDS access)
- **MFA** required for all AWS console and kubectl access via SSO

**Secrets Management:**
- AWS Secrets Manager as the single secret store
- External Secrets Operator syncs secrets to Kubernetes; application pods consume Kubernetes Secrets
- No secrets in source code, Dockerfiles, or CI logs (enforced by Gitleaks in CI)

**Encryption:**
- **In transit:** TLS everywhere — ALB terminates external TLS; all AWS API calls over TLS
- **At rest:** KMS encryption for RDS, EBS volumes, S3 (SSE-KMS), Kubernetes etcd (EKS managed key)

**Admission Control:**
- **OPA (Open Policy Agent) / Gatekeeper:** Enforces pod security policies (no privileged, no hostPID), IRSA annotation requirements, resource limit requirements
- **Pod Security Standards:** `restricted` profile enforced in `primary-markets` namespace

**Supply Chain:**
- **Trivy:** Scans container images for CVEs in CI pipeline; blocks HIGH/CRITICAL findings
- **Dependabot:** Automated dependency PRs for all services
- **Immutable image tags:** Production deployments use `{service}:{git-sha}` — no `latest`

**Network:**
- **Kubernetes Network Policies:** Restrict inter-namespace traffic; `primary-markets` namespace only accepts traffic from the ALB ingress
- **RDS Security Group:** Inbound 5432 from EKS node SG only; no public endpoint
- **VPC Flow Logs:** Full traffic logging for forensic analysis

---

## 7. Observability

Observability is implemented via Datadog with the following coverage:

| Signal | Tool | Key Monitors |
|--------|------|-------------|
| **APM traces** | Datadog APM (auto-instrumented) | p95 latency, error rate per service |
| **Metrics** | Datadog Agent (DogStatsD + integrations) | Kubernetes, RDS, S3, custom business metrics |
| **Logs** | Datadog Log Management (from stdout) | Error log stream, issuance state transitions |
| **SLOs** | Datadog metric-based SLOs | API Availability (99.9%), API Latency (p95 < 300ms) |
| **Synthetic monitoring** | Datadog Synthetic Tests | /health endpoint from eu-central-1 and eu-west-1 |
| **Dashboards** | Datadog Dashboards | Golden Signals, Infrastructure Health |

All monitors are linked to runbooks in `docs/sre-ops/runbooks/`. See `docs/sre-ops/alerting-policy.md` for the full monitor inventory and routing policy.

---

## 8. CI/CD Pipeline

```
Developer pushes to feature branch
          │
          ▼
GitLab CI (.gitlab-ci.yml)
  ├── Unit tests
  ├── Integration tests
  ├── Trivy image scan (CRITICAL CVEs block pipeline)
  ├── Gitleaks secret scan
  ├── OPA/Conftest IaC policy check
  ├── Helm lint + dry-run
  └── Build + push to ECR ({service}:{git-sha})
          │
          ▼
Merge to main (requires 1 peer review + CI pass)
          │
          ▼
Auto-deploy to DEV namespace
          │
          ▼
Manual approval gate (GitLab environment)
          │
          ▼
Deploy to PROD namespace (Helm upgrade)
  └── Rollback available: helm rollback <service> -n primary-markets
```

A parallel `Jenkinsfile` is provided for teams using CloudBees/Jenkins, implementing the same stage gates. Both pipelines reference the same Helm chart values in `platform/helm/{service}/`.

---

## 9. Diagram References

Architectural diagrams are maintained in `docs/architecture/diagrams/`:

| Diagram | Format | Description |
|---------|--------|-------------|
| `c4-context.svg` | C4 Context | System context: Primary Markets platform and external actors |
| `c4-container.svg` | C4 Container | Container-level view of services and databases |
| `c4-deployment.svg` | C4 Deployment | AWS deployment view: VPC, subnets, AZs, EKS, RDS |
| `network-flow.svg` | Network diagram | Traffic flow from internet through ALB to services to RDS |
| `state-machine.svg` | State diagram | Issuance lifecycle state machine |

---

## 10. Architecture Decision Records

| ADR | Title | Status |
|-----|-------|--------|
| ADR 0001 | EKS over ECS for container orchestration | Accepted |
| ADR 0002 | Datadog over Prometheus+Grafana for observability | Accepted |
| ADR 0003 | External Secrets Operator for secret management | Accepted |
| ADR 0004 | IRSA over node-level IAM for AWS API access | Accepted |

Full ADRs in `docs/architecture/adr/`.

---

## 11. References

- ADRs: `docs/architecture/adr/`
- Security: `docs/security/`
- SRE Operations: `docs/sre-ops/`
- Terraform: `terraform/`
- Helm charts: `platform/helm/`
- Observability: `platform/observability/datadog/`
