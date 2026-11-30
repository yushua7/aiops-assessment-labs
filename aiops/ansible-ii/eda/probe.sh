#!/usr/bin/env bash
# Minimal synthetic monitor: checks each web node and raises WebappDown in Alertmanager.
set -u
AM="http://127.0.0.1:9093/api/v2/alerts"
declare -A TARGETS=( [web1]=8081 [web2]=8082 )

for host in "${!TARGETS[@]}"; do
  port=${TARGETS[$host]}
  if curl -fsS -m 3 "http://127.0.0.1:${port}/health" >/dev/null 2>&1; then
    echo "$(date -u +%FT%TZ) ${host} OK"
  else
    echo "$(date -u +%FT%TZ) ${host} DOWN - raising WebappDown"
    curl -fsS -X POST "$AM" -H 'Content-Type: application/json' -d "[{
      \"labels\": {\"alertname\": \"WebappDown\", \"instance\": \"${host}\", \"severity\": \"critical\", \"service\": \"webapp\"},
      \"annotations\": {\"summary\": \"Health check failed on ${host}:${port}\"},
      \"generatorURL\": \"http://probe.local/${host}\"
    }]"
  fi
done
