# Postmortem: EKS Node Memory Pressure (2026-03-15)

**Date:** 2026-03-15
**Severity:** SEV1 (escalated from SEV2)
**Duration:** 1 hour 22 minutes (09:14 – 10:36 UTC)
**Services Affected:** All services in primary-markets namespace
**Author:** On-call SRE, Platform Lead

## Impact

- All three services (api-gateway, issuance-service, order-book-service) experienced pod evictions
- API availability dropped to 94.2% during the 82-minute window (~5.8% requests failed)
- ~12 active issuance workflows were interrupted; 4 required manual re-submission
- Consumed 14 days of monthly error budget in one incident

## Timeline (UTC)

| Time | Event |
|------|-------|
| 09:14 | Datadog `node memory pressure` monitor fires; node `ip-10-30-11-42` at 94% memory |
| 09:16 | Kubernetes begins evicting BestEffort pods (logging agents first) |
| 09:19 | Pod evictions reach Burstable pods; issuance-service replicas drop from 4 to 2 |
| 09:21 | PagerDuty auto-escalation to SEV1; platform-lead paged |
| 09:25 | Platform lead joins; root cause hypothesis: Datadog agent memory leak (v7.51.0) |
| 09:28 | Decision: cordon the affected node and drain it |
| 09:30 | `kubectl cordon ip-10-30-11-42` executed; node isolated from new scheduling |
| 09:33 | `kubectl drain ip-10-30-11-42 --ignore-daemonsets --delete-emptydir-data` started |
| 09:41 | Node drained; pods rescheduled on remaining healthy nodes |
| 09:45 | Cluster autoscaler detects under-capacity and provisions new replacement node |
| 09:52 | New node Ready; Datadog agent DaemonSet scheduled on new node |
| 10:02 | All primary-markets pods Running with full desired replica count |
| 10:20 | Error rate returns to < 0.1%; p95 latency normal |
| 10:36 | Incident closed; postmortem scheduled |

## Root Cause

Datadog agent v7.51.0 contained a memory leak in the Kubernetes state metrics check (`kubernetes_state` integration). The agent DaemonSet pod on node `ip-10-30-11-42` grew from its baseline of ~256 MB to 3.8 GB over a 6-hour period without bound. This pushed the node into `MemoryPressure` condition, triggering the kubelet's eviction manager to terminate workload pods in priority order (BestEffort first, then Burstable).

## Contributing Factors

1. **No memory resource limits on Datadog agent pods:** The Helm chart deployment did not set `agents.containers.agent.resources.limits.memory`, allowing uncapped growth. A 1 Gi limit would have caused only the agent pod to OOMKill rather than evicting application workloads.

2. **No node memory utilization warning-level monitor:** Only the Kubernetes-native `MemoryPressure` condition monitor existed (fires at ~95% utilization). A 75–80% utilization warning would have given the team 30–60 minutes of proactive lead time.

3. **Automatic Datadog agent upgrades enabled:** The Helm chart was configured with `image.tag: latest`, which auto-upgraded to v7.51.0 from v7.50.2 during a routine maintenance window. The upgrade was not tested in dev/UAT before reaching production.

4. **No PodDisruptionBudgets:** issuance-service lacked a PDB with `minAvailable: 1`, which would have prevented the eviction from reducing the service below minimum availability.

## Corrective Actions

| Action | Owner | Due Date | Status |
|--------|-------|----------|--------|
| Pin Datadog agent image tag to specific version in Helm values; disable auto-upgrade | SRE | 2026-03-16 | DONE |
| Add memory resource limit to Datadog agent Helm values (`limits.memory: 1Gi`) | SRE | 2026-03-16 | DONE |
| Add node memory utilization WARNING monitor (threshold: 75%) to fire before MemoryPressure | SRE | 2026-03-17 | DONE |
| Add `memory-pressure.json` monitor to platform/observability repo | SRE | 2026-03-17 | DONE |
| Implement PodDisruptionBudgets for all primary-markets services (`minAvailable: 1`) | Platform Eng | 2026-03-20 | DONE |
| Enforce Datadog agent upgrades through dev → UAT → prod pipeline; never direct-to-prod | SRE | 2026-03-22 | TODO |
| Add node memory pressure to weekly infrastructure capacity review agenda | Platform Eng | 2026-03-22 | TODO |
| Review issuance workflow idempotency; reduce workflows requiring manual re-submission | Engineering | 2026-03-29 | TODO |

## What Went Well

- Node cordon/drain procedure was well-practiced; executed without hesitation or errors
- Cluster autoscaler provisioned a replacement node in under 10 minutes with no manual intervention
- PagerDuty SEV1 escalation fired automatically at the correct threshold; platform lead was available
- Multi-AZ EKS setup meant pods redistributed to healthy nodes in other AZs successfully

## What Didn't Go Well

- No memory resource limits on the agent DaemonSet was a known gap that hadn't been prioritised
- The only node memory monitor was the Kubernetes `MemoryPressure` condition — by the time it fires, eviction has already begun; there was no early warning
- 4 of 12 interrupted issuance workflows required manual operator re-submission, indicating incomplete idempotency implementation in the issuance-service state machine
- The affected Datadog agent version was not in a known-bad list; bug was discovered via community Slack post, not via internal testing

## Where We Got Lucky

- The incident occurred on a weekday during business hours (09:14 UTC); the on-call response time was 7 minutes. An overnight incident could have taken 20+ minutes.
- Only one of three cluster nodes was affected, preventing a complete outage
- No financial data was corrupted; the 4 workflows requiring manual re-submission were in early PENDING state with no side effects committed

## Lessons

The combination of no resource limits + no warning-level monitoring + no PodDisruptionBudgets represented a class of "missing guardrails" that individually seemed low-risk but compounded into a SEV1. After this incident the team adopted a checklist for any DaemonSet deployment:

1. Always set CPU and memory resource limits
2. Always pin image tags; upgrade via dev → UAT → prod pipeline
3. Always have a warning-level monitor at 75–80% of the critical threshold
4. Always define a PodDisruptionBudget for stateful or critical services
