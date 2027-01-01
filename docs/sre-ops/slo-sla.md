# SLO / SLA — Primary Markets DevOps Platform

**Version:** 1.1
**Last Reviewed:** 2026-05-01
**Owner:** Platform Engineering / SRE
**Review Cadence:** Monthly SLO review; annual SLA review

---

## 1. SLO vs SLA — Distinction

| Term | Definition | Audience | Consequence of breach |
|------|-----------|----------|----------------------|
| **SLI** (Service Level Indicator) | The quantitative measure of service behaviour (e.g., p95 latency) | Internal | None — it is raw data |
| **SLO** (Service Level Objective) | The internal target for an SLI over a time window | Engineering team | Error budget consumed; process response triggered |
| **SLA** (Service Level Agreement) | The external contractual commitment to a customer | External customers / management | Financial penalty or contractual remedy |

**Key principle:** The SLO must be set *stricter* than the SLA. If the SLO is 99.9% availability and the SLA is 99.5%, the team is alerted and takes action before any SLA breach occurs. For this platform (a reference implementation), SLAs are indicative and there are no contractual customers; however, the operational process is run as if the SLOs are contractually backed.

---

## 2. SLO Definitions

### SLO 1: API Availability (Monthly)

| Property | Value |
|----------|-------|
| **SLI** | Ratio of successful (non-5xx) HTTP responses from api-gateway to total HTTP responses |
| **Objective** | 99.9% of requests succeed (non-5xx) over a rolling 30-day window |
| **SLA equivalent** | 99.5% (indicative) |
| **Time window** | Rolling 30 days |
| **Measurement tool** | Datadog metric-based SLO |
| **Datadog SLO ID** | `primary-markets-api-availability-30d` |
| **Monitor** | `platform/observability/datadog/monitors/api-5xx-rate.json` |
| **Dashboard** | Primary Markets — API Service Golden Signals |

**Error budget:** 99.9% availability over 30 days = **43.8 minutes** of allowable downtime per month.

```
Error budget (minutes) = (1 - SLO_target) × window_minutes
                       = (1 - 0.999) × 43,200
                       = 0.001 × 43,200
                       = 43.2 minutes
```

---

### SLO 2: API Latency (Monthly)

| Property | Value |
|----------|-------|
| **SLI** | Ratio of HTTP requests served with p95 latency < 300ms to total requests (excluding 5xx) |
| **Objective** | 95% of requests have p95 latency below 300ms over a rolling 30-day window |
| **SLA equivalent** | 90% (indicative) |
| **Time window** | Rolling 30 days |
| **Measurement tool** | Datadog metric-based SLO |
| **Datadog SLO ID** | `primary-markets-api-latency-30d` |
| **Monitor** | `platform/observability/datadog/monitors/api-latency-p95.json` |
| **Dashboard** | Primary Markets — API Service Golden Signals |

**Note on p95 SLO framing:** The SLO is defined as "95% of requests complete in < 300ms." This is distinct from "the p95 latency is < 300ms." The Datadog metric SLO approximates this by measuring the fraction of requests below the threshold using histogram buckets.

---

### SLO 3: Issuance Workflow Completion (Monthly) — *Aspirational*

| Property | Value |
|----------|-------|
| **SLI** | Ratio of issuance workflows that successfully transition from PENDING to SETTLED (or are explicitly cancelled) within 24h to all initiated workflows |
| **Objective** | 99.5% of initiated workflows complete or are cancelled within 24 hours |
| **Time window** | Rolling 30 days |
| **Measurement tool** | Custom metric `primary_markets.issuance.completion_ratio` emitted by issuance-service |
| **Status** | Aspirational — metric not yet instrumented. Target Q3 2026. |

---

## 3. SLO Summary Table

| Service | Indicator (SLI) | Threshold | Window | Datadog SLO | Dashboard |
|---------|-----------------|-----------|--------|-------------|-----------|
| api-gateway | HTTP success rate | ≥ 99.9% | 30d rolling | `api-availability-30d` | Golden Signals |
| api-gateway | p95 request latency | ≤ 300ms (95% of requests) | 30d rolling | `api-latency-30d` | Golden Signals |
| issuance-service | Workflow completion rate | ≥ 99.5% within 24h | 30d rolling | TBD (Q3 2026) | — |

---

## 4. Error Budget Calculations

### Monthly Error Budgets

| SLO | Target | Window (minutes) | Error Budget (minutes) | Error Budget (requests at 100 rps) |
|-----|--------|-----------------|----------------------|-----------------------------------|
| API Availability | 99.9% | 43,200 | **43.2 min** | ~259,200 failed requests |
| API Latency | 95.0% | 43,200 | 5% of requests | ~2,160 slow request-minutes |

