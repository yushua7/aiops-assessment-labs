#!/usr/bin/env python3
"""Scheduled synthetic monitor: runs the journey every INTERVAL_S seconds,
alternating Chrome and Firefox, and serves Prometheus metrics on :9105/metrics."""
import json
import os
import pathlib
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import synthetic_monitor as sm                      # noqa: E402
from framework.anomaly import zscore_anomalies      # noqa: E402
from framework.slo import evaluate_slo              # noqa: E402

INTERVAL = int(os.environ.get("INTERVAL_S", "30"))
BASE_URL = os.environ.get("BASE_URL", "http://opsboard:5000")
PORT = int(os.environ.get("METRICS_PORT", "9105"))
OUT = pathlib.Path(os.environ.get("OUT_DIR", "/tmp/monitor"))
OUT.mkdir(parents=True, exist_ok=True)
BROWSERS = ["chrome", "firefox"]

LOCK = threading.Lock()
LATEST = {}      # browser -> (result, breaches)
HISTORY = {}     # browser -> [metrics_s, ...]
ANOMALY = {}     # browser -> 0/1


def render():
    families = {}
    with LOCK:
        for browser, (res, breaches) in sorted(LATEST.items()):
            for line in sm.to_prometheus(res, breaches).splitlines():
                if line.startswith("#"):
                    fam = families.setdefault(line.split()[2], {"head": [], "samples": []})
                    if line not in fam["head"]:
                        fam["head"].append(line)
                else:
                    families.setdefault(line.split("{")[0], {"head": [], "samples": []})["samples"].append(line)
        fam = families.setdefault("opsboard_synthetic_metrics_anomaly", {"head": [], "samples": []})
        fam["head"] = ["# HELP opsboard_synthetic_metrics_anomaly 1 if the latest metrics_s value is anomalous.",
                       "# TYPE opsboard_synthetic_metrics_anomaly gauge"]
        for browser, flag in sorted(ANOMALY.items()):
            fam["samples"].append(f'opsboard_synthetic_metrics_anomaly{{browser="{browser}"}} {flag}')
    out = []
    for fam in families.values():
        out += fam["head"] + fam["samples"]
    return "\n".join(out) + "\n"


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path != "/metrics":
            self.send_response(404)
            self.end_headers()
            return
        body = render().encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


def loop():
    i = 0
    while True:
        browser = BROWSERS[i % len(BROWSERS)]
        i += 1
        started = time.time()
        res = sm.run_journey(browser, BASE_URL)
        breaches = evaluate_slo(res["steps"], sm.SLO)
        res["breaches"] = breaches
        with open(OUT / "synthetic.jsonl", "a") as fh:
            fh.write(json.dumps(res) + "\n")
        with LOCK:
            LATEST[browser] = (res, breaches)
            hist = HISTORY.setdefault(browser, [])
            if "metrics_s" in res["steps"]:
                hist.append(res["steps"]["metrics_s"])
                ANOMALY[browser] = 1 if (len(hist) > 10 and zscore_anomalies(hist)[-1]) else 0
            else:
                ANOMALY[browser] = 0
        (OUT / "synthetic.prom").write_text(render())
        print(f"{res['ts']} {browser} ok={res['ok']} steps={res['steps']} "
              f"breaches={len(breaches)} anomaly={ANOMALY.get(browser)}", flush=True)
        time.sleep(max(0, INTERVAL - (time.time() - started)))


if __name__ == "__main__":
    threading.Thread(target=loop, daemon=True).start()
    HTTPServer(("0.0.0.0", PORT), Handler).serve_forever()
