# RB-004: RDS Connection Count High

**Severity:** SEV2
**Monitor:** `[primary-markets][*] RDS connection count high`
**Owner:** Platform Engineering / Database

## Summary

The PostgreSQL `issuancedb` connection count is approaching the `max_connections` limit on the `primary-markets-{env}-postgres` RDS instance. When this limit is exceeded, new connections are refused, causing 500 errors from the issuance-service and preventing issuance workflow progression.

The default RDS `max_connections` for a `db.t3.medium` is approximately 170. The WARNING threshold is 60; CRITICAL is 80. If the count reaches 100+, expect connection refusals.

## Triage Checklist (target: 5 minutes)

1. **Check current connection count** against `max_connections` limit.
2. **Identify the source** — which application state/user is holding connections.
3. **Check for idle-in-transaction connections** — these are leaked/stuck connections, most dangerous.
4. **Check issuance-service pod count** — HPA may have scaled out too aggressively.
5. **Check for long-running queries** blocking connection slots.

## Kubernetes / PostgreSQL Investigation

```bash
# Total connection count
kubectl -n primary-markets exec -it deploy/issuance-service -- \
  psql "$DATABASE_URL" -c "SELECT count(*) FROM pg_stat_activity WHERE datname='issuancedb';"

# Breakdown by state (idle, active, idle in transaction)
kubectl -n primary-markets exec -it deploy/issuance-service -- \
  psql "$DATABASE_URL" -c "
    SELECT state, wait_event_type, count(*)
    FROM pg_stat_activity
    WHERE datname='issuancedb'
    GROUP BY state, wait_event_type
    ORDER BY count DESC;
  "

# Long-running queries (duration > 30 seconds)
kubectl -n primary-markets exec -it deploy/issuance-service -- \
  psql "$DATABASE_URL" -c "
    SELECT pid,
           age(clock_timestamp(), query_start) AS duration,
           state,
           left(query, 120) AS query_preview
    FROM pg_stat_activity
    WHERE datname='issuancedb'
      AND state != 'idle'
      AND query_start < now() - interval '30 seconds'
    ORDER BY duration DESC
    LIMIT 10;
  "

# Show max_connections setting
kubectl -n primary-markets exec -it deploy/issuance-service -- \
  psql "$DATABASE_URL" -c "SHOW max_connections;"

# Current issuance-service pod count (each pod has its own connection pool)
kubectl -n primary-markets get pods -l app=issuance-service --no-headers | wc -l
```

## Datadog Checks

```
# Connection count trend (last 1h)
avg:aws.rds.database_connections{dbinstanceidentifier:primary-markets-prod-postgres}

# RDS CPU (high CPU + high connections = slow queries holding connections)
avg:aws.rds.cpuutilization{dbinstanceidentifier:primary-markets-prod-postgres}

# RDS I/O saturation
avg:aws.rds.read_iops{dbinstanceidentifier:primary-markets-prod-postgres}
avg:aws.rds.write_iops{dbinstanceidentifier:primary-markets-prod-postgres}

# Network throughput
avg:aws.rds.network_receive_throughput{dbinstanceidentifier:primary-markets-prod-postgres}
```

## Mitigations

| Cause | Mitigation |
|-------|------------|
| **Connection pool leak in issuance-service** | Rolling restart clears leaked connections: `kubectl -n primary-markets rollout restart deploy/issuance-service` |
| **Too many issuance-service replicas (HPA over-scaled)** | Temporarily cap HPA: `kubectl -n primary-markets patch hpa issuance-service-hpa -p '{"spec":{"maxReplicas":3}}'` |
| **Idle connections from previously crashed pods** | Kill idle connections older than 10 minutes (see below) |
| **Long-running / stuck transactions** | Identify and terminate: `SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE state='idle in transaction' AND query_start < now() - interval '5 minutes';` |
| **max_connections too low for scale** | Short-term: deploy PgBouncer in transaction pooling mode. Long-term: modify RDS parameter group (requires reboot) or upgrade instance class |

### Killing Stale Idle Connections

```bash
kubectl -n primary-markets exec -it deploy/issuance-service -- \
  psql "$DATABASE_URL" -c "
    SELECT pg_terminate_backend(pid)
    FROM pg_stat_activity
    WHERE datname='issuancedb'
      AND state IN ('idle', 'idle in transaction')
      AND query_start < now() - interval '10 minutes'
      AND pid <> pg_backend_pid();
  "
```

> **Caution:** Terminating active backends forcibly aborts in-flight transactions. Only terminate `idle` and `idle in transaction` connections unless there is an active emergency.

## PgBouncer Consideration

If this alert fires more than 3 times in a rolling 30-day period, the team should evaluate deploying PgBouncer in `transaction` pooling mode as a connection multiplexer in front of RDS. This is the standard solution for PostgreSQL connection exhaustion under Kubernetes horizontal scaling.

## Escalation

- **Connection count > 120 (> 70% of max):** Escalate to secondary on-call.
- **issuance-service throwing connection refusals (FATAL: remaining connection slots are reserved):** SEV1 — all issuance workflows are failing.
- **RDS failover triggered:** Page DB operations contact and platform lead.

## Recovery Verification

Monitor shows connection count dropped below WARNING threshold (60) and remains stable for 15 minutes. Verify issuance-service error rate has returned to baseline in Datadog APM.

## Related

- Monitor: `platform/observability/datadog/monitors/rds-connections.json`
- RDS parameter group: `primary-markets-{env}-pg15`
- RB-002: API 5xx (downstream effect of connection exhaustion)
- RB-003: Pod CrashLoop (issuance-service may crash if DB connection fails at startup)
