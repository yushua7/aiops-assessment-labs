#!/usr/bin/env bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
export DEBIAN_FRONTEND=noninteractive
log(){ echo; echo "=== $* ==="; }
retry(){ local n=$1 i; shift; for i in $(seq 1 "$n"); do "$@" && return 0; echo "retry $i/$n: $*"; sleep 5; done; return 1; }
wuntil(){ local t=$1; shift; local end=$((SECONDS+t)); until eval "$*" >/dev/null 2>&1; do [ $SECONDS -ge $end ] && return 1; sleep 3; done; return 0; }

log "Setup"
sudo chmod 666 /var/run/docker.sock
retry 5 sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq ca-certificates curl gnupg jq git python3-venv python3-pip
docker compose version >/dev/null 2>&1 || retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq docker-compose-plugin
docker compose version
docker run --rm hello-world 2>&1 | grep "Hello from Docker"
mkdir -p ~/fleet/app ~/fleet/prometheus ~/aiops-bot/src/aiops_bot ~/aiops-bot/tests

log "Task 1: fleet"
cat <<'EOF' > ~/fleet/app/requirements.txt
flask==3.0.3
prometheus-client==0.20.0
EOF
cat <<'EOF' > ~/fleet/app/app.py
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
EOF
cat <<'EOF' > ~/fleet/app/loadgen.py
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
EOF
cat <<'EOF' > ~/fleet/app/Dockerfile
FROM python:3.11-slim
WORKDIR /app
COPY requirements.txt .
RUN pip install --no-cache-dir -r requirements.txt
COPY app.py loadgen.py ./
ENV PYTHONUNBUFFERED=1
EXPOSE 8000
CMD ["python", "app.py"]
EOF
cd ~/fleet
retry 3 docker build -q --provenance=false --sbom=false -t nimbus/orders:1.0 ./app
docker image ls nimbus/orders
cat <<'EOF' > ~/fleet/prometheus/prometheus.yml
global:
  scrape_interval: 5s
  evaluation_interval: 5s

scrape_configs:
  - job_name: orders
    static_configs:
      - targets: ["orders-1:8000", "orders-2:8000", "orders-3:8000"]
EOF
cat <<'EOF' > ~/fleet/compose.yaml
name: fleet

x-orders: &orders
  image: nimbus/orders:1.0
  pull_policy: never
  init: true
  restart: unless-stopped
  labels:
    aiops.managed: "true"

services:
  orders-1:
    <<: *orders
    container_name: orders-1
    environment:
      INSTANCE_NAME: orders-1
    ports:
      - "127.0.0.1:8001:8000"

  orders-2:
    <<: *orders
    container_name: orders-2
    environment:
      INSTANCE_NAME: orders-2
    ports:
      - "127.0.0.1:8002:8000"

  orders-3:
    <<: *orders
    container_name: orders-3
    environment:
      INSTANCE_NAME: orders-3
    ports:
      - "127.0.0.1:8003:8000"

  loadgen:
    image: nimbus/orders:1.0
    pull_policy: never
    init: true
    container_name: loadgen
    restart: unless-stopped
    command: ["python", "loadgen.py"]
    environment:
      TARGETS: "http://orders-1:8000,http://orders-2:8000,http://orders-3:8000"
    depends_on: [orders-1, orders-2, orders-3]

  prometheus:
    image: prom/prometheus:v2.53.0
    container_name: prometheus
    restart: unless-stopped
    volumes:
      - ./prometheus/prometheus.yml:/etc/prometheus/prometheus.yml:ro
    ports:
      - "127.0.0.1:9090:9090"
EOF
cd ~/fleet
retry 3 docker compose pull prometheus
docker compose up -d
COMPOSE_T0=$SECONDS
docker compose ps --format 'table {{.Name}}\t{{.Status}}'
cat <<'EOF' > ~/fleet/fault.sh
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
EOF
chmod +x ~/fleet/fault.sh
wuntil 60 "curl -s 127.0.0.1:8001/health | grep -q ok"
~/fleet/fault.sh all ok
curl -s 127.0.0.1:8001/health
curl -s 127.0.0.1:8002/metrics | grep -E '^http_requests_total' | head -3
wuntil 90 "curl -s 127.0.0.1:9090/api/v1/targets | jq -e '[.data.activeTargets[] | select(.health==\"up\")] | length == 3'"
curl -s 127.0.0.1:9090/api/v1/targets | jq -c '.data.activeTargets[] | {instance: .labels.instance, health}'

log "Task 2: package, config, logging, CLI"
cd ~/aiops-bot
cat <<'EOF' > requirements.txt
httpx==0.27.0
tenacity==8.5.0
pydantic==2.8.2
PyYAML==6.0.1
typer==0.12.3
click==8.1.7
docker==7.1.0
pandas==2.2.2
numpy==1.26.4
pytest==8.3.2
pytest-asyncio==0.23.8
respx==0.21.1
EOF
python3 -m venv .venv
source .venv/bin/activate
pip install --upgrade pip==24.2 setuptools==72.1.0 wheel==0.44.0
retry 3 pip install -r requirements.txt
cat <<'EOF' > ~/aiops-bot/pyproject.toml
[build-system]
requires = ["setuptools>=68", "wheel"]
build-backend = "setuptools.build_meta"

[project]
name = "aiops-bot"
version = "0.1.0"
description = "NimbusRetail self-healing automation bot"
requires-python = ">=3.10"
dependencies = [
  "httpx>=0.27,<0.28",
  "tenacity>=8.2",
  "pydantic>=2.7,<3",
  "PyYAML>=6",
  "typer>=0.12,<0.13",
  "click>=8.1,<8.2",
  "docker>=7.1",
  "pandas>=2.2,<3",
  "numpy<2",
]

[project.scripts]
aiops-bot = "aiops_bot.cli:app"

[tool.setuptools.packages.find]
where = ["src"]

[tool.pytest.ini_options]
asyncio_mode = "auto"
testpaths = ["tests"]
EOF
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/__init__.py
__version__ = "0.1.0"
EOF
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/logging_setup.py
"""JSON logging to stderr so stdout stays clean for machine-readable results."""
import json
import logging
import sys
from datetime import datetime, timezone


class JsonFormatter(logging.Formatter):
    def format(self, record: logging.LogRecord) -> str:
        payload = {
            "ts": datetime.fromtimestamp(record.created, tz=timezone.utc).isoformat(timespec="milliseconds"),
            "level": record.levelname,
            "logger": record.name,
            "msg": record.getMessage(),
        }
        ctx = getattr(record, "ctx", None)
        if isinstance(ctx, dict):
            payload.update(ctx)
        if record.exc_info:
            payload["exc"] = self.formatException(record.exc_info)
        return json.dumps(payload, default=str)


