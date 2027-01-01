# Primary Markets DevOps Platform (AWS/EKS)

A production-shaped reference platform simulating **Primary Markets** workflows (bond/equity issuance lifecycle) on **AWS**, designed to demonstrate end-to-end **DevOps ownership**: Infrastructure as Code, CI/CD, security gates, observability (Datadog), and operational readiness (runbooks, postmortems).

---

## Goals

- Deploy a business-critical, resilient platform on AWS using **EKS** (multi-AZ, managed node groups)
- Implement enterprise-grade **CI/CD** (GitLab CI + CloudBees-style Jenkinsfile) with security gates at every stage
- Operationalize with **Datadog**: APM + metrics + logs + monitors + dashboards + SLOs + synthetic tests
- Provide L2-ready operational artifacts: runbooks, alerting policy, on-call model, incident postmortems

---

## Architecture

The platform simulates an issuance lifecycle: `PENDING → BOOK_BUILDING → PRICED → SETTLED`.

```
Internet → ALB (HTTPS) → api-gateway → issuance-service → RDS PostgreSQL
                                      → order-book-service
```

### Components

| Component | Technology | Purpose |
|-----------|-----------|---------|
| `api-gateway` | FastAPI (Python) | Ingress proxy, routing, Datadog APM entry point |
| `issuance-service` | FastAPI (Python) | Issuance lifecycle state machine, audit logging |
| `order-book-service` | FastAPI (Python) | Order book management, oversubscription tracking |
| `EKS` | AWS EKS 1.29 | Multi-AZ Kubernetes cluster, managed node groups |
| `RDS PostgreSQL` | AWS RDS 15.4 | Issuance data, encrypted at rest (KMS), Multi-AZ in prod |
| `ECR` | AWS ECR | Immutable image registry with scan-on-push |
| `S3 audit bucket` | AWS S3 | Immutable audit logs (Object Lock COMPLIANCE, KMS encrypted) |
| `Datadog` | Datadog Agent (Helm) | APM, metrics, logs, monitors, SLOs, synthetic tests |

### Infrastructure Layout

```
AWS eu-central-1
├── VPC (10.x.0.0/16, 2 AZs)
│   ├── Public subnets  → NAT Gateways, ALB
│   └── Private subnets → EKS nodes, RDS
├── EKS cluster (KMS-encrypted secrets, all control plane logs)
│   ├── Managed node group (gp3, IMDSv2, KMS-encrypted EBS)
│   └── Add-ons: vpc-cni, coredns, kube-proxy, aws-ebs-csi-driver
├── RDS PostgreSQL (Multi-AZ in UAT/prod, performance insights)
├── ECR (3 repositories, immutable tags, lifecycle policies)
├── S3 audit bucket (Object Lock COMPLIANCE, lifecycle to GLACIER)
└── Remote state: S3 + DynamoDB lock table
```

---

## Repository Structure

