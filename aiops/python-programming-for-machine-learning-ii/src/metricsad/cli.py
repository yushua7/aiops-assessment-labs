"""Command-line scoring for persisted metricsad models."""
import argparse
import json
import sys

import joblib
import pandas as pd
import sklearn

from metricsad.data import METRICS

REQUIRED = ["timestamp", "host", *METRICS]


def main(argv=None):
    p = argparse.ArgumentParser(description="Score server metrics for anomalies")
    p.add_argument("--model", default="models/model.joblib")
    p.add_argument("--meta", default="models/model_meta.json")
    p.add_argument("--input", required=True)
    p.add_argument("--output", required=True)
    p.add_argument("--threshold", type=float, default=None,
                   help="override the tuned threshold")
    a = p.parse_args(argv)

    with open(a.meta) as f:
        meta = json.load(f)
    trained_with = meta.get("versions", {}).get("sklearn")
    if trained_with and trained_with != sklearn.__version__:
        print(f"WARNING: model trained with scikit-learn {trained_with}, "
              f"running {sklearn.__version__}", file=sys.stderr)

    df = pd.read_csv(a.input, parse_dates=["timestamp"])
    missing = [c for c in REQUIRED if c not in df.columns]
    if missing:
        print(f"ERROR: input is missing required columns: {missing}", file=sys.stderr)
        return 2
    if df[METRICS].isna().any().any():
        print("ERROR: input contains missing metric values", file=sys.stderr)
        return 2

    pipe = joblib.load(a.model)
    thr = a.threshold if a.threshold is not None else float(meta["threshold"])
    X = df.drop(columns=["label"], errors="ignore")
    df["anomaly_score"] = pipe.predict_proba(X)[:, 1].round(4)
    df["is_anomaly"] = (df["anomaly_score"] >= thr).astype(int)
    df.to_csv(a.output, index=False)

    print(f"scored {len(df)} rows, threshold {thr:.3f}, "
          f"flagged {int(df['is_anomaly'].sum())} rows -> {a.output}")
    print(df.groupby("host")["is_anomaly"].sum().to_string())
    if "label" in df.columns:
        tp = int(((df.label == 1) & (df.is_anomaly == 1)).sum())
        prec = tp / max(int(df.is_anomaly.sum()), 1)
        rec = tp / max(int(df.label.sum()), 1)
        print(f"labels present: precision={prec:.3f} recall={rec:.3f}")
    return 0
