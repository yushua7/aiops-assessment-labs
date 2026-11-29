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
