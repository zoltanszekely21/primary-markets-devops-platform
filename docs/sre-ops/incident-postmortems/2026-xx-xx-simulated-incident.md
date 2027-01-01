# Postmortem: Simulated API Latency Spike (Template)

**Date:** 2026-xx-xx
**Severity:** SEV2
**Duration:** ~45 minutes
**Services Affected:** api-gateway, issuance-service
**Author:** On-call SRE

## Impact

- API p95 latency exceeded 300ms SLO threshold for 43 minutes
- Estimated 15% of issuance workflow requests experienced timeouts
- No data loss or corruption; all writes completed eventually
- Error budget consumed: ~3% of monthly 99.9% availability SLO

## Timeline (UTC)

| Time | Event |
|------|-------|
| 14:02 | Datadog monitor `API p95 latency high` fires (threshold: 300ms, actual: 480ms) |
| 14:04 | PagerDuty pages primary on-call (SRE) |
| 14:07 | SRE opens Datadog dashboard; confirms latency spike on api-gateway |
| 14:10 | Recent deploy found (api-gateway v1.4.2 deployed at 13:55) |
| 14:12 | Suspected root cause: new JSON serialization logic in v1.4.2 |
| 14:15 | Decision: roll back to v1.4.1 |
| 14:18 | `helm rollback api-gateway -n primary-markets` executed |
| 14:22 | Rollback complete; latency returning to normal |
| 14:32 | p95 latency back below 200ms for 10 consecutive minutes; monitor resolves |
| 14:45 | Incident closed; postmortem scheduled |

## Root Cause

The api-gateway v1.4.2 release introduced a synchronous JSON serialization step inside the hot path for issuance list responses. For order books with > 500 entries, this caused 200-400ms of additional latency per request. Under normal load, this pushed p95 above the SLO threshold.

## Contributing Factors

1. **No load test gate in CI:** The new serialization code was not benchmarked before release.
2. **No canary deploy:** The release was deployed 100% immediately rather than gradually.
3. **Latency regression went unnoticed in UAT:** UAT data set was small (<10 entries) and didn't trigger the slow path.

## Corrective Actions

| Action | Owner | Due Date | Status |
|--------|-------|----------|--------|
| Add latency benchmarks for issuance list endpoint in CI | Platform Eng | 2026-xx+7 | TODO |
| Implement canary deploy strategy (10% → 50% → 100%) | Platform Eng | 2026-xx+14 | TODO |
| Increase UAT dataset to match production-scale order books | QA | 2026-xx+7 | TODO |
| Add p99 latency alert at 80% of SLO threshold (warning) | SRE | 2026-xx+3 | TODO |

## What Went Well

- Monitor fired within 3 minutes of threshold breach (good alert sensitivity)
- Rollback was fast (< 4 minutes) due to Helm release history
- Structured JSON logs allowed quick root cause identification

## What Didn't Go Well

- 12-minute gap between alert and actionable hypothesis (need better correlation tooling)
- No runbook step for "latency spike correlated with deploy" — added to RB-001

## Where We Got Lucky

- No issuance transactions were in-flight during the spike; idempotency protected data integrity
- Primary on-call responded within 2 minutes of page
