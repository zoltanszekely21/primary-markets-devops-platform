# On-Call Rotation — Primary Markets DevOps Platform

**Version:** 1.0
**Last Reviewed:** 2026-05-01
**Owner:** Platform Engineering Lead
**Review Cadence:** Quarterly, or when team composition changes

---

## 1. Purpose

This document defines the on-call model, roles, schedule, escalation policy, and operational health standards for the Primary Markets platform. The on-call programme exists to ensure user-impacting incidents are detected, triaged, and resolved as rapidly as possible — and that the burden of doing so is shared sustainably across the team.

---

## 2. On-Call Roles

### Primary On-Call

The primary responder for all PagerDuty alerts. Responsible for:

- Acknowledging pages within SLA (5 min SEV1, 15 min SEV2)
- Initial triage using the relevant runbook
- Determining impact severity and escalating if necessary
- Owning the incident channel and communication cadence during active incidents
- Filing a brief post-incident note (even for non-escalated SEV2s)
- Completing the end-of-week handoff

**Commitment:** One week of primary coverage. Expected to be reachable within 5 minutes during coverage period. Laptop within reach during business hours; phone reachable after hours.

### Secondary On-Call

The backup responder. Responsible for:

- Taking over if primary is unresponsive after 5 minutes (automatic PagerDuty escalation)
- Assisting with complex incidents requiring a second engineer
- Approving break-glass actions (e.g., production database queries, force-draining a node)
- Available to pair during triage if primary requests help

**Commitment:** One week of secondary coverage, running in parallel with primary. Secondary does not need to be on immediate standby but must be reachable within 15 minutes after-hours.

### Platform Lead (Escalation Target)

Not scheduled in PagerDuty but auto-escalated to for SEV1 incidents. Provides:
- Architectural guidance for unusual failure modes
- Approval authority for high-impact mitigations (e.g., RDS manual failover, disabling an endpoint)
- Stakeholder communication for extended incidents (> 30 minutes SEV1)

---

## 3. Schedule

**Rotation frequency:** Weekly, Monday 09:00 UTC → Monday 09:00 UTC.

**Scheduling tool:** PagerDuty (schedule IDs: `primary-markets-primary`, `primary-markets-secondary`).

**Rotation pool:** All senior platform engineers and SREs with completed on-call onboarding. Minimum 4 engineers in the pool to avoid > 1 week in 4 frequency.

**Coverage model:**

| Hours | Day | Coverage |
|-------|-----|----------|
| 08:00–18:00 UTC | Mon–Fri | Business hours — primary on-call (full coverage) |
| 18:00–08:00 UTC | Mon–Fri | After hours — primary on-call (phone standby) |
| All hours | Sat–Sun | Weekend — primary on-call (phone standby, SEV1 only auto-escalates to secondary) |

For SEV2 alerts outside business hours, the primary on-call uses their judgment. If the alert is clearly recovering or affects < 10% of traffic, they may choose to address it at the start of the next business day. They must document this decision in Slack `#platform-alerts`.

---

## 4. Escalation Policy

```
Alert fires (PagerDuty)
        │
        ▼
Primary on-call notified
        │
   [No ack in 5 min?]
        │
        ▼
Secondary on-call notified
        │
   [No ack in 5 min?]
        │
        ▼
Platform Lead notified (SEV1 only)
        │
   [SEV1 > 30 min unresolved?]
        │
        ▼
Engineering Manager notified
```

**SEV1 escalation path:**
1. Primary on-call (T+0)
2. Secondary on-call (T+5, auto)
3. Platform Lead (T+10, auto)
4. Engineering Manager (T+30, manual escalation from incident commander)

**SEV2 escalation path:**
1. Primary on-call (T+0)
2. Secondary on-call (T+15, auto if no ack)
3. Platform Lead (T+30, manual if not resolving)

---

## 5. Tools & Communication Channels

| Tool | Purpose | URL / Channel |
|------|---------|---------------|
| PagerDuty | Alert delivery, escalation, on-call scheduling | `primary-markets-{sev1,sev2}` services |
| Slack `#platform-alerts` | All monitor notifications, SEV3 alerts, maintenance announcements | Required reading during on-call week |
| Slack `#incident-response` | Active SEV1 incident coordination; war room | Created automatically by PagerDuty integration |
| Datadog | Monitors, dashboards, APM, logs | `app.datadoghq.eu` (EU region) |
| AWS Console | EKS, RDS, CloudWatch, S3 — break-glass access | Requires MFA; use `pm-sre-readonly` role by default |
| GitLab CI | Pipeline history, recent deploys | `gitlab.internal/primary-markets` |
| Helm | Release history and rollback | `helm history <service> -n primary-markets` |

