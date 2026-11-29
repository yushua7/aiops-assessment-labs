"""Per-host rolling-window feature engineering."""
import numpy as np
import pandas as pd
from sklearn.base import BaseEstimator, TransformerMixin
from sklearn.utils.validation import check_is_fitted

from metricsad.data import METRICS


class RollingFeatures(BaseEstimator, TransformerMixin):
    """Stateless transformer: DataFrame(timestamp, host, metrics) -> 27 features."""

    def __init__(self, window=12, metrics=None):
        self.window = window
        self.metrics = metrics

    def _metrics(self):
        return list(self.metrics) if self.metrics is not None else list(METRICS)

    def fit(self, X, y=None):
        missing = {"timestamp", "host", *self._metrics()} - set(X.columns)
        if missing:
            raise ValueError(f"missing required columns: {sorted(missing)}")
        names = []
        for m in self._metrics():
            names += [m, f"{m}_roll_mean", f"{m}_roll_std", f"{m}_zscore", f"{m}_diff"]
        names += ["hour_sin", "hour_cos"]
        self.feature_names_out_ = np.array(names, dtype=object)
        return self

    def get_feature_names_out(self, input_features=None):
        check_is_fitted(self, "feature_names_out_")
        return self.feature_names_out_

    def transform(self, X):
        check_is_fitted(self, "feature_names_out_")
        X = X.reset_index(drop=True)
        ts = pd.to_datetime(X["timestamp"])
        Xs = X.assign(timestamp=ts).sort_values(["host", "timestamp"], kind="mergesort")
        g = Xs.groupby("host", sort=False)
        w = int(self.window)
        cols = {}
        for m in self._metrics():
            s = Xs[m].astype(float)
            mean = g[m].transform(
                lambda v: v.shift(1).rolling(w, min_periods=1).mean()).fillna(s)
            std = g[m].transform(
                lambda v: v.shift(1).rolling(w, min_periods=2).std()).fillna(0.0)
            cols[m] = s
            cols[f"{m}_roll_mean"] = mean
            cols[f"{m}_roll_std"] = std
            # PART 1: z-score against the past window
            cols[f"{m}_zscore"] = ((s - mean) / (std + 1e-3)).clip(-50, 50)
            # PART 2: difference to the previous value of the SAME host
            cols[f"{m}_diff"] = g[m].diff().fillna(0.0)
        # PART 3: cyclic hour-of-day encoding
        hour = Xs["timestamp"].dt.hour + Xs["timestamp"].dt.minute / 60.0
        cols["hour_sin"] = np.sin(2 * np.pi * hour / 24)
        cols["hour_cos"] = np.cos(2 * np.pi * hour / 24)
        # sort_index() restores the caller's original row order
        out = pd.DataFrame(cols, index=Xs.index).sort_index()
        return out[list(self.feature_names_out_)]
