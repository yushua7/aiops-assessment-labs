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
