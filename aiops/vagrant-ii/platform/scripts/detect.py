#!/usr/bin/env python3
"""detect.py - per-node anomaly detection for nginx JSON access logs.

Usage: python3 scripts/detect.py [DATA_DIR]
Each DATA_DIR/<node>.jsonl holds one JSON object per line with at least
"status" (int) and "rt" (request time in seconds).
Exit code: 0 = all healthy, 1 = at least one anomaly, 2 = no data.
"""
import glob
import json
import os
import sys

ERROR_RATE_THRESHOLD = 0.05   # > 5 % of responses with status >= 500 is anomalous
P95_THRESHOLD_MS = 500.0      # 95th percentile latency above 500 ms is anomalous


def load(path):
    records = []
    with open(path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            try:
                records.append(json.loads(line))
            except json.JSONDecodeError:
                continue
    return records


def p95(values):
    if not values:
        return 0.0
    ordered = sorted(values)
    return ordered[int(round(0.95 * (len(ordered) - 1)))]


def analyse(records):
    total = len(records)
    errors = sum(1 for r in records if int(r.get("status", 0)) >= 500)
    error_rate = errors / total if total else 0.0
    latencies_ms = [float(r.get("rt", 0)) * 1000.0 for r in records]
    return {"requests": total, "errors": errors,
            "error_rate": error_rate, "p95_ms": p95(latencies_ms)}


def classify(stats):
    if stats["error_rate"] > ERROR_RATE_THRESHOLD or stats["p95_ms"] > P95_THRESHOLD_MS:
        return "ANOMALY"
    return "OK"


def main():
    data_dir = sys.argv[1] if len(sys.argv) > 1 else "data"
    files = sorted(glob.glob(os.path.join(data_dir, "*.jsonl")))
    if not files:
        print(f"no *.jsonl files in {data_dir}")
        return 2
    anomalies = {}
    for path in files:
        node = os.path.basename(path)[: -len(".jsonl")]
        stats = analyse(load(path))
        status = classify(stats)
        print(f"{node:<5} requests={stats['requests']:<4} errors={stats['errors']:<4} "
              f"error_rate={stats['error_rate']:6.1%} p95_ms={stats['p95_ms']:7.1f} status={status}")
        if status == "ANOMALY":
            anomalies[node] = stats["error_rate"]
    if not anomalies:
        print("SUMMARY: all nodes healthy")
        return 0
    # Correlation: the edge (lb) shows symptoms; prefer a backend as probable source.
    backends = {k: v for k, v in anomalies.items() if k != "lb"}
    suspect = max(backends, key=backends.get) if backends else "lb"
    print(f"SUMMARY: {len(anomalies)} anomalous node(s); probable source: {suspect}")
    return 1


if __name__ == "__main__":
    sys.exit(main())
