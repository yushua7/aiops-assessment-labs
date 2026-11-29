import numpy as np
import pandas as pd
import pytest

from metricsad.features import RollingFeatures


def test_shape_and_finite(small_df):
    F = RollingFeatures().fit_transform(small_df)
    assert F.shape == (len(small_df), 27)
    assert np.isfinite(F.to_numpy()).all()


def test_missing_column_raises(small_df):
    with pytest.raises(ValueError, match="latency"):
        RollingFeatures().fit(small_df.drop(columns=["latency"]))


def test_no_lookahead_leakage(small_df):
    """Changing the LAST value of a host must not change any earlier feature row."""
    rf = RollingFeatures().fit(small_df)
    base = rf.transform(small_df)
    modified = small_df.copy()
    last_idx = modified[modified.host == "web-01"].index[-1]
    modified.loc[last_idx, "cpu"] = 99.0
    after = rf.transform(modified)
    earlier = modified.index[modified.index != last_idx]
    pd.testing.assert_frame_equal(base.loc[earlier], after.loc[earlier])


def test_zscore_flags_spike():
    rng = np.random.default_rng(0)
    n = 50
    df = pd.DataFrame({
        "timestamp": pd.date_range("2024-01-01", periods=n, freq="5min"),
        "host": "h1",
        "cpu": 30 + rng.normal(0, 1, n),
        "mem": 50 + rng.normal(0, 1, n),
        "disk_io": 100 + rng.normal(0, 1, n),
        "net": 200 + rng.normal(0, 1, n),
        "latency": 30 + rng.normal(0, 1, n),
    })
    df.loc[40, "cpu"] = 95.0
    F = RollingFeatures().fit_transform(df)
    assert F.loc[40, "cpu_zscore"] > 5
    assert abs(F.loc[39, "cpu_zscore"]) < 5
