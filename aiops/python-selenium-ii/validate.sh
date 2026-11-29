#!/usr/bin/env bash
# Final validation for the Python Selenium II lab
cd "$HOME/selenium2-lab" || exit 1
source env.sh
source .venv/bin/activate
curl -s "http://localhost:5000/admin/latency?ms=800" >/dev/null
if docker info >/dev/null 2>&1; then DC="docker compose"; else DC="sudo docker compose"; fi

PASS=0; FAIL=0
check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then echo "[PASS] $desc"; PASS=$((PASS+1));
  else echo "[FAIL] $desc"; FAIL=$((FAIL+1)); fi
}

check "T1 OpsBoard /healthz responds"          curl -fsS http://localhost:5000/healthz
check "T1 Grid ready"                           bash -c 'curl -fsS http://localhost:4444/status | jq -e ".value.ready == true"'
check "T1 Grid has chrome + firefox nodes"      bash -c 'curl -fsS http://localhost:4444/status | jq -e "[.value.nodes[].slots[0].stereotype.browserName] | sort == [\"chrome\",\"firefox\"]"'
check "T2 smoke screenshots are PNG"            bash -c 'file artifacts/smoke-chrome.png artifacts/smoke-firefox.png | grep -c "PNG image data" | grep -qx 2'
check "T2 remote smoke run (chrome)"            python scripts/smoke_remote.py chrome
check "T3 custom wait conditions"               python -m pytest -q tests/unit/test_waits_unit.py
check "T4 POM login + dashboard tests"          python -m pytest -q tests/test_login.py tests/test_dashboard.py
check "T4 no raw locators in tests"             bash -c '! grep -q "By\." tests/test_login.py tests/test_dashboard.py'
check "T5 interactions + stale-safe refresh"    python -m pytest -q tests/test_interactions.py tests/test_refresh.py
check "T6 data-driven incidents (chrome)"       python -m pytest -q tests/test_incidents.py
check "T6 uploads reached the server"           bash -c "$DC exec -T opsboard ls /tmp/uploads | grep -q valid-critical-db.log"
check "T7 cross-browser JUnit reports green"    python scripts/summarise_junit.py --strict artifacts/junit-chrome.xml artifacts/junit-firefox.xml
check "T7 failure artefacts captured"           bash -c 'ls artifacts/FAILED_chrome_*demo_failure*.png'
check "T8 SLO evaluator unit tests"             python -m pytest -q tests/unit/test_slo_unit.py
check "T8 synthetic journey healthy now"        python scripts/synthetic_monitor.py --jsonl /tmp/validate.jsonl --prom /tmp/validate.prom
check "T8 breaches recorded in history"         bash -c 'jq -s -e "map(select((.breaches|length) > 0)) | length >= 1" artifacts/synthetic.jsonl'
check "T8 Prometheus textfile exported"         grep -q "^opsboard_synthetic_success" artifacts/synthetic.prom

echo "Result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