def setup_logging(level: str = "INFO") -> None:
    handler = logging.StreamHandler(sys.stderr)
    handler.setFormatter(JsonFormatter())
    root = logging.getLogger()
    root.handlers.clear()
    root.addHandler(handler)
    root.setLevel(level)
    for noisy in ("httpx", "httpcore", "urllib3", "docker"):
        logging.getLogger(noisy).setLevel(logging.WARNING)


def kv(**fields) -> dict:
    """Helper: log.info("msg", extra=kv(service="orders-1", attempt=2))"""
    return {"ctx": fields}
EOF
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/config.py
"""Strictly validated configuration for aiops-bot."""
from pathlib import Path
from typing import List, Union

import yaml
from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class StrictModel(BaseModel):
    # Reject unknown keys: a typo such as 'retires' must fail loudly, not be ignored.
    model_config = ConfigDict(extra="forbid")


class HttpConfig(StrictModel):
    timeout_seconds: float = Field(2.0, gt=0, le=30)
    retries: int = Field(3, ge=1, le=10)
    backoff_base: float = Field(0.2, gt=0, le=5)


class ServiceTarget(StrictModel):
    name: str = Field(min_length=1)
    container: str = Field(min_length=1)
    health_url: str

    @field_validator("health_url")
    @classmethod
    def _check_scheme(cls, value: str) -> str:
        if not value.startswith(("http://", "https://")):
            raise ValueError("health_url must start with http:// or https://")
        return value


class AnomalyConfig(StrictModel):
    window: int = Field(12, ge=5)
    z_threshold: float = Field(3.0, gt=0)
    min_latency_seconds: float = Field(0.5, ge=0)
    error_rate_threshold: float = Field(0.2, gt=0, le=1)


class RemediationConfig(StrictModel):
    dry_run: bool = True
    cooldown_seconds: int = Field(300, ge=0)
    max_restarts_per_hour: int = Field(3, ge=1)
    state_file: str = "state/remediation.json"


class AppConfig(StrictModel):
    prometheus_url: str
    http: HttpConfig = Field(default_factory=HttpConfig)
    services: List[ServiceTarget] = Field(min_length=1)
    anomaly: AnomalyConfig = Field(default_factory=AnomalyConfig)
    remediation: RemediationConfig = Field(default_factory=RemediationConfig)

    @model_validator(mode="after")
    def _unique_names(self):
        names = [s.name for s in self.services]
        dupes = sorted({n for n in names if names.count(n) > 1})
        if dupes:
            raise ValueError(f"duplicate service names: {dupes}")
        return self


def load_config(path: Union[str, Path]) -> AppConfig:
    with open(path, encoding="utf-8") as fh:
        data = yaml.safe_load(fh) or {}
    return AppConfig.model_validate(data)
EOF
cat <<'EOF' > ~/aiops-bot/config.yaml
prometheus_url: http://127.0.0.1:9090

http:
  timeout_seconds: 2.0
  retries: 3
  backoff_base: 0.2

services:
  - name: orders-1
    container: orders-1
    health_url: http://127.0.0.1:8001/health
  - name: orders-2
    container: orders-2
    health_url: http://127.0.0.1:8002/health
  - name: orders-3
    container: orders-3
    health_url: http://127.0.0.1:8003/health

anomaly:
  window: 12
  z_threshold: 3.0
  min_latency_seconds: 0.5
  error_rate_threshold: 0.2

remediation:
  dry_run: true
  cooldown_seconds: 300
  max_restarts_per_hour: 3
  state_file: state/remediation.json
EOF
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/cli.py
"""Command-line entry point for aiops-bot."""
import asyncio
import json
import time
from dataclasses import asdict
from pathlib import Path
from typing import Optional

import httpx
import typer
from pydantic import ValidationError

from aiops_bot.config import AppConfig, load_config
from aiops_bot.logging_setup import setup_logging

app = typer.Typer(
    add_completion=False,
    no_args_is_help=True,
    pretty_exceptions_show_locals=False,
    help="NimbusRetail AIOps automation bot.",
)
DEFAULT_CONFIG = Path("config.yaml")


def _load(path: Path) -> AppConfig:
    try:
        return load_config(path)
    except FileNotFoundError:
        typer.echo(f"config file not found: {path}", err=True)
        raise typer.Exit(2)
    except ValidationError as exc:
        for err in exc.errors():
            loc = ".".join(str(p) for p in err["loc"]) or "(root)"
            typer.echo(f"config error at {loc}: {err['msg']}", err=True)
        raise typer.Exit(2)


def _emit(obj, compact: bool = False) -> None:
    typer.echo(json.dumps(obj, indent=None if compact else 2, default=str))


def _prom_fail(exc: Exception) -> None:
    typer.echo(f"Prometheus problem: {type(exc).__name__}: {exc}", err=True)
    raise typer.Exit(2)


@app.callback()
def main(verbose: bool = typer.Option(False, "--verbose", "-v", help="Enable DEBUG logging")):
    setup_logging("DEBUG" if verbose else "INFO")


@app.command("validate-config")
def validate_config(config: Path = typer.Option(DEFAULT_CONFIG, "--config", "-c")):
    """Validate the YAML configuration and print a summary."""
    cfg = _load(config)
    _emit({"valid": True, "services": [s.name for s in cfg.services], "dry_run": cfg.remediation.dry_run})


@app.command()
def health(
    sequential: bool = typer.Option(False, "--sequential", help="Check one service at a time (comparison)"),
    config: Path = typer.Option(DEFAULT_CONFIG, "--config", "-c"),
):
    """Health-check all services. Exit code 1 if any is unhealthy."""
    from aiops_bot.health import check_all

    cfg = _load(config)
    started = time.perf_counter()
    results = asyncio.run(check_all(cfg, sequential=sequential))
    _emit({"elapsed_s": round(time.perf_counter() - started, 2), "results": [asdict(r) for r in results]})
    if not all(r.healthy for r in results):
        raise typer.Exit(1)


@app.command()
def query(
    expr: str = typer.Argument(..., help="PromQL expression"),
    config: Path = typer.Option(DEFAULT_CONFIG, "--config", "-c"),
):
    """Run an ad-hoc instant PromQL query."""
    from aiops_bot.prom import PromClient, PromError

    cfg = _load(config)
    try:
        with PromClient(cfg.prometheus_url) as prom:
            result = prom.instant(expr)
    except (PromError, httpx.HTTPError) as exc:
        _prom_fail(exc)
    _emit(result)


