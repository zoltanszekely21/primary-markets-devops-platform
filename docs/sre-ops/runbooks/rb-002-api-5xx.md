# RB-002: API 5xx Error Rate High

**Severity:** SEV2 (>1% for >5min) / SEV1 (>5% for >2min)
**Monitor:** `[primary-markets][*] API 5xx rate`
**SLO Impact:** API Availability SLO (99.9% monthly)
**Owner:** Platform Engineering / SRE

## Summary

Fires when the HTTP 5xx error rate from the API Gateway exceeds threshold. A sustained 5xx rate degrades the Availability SLO and can prevent issuance workflows from completing.

## Triage Checklist (target: 5 minutes)

1. **Confirm scope:** single endpoint or all endpoints?
2. **Check logs** for exception/stack traces.
3. **Check upstream services:** is issuance-service or order-book-service returning errors?
4. **Check recent deploys.**
5. **Check RDS connectivity:** connection pool exhaustion or DB failover?

## Datadog Investigation

```
# Error rate (per service)
sum:trace.http.request.errors{service:api-gateway,env:prod}.as_rate()
sum:trace.http.request.errors{service:issuance-service,env:prod}.as_rate()

# Top errored endpoints (APM -> Traces, filter by status:error)
# Look for patterns: 502 = upstream down, 503 = overloaded, 500 = application bug
```

## Kubernetes Investigation

```bash
# Check all pods in namespace
kubectl -n primary-markets get pods -o wide

# Look for pods in crash state
kubectl -n primary-markets get pods | grep -v Running

# Tail error logs across all api-gateway pods
kubectl -n primary-markets logs -l app=api-gateway --tail=200 --prefix | jq 'select(.status>=500)'

# Check issuance-service
kubectl -n primary-markets logs -l app=issuance-service --tail=200 --prefix | jq 'select(.level=="error")'

# Check events for OOM kills, probe failures
kubectl -n primary-markets get events --sort-by='.lastTimestamp' | tail -20
```

## Common Causes & Mitigations

| Cause | Evidence | Mitigation |
|-------|----------|------------|
| Application bug (bad deploy) | 500s started with deploy; exception in logs | `helm rollback api-gateway -n primary-markets` |
| issuance-service down | 502s from api-gateway, issuance pods not Running | Restart: `kubectl -n primary-markets rollout restart deploy/issuance-service` |
| RDS connection exhaustion | `max_connection` error in logs | Restart issuance-service to clear pool; check RDS max_connections |
| OOM kill | Pod status OOMKilled | Increase memory limit or reduce concurrent connections |
| Certificate expired | TLS handshake errors in ingress logs | Rotate ACM certificate; check cert-manager if used |
| Namespace quota exceeded | "exceeded quota" in events | `kubectl -n primary-markets describe resourcequota` |

## Rollback Procedure

```bash
# List Helm release history
helm history api-gateway -n primary-markets

# Roll back to previous release
helm rollback api-gateway 0 -n primary-markets --wait --timeout 5m

# Verify
kubectl -n primary-markets rollout status deploy/api-gateway
```

## Escalation

- **> 5% error rate for > 2 minutes:** SEV1 — page all on-call. Open incident channel.
- **Data integrity risk (failed issuance writes):** Escalate to engineering leads immediately.

## Related

- Monitor: `platform/observability/datadog/monitors/api-5xx-rate.json`
- RB-001: API Latency High
- RB-003: Pod CrashLoop
