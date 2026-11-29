"""Fit IsolationForest (unsupervised) and RandomForest (supervised) baselines."""
import json
import time

import pandas as pd

from metricsad.data import load_csv, time_split
from metricsad.model import (build_iforest_pipeline, build_rf_pipeline,
                             evaluate, iforest_scores, split_xy)

df = load_csv("data/metrics.csv")
train, val, _ = time_split(df)
X_tr, y_tr = split_xy(train)
X_val, y_val = split_xy(val)
results = {}

t = time.time()
iforest = build_iforest_pipeline().fit(X_tr)        # labels are NOT used
s, thr = iforest_scores(iforest, X_val)
results["isolation_forest"] = evaluate(y_val, s, thr)
print(f"IsolationForest fitted in {time.time() - t:.1f}s")

t = time.time()
rf = build_rf_pipeline().fit(X_tr, y_tr)
p = rf.predict_proba(X_val)[:, 1]
results["random_forest"] = evaluate(y_val, p, 0.5)
print(f"RandomForest fitted in {time.time() - t:.1f}s")

table = pd.DataFrame(results).T[["precision", "recall", "f1", "roc_auc",
                                 "average_precision", "n_alerts", "n_positive"]]
print("\nValidation metrics (days 9-10):")
print(table.round(3).to_string())

imp = pd.Series(rf[-1].feature_importances_,
                index=rf[0].get_feature_names_out()).sort_values(ascending=False)
print("\nTop 8 RandomForest features:")
print(imp.head(8).round(3).to_string())

with open("reports/baseline.json", "w") as f:
    json.dump(results, f, indent=2)