@app.command()
def metrics(
    as_json: bool = typer.Option(False, "--json", help="Emit JSON records instead of a table"),
    config: Path = typer.Option(DEFAULT_CONFIG, "--config", "-c"),
):
    """Show the current golden signals per service."""
    from aiops_bot.prom import PromClient, PromError, snapshot

    cfg = _load(config)
    try:
        with PromClient(cfg.prometheus_url) as prom:
            df = snapshot(prom)
    except (PromError, httpx.HTTPError) as exc:
        _prom_fail(exc)
    if as_json:
        _emit(json.loads(df.reset_index().to_json(orient="records")))
    else:
        typer.echo(df.to_string())


@app.command()
def detect(
    minutes: int = typer.Option(10, help="Look-back window for latency history"),
    config: Path = typer.Option(DEFAULT_CONFIG, "--config", "-c"),
):
    """Detect anomalies from Prometheus data. Exit code 1 if any found."""
    from aiops_bot.anomaly import detect as run_detect
    from aiops_bot.prom import PromClient, PromError, latency_history, snapshot

    cfg = _load(config)
    try:
        with PromClient(cfg.prometheus_url) as prom:
            anomalies = run_detect(latency_history(prom, minutes=minutes), snapshot(prom), cfg.anomaly)
    except (PromError, httpx.HTTPError) as exc:
        _prom_fail(exc)
    _emit([asdict(a) for a in anomalies])
    if anomalies:
        raise typer.Exit(1)


@app.command()
def remediate(
    service: Optional[str] = typer.Option(None, "--service", help="Service name from config"),
    container: Optional[str] = typer.Option(None, "--container", help="Raw container name"),
    reason: str = typer.Option("manual request", "--reason"),
    execute: bool = typer.Option(False, "--execute", help="Really restart (overrides dry_run)"),
    config: Path = typer.Option(DEFAULT_CONFIG, "--config", "-c"),
):
    """Restart a container, subject to guardrails."""
    from aiops_bot.remediate import Remediator

    cfg = _load(config)
    if bool(service) == bool(container):
        typer.echo("specify exactly one of --service or --container", err=True)
        raise typer.Exit(2)
    if service:
        match = [s for s in cfg.services if s.name == service]
        if not match:
            typer.echo(f"unknown service: {service}", err=True)
            raise typer.Exit(2)
        container = match[0].container
    result = Remediator(cfg.remediation).remediate(container, reason, dry_run=False if execute else None)
    _emit(result)
    if result["action"] in ("refused", "skipped"):
        raise typer.Exit(1)


@app.command()
def run(
    execute: bool = typer.Option(False, "--execute", help="Allow real restarts"),
    report_dir: Path = typer.Option(Path("reports"), "--report-dir"),
    config: Path = typer.Option(DEFAULT_CONFIG, "--config", "-c"),
):
    """One full observe -> detect -> remediate -> verify cycle."""
    from aiops_bot.pipeline import run_once

    cfg = _load(config)
    _emit(run_once(cfg, execute=execute, report_dir=report_dir), compact=True)
EOF
pip install -e . 2>&1 | tail -1
which aiops-bot
aiops-bot --help | head -8
aiops-bot validate-config
sed 's#http://127.0.0.1:8002/health#127.0.0.1:8002/health#' config.yaml > /tmp/bad-url.yaml
sed 's/name: orders-3/name: orders-1/' config.yaml > /tmp/bad-dup.yaml
sed 's/retries: 3/retries: 25/' config.yaml > /tmp/bad-retries.yaml
sed 's/retries: 3/retires: 3/' config.yaml > /tmp/bad-typo.yaml
for f in /tmp/bad-*.yaml; do echo "== $f"; aiops-bot validate-config -c "$f"; echo "exit=$?"; done

log "Task 3: health checks"
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/health.py
"""Concurrent, retrying HTTP health checks."""
import asyncio
import logging
import time
from dataclasses import dataclass
from typing import List, Optional

import httpx
from tenacity import AsyncRetrying, retry_if_exception, stop_after_attempt, wait_exponential

from aiops_bot.config import AppConfig, HttpConfig, ServiceTarget
from aiops_bot.logging_setup import kv

log = logging.getLogger("aiops_bot.health")


class TransientHTTPError(Exception):
    """Raised for HTTP 5xx answers so the retry policy can see them."""


@dataclass
class HealthResult:
    name: str
    healthy: bool
    status_code: Optional[int]
    latency_ms: float
    attempts: int
    error: Optional[str] = None


def is_retryable(exc: BaseException) -> bool:
    """Retry transport errors and 5xx answers; never programming errors or 4xx."""
    return isinstance(exc, (httpx.TransportError, TransientHTTPError))


async def check_one(client: httpx.AsyncClient, svc: ServiceTarget, http_cfg: HttpConfig) -> HealthResult:
    attempts = 0
    last_status: Optional[int] = None
    started = time.perf_counter()

    def _before_sleep(retry_state) -> None:
        exc = retry_state.outcome.exception() if retry_state.outcome else None
        log.warning(
            "health attempt failed, retrying",
            extra=kv(service=svc.name, attempt=retry_state.attempt_number,
                     error=f"{type(exc).__name__}: {exc}",
                     sleep_s=round(retry_state.next_action.sleep, 3)),
        )

    try:
        async for attempt in AsyncRetrying(
            stop=stop_after_attempt(http_cfg.retries),
            wait=wait_exponential(multiplier=http_cfg.backoff_base, min=http_cfg.backoff_base, max=2),
            retry=retry_if_exception(is_retryable),
            before_sleep=_before_sleep,
            reraise=True,
        ):
            with attempt:
                attempts = attempt.retry_state.attempt_number
                last_status = None
                resp = await client.get(svc.health_url, timeout=http_cfg.timeout_seconds)
                last_status = resp.status_code
                if resp.status_code >= 500:
                    raise TransientHTTPError(f"HTTP {resp.status_code}")
    except Exception as exc:  # final failure after retries (or a non-retryable error)
        elapsed = round((time.perf_counter() - started) * 1000, 1)
        log.error("service unhealthy", extra=kv(service=svc.name, attempts=attempts, error=f"{type(exc).__name__}: {exc}"))
        return HealthResult(svc.name, False, last_status, elapsed, attempts, f"{type(exc).__name__}: {exc}")

    elapsed = round((time.perf_counter() - started) * 1000, 1)
    healthy = last_status == 200
    log.debug("health check complete", extra=kv(service=svc.name, status=last_status, attempts=attempts))
    return HealthResult(svc.name, healthy, last_status, elapsed, attempts, None if healthy else f"HTTP {last_status}")


