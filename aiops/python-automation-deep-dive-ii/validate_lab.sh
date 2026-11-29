#!/usr/bin/env bash
cd ~/aiops-bot || exit 1
source .venv/bin/activate
pass=0; fail=0
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "PASS  $desc"; pass=$((pass+1));
  else echo "FAIL  $desc"; fail=$((fail+1)); fi
}

# bring the fleet to a known-good state first
docker start orders-1 orders-2 orders-3 >/dev/null 2>&1
~/fleet/fault.sh all ok >/dev/null 2>&1
sleep 3
sed 's#http://127.0.0.1:8002/health#127.0.0.1:8002/health#' config.yaml > /tmp/validate-bad.yaml

check "Task 1: 5 fleet containers running" \
  bash -c '[ "$(docker ps --filter label=com.docker.compose.project=fleet --format "{{.Names}}" | wc -l)" -eq 5 ]'
check "Task 1: 3 Prometheus targets up" \
  bash -c 'curl -s 127.0.0.1:9090/api/v1/targets | jq -e "[.data.activeTargets[] | select(.health==\"up\")] | length == 3"'
check "Task 2: aiops-bot entry point installed" command -v aiops-bot
check "Task 2: config validates" aiops-bot validate-config
check "Task 2: invalid config rejected" bash -c '! aiops-bot validate-config -c /tmp/validate-bad.yaml'
check "Task 3: concurrent health checks all healthy" aiops-bot health
check "Task 4: metrics returns 3 services with p95" \
  bash -c 'aiops-bot metrics --json | jq -e "length == 3 and all(.[]; .p95_s != null)"'
check "Task 5: z-score handles zero variance" \
  python -c "import pandas as pd; from aiops_bot.anomaly import rolling_zscore as z; assert abs(z(pd.Series([0.05]*10+[0.06]),8).iloc[-1]-10)<1e-6"
check "Task 6: remediation state recorded" jq -e '.restarts | length >= 1' state/remediation.json
check "Task 7: unit tests pass" python -m pytest -q
check "Task 8: run reports written" bash -c 'ls reports/run-*.json'
check "Task 8: systemd timer active" systemctl is-active --quiet aiops-bot.timer
check "Task 8: last scheduled run succeeded" \
  bash -c 'systemctl show aiops-bot.service -p Result | grep -q "Result=success"'

echo "----"
echo "passed=$pass failed=$fail"
[ "$fail" -eq 0 ]
