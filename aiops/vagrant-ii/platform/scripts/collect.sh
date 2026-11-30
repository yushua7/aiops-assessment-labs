#!/usr/bin/env bash
# collect.sh [--reset] - fetch (or truncate) JSON access logs from all nodes into ./data
set -euo pipefail
cd "$(dirname "$0")/.."
vagrant ssh-config > .ssh_config 2>/dev/null
mkdir -p data
for n in web1 web2 lb; do
  if [ "$n" = "lb" ]; then log=/var/log/nginx/lb.json; else log=/var/log/nginx/access.json; fi
  if [ "${1:-}" = "--reset" ]; then
    ssh -F .ssh_config "$n" "sudo truncate -s 0 $log" < /dev/null
    rm -f "data/$n.jsonl"
  else
    ssh -F .ssh_config "$n" "sudo cat $log" < /dev/null > "data/$n.jsonl"
    echo "collected $(wc -l < "data/$n.jsonl") lines from $n"
  fi
done
