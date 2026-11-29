#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
for b in chrome firefox; do
  echo "=== $b ==="
  python -m pytest -q -n 2 --browser "$b" --junitxml="artifacts/junit-$b.xml"
done
python scripts/summarise_junit.py --strict artifacts/junit-chrome.xml artifacts/junit-firefox.xml