async def check_services(services: List[ServiceTarget], http_cfg: HttpConfig, sequential: bool = False) -> List[HealthResult]:
    async with httpx.AsyncClient(limits=httpx.Limits(max_connections=20)) as client:
        if sequential:
            return [await check_one(client, s, http_cfg) for s in services]
        return list(await asyncio.gather(*(check_one(client, s, http_cfg) for s in services)))


async def check_all(cfg: AppConfig, sequential: bool = False) -> List[HealthResult]:
    return await check_services(cfg.services, cfg.http, sequential=sequential)
EOF
aiops-bot health | jq -c '{elapsed_s, n: (.results|length)}'; echo "exit=${PIPESTATUS[0]}"
~/fleet/fault.sh orders-1 slow; ~/fleet/fault.sh orders-2 slow
aiops-bot health --sequential | jq '.elapsed_s'
aiops-bot health | jq '.elapsed_s'
~/fleet/fault.sh all ok
~/fleet/fault.sh orders-2 flaky
rm -f /tmp/health-log.jsonl
for i in 1 2 3; do
  aiops-bot health 2>>/tmp/health-log.jsonl | jq -c '.results[] | select(.name=="orders-2") | {healthy, attempts, error}'
done
jq -c 'select(.msg=="health attempt failed, retrying") | {service, attempt, error, sleep_s}' /tmp/health-log.jsonl
~/fleet/fault.sh orders-2 ok
sed 's/timeout_seconds: 2.0/timeout_seconds: 0.5/' config.yaml > /tmp/tight.yaml
~/fleet/fault.sh orders-1 slow
aiops-bot health -c /tmp/tight.yaml 2>/dev/null | jq -c '.elapsed_s, (.results[] | select(.name=="orders-1") | {healthy, attempts, error})'
~/fleet/fault.sh orders-1 ok
aiops-bot health >/dev/null; echo "healthy-fleet exit=$?"
python -c "import httpx; from aiops_bot.health import is_retryable, TransientHTTPError as T; print(is_retryable(httpx.ConnectError('x')), is_retryable(T('503')), is_retryable(ValueError()))"

log "Task 4: Prometheus client"
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/prom.py
"""Thin Prometheus HTTP API client plus pandas helpers."""
import time
from typing import Dict

import httpx
import pandas as pd

UP_Q = 'up{job="orders"}'

RPS_Q = 'sum by (instance) (rate(http_requests_total{job="orders",endpoint="/api/orders"}[1m]))'

# Ratio of 5xx responses. The "or ... * 0" branch yields 0 for replicas that have no 5xx series yet.
ERROR_RATE_Q = (
    '(sum by (instance) (rate(http_requests_total{job="orders",endpoint="/api/orders",status=~"5.."}[1m]))'
    ' or sum by (instance) (rate(http_requests_total{job="orders",endpoint="/api/orders"}[1m])) * 0)'
    ' / sum by (instance) (rate(http_requests_total{job="orders",endpoint="/api/orders"}[1m]))'
)

P95_Q = ('histogram_quantile(0.95, sum by (instance, le) '
         '(rate(http_request_duration_seconds_bucket{job="orders",endpoint="/api/orders"}[1m])))')

AVG_LATENCY_Q = (
    'sum by (instance) (rate(http_request_duration_seconds_sum{job="orders",endpoint="/api/orders"}[30s]))'
    ' / sum by (instance) (rate(http_request_duration_seconds_count{job="orders",endpoint="/api/orders"}[30s]))'
)


class PromError(Exception):
    """Prometheus answered, but with an error envelope."""


def instance_to_service(instance: str) -> str:
    return instance.split(":")[0]


class PromClient:
    def __init__(self, base_url: str, timeout: float = 5.0):
        self._client = httpx.Client(base_url=base_url, timeout=timeout)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        self.close()

    def close(self) -> None:
        self._client.close()

    def _get(self, path: str, params: dict) -> dict:
        resp = self._client.get(path, params=params)
        try:
            body = resp.json()
        except ValueError:
            resp.raise_for_status()
            raise PromError(f"non-JSON response from Prometheus (HTTP {resp.status_code})")
        if body.get("status") != "success":
            raise PromError(f"{body.get('errorType', 'error')}: {body.get('error', 'unknown error')}")
        return body["data"]

    def instant(self, query: str) -> Dict[str, float]:
        data = self._get("/api/v1/query", {"query": query})
        return {s["metric"].get("instance", "unknown"): float(s["value"][1]) for s in data["result"]}

    def range_query(self, query: str, minutes: int = 10, step: str = "15s") -> pd.DataFrame:
        end = time.time()
        data = self._get("/api/v1/query_range",
                         {"query": query, "start": end - minutes * 60, "end": end, "step": step})
        columns = []
        for series in data["result"]:
            name = series["metric"].get("instance", "unknown")
            points = {pd.to_datetime(float(t), unit="s", utc=True): float(v) for t, v in series["values"]}
            columns.append(pd.Series(points, name=name))
        if not columns:
            return pd.DataFrame()
        return pd.concat(columns, axis=1).sort_index()


def snapshot(prom: PromClient) -> pd.DataFrame:
    """One row per service with the current golden signals."""
    queries = {"up": UP_Q, "rps": RPS_Q, "error_rate": ERROR_RATE_Q, "p95_s": P95_Q}
    data = {col: {instance_to_service(k): v for k, v in prom.instant(q).items()} for col, q in queries.items()}
    df = pd.DataFrame(data)
    df.index.name = "service"
    return df.sort_index().round(4)


def latency_history(prom: PromClient, minutes: int = 10, step: str = "15s") -> pd.DataFrame:
    """Average /api/orders latency per service as a time-indexed DataFrame."""
    df = prom.range_query(AVG_LATENCY_Q, minutes=minutes, step=step)
    return df.rename(columns=instance_to_service)
EOF
aiops-bot query 'rate(http_requests_total[1m]'; echo "exit=$?"
aiops-bot query 'up{job="orders"}'
aiops-bot metrics
python - <<'EOF'
from aiops_bot.prom import PromClient, latency_history
with PromClient("http://127.0.0.1:9090") as prom:
    df = latency_history(prom, minutes=5)
