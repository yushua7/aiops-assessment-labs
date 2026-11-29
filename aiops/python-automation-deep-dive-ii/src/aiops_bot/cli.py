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
