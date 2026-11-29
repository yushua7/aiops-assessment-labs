"""Generates steady background traffic against every orders replica."""
import os
import threading
import time
import urllib.request

TARGETS = [t.strip() for t in os.environ.get("TARGETS", "").split(",") if t.strip()]


def worker(base):
    while True:
        try:
            with urllib.request.urlopen(f"{base}/api/orders", timeout=5) as resp:
                resp.read()
        except Exception:
            pass
        time.sleep(0.2)


for target in TARGETS:
    threading.Thread(target=worker, args=(target,), daemon=True).start()
print(f"loadgen started for {TARGETS}", flush=True)
while True:
    time.sleep(60)