print(df.shape)
print(df.tail(4).round(4).to_string())
print(df.agg(["mean", "std", "max"]).T.round(4).to_string())
EOF
aiops-bot metrics --json | jq -c '.[] | {service, up, p95_ok: (.p95_s != null and .p95_s < 0.5)}'

log "Task 5: anomaly detection"
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/anomaly.py
"""Robust statistical + rule-based anomaly detection."""
import logging
from dataclasses import dataclass
from typing import List

import numpy as np
import pandas as pd

from aiops_bot.config import AnomalyConfig
from aiops_bot.logging_setup import kv

log = logging.getLogger("aiops_bot.anomaly")


@dataclass
class Anomaly:
    service: str
    kind: str          # "down" | "error_rate" | "latency"
    value: float
    threshold: float
    detail: str


def rolling_zscore(series: pd.Series, window: int, min_std: float = 1e-3) -> pd.Series:
    """Robust z-score of each point against the `window` points BEFORE it (median / MAD)."""
    past = series.shift(1)
    roll = past.rolling(window, min_periods=window)
    median = roll.median()
    mad = roll.apply(lambda w: np.median(np.abs(w - np.median(w))), raw=True)
    scale = (1.4826 * mad).clip(lower=min_std)
    return ((series - median) / scale).fillna(0.0)


def detect(hist: pd.DataFrame, snap: pd.DataFrame, cfg: AnomalyConfig) -> List[Anomaly]:
    found: List[Anomaly] = []

    for service, row in snap.iterrows():
        up = row.get("up", np.nan)
        if pd.notna(up) and up == 0:
            found.append(Anomaly(service, "down", 0.0, 1.0, "Prometheus scrape failing (up == 0)"))
            continue
        err = row.get("error_rate", np.nan)
        if pd.notna(err) and err >= cfg.error_rate_threshold:
            found.append(Anomaly(service, "error_rate", round(float(err), 3), cfg.error_rate_threshold,
                                 f"5xx ratio {err:.2f} >= {cfg.error_rate_threshold} over 1m"))

    for service in hist.columns:
        series = hist[service].dropna()
        if len(series) <= cfg.window:
            log.debug("not enough history", extra=kv(service=service, points=len(series)))
            continue
        z = rolling_zscore(series, cfg.window)
        last_val, last_z = float(series.iloc[-1]), float(z.iloc[-1])
        if last_z >= cfg.z_threshold and last_val >= cfg.min_latency_seconds:
            found.append(Anomaly(service, "latency", round(last_val, 3), cfg.z_threshold,
                                 f"avg latency {last_val:.3f}s, robust z={last_z:.1f} vs "
                                 f"{cfg.window}-point baseline (floor {cfg.min_latency_seconds}s)"))

    for a in found:
        log.warning("anomaly detected", extra=kv(service=a.service, kind=a.kind, value=a.value))
    return found
EOF
# a robust baseline needs more than 12 history points (3+ minutes of data)
while [ $((SECONDS-COMPOSE_T0)) -lt 240 ]; do sleep 5; done
aiops-bot detect; echo "exit=$?"
~/fleet/fault.sh orders-2 slow
sleep 45
aiops-bot detect; echo "exit=$?"
python - <<'EOF'
from aiops_bot.prom import PromClient, latency_history
from aiops_bot.anomaly import rolling_zscore
with PromClient("http://127.0.0.1:9090") as prom:
    df = latency_history(prom, minutes=10)
s = df["orders-2"].dropna()
out = s.to_frame("latency_s")
out["robust_z"] = rolling_zscore(s, window=12)
print(out.tail(6).round(3).to_string())
EOF
~/fleet/fault.sh orders-3 fail
sleep 30
aiops-bot detect | jq -c '.[] | {service, kind, value}'
~/fleet/fault.sh all ok
python - <<'EOF'
import pandas as pd
from aiops_bot.anomaly import rolling_zscore
s = pd.Series([0.05] * 10 + [0.06])
z = rolling_zscore(s, window=8)
print(round(float(z.iloc[-1]), 3), float(z.iloc[0]))
EOF

log "Task 6: guard-railed remediation"
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/remediate.py
"""Guard-railed container remediation using the Docker SDK."""
import json
import logging
import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

import docker
from docker.errors import NotFound

from aiops_bot.config import RemediationConfig
from aiops_bot.logging_setup import kv

log = logging.getLogger("aiops_bot.remediate")
MANAGED_LABEL = "aiops.managed"
HOUR = 3600


class Remediator:
    def __init__(self, cfg: RemediationConfig, client=None, clock: Callable[[], float] = time.time):
        self.cfg = cfg
        self._client = client
        self.clock = clock
        self.state_path = Path(cfg.state_file)

    @property
    def client(self):
        if self._client is None:          # connect lazily: no Docker needed unless we act
            self._client = docker.from_env()
        return self._client

    def _load_state(self) -> Dict:
        if not self.state_path.exists():
            return {"restarts": {}}
        return json.loads(self.state_path.read_text())

    def _save_state(self, state: Dict) -> None:
        self.state_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.state_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(state, indent=2))
        os.replace(tmp, self.state_path)  # atomic on POSIX: never a half-written state file

    def check_guardrails(self, history: List[float], now: float) -> Tuple[bool, str, List[float]]:
        """Return (allowed, reason, recent_history)."""
        recent = [t for t in history if now - t < HOUR]
        if recent and now - max(recent) < self.cfg.cooldown_seconds:
            remaining = int(self.cfg.cooldown_seconds - (now - max(recent)))
            return False, f"cooldown active ({remaining}s remaining)", recent
        if len(recent) >= self.cfg.max_restarts_per_hour:
            return False, (f"restart budget exhausted ({len(recent)}/"
                           f"{self.cfg.max_restarts_per_hour} in last hour)"), recent
        return True, "ok", recent

    def remediate(self, container_name: str, reason: str, dry_run: Optional[bool] = None) -> Dict:
        dry_run = self.cfg.dry_run if dry_run is None else dry_run
        now = self.clock()
        result = {
            "container": container_name,
            "reason": reason,
            "dry_run": dry_run,
            "decided_at": datetime.fromtimestamp(now, tz=timezone.utc).isoformat(timespec="seconds"),
        }
        try:
            container = self.client.containers.get(container_name)
        except NotFound:
            return self._finish(result, "skipped", "container not found")

        if container.labels.get(MANAGED_LABEL) != "true":
            return self._finish(result, "refused", f"container lacks label {MANAGED_LABEL}=true")

        state = self._load_state()
        allowed, why, recent = self.check_guardrails(state["restarts"].get(container_name, []), now)
        if not allowed:
            return self._finish(result, "suppressed", why)

        if dry_run:
            return self._finish(result, "dry-run", "would restart container (dry-run)")

        container.restart(timeout=5)
        container.reload()
        recent.append(now)
        state["restarts"][container_name] = recent
        self._save_state(state)
        return self._finish(result, "restarted", f"container status after restart: {container.status}")

    def _finish(self, result: Dict, action: str, detail: str) -> Dict:
        result.update(action=action, detail=detail)
        level = logging.WARNING if action in ("refused", "skipped", "suppressed") else logging.INFO
        log.log(level, "remediation action", extra=kv(**result))
        return result