```
├── charts/                          # Helm charts (api-gateway, issuance-service, order-book-service)
├── docs/
│   ├── architecture/
│   │   ├── overview.md              # Full architecture description
│   │   ├── adr/                     # Architecture Decision Records (0001–0004)
│   │   └── diagrams/                # C4 diagrams (add PNG/SVG here)
│   ├── security/
│   │   ├── threat-model.md          # STRIDE-based threat model
│   │   ├── iam-least-privilege.md   # IRSA role inventory + policies
│   │   ├── secrets-strategy.md      # Secret lifecycle + rotation
│   │   └── audit-logging.md         # Audit log strategy, retention, PII
│   └── sre-ops/
│       ├── alerting-policy.md       # Severity levels, routing, SLAs
│       ├── oncall-rotation.md       # On-call model, escalation, handoff
│       ├── slo-sla.md               # SLO definitions, error budget policy
│       ├── runbooks/                # RB-001 through RB-004
│       └── incident-postmortems/    # 2 completed postmortems
├── infra/
│   ├── scripts/                     # eks-kubeconfig.sh, datadog-apply-monitors.sh, rotate-secrets.sh
│   └── terraform/
│       ├── versions.tf              # Provider constraints
│       ├── global/remote-state/     # Bootstrap S3 + DynamoDB for Terraform state
│       ├── modules/
│       │   ├── networking/          # VPC, subnets, NAT, flow logs
│       │   ├── eks/                 # EKS cluster, node group, IRSA, KMS, add-ons
│       │   ├── rds/                 # RDS PostgreSQL, parameter group, KMS
│       │   ├── ecr/                 # ECR repos, lifecycle policies, KMS
│       │   └── s3-audit/            # S3 Object Lock, KMS, lifecycle tiers
│       └── envs/
│           ├── dev/                 # t3.medium nodes, single NAT, short retention
│           ├── uat/                 # t3.large, Multi-AZ RDS, manual approvals
│           └── prod/                # m5.xlarge, private EKS endpoint, 35d backups
├── pipelines/
│   ├── gitlab/templates/
│   │   ├── .gitlab-ci.yml           # Main pipeline: validate→scan→build→plan→apply→deploy
│   │   ├── terraform.yml            # fmt check, plan, gated apply
│   │   ├── security-scans.yml       # Checkov, Gitleaks, Trivy, Semgrep, Syft (SBOM)
│   │   ├── container-build.yml      # Docker BuildKit + ECR push for all 3 services
│   │   └── deploy.yml               # Helm deploy per service + smoke test
│   └── jenkins/Jenkinsfile          # CloudBees declarative pipeline with Kubernetes agents
├── platform/
│   ├── k8s/
│   │   ├── namespaces/              # Namespace with ResourceQuota + LimitRange
│   │   ├── deployments/             # Deployment + Service + ServiceAccount per service
│   │   ├── hpa/                     # HorizontalPodAutoscaler (CPU + memory)
│   │   ├── pdb/                     # PodDisruptionBudgets (minAvailable=1)
│   │   ├── network-policies/        # Default deny-all + targeted allow rules
│   │   ├── ingress/                 # ALB Ingress (HTTPS, ACM cert, path routing)
│   │   └── rbac/                    # ServiceAccounts, Roles, IRSA annotations
│   ├── observability/datadog/
│   │   ├── helm-values/             # Datadog agent Helm values per env
│   │   ├── monitors/                # 7 monitors: latency, 5xx, crashloop, node, RDS, memory, issuance queue
│   │   ├── dashboards/              # Overview, golden signals, infrastructure health
│   │   ├── slo/                     # Availability SLO + latency SLO
│   │   └── synthetic/               # API health check synthetic test
│   └── security/opa-policies/       # OPA admission: require-labels, deny-privileged
└── services/
    ├── api-gateway/                 # FastAPI proxy (app.py, Dockerfile, requirements.txt)
    ├── issuance-service/            # FastAPI lifecycle service with audit logging
    └── order-book-service/          # FastAPI order book with oversubscription tracking
```

---

## Environments

| Environment | EKS Nodes | RDS | NAT | EKS Endpoint | Object Lock |
|-------------|-----------|-----|-----|--------------|-------------|
| `dev` | 2×t3.medium, max 4 | db.t3.micro, no Multi-AZ | Single (cost saving) | Public | 30 days |
| `uat` | 3×t3.large, max 6 | db.t3.small, Multi-AZ | Per-AZ | Public | 180 days |
| `prod` | 4×m5.xlarge, max 12 | db.r6g.large, Multi-AZ | Per-AZ | **Private only** | 365 days |

---

## Quick Start

### 1. Bootstrap remote state (first time only)

```bash
cd infra/terraform/global/remote-state
terraform init
terraform apply
# Note the bucket and table names from outputs — put them in envs/*/backend.tf
```

### 2. Deploy dev infrastructure

```bash
cp infra/terraform/envs/dev/terraform.tfvars.example infra/terraform/envs/dev/terraform.tfvars
# Edit terraform.tfvars and add db_password

cd infra/terraform/envs/dev
terraform init
terraform plan
terraform apply
```

### 3. Configure kubectl

```bash
./infra/scripts/eks-kubeconfig.sh dev
kubectl get nodes
```

### 4. Deploy Datadog agent

