#!/usr/bin/env bash
# smoke.sh [url] - runs on the HOST; passes when the lb serves >= 2 distinct backends.
set -uo pipefail
URL="${1:-http://127.0.0.1:8080/}"
for attempt in $(seq 1 60); do
  seen=$(for i in 1 2 3 4 5 6; do curl -s --max-time 3 "$URL"; done \
         | grep -o 'node=web[0-9]\+' | sort -u | tr '\n' ' ')
  count=$(echo "$seen" | wc -w)
  if [ "$count" -ge 2 ]; then
    echo "SMOKE PASS: backends seen: ${seen}(attempt ${attempt})"
    exit 0
  fi
  sleep 3
done
echo "SMOKE FAIL: fewer than 2 backends answered via ${URL} (seen: ${seen:-none})"
exit 1
