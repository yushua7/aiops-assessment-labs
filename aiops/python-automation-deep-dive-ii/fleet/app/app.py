"""NimbusRetail 'orders' demo service with Prometheus metrics and fault injection."""
import os
import random
import time

from flask import Flask, Response, jsonify, request
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Gauge, Histogram, generate_latest

INSTANCE = os.environ.get("INSTANCE_NAME", "orders")
VALID_MODES = {"ok", "slow", "fail", "flaky"}
STATE = {"mode": "ok"}

app = Flask(__name__)

REQUESTS = Counter("http_requests_total", "HTTP requests", ["endpoint", "status"])
LATENCY = Histogram("http_request_duration_seconds", "Request latency in seconds", ["endpoint"])
MODE = Gauge("demo_fault_mode", "1 for the currently active fault mode", ["mode"])


def set_mode(mode):
    STATE["mode"] = mode
    for m in VALID_MODES:
        MODE.labels(mode=m).set(1 if m == mode else 0)


def observe(endpoint, status, started):
    REQUESTS.labels(endpoint=endpoint, status=str(status)).inc()
    LATENCY.labels(endpoint=endpoint).observe(time.perf_counter() - started)


set_mode("ok")


@app.get("/health")
def health():
    started = time.perf_counter()
    mode = STATE["mode"]
    if mode == "slow":
        time.sleep(1.2)
    if mode == "fail" or (mode == "flaky" and random.random() < 0.5):
        observe("/health", 503, started)
        return jsonify(status="unhealthy", instance=INSTANCE, mode=mode), 503
    observe("/health", 200, started)
    return jsonify(status="ok", instance=INSTANCE, mode=mode)


@app.get("/api/orders")
def orders():
    started = time.perf_counter()
    mode = STATE["mode"]
    time.sleep(random.uniform(0.02, 0.08))
    if mode == "slow":
        time.sleep(1.5)
    if mode == "fail" or (mode == "flaky" and random.random() < 0.3):
        observe("/api/orders", 500, started)
        return jsonify(error="internal error", instance=INSTANCE), 500
    observe("/api/orders", 200, started)
    return jsonify(orders=random.randint(1, 50), instance=INSTANCE)


@app.post("/admin/mode")
def admin_mode():
    body = request.get_json(silent=True) or {}
    mode = body.get("mode")
    if mode not in VALID_MODES:
        return jsonify(error=f"mode must be one of {sorted(VALID_MODES)}"), 400
    set_mode(mode)
    return jsonify(instance=INSTANCE, mode=mode)


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), content_type=CONTENT_TYPE_LATEST)


if __name__ == "__main__":
    app.run(host="0.0.0.0", port=8000, threaded=True)
