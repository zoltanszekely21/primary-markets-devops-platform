# RB-001: API p95 Latency High

**Severity:** SEV2
**Monitor:** `[primary-markets][*] API p95 latency high`
**SLO Impact:** API Latency SLO (p95 < 300ms)
**Owner:** Platform Engineering / SRE

## Summary

Fires when the API Gateway p95 request latency exceeds 300 ms over a 5-minute window. This indicates user-facing degradation and potential workflow timeouts on the Primary Markets issuance platform.

## Triage Checklist (target: 5 minutes to assess)

1. **Confirm scope** — single pod, single service, or cluster-wide?
2. **Check recent deploys** — any release in the last 60 minutes? Check GitLab CI or Jenkins history.
3. **Check saturation** — CPU/memory throttling, pod restarts, HPA ceiling reached?
4. **Check upstream dependencies** — RDS connection pool exhaustion? External API timeouts?

## Datadog Investigation

Open the [Primary Markets Overview dashboard] and check:

| Signal | Query | Alert level |
|--------|-------|-------------|
| p95 latency | `p95:trace.http.request.duration{service:api-gateway}` | > 300ms |
| p99 latency | `p99:trace.http.request.duration{service:api-gateway}` | > 500ms |
| Request rate | `sum:trace.http.request.hits{service:api-gateway}.as_rate()` | sudden drop = shedding load |
| Error rate | `sum:trace.http.request.errors{service:api-gateway}.as_rate()` | > 1% |
| CPU throttling | `kubernetes.cpu.throttled{kube_deployment:api-gateway}` | > 50% |
| DB query time | `avg:trace.postgresql.query.duration{service:issuance-service}` | > 100ms |

## Kubernetes Investigation

```bash
# Pod status and restarts
kubectl -n primary-markets get pods -l app=api-gateway
kubectl -n primary-markets top pods -l app=api-gateway

# HPA status (is it scaling?)
kubectl -n primary-markets get hpa api-gateway-hpa -o wide

# Recent events
kubectl -n primary-markets describe deploy api-gateway | tail -20

# Logs (look for slow upstream calls, connection errors)
kubectl -n primary-markets logs deploy/api-gateway --tail=500 | jq 'select(.level=="error" or .duration_ms>200)'

# Check issuance-service too
kubectl -n primary-markets get pods -l app=issuance-service
kubectl -n primary-markets logs deploy/issuance-service --tail=200 | jq 'select(.level=="error")'
```

## Common Causes & Mitigations

| Cause | Evidence | Mitigation |
|-------|----------|------------|
| CPU throttling (limits too tight) | `kubernetes.cpu.throttled` > 50% | Temporarily increase CPU limit or trigger HPA scale-out |
| HPA ceiling reached | `kubectl get hpa` shows maxReplicas reached | Manually scale: `kubectl -n primary-markets scale deploy api-gateway --replicas=N` |
| Slow RDS queries | DB trace spans > 100ms | Check `pg_stat_activity` via `kubectl -n primary-markets exec -it <issuance-pod> -- psql $DB_URL -c "SELECT * FROM pg_stat_activity WHERE state='active'"` |
| Downstream service timeout | Trace waterfall shows issuance-service spans | Investigate issuance-service independently (see RB-002 if 5xx) |
| Bad deploy | Latency spike correlated with deploy time | Roll back: `helm rollback api-gateway -n primary-markets` |

## Escalation

- **Not resolved in 15 min:** Escalate to secondary on-call (see on-call rotation).
- **SLO error budget < 10%:** Page platform-leads Slack channel and open SEV1.
- **Blast radius > 50% of requests:** Declare incident, open war room in `#incident-response`.

## Recovery Verification

Confirm alert resolves in Datadog. Check p95 latency is back below 200ms for 10 consecutive minutes before closing.

## Related

- Monitor: `platform/observability/datadog/monitors/api-latency-p95.json`
- Dashboard: Primary Markets Overview
- SLO: API Latency (30d)
- RB-002: API 5xx Rate High
