# Alerting Policy — Primary Markets DevOps Platform

**Version:** 1.1
**Last Reviewed:** 2026-05-01
**Owner:** Platform Engineering / SRE
**Review Cadence:** Quarterly, or after any SEV1 incident

---

## 1. Principles

The alerting strategy for the Primary Markets platform follows the Google SRE "symptoms over causes" philosophy. Every monitor must represent a customer-facing or platform-stability problem that requires human action.

**Core principles:**

1. **Alerts must be actionable.** If an alert fires and the correct response is "check again in 10 minutes," it should not page anyone. Move it to a dashboard or a lower severity.

2. **Symptom-based over cause-based.** Alert on `5xx rate > 1%` (what the user experiences), not `pod restart count > 0` (an internal mechanism). Infrastructure alerts are acceptable only when they have a predictable path to user impact.

3. **Every alert must have a runbook.** No alert should be created without a corresponding runbook entry in `docs/sre-ops/runbooks/`. The runbook link is a required field in the monitor message body.

4. **Minimize alert fatigue.** Noisy alerts that resolve without action train responders to ignore pages. Any alert that fires more than once per week without an associated incident should be reviewed for threshold adjustment or suppression.

5. **Alert on SLO burn rate where possible.** Long-window / short-window multi-burn-rate alerts provide the best signal-to-noise ratio for SLO-backed services. Datadog SLO burn rate monitors are preferred over raw metric thresholds for the API Availability and Latency SLOs.

---

## 2. Severity Levels

### SEV1 — Critical / Production Outage

**Definition:** Complete service unavailability, data integrity risk, or SLO error budget being consumed faster than 14.4x the baseline burn rate (i.e., the monthly budget will be exhausted in < 2 days at current rate).

**Examples:**
- All api-gateway replicas in CrashLoopBackOff
- API availability below 95% for > 2 minutes
- EKS node(s) NotReady causing < minimum viable replica count
- RDS instance unreachable

**Response time:** Primary on-call must acknowledge within **5 minutes** of page, 24x7.
**Escalation path:** Primary on-call → Secondary on-call (auto after 5 min no-ack) → Platform Lead (auto after 10 min) → Engineering Manager (manual escalation for prolonged incidents).
**Communication:** Open `#incident-response` Slack channel within 10 minutes. Post status update every 20 minutes until resolved.

---

### SEV2 — Major Degradation

**Definition:** Partial service degradation affecting a significant fraction of users or workflows, or platform signals indicating imminent SEV1 risk. SLO is being impacted but not critically exhausted.

**Examples:**
- API p95 latency > 300ms for > 5 minutes
- API 5xx rate > 1% for > 5 minutes
- Pod CrashLoopBackOff for any service (< all replicas affected)
- RDS connection count > 80% of max_connections
- Issuance PENDING queue depth > 50 for > 15 minutes

**Response time:** Primary on-call must acknowledge within **15 minutes**, business hours. After-hours escalation is at on-call discretion based on impact assessment.
**Escalation path:** Primary on-call → Secondary on-call (manual escalation, or auto after 15 min no-ack after-hours).
**Communication:** Post to `#platform-alerts` Slack. Open incident channel if duration > 30 minutes.

---

### SEV3 — Early Warning / Minor Degradation

**Definition:** Platform health signals that indicate potential future problems but are not yet causing user-visible impact. These monitors support proactive remediation.

**Examples:**
- Node memory utilization > 75%
- Issuance PENDING queue depth > 20
- HPA at 80% of maxReplicas
- Certificate expiry within 14 days

**Response time:** Next business day review. No after-hours paging.
**Escalation path:** Slack `#platform-alerts` notification only.
**Communication:** Slack only. Ticket created in backlog for follow-up.

---

## 3. Required Fields for Every Monitor

All Datadog monitors in `platform/observability/datadog/monitors/` must include the following fields in the `message` body:

| Field | Format | Example |
|-------|--------|---------|
| **Impact** | 1-sentence user-facing description | `API 5xx error rate is above 1%; issuance workflows may be failing.` |
| **Confirmation steps** | 2-3 kubectl/Datadog steps | `kubectl -n primary-markets get pods -l app=api-gateway` |
| **Immediate mitigation** | First action to reduce impact | `helm rollback api-gateway -n primary-markets` |
| **Runbook link** | Relative path in repo | `docs/sre-ops/runbooks/rb-002-api-5xx.md` |
| **Escalation** | Who to escalate to | `@pagerduty-primary-markets-sev2 @slack-platform-alerts` |

Monitors that lack these fields will be flagged in the weekly alert review and must be updated within 5 business days or disabled.

---

## 4. Alert Routing

```
Datadog Monitor Fires
        │
        ▼
  Severity tag on monitor?
        │
   ┌────┴────┐
  SEV1      SEV2/SEV3
   │             │
   ▼             ▼
PagerDuty    PagerDuty (SEV2)
High-Urgency  Low-Urgency
   │         Slack #platform-alerts (SEV3)
   ▼
Slack #incident-response
(auto-posted by PagerDuty)
```

**Routing rules:**