EOF
cd ~/aiops-bot
rm -rf state
~/fleet/fault.sh orders-2 fail
aiops-bot health 2>/dev/null | jq -c '.results[] | {name, healthy}'
aiops-bot remediate --service orders-2 --reason "health 503" 2>/dev/null
docker inspect -f '{{.State.StartedAt}}' orders-2
aiops-bot remediate --service orders-2 --reason "health 503" --execute 2>/dev/null | jq -c '{action, detail}'
docker inspect -f '{{.State.StartedAt}}' orders-2
wuntil 30 "curl -s 127.0.0.1:8002/health | grep -q ok"
curl -s 127.0.0.1:8002/health
cat state/remediation.json
aiops-bot remediate --service orders-2 --execute 2>/dev/null | jq -c '{action, detail}'
aiops-bot remediate --container loadgen --execute 2>/dev/null | jq -c '{action, detail}'; echo "exit=${PIPESTATUS[0]}"
aiops-bot remediate --container does-not-exist --execute 2>/dev/null | jq -c '{action, detail}'
jq -e '.restarts["orders-2"] | length >= 1' state/remediation.json
docker ps --filter name=orders-2 --format '{{.Names}} {{.Status}}'

log "Task 7: tests"
cat <<'EOF' > ~/aiops-bot/tests/test_config.py
import copy

import pytest
import yaml
from pydantic import ValidationError

from aiops_bot.config import AppConfig, load_config

BASE = {
    "prometheus_url": "http://127.0.0.1:9090",
    "http": {"timeout_seconds": 2.0, "retries": 3, "backoff_base": 0.2},
    "services": [
        {"name": "a", "container": "a", "health_url": "http://127.0.0.1:8001/health"},
        {"name": "b", "container": "b", "health_url": "http://127.0.0.1:8002/health"},
    ],
}


def variant(mutate):
    data = copy.deepcopy(BASE)
    mutate(data)
    return data


def test_valid_config_loads_with_defaults(tmp_path):
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump(BASE))
    cfg = load_config(path)
    assert cfg.http.retries == 3
    assert cfg.remediation.dry_run is True
    assert [s.name for s in cfg.services] == ["a", "b"]


@pytest.mark.parametrize("retries", [0, 11])
def test_retries_must_be_between_1_and_10(retries):
    with pytest.raises(ValidationError):
        AppConfig.model_validate(variant(lambda d: d["http"].update(retries=retries)))


def test_health_url_requires_scheme():
    data = variant(lambda d: d["services"][1].update(health_url="127.0.0.1:8002/health"))
    with pytest.raises(ValidationError, match="must start with http"):
        AppConfig.model_validate(data)


def test_duplicate_service_names_rejected():
    with pytest.raises(ValidationError, match="duplicate service names"):
        AppConfig.model_validate(variant(lambda d: d["services"][1].update(name="a")))


def test_unknown_keys_rejected():
    with pytest.raises(ValidationError, match="Extra inputs"):
        AppConfig.model_validate(variant(lambda d: d["http"].update(retires=3)))
EOF
cat <<'EOF' > ~/aiops-bot/tests/test_health.py
import httpx
import respx

from aiops_bot.config import HttpConfig, ServiceTarget
from aiops_bot.health import TransientHTTPError, check_one, is_retryable

URL = "http://svc.test/health"
SVC = ServiceTarget(name="svc", container="svc", health_url=URL)
HTTP = HttpConfig(timeout_seconds=1, retries=3, backoff_base=0.01)


def test_retry_classification():
    assert is_retryable(httpx.ConnectError("refused"))
    assert is_retryable(httpx.ReadTimeout("slow"))
    assert is_retryable(TransientHTTPError("HTTP 503"))
    assert not is_retryable(ValueError("bug"))


async def test_healthy_on_first_attempt():
    with respx.mock() as mock:
        route = mock.get(URL).mock(return_value=httpx.Response(200, json={"status": "ok"}))
        async with httpx.AsyncClient() as client:
            result = await check_one(client, SVC, HTTP)
    assert result.healthy and result.attempts == 1 and route.call_count == 1


async def test_transient_503_is_retried_until_success():
    with respx.mock() as mock:
        route = mock.get(URL).mock(side_effect=[httpx.Response(503), httpx.Response(503), httpx.Response(200)])
        async with httpx.AsyncClient() as client:
            result = await check_one(client, SVC, HTTP)
    assert result.healthy
    assert result.attempts == 3 and route.call_count == 3


async def test_404_is_not_retried():
    with respx.mock() as mock:
        route = mock.get(URL).mock(return_value=httpx.Response(404))
        async with httpx.AsyncClient() as client:
            result = await check_one(client, SVC, HTTP)
    assert not result.healthy
    assert result.status_code == 404 and route.call_count == 1


async def test_connection_refused_exhausts_retries():
    with respx.mock() as mock:
        route = mock.get(URL).mock(side_effect=httpx.ConnectError("refused"))
        async with httpx.AsyncClient() as client:
            result = await check_one(client, SVC, HTTP)
    assert not result.healthy
    assert result.attempts == 3 and route.call_count == 3
    assert "ConnectError" in result.error and result.status_code is None
EOF
cat <<'EOF' > ~/aiops-bot/tests/test_anomaly.py
import numpy as np
import pandas as pd
import pytest

from aiops_bot.anomaly import detect, rolling_zscore
from aiops_bot.config import AnomalyConfig

CFG = AnomalyConfig(window=12, z_threshold=3.0, min_latency_seconds=0.5, error_rate_threshold=0.2)


def series_with_last(last, n=24, seed=42):
    rng = np.random.default_rng(seed)
    values = list(0.05 + rng.normal(0, 0.003, n)) + [last]
    index = pd.date_range("2024-01-01", periods=n + 1, freq="15s", tz="UTC")
    return pd.Series(values, index=index)


