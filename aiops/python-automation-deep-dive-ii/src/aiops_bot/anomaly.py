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