### Error Budget Burn Rate

Multi-burn-rate alerting (Google SRE recommendation) fires at two windows to balance fast detection with low false-positive rate:

| Alert window | Burn rate | Budget consumed | Fire condition |
|-------------|-----------|-----------------|----------------|
| 1h / 5min (fast burn) | 14.4× | 2% in 1h | SEV1 — imminent full exhaustion |
| 6h / 30min (slow burn) | 6× | 5% in 6h | SEV2 — budget being eroded |

At 14.4× burn rate, the entire monthly budget is consumed in ~3 hours.

---

## 5. Error Budget Policy

The error budget is the team's licence to take risk (deployments, experiments). The following policy governs how the budget constrains operations:

| Budget Remaining | Policy |
|-----------------|--------|
| **> 50% remaining** | Normal operations. Deploy freely following standard review process. |
| **25–50% remaining** | Caution mode. Deployments require peer review and a rollback plan. No non-essential infrastructure changes. |
| **< 25% remaining** | **Freeze mode.** Non-essential feature releases are paused. Only bug fixes and stability improvements may be deployed. Platform lead must approve all production changes. |
| **< 10% remaining** | **Incident review mode.** All deployments require incident review board sign-off. Mandatory postmortem for the incident(s) that consumed budget. Platform engineering escalates to engineering leadership. |
| **0% remaining (exhausted)** | SLO in breach. Immediate SEV1 declaration. All deployments frozen until budget replenishes or leadership explicitly overrides. |

Budget consumption is reviewed in the **weekly SLO report** posted to `#platform-alerts` every Monday. If budget drops below 25% during the week, an ad-hoc alert is posted to `#platform-alerts` with the current budget and burn rate.

---

## 6. Measurement Methodology

### Tool: Datadog Metric-Based SLOs

All SLOs are implemented as Datadog metric-based SLOs. This approach:

- Uses the same data source as the alerting monitors (APM trace metrics)
- Provides a real-time error budget burn widget in Datadog dashboards
- Supports multi-window alerting via SLO burn rate monitors
- Captures data at 10-second resolution; SLO compliance is calculated over the time window

**Query structure for Availability SLO:**

```
Good events:  sum:trace.http.request.hits{service:api-gateway,env:prod,http.status_code:!5xx}
Total events: sum:trace.http.request.hits{service:api-gateway,env:prod}
SLO = good_events / total_events × 100
```

### Exclusions

The following are excluded from SLO calculations:
- Requests during declared maintenance windows (Datadog scheduled downtime applied to SLO)
- Requests that fail due to client errors (4xx) — these are not service failures
- Health check endpoint (`/health`) traffic — excluded from SLI to avoid statistical skew

### Data Gaps

If the APM metric source reports no data (e.g., during a complete outage where no requests reach the service), the SLO treats the window as 0% good events. This is intentional — a complete outage must consume error budget.

---

## 7. SLA (Indicative)

As a reference platform, there are no external customers or contracts. The following SLAs are defined as targets that a production deployment of this architecture would commit to:

| Tier | Availability SLA | Latency SLA | Support Response |
|------|-----------------|-------------|-----------------|
| Platform (internal) | 99.9% monthly | p95 < 300ms | SEV1: 4h resolution |
| API consumers (external, if applicable) | 99.5% monthly | p95 < 500ms | SEV1: 8h resolution; SLA credits > 99.5% breach |

SLA credits (indicative): 10% monthly fee credit per 1% availability below 99.5%, up to 30% monthly.

---

## 8. Review Cadence

### Monthly SLO Review

Held on the first Tuesday of each month. Attendees: Platform Engineering, SRE lead, Engineering Manager.

Agenda:
1. Review 30-day SLO attainment for all SLOs
2. Review error budget consumed and remaining
3. Review incidents that impacted SLO
4. Review pending corrective actions from postmortems
5. Adjust SLO targets if evidence shows they are miscalibrated

### Quarterly SLA Review

Review whether indicative SLA targets remain appropriate given observed platform performance. Update `docs/sre-ops/slo-sla.md` and communicate changes to stakeholders.

---

## 9. References

- Datadog SLOs: `platform/observability/datadog/slo/`
- Alerting policy: `docs/sre-ops/alerting-policy.md`
- Postmortems: `docs/sre-ops/incident-postmortems/`
- Google SRE Workbook — [Implementing SLOs](https://sre.google/workbook/implementing-slos/)
