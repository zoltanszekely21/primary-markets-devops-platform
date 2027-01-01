#!/usr/bin/env bash
set -euo pipefail

# Apply all Datadog monitor JSON definitions via the Datadog API.
# Usage: DD_API_KEY=xxx DD_APP_KEY=xxx DD_SITE=datadoghq.eu ./datadog-apply-monitors.sh [env]

ENV=${1:-dev}
DD_SITE=${DD_SITE:-datadoghq.eu}
MONITORS_DIR="$(dirname "$0")/../../platform/observability/datadog/monitors"

if [[ -z "${DD_API_KEY:-}" || -z "${DD_APP_KEY:-}" ]]; then
  echo "ERROR: DD_API_KEY and DD_APP_KEY must be set" >&2
  exit 1
fi

echo "Applying Datadog monitors for environment: ${ENV}"
echo "Site: ${DD_SITE}"

for MONITOR_FILE in "${MONITORS_DIR}"/*.json; do
  MONITOR_NAME=$(jq -r '.name' "${MONITOR_FILE}")
  echo "  -> Applying: ${MONITOR_NAME} (${MONITOR_FILE})"

  # Substitute env placeholder
  PAYLOAD=$(sed "s/env:dev/env:${ENV}/g" "${MONITOR_FILE}")

  RESPONSE=$(curl -sf \
    -X POST "https://api.${DD_SITE}/api/v1/monitor" \
    -H "Content-Type: application/json" \
    -H "DD-API-KEY: ${DD_API_KEY}" \
    -H "DD-APPLICATION-KEY: ${DD_APP_KEY}" \
    -d "${PAYLOAD}")

  MONITOR_ID=$(echo "${RESPONSE}" | jq -r '.id // empty')
  if [[ -n "${MONITOR_ID}" ]]; then
    echo "     Created monitor ID: ${MONITOR_ID}"
  else
    echo "     WARNING: unexpected response for ${MONITOR_FILE}"
    echo "${RESPONSE}" | jq .
  fi
done

echo "Done."
