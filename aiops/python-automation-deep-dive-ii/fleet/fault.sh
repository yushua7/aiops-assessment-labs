#!/usr/bin/env bash
# Usage: fault.sh <orders-1|orders-2|orders-3|all> <ok|slow|fail|flaky>
set -euo pipefail
svc="${1:?usage: fault.sh <orders-1|orders-2|orders-3|all> <ok|slow|fail|flaky>}"
mode="${2:?usage: fault.sh <service|all> <ok|slow|fail|flaky>}"
declare -A PORTS=([orders-1]=8001 [orders-2]=8002 [orders-3]=8003)
targets=("$svc")
[ "$svc" = "all" ] && targets=(orders-1 orders-2 orders-3)
for t in "${targets[@]}"; do
  port="${PORTS[$t]:?unknown service $t}"
  printf '%s -> ' "$t"
  curl -s -X POST -H 'Content-Type: application/json' \
       -d "{\"mode\":\"$mode\"}" "http://127.0.0.1:${port}/admin/mode"
done
