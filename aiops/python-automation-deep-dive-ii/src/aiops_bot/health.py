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