def snap(rows):
    return pd.DataFrame(rows).set_index("service")


def test_zscore_flags_spike_and_has_warmup():
    z = rolling_zscore(series_with_last(1.5), window=12)
    assert z.iloc[-1] > 50
    assert z.iloc[-1] == z.max()
    assert (z.iloc[:12] == 0).all()


def test_zscore_survives_zero_variance():
    z = rolling_zscore(pd.Series([0.05] * 10 + [0.06]), window=8)
    assert z.iloc[-1] == pytest.approx(10.0)


def test_detect_latency_only_for_real_spike():
    hist = pd.DataFrame({"orders-1": series_with_last(0.06), "orders-2": series_with_last(1.5)})
    s = snap([{"service": "orders-1", "up": 1.0, "error_rate": 0.0},
              {"service": "orders-2", "up": 1.0, "error_rate": 0.0}])
    found = detect(hist, s, CFG)
    assert [(a.service, a.kind) for a in found] == [("orders-2", "latency")]


def test_floor_suppresses_small_absolute_change():
    series = series_with_last(0.3)
    assert rolling_zscore(series, 12).iloc[-1] > CFG.z_threshold  # statistically odd...
    found = detect(pd.DataFrame({"orders-2": series}),
                   snap([{"service": "orders-2", "up": 1.0, "error_rate": 0.0}]), CFG)
    assert found == []                                             # ...but operationally fine


def test_down_and_error_rate_rules():
    s = snap([{"service": "orders-1", "up": 0.0, "error_rate": float("nan")},
              {"service": "orders-2", "up": 1.0, "error_rate": 0.0},
              {"service": "orders-3", "up": 1.0, "error_rate": 0.9}])
    found = detect(pd.DataFrame(), s, CFG)
    assert {(a.service, a.kind) for a in found} == {("orders-1", "down"), ("orders-3", "error_rate")}
EOF
cat <<'EOF' > ~/aiops-bot/tests/test_remediate.py
import json

import pytest
from docker.errors import NotFound

from aiops_bot.config import RemediationConfig
from aiops_bot.remediate import Remediator


class FakeContainer:
    def __init__(self, name, managed=True):
        self.name = name
        self.labels = {"aiops.managed": "true"} if managed else {}
        self.status = "running"
        self.restarts = 0

    def restart(self, timeout=10):
        self.restarts += 1

    def reload(self):
        pass


class FakeContainers:
    def __init__(self, items):
        self.items = {c.name: c for c in items}

    def get(self, name):
        if name not in self.items:
            raise NotFound(f"No such container: {name}")
        return self.items[name]


class FakeDocker:
    def __init__(self, *items):
        self.containers = FakeContainers(items)


class Clock:
    def __init__(self, t=1_000_000.0):
        self.t = t

    def __call__(self):
        return self.t


@pytest.fixture
def clock():
    return Clock()


@pytest.fixture
def web():
    return FakeContainer("web")


def make(tmp_path, clock, *containers, **overrides):
    settings = {"dry_run": False, "cooldown_seconds": 300, "max_restarts_per_hour": 3,
                "state_file": str(tmp_path / "state.json")}
    settings.update(overrides)
    return Remediator(RemediationConfig(**settings), client=FakeDocker(*containers), clock=clock)


def test_dry_run_never_restarts(tmp_path, clock, web):
    result = make(tmp_path, clock, web, dry_run=True).remediate("web", "test")
    assert result["action"] == "dry-run"
    assert web.restarts == 0
    assert not (tmp_path / "state.json").exists()


def test_restart_is_recorded(tmp_path, clock, web):
    result = make(tmp_path, clock, web).remediate("web", "test")
    assert result["action"] == "restarted" and web.restarts == 1
    state = json.loads((tmp_path / "state.json").read_text())
    assert state["restarts"]["web"] == [clock.t]


def test_cooldown_blocks_then_expires(tmp_path, clock, web):
    r = make(tmp_path, clock, web)
    r.remediate("web", "first")
    clock.t += 60
    second = r.remediate("web", "second")
    assert second["action"] == "suppressed" and "cooldown" in second["detail"]
    clock.t += 300
    assert r.remediate("web", "third")["action"] == "restarted"
    assert web.restarts == 2


def test_hourly_budget(tmp_path, clock, web):
    r = make(tmp_path, clock, web, cooldown_seconds=0, max_restarts_per_hour=3)
    for _ in range(3):
        assert r.remediate("web", "x")["action"] == "restarted"
        clock.t += 10
    blocked = r.remediate("web", "x")
    assert blocked["action"] == "suppressed" and "budget" in blocked["detail"]
    clock.t += 3600
    assert r.remediate("web", "x")["action"] == "restarted"


def test_unmanaged_container_refused(tmp_path, clock):
    lb = FakeContainer("loadgen", managed=False)
    assert make(tmp_path, clock, lb).remediate("loadgen", "x")["action"] == "refused"
    assert lb.restarts == 0


def test_missing_container_skipped(tmp_path, clock):
    assert make(tmp_path, clock).remediate("ghost", "x")["action"] == "skipped"
EOF
cat <<'EOF' > ~/aiops-bot/tests/test_cli.py
from pathlib import Path

from typer.testing import CliRunner

from aiops_bot.cli import app

runner = CliRunner()
PROJECT_CONFIG = Path(__file__).resolve().parents[1] / "config.yaml"


def test_validate_config_ok():
    result = runner.invoke(app, ["validate-config", "-c", str(PROJECT_CONFIG)])
    assert result.exit_code == 0
    assert '"valid": true' in result.output


def test_validate_config_rejects_bad_url(tmp_path):
    bad = tmp_path / "bad.yaml"
    bad.write_text(PROJECT_CONFIG.read_text().replace("http://127.0.0.1:8002/health", "127.0.0.1:8002/health"))
    result = runner.invoke(app, ["validate-config", "-c", str(bad)])
    assert result.exit_code == 2
    assert "services.1.health_url" in result.output
EOF
cd ~/aiops-bot
python -m pytest -q 2>&1 | tail -5
cp src/aiops_bot/health.py /tmp/health.bak
sed -i 's/return isinstance(exc, (httpx.TransportError, TransientHTTPError))/return isinstance(exc, TransientHTTPError)/' src/aiops_bot/health.py
python -m pytest -q tests/test_health.py 2>&1 | tail -3
cp /tmp/health.bak src/aiops_bot/health.py
python -m pytest -q 2>&1 | tail -1

