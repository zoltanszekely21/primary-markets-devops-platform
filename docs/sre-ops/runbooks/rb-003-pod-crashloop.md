# RB-003: Pod CrashLoopBackOff

**Severity:** SEV2
**Monitor:** `[primary-markets][*] Pod CrashLoopBackOff`
**Owner:** Platform Engineering

## Summary

One or more pods in the `primary-markets` namespace are in CrashLoopBackOff, indicating a recurring crash. This may affect service availability depending on replica count and HPA state. If all replicas of a service are crashing, impact is equivalent to a full service outage (SEV1).

## Triage Checklist (target: 5 minutes)

1. **Identify the affected pod and service** — determine how many replicas are affected.
2. **Check exit code** — OOMKilled (137) vs application crash (1) vs config/startup error.
3. **Check logs before crash** for the root cause exception or error message.
4. **Check recent config/secret changes** and deploys in the last 2 hours.
5. **Assess impact** — if all replicas of a critical service are down, escalate to SEV1.

## Investigation

```bash
# Find all crashing pods
kubectl -n primary-markets get pods | grep -E 'CrashLoop|Error|OOMKilled'

# Get exit code and last termination reason
kubectl -n primary-markets describe pod <pod-name> | grep -A8 "Last State:"

# Logs from the most recent crashed container (previous run)
kubectl -n primary-markets logs <pod-name> --previous --tail=150

# Current logs (if pod is running momentarily before next crash)
kubectl -n primary-markets logs <pod-name> --tail=50

# Events for the pod (probe failures, image issues, OOM)
kubectl -n primary-markets describe pod <pod-name> | grep -A25 "Events:"

# Check if the service is degraded (fewer ready replicas than desired)
kubectl -n primary-markets get deploy -o wide
```

## Common Exit Codes

| Exit Code | Kernel Signal | Meaning | Typical Action |
|-----------|---------------|---------|----------------|
| 0 | — | Clean exit (unexpected) | Check liveness probe — may be too aggressive |
| 1 | — | Application unhandled error | Check logs for exception/startup failure |
| 137 | SIGKILL | OOMKilled by kernel | Increase memory limit or investigate memory leak |
| 143 | SIGTERM | Graceful shutdown signal | Usually expected; check if probe timeout too short |
| 2 | — | Misuse of shell built-in | Check ENTRYPOINT / CMD in Dockerfile |

## Common Causes & Mitigations

| Cause | Evidence | Mitigation |
|-------|----------|------------|
| Missing or invalid secret/env var | "key not found", "auth error", "env var not set" in logs | Verify secret: `kubectl -n primary-markets get secret <name> -o json \| jq '.data \| keys'` |
| OOMKilled | Exit code 137, `OOMKilled` in `kubectl describe` | Increase memory limit: `kubectl -n primary-markets set resources deploy/<name> --limits=memory=1Gi` |
| Liveness probe too aggressive | `Liveness probe failed` in events, no crash in logs | Patch probe: increase `initialDelaySeconds` or `failureThreshold`; fix underlying slow startup |
| Image pull failure | `ErrImagePull` / `ImagePullBackOff` in events | Verify ECR credentials and image tag: `aws ecr describe-images --repository-name primary-markets/<service>` |
| DB connection refused at startup | `connection refused` or `dial tcp` error in first log lines | Check RDS security group rules; verify `issuance-db-secret` contains correct host/port |
| Bad config map | Config parse error in startup | `kubectl -n primary-markets get configmap <name> -o yaml` and validate contents |
| Out-of-disk on node | `disk pressure` taint on node | `kubectl get nodes` for disk pressure; free space or cordon node |

## Recovery Steps

```bash
# Step 1: If it's a bad deploy, roll back immediately
helm history <service-name> -n primary-markets
helm rollback <service-name> 0 -n primary-markets --wait --timeout 5m

# Step 2: If it's a config/secret issue, patch and force restart
kubectl -n primary-markets rollout restart deploy/<service-name>

# Step 3: If OOM, temporarily raise limits while investigating root cause
kubectl -n primary-markets set resources deploy/<service-name> \
  --limits=memory=2Gi --requests=memory=512Mi

# Step 4: Verify rollout is healthy
kubectl -n primary-markets rollout status deploy/<service-name>
kubectl -n primary-markets get pods -l app=<service-name>
```

## Escalation

- **All replicas of api-gateway, issuance-service, or order-book-service crashing:** Immediately escalate to SEV1.
- **Not resolved within 15 minutes:** Page secondary on-call.
- **Data corruption suspected (e.g., issuance-service crashing mid-write):** Page engineering lead immediately.

## Recovery Verification

All target pods are Running and Ready. Confirm in Datadog: error rate returning to baseline, pod restart counter stable for 10 minutes.

## Related

- Monitor: `platform/observability/datadog/monitors/pod-crashloop.json`
- RB-002: API 5xx Rate High
- RB-004: RDS Connections High (common trigger for issuance-service crashes)
- Postmortem: `docs/sre-ops/incident-postmortems/2026-03-15-eks-node-pressure.md`