---

## 6. Handoff Procedure

Handoffs occur every Monday at 09:00 UTC. The outgoing primary on-call is responsible for completing the handoff before 09:00.

### Handoff Checklist

The outgoing on-call engineer must complete the following and post the summary in `#platform-alerts`:

- [ ] **Open incidents:** Are there any active or unresolved incidents? If yes, do not hand off — brief the incoming engineer live.
- [ ] **Outstanding action items:** Any postmortem action items due this week? Assign to appropriate owner.
- [ ] **Alert health:** Review the week's alert volume. Flag any monitors that were noisy or require threshold review.
- [ ] **Pending changes:** Any deployments or infrastructure changes in progress that the incoming engineer should know about?
- [ ] **Scheduled maintenance:** Any planned maintenance windows in the coming week? Ensure Datadog downtimes are created.
- [ ] **Runbook currency:** Did any incident reveal a runbook gap? File a ticket or update the runbook before handoff.
- [ ] **PagerDuty schedule:** Confirm incoming engineer is correctly scheduled in PagerDuty for the new week.

Handoff template (post to `#platform-alerts`):
```
On-Call Handoff — Week of <date>
Outgoing: @<name>
Incoming: @<name>

Summary:
- Pages this week: <count> SEV1 / <count> SEV2 / <count> SEV3
- Open incidents: <none / list>
- Action items for incoming week: <none / list>
- Monitors requiring review: <none / list>
- Scheduled maintenance: <none / list>
- Notes: <anything else the incoming engineer should know>
```

---

## 7. Break-Glass Procedure

Break-glass access is required for production actions that exceed normal on-call permissions (e.g., direct RDS access, manual override of autoscaling, kubectl exec into production pods).

**Process:**
1. Confirm the action is necessary to resolve or contain an active incident.
2. Inform secondary on-call or platform lead of the intended action (Slack message in incident channel).
3. Perform the action using the `pm-sre-breakglass` AWS role (requires MFA re-authentication).
4. All break-glass API calls are captured in CloudTrail and Datadog Security Monitoring.
5. Document the action in the incident timeline in PagerDuty.
6. File a postmortem ticket if break-glass was required (even if the incident is minor).

Break-glass actions are audited monthly. Repeated use of break-glass for routine operations indicates a missing runbook step or a permissions model that needs adjustment.

---

## 8. On-Call Health Standards

On-call should not be sustainably stressful. The following standards protect on-call health:

| Metric | Target | Action if breached |
|--------|--------|--------------------|
| Pages per week (SEV1 + SEV2) | ≤ 5 per engineer per week | Trigger immediate alert review; freeze non-essential changes if > 7 pages |
| SEV1 incidents per month | ≤ 2 | Mandatory postmortem + engineering leadership review |
| MTTA (SEV1) | ≤ 5 minutes | Review PagerDuty escalation config; check on-call had working phone |
| MTTD (SEV2) | ≤ 30 minutes | Review alert sensitivity; add monitors if gaps found |
| On-call rotation frequency | ≤ 1 week in 4 | Grow rotation pool before adding new engineers to rotation |

If an engineer reports on-call burnout (too many pages, poor sleep), the Platform Lead must:
1. Immediately review the alert volume for the past 4 weeks.
2. Suspend non-essential monitors contributing to noise.
3. Schedule a dedicated "alert quality" session to fix thresholds.
4. Temporarily adjust the rotation schedule to give the engineer an off-week.

---

## 9. New On-Call Engineer Onboarding

Before joining the on-call rotation, engineers must complete:

- [ ] Shadow a primary on-call for one full week
- [ ] Demonstrate ability to run all commands in RB-001 through RB-004 in a non-production environment
- [ ] Successfully complete a simulated incident exercise (see `docs/sre-ops/incident-postmortems/2026-xx-xx-simulated-incident.md`)
- [ ] Review and acknowledge the alerting policy (this document)
- [ ] Confirm PagerDuty mobile app installed and notifications working
- [ ] Confirm access to: AWS Console, Datadog, GitLab CI, production EKS cluster (read-only), break-glass role
- [ ] Sign off from Platform Lead

---

## 10. References

- Alerting Policy: `docs/sre-ops/alerting-policy.md`
- Runbooks: `docs/sre-ops/runbooks/`
- SLO/SLA: `docs/sre-ops/slo-sla.md`
- PagerDuty service: `primary-markets-critical`, `primary-markets-sev2`
- Break-glass IAM role: `pm-sre-breakglass` (defined in `terraform/iam/`)