log "Task 8: pipeline and systemd"
cat <<'EOF' > ~/aiops-bot/src/aiops_bot/pipeline.py
"""One full observe -> detect -> decide -> act -> verify -> report cycle."""
import asyncio
import json
import logging
import time
from dataclasses import asdict
from datetime import datetime, timezone
from pathlib import Path
from typing import Dict, List

import httpx
from docker.errors import DockerException

from aiops_bot.anomaly import detect
from aiops_bot.config import AppConfig
from aiops_bot.health import check_all, check_services
from aiops_bot.logging_setup import kv
from aiops_bot.prom import PromClient, PromError, latency_history, snapshot
from aiops_bot.remediate import Remediator

log = logging.getLogger("aiops_bot.pipeline")
VERIFY_DELAY_S = 3


def run_once(cfg: AppConfig, execute: bool, report_dir: Path) -> dict:
    run_id = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    t0 = time.perf_counter()
    log.info("run started", extra=kv(run_id=run_id, execute=execute))

    # 1. Observe: active health checks (always available)
    health = asyncio.run(check_all(cfg))
    findings: Dict[str, List[dict]] = {}
    for r in health:
        if not r.healthy:
            findings.setdefault(r.name, []).append({"source": "health", "detail": r.error or "unhealthy"})

    # 2. Detect: metrics-based anomalies (degrade gracefully if Prometheus is unavailable)
    anomalies = []
    try:
        with PromClient(cfg.prometheus_url) as prom:
            anomalies = detect(latency_history(prom, minutes=10), snapshot(prom), cfg.anomaly)
    except (httpx.HTTPError, PromError) as exc:
        log.error("prometheus unavailable - continuing with health data only",
                  extra=kv(run_id=run_id, error=f"{type(exc).__name__}: {exc}"))
    for a in anomalies:
        findings.setdefault(a.service, []).append(
            {"source": "metrics", "kind": a.kind, "value": a.value, "detail": a.detail})

    # 3. Decide + act: one remediation per affected service (findings are de-duplicated per service)
    services = {s.name: s for s in cfg.services}
    remediator = Remediator(cfg.remediation)
    actions = []
    for name in sorted(findings):
        svc = services.get(name)
        if svc is None:
            log.warning("finding for unknown service ignored", extra=kv(service=name))
            continue
        reason = "; ".join(f["detail"] for f in findings[name])
        try:
            action = remediator.remediate(svc.container, reason, dry_run=False if execute else None)
        except DockerException as exc:
            log.error("docker unavailable", extra=kv(container=svc.container, error=str(exc)))
            action = {"container": svc.container, "action": "error", "detail": str(exc)}
        # 4. Verify: never assume a restart fixed the problem
        if action.get("action") == "restarted":
            time.sleep(VERIFY_DELAY_S)
            post = asyncio.run(check_services([svc], cfg.http))[0]
            action["verified_healthy"] = post.healthy
        actions.append(action)

    # 5. Report
    report = {
        "run_id": run_id,
        "execute": execute,
        "health": [asdict(r) for r in health],
        "anomalies": [asdict(a) for a in anomalies],
        "findings": findings,
        "actions": actions,
    }
    report_dir.mkdir(parents=True, exist_ok=True)
    path = report_dir / f"run-{run_id}.json"
    path.write_text(json.dumps(report, indent=2, default=str))

    summary = {
        "run_id": run_id,
        "duration_s": round(time.perf_counter() - t0, 2),
        "unhealthy": sorted(r.name for r in health if not r.healthy),
        "anomalies": len(anomalies),
        "actions": [{"container": a.get("container"), "action": a.get("action"),
                     "verified_healthy": a.get("verified_healthy")} for a in actions],
        "report": str(path),
    }
    log.info("run finished", extra=kv(run_id=run_id, actions=len(actions), duration_s=summary["duration_s"]))
    return summary
EOF
cd ~/aiops-bot
sleep 60
~/fleet/fault.sh orders-3 fail
sleep 30
aiops-bot run 2>/dev/null | jq .
aiops-bot run --execute 2>/dev/null | jq -c '.actions'
curl -s 127.0.0.1:8003/health
jq '.findings' "$(ls -t reports/run-*.json | head -1)"
docker stop prometheus
aiops-bot run 2>&1 >/dev/null | jq -c 'select(.level=="ERROR") | {msg, error}'
docker start prometheus
wuntil 60 "curl -s 127.0.0.1:9090/-/ready | grep -qi ready"
ME=$(id -un); GRP=$(id -gn)
sudo tee /etc/systemd/system/aiops-bot.service > /dev/null <<EOF
[Unit]
Description=NimbusRetail AIOps bot - one detection/remediation cycle
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=$ME
Group=$GRP
WorkingDirectory=$HOME/aiops-bot
ExecStart=$HOME/aiops-bot/.venv/bin/aiops-bot run --execute
TimeoutStartSec=120
NoNewPrivileges=true
SyslogIdentifier=aiops-bot
EOF
sudo tee /etc/systemd/system/aiops-bot.timer > /dev/null <<EOF
[Unit]
Description=Run the AIOps bot every 2 minutes

[Timer]
OnActiveSec=15s
OnUnitActiveSec=2min
AccuracySec=5s
Unit=aiops-bot.service

[Install]
WantedBy=timers.target
EOF
sudo systemctl daemon-reload
sudo systemctl enable --now aiops-bot.timer
systemctl list-timers aiops-bot.timer --no-pager
docker stop orders-1
docker ps -a --filter name=orders-1 --format '{{.Names}} {{.Status}}'
sudo systemctl start aiops-bot.service
docker ps --filter name=orders-1 --format '{{.Names}} {{.Status}}'
sudo journalctl -u aiops-bot.service --since "-5 min" -o cat --no-pager \
  | jq -R -c 'fromjson? | select(.logger=="aiops_bot.remediate" or .run_id? and .actions?) | {msg, container, action, detail, actions}'
systemctl show aiops-bot.service -p Result
systemctl is-active aiops-bot.timer
ls reports/ | wc -l
jq -r '.restarts | to_entries[] | "\(.key) \(.value | length)"' state/remediation.json

log "Validation"
cat <<'EOF' > ~/aiops-bot/validate_lab.sh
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
EOF
chmod +x ~/aiops-bot/validate_lab.sh
~/aiops-bot/validate_lab.sh
echo "LAB48 DONE"
# END_OF_LAB48