```bash
export DD_API_KEY=<your-key>
helm upgrade --install datadog datadog/datadog \
  --namespace datadog --create-namespace \
  --values platform/observability/datadog/helm-values/dev.yaml \
  --set datadog.apiKey=$DD_API_KEY
```

### 5. Deploy services

```bash
# Update image.repository in each chart's values.yaml with your ECR URI, then:
helm upgrade --install api-gateway charts/api-gateway \
  --namespace primary-markets --create-namespace \
  --set image.tag=latest

helm upgrade --install issuance-service charts/issuance-service \
  --namespace primary-markets

helm upgrade --install order-book-service charts/order-book-service \
  --namespace primary-markets
```

### 6. Apply Datadog monitors

```bash
export DD_API_KEY=<key>
export DD_APP_KEY=<app-key>
./infra/scripts/datadog-apply-monitors.sh dev
```

---

## CI/CD Pipeline

### GitLab CI

```
validate  →  scan (parallel)  →  build  →  infra_plan  →  infra_apply  →  deploy
              ├── checkov (IaC)      ├── api-gateway image   (manual: UAT/prod)    ├── datadog agent
              ├── gitleaks (secrets) ├── issuance-service                          ├── api-gateway
              ├── trivy (images)     └── order-book-service                        ├── issuance-service
              ├── semgrep (SAST)                                                   └── smoke test
              └── syft (SBOM)
```

### Jenkins (CloudBees)

Declarative pipeline with Kubernetes pod agents (terraform, helm, trivy, checkov containers). Parallel security scans, `input` gates for UAT/prod with role-restricted approvers, Slack notifications on success/failure.

---

## Observability (Datadog)

| Artifact | Count | Details |
|----------|-------|---------|
| Monitors | 7 | API latency p95, 5xx rate, pod crashloop, node NotReady, RDS connections, memory pressure, issuance queue depth |
| Dashboards | 3 | Primary Markets overview, API golden signals, infrastructure health |
| SLOs | 2 | API availability (99.9% monthly), API latency p95 < 300ms |
| Synthetic tests | 1 | API health check from eu-central-1 + eu-west-1 |

All monitors include: runbook link, triage steps, PagerDuty + Slack routing.

---

## Security

| Control | Implementation |
|---------|---------------|
| IAM | IRSA (pod-level AWS identity via OIDC), separate role per service |
| Secrets | Kubernetes Secrets → target: External Secrets Operator + AWS Secrets Manager |
| Encryption | KMS keys for EKS secrets, RDS, ECR, S3, EBS volumes |
| Network | Default-deny NetworkPolicy + targeted allow rules; private RDS SG |
| Container | Non-root (UID 1000), readOnlyRootFilesystem, capabilities: drop ALL, IMDSv2 |
| Admission | OPA policies: require Datadog labels, deny privileged/hostNetwork/hostPID |
| CI gates | Gitleaks (secrets), Checkov (IaC), Trivy (images), Semgrep (SAST), Syft (SBOM) |
| Audit | CloudTrail + structured JSON logs + S3 Object Lock COMPLIANCE (365d) |

---

## SRE / Operational Readiness

| Artifact | Location |
|----------|----------|
| Runbooks | `docs/sre-ops/runbooks/` (RB-001 through RB-004) |
| Alerting policy | `docs/sre-ops/alerting-policy.md` |
| On-call model | `docs/sre-ops/oncall-rotation.md` |
| SLO/SLA definitions | `docs/sre-ops/slo-sla.md` |
| Incident postmortems | `docs/sre-ops/incident-postmortems/` (2 completed) |
| Secret rotation | `infra/scripts/rotate-secrets.sh` |

---

## Architecture Decision Records

| ADR | Decision |
|-----|----------|
| [0001](docs/architecture/adr/0001-terraform-layout.md) | Terraform module layout |
| [0002](docs/architecture/adr/0002-alb-ingress-choice.md) | ALB Ingress Controller over nginx |
| [0003](docs/architecture/adr/0003-observability-datadog.md) | Datadog over self-hosted Prometheus/Grafana |
| [0004](docs/architecture/adr/0004-irsa-vs-node-iam.md) | IRSA over node-level IAM |
