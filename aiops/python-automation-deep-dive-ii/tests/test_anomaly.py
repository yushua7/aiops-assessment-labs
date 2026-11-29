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