- `severity:sev1` → PagerDuty high-urgency policy `primary-markets-critical` → phone call + SMS
- `severity:sev2` → PagerDuty low-urgency policy `primary-markets-sev2` → push notification + Slack DM
- `severity:sev3` → Slack `#platform-alerts` only (no PagerDuty)

Datadog notification handles used:
- `@pagerduty-primary-markets-sev1` — routes to high-urgency escalation policy
- `@pagerduty-primary-markets-sev2` — routes to low-urgency escalation policy
- `@slack-platform-alerts` — posts to `#platform-alerts` channel
- `@slack-incident-response` — posts to `#incident-response` channel (SEV1 only)

---

## 5. Notification Channels Per Severity

| Severity | PagerDuty | Slack | Email |
|----------|-----------|-------|-------|
| SEV1 | High-urgency (phone + SMS) | `#incident-response` (auto) | Engineering distribution list |
| SEV2 | Low-urgency (push + Slack DM) | `#platform-alerts` | None |
| SEV3 | None | `#platform-alerts` | None |

---

## 6. Silencing and Maintenance Windows

### Planned Maintenance

When planned maintenance is scheduled (e.g., RDS failover test, EKS node recycling), create a Datadog **Scheduled Downtime** via Terraform in `platform/observability/datadog/maintenance/`.

Maintenance windows:
- Must be scoped to specific monitors and tags (never mute all monitors)
- Must have a description explaining the maintenance activity
- Must be limited to the expected maintenance duration plus 30-minute buffer
- Must be communicated in `#platform-alerts` at least 2 hours before start

### Ad-hoc Silencing

Ad-hoc monitor mutes (via Datadog UI or API) are permitted during incident triage to silence flapping monitors. Rules:

- Maximum duration: 2 hours
- Must add a comment with JIRA ticket or incident channel reference
- Must be reviewed and explicitly extended or removed — no indefinite silencing

### Never-Silence Policy

The following monitors must **never** be silenced outside of scheduled maintenance windows:
- Any `severity:sev1` monitor
- API Availability SLO burn rate alert
- EKS Node NotReady

---

## 7. Alert Review Cadence

### Weekly Alert Review (every Monday, 15 minutes)

The on-call engineer from the previous week reviews:

1. **Alert volume:** Total pages by severity. Goal: < 5 SEV2 pages/week.
2. **False positive rate:** Alerts that resolved without human action.
3. **Mean time to acknowledge (MTTA):** Target < 5 min (SEV1), < 15 min (SEV2).
4. **Unused monitors:** Monitors that have not fired in > 90 days.

Monitors with > 20% false positive rate over 4 weeks are flagged for threshold review. Monitors that have not fired in > 90 days are disabled unless justified.

### Quarterly Full Review

Full review of all monitors against:
- Current SLO definitions
- Recent incident postmortems (are there gaps?)
- Any monitors for deprecated services (must be deleted)
- Runbook currency (are runbooks still accurate?)

---

## 8. False Positive Policy

A false positive is defined as an alert that fires, is acknowledged, and resolves without any remediation action being required.

**Process:**
1. On-call engineer annotates the PagerDuty incident as "false positive" during or after the alert.
2. False positives are aggregated in the weekly review.
3. If a monitor has > 3 false positives in a 2-week window, a threshold adjustment ticket must be filed and prioritised.
4. **Alert threshold adjustments require peer review.** Changes to monitor thresholds or evaluation windows must be submitted as a pull request to the observability repo and approved by at least one other SRE/platform engineer before merging.
5. **Alert suppression (disabling a monitor) requires team lead approval** and must be time-bounded with a ticket tracking re-enablement.

---

## 9. Monitor Inventory

All monitors are defined in `platform/observability/datadog/monitors/` and managed via Terraform or Datadog provider.

| Monitor Name | Severity | Runbook | SLO Impact |
|--------------|----------|---------|------------|
| `[primary-markets][*] API p95 latency high` | SEV2 | RB-001 | API Latency SLO |
| `[primary-markets][*] API 5xx error rate high` | SEV2 / SEV1 | RB-002 | API Availability SLO |
| `[primary-markets][*] Pod CrashLoopBackOff` | SEV2 | RB-003 | API Availability SLO |
| `[primary-markets][*] EKS Node NotReady` | SEV1 | RB-003 | API Availability SLO |
| `[primary-markets][*] RDS connection count high` | SEV2 | RB-004 | Indirect (API availability) |
| `[primary-markets][*] Node memory utilization high` | SEV3 | RB-003 | Predictive |
| `[primary-markets][*] Issuance PENDING queue depth high` | SEV2 | RB-004 | Business SLO |
| `[primary-markets][*] API Gateway health check (synthetic)` | SEV2 | RB-002 | API Availability SLO |

---

## 10. References

- [Google SRE Book — Alerting on SLOs](https://sre.google/workbook/alerting-on-slos/)
- Runbooks: `docs/sre-ops/runbooks/`
- SLO definitions: `docs/sre-ops/slo-sla.md`
- On-call rotation: `docs/sre-ops/oncall-rotation.md`
- Datadog monitors (source of truth): `platform/observability/datadog/monitors/`
