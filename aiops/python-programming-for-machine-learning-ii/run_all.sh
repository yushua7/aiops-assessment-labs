#!/usr/bin/env bash
unset http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY all_proxy
export NO_PROXY=localhost,127.0.0.1 no_proxy=localhost,127.0.0.1
export DEBIAN_FRONTEND=noninteractive
export MPLBACKEND=Agg
log(){ echo; echo "=== $* ==="; }
retry(){ local n=$1 i; shift; for i in $(seq 1 "$n"); do "$@" && return 0; echo "retry $i/$n: $*"; sleep 5; done; return 1; }

log "Setup"
retry 5 sudo apt-get -o DPkg::Lock::Timeout=300 update -qq
retry 3 sudo apt-get -o DPkg::Lock::Timeout=300 install -y -qq python3-venv python3-pip git tree
if [ "$(swapon --show --noheadings | wc -l)" -eq 0 ]; then
  sudo fallocate -l 4G /swapfile && sudo chmod 600 /swapfile && sudo mkswap /swapfile >/dev/null && sudo swapon /swapfile
fi
python3 --version
git --version
mkdir -p ~/aiops-lab/metricsad-project
cd ~/aiops-lab/metricsad-project
python3 -m venv .venv
source .venv/bin/activate
python -m pip install --upgrade pip==24.2 setuptools==72.1.0 wheel==0.44.0
which python
cat <<'EOF' > requirements.txt
numpy==1.26.4
pandas==2.2.2
scikit-learn==1.5.1
scipy==1.13.1
matplotlib==3.9.1
joblib==1.4.2
pytest==8.3.2
nbconvert==7.16.4
nbformat==5.10.4
ipykernel==6.29.5
build==1.2.1
EOF
pip install --dry-run --only-binary=:all: -r requirements.txt | tail -1
retry 3 pip install torch==2.3.1+cpu --extra-index-url https://download.pytorch.org/whl/cpu
retry 3 pip install -r requirements.txt
grep -q 'MPLBACKEND=Agg' ~/.bashrc || echo 'export MPLBACKEND=Agg' >> ~/.bashrc
git config --global user.name  "AIOps Student"
git config --global user.email "student@example.local"
git config --global init.defaultBranch main
python - <<'EOF'
import numpy, pandas, sklearn, matplotlib, joblib, torch, nbconvert
print("numpy", numpy.__version__)
print("pandas", pandas.__version__)
print("sklearn", sklearn.__version__)
print("matplotlib", matplotlib.__version__, matplotlib.get_backend())
print("torch", torch.__version__, "cuda:", torch.cuda.is_available())
print("nbconvert", nbconvert.__version__)
EOF

log "Task 1: package and data"
cd ~/aiops-lab/metricsad-project
source .venv/bin/activate
mkdir -p src/metricsad tests scripts notebooks data models reports
git init -q
cat <<'EOF' > .gitignore
.venv/
__pycache__/
*.pyc
.pytest_cache/
*.egg-info/
build/
dist/
data/
models/
reports/*.png
reports/*.html
reports/*.csv
notebooks/.ipynb_checkpoints/
EOF
cat <<'EOF' > pyproject.toml
[build-system]
requires = ["setuptools==72.1.0"]
build-backend = "setuptools.build_meta"

[project]
name = "metricsad"
version = "0.1.0"
description = "Anomaly detection for server metrics"
requires-python = ">=3.10"
dependencies = [
    "numpy==1.26.4",
    "pandas==2.2.2",
    "scikit-learn==1.5.1",
    "joblib==1.4.2",
]

[project.scripts]
metricsad-generate = "metricsad.data:main"
metricsad-score = "metricsad.cli:main"

[tool.setuptools.packages.find]
where = ["src"]

[tool.pytest.ini_options]
testpaths = ["tests"]
EOF
cat <<'EOF' > src/metricsad/__init__.py
"""metricsad - anomaly detection for server metrics."""
__version__ = "0.1.0"
EOF
cat <<'EOF' > src/metricsad/data.py
"""Synthetic server-metric generation, loading and time-based splitting."""
import argparse

import numpy as np
import pandas as pd

METRICS = ["cpu", "mem", "disk_io", "net", "latency"]
COLUMNS = ["timestamp", "host", *METRICS, "label"]


def generate(n_hosts=6, days=14, freq_min=5, anomaly_rate=0.03, seed=42,
             start="2024-01-01"):
    """Return a DataFrame of per-host metrics with labelled anomaly episodes."""
    rng = np.random.default_rng(seed)
    periods = days * 24 * 60 // freq_min
    ts = pd.date_range(start, periods=periods, freq=f"{freq_min}min")
    hour = ts.hour.to_numpy() + ts.minute.to_numpy() / 60.0
    daily = np.sin(2 * np.pi * (hour - 6) / 24)  # peak in the afternoon

    frames = []
    for h in range(n_hosts):
        cpu = rng.uniform(20, 40) + 15 * daily + rng.normal(0, 3, periods)
        mem = rng.uniform(40, 60) + 5 * daily + rng.normal(0, 1.5, periods)
        disk = rng.uniform(50, 150) + 20 * daily + rng.gamma(2.0, 5.0, periods)
        net = rng.uniform(100, 300) * (1 + 0.4 * daily) + rng.normal(0, 15, periods)
        extra_lat = np.zeros(periods)
        label = np.zeros(periods, dtype=int)

        n_events = max(1, int(periods * anomaly_rate / 15))
        for _ in range(n_events):
            length = int(rng.integers(6, 24))
            s = int(rng.integers(12, periods - length))
            e = s + length
            kind = rng.choice(["cpu", "mem", "io"])
            if kind == "cpu":
                cpu[s:e] += rng.uniform(35, 55)
            elif kind == "mem":
                mem[s:e] += np.linspace(8, 35, length)
            else:
                disk[s:e] *= rng.uniform(3, 5)
                extra_lat[s:e] += rng.uniform(30, 60)
            label[s:e] = 1

        cpu = np.clip(cpu, 0, 100)
        mem = np.clip(mem, 0, 100)
        latency = 20 + 0.3 * cpu + extra_lat + rng.normal(0, 2, periods)

        frames.append(pd.DataFrame({
            "timestamp": ts,
            "host": f"web-{h + 1:02d}",
            "cpu": cpu.round(2),
            "mem": mem.round(2),
            "disk_io": disk.round(2),
            "net": net.round(2),
            "latency": latency.round(2),
            "label": label,
        }))

    df = pd.concat(frames, ignore_index=True)
    return df.sort_values(["timestamp", "host"], kind="mergesort").reset_index(drop=True)


def load_csv(path):
    """Load a metrics CSV and parse timestamps."""
    return pd.read_csv(path, parse_dates=["timestamp"])


def time_split(df, train_days=8, val_days=2):
    """Split chronologically into train / validation / test (no shuffling)."""
    t0 = df["timestamp"].min()
    t1 = t0 + pd.Timedelta(days=train_days)
    t2 = t1 + pd.Timedelta(days=val_days)
    train = df[df["timestamp"] < t1]
    val = df[(df["timestamp"] >= t1) & (df["timestamp"] < t2)]
    test = df[df["timestamp"] >= t2]
    return train, val, test


def main(argv=None):
    p = argparse.ArgumentParser(description="Generate synthetic server metrics")
    p.add_argument("--out", required=True)
    p.add_argument("--hosts", type=int, default=6)
    p.add_argument("--days", type=int, default=14)
    p.add_argument("--seed", type=int, default=42)
    p.add_argument("--start", default="2024-01-01")
    a = p.parse_args(argv)
    df = generate(n_hosts=a.hosts, days=a.days, seed=a.seed, start=a.start)
    df.to_csv(a.out, index=False)
    print(f"wrote {len(df)} rows, {df['host'].nunique()} hosts, "
          f"anomaly rate {df['label'].mean():.4f} -> {a.out}")
    return 0
EOF
retry 3 pip install -e .
metricsad-generate --out data/metrics.csv
head -3 data/metrics.csv
python - <<'EOF'
from metricsad.data import load_csv, time_split
df = load_csv("data/metrics.csv")
print(df.dtypes)
print(df.groupby("host")["label"].agg(["sum", "mean"]).round(3))
tr, va, te = time_split(df)
print("split sizes:", len(tr), len(va), len(te))
print("positives  :", tr.label.sum(), va.label.sum(), te.label.sum())
print(df.groupby("label")[["cpu", "mem", "disk_io", "latency"]].mean().round(1))
EOF
git add .
git commit -qm "Task 1: package scaffold and synthetic metric generator"
python - <<'EOF'
from metricsad.data import load_csv, COLUMNS
df = load_csv("data/metrics.csv")
assert list(df.columns) == COLUMNS, df.columns
assert len(df) == 24192
assert 0.015 < df.label.mean() < 0.04, df.label.mean()
assert df.host.nunique() == 6
print("Task 1 OK")
EOF
pip show metricsad | head -2

log "Task 2: rolling features"
cat <<'EOF' > src/metricsad/features.py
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
EOF
grep -n "PART" src/metricsad/features.py
python - <<'EOF'
from metricsad.data import load_csv
from metricsad.features import RollingFeatures
df = load_csv("data/metrics.csv")
F = RollingFeatures(window=12).fit_transform(df)
print(F.shape)
print(F.isna().sum().sum(), "NaNs")
print(F.columns[:5].tolist())
cmp = F[["cpu_zscore", "mem_zscore", "disk_io_zscore", "latency_zscore"]].abs()
print(cmp.groupby(df["label"]).median().round(2))
EOF
git add src/metricsad/features.py
git commit -qm "Task 2: rolling feature transformer"
python - <<'EOF'
import numpy as np
from metricsad.data import load_csv
from metricsad.features import RollingFeatures
df = load_csv("data/metrics.csv").head(3000)
rf = RollingFeatures().fit(df)
F = rf.transform(df)
assert F.shape == (3000, 27)
assert np.isfinite(F.to_numpy()).all()
assert np.allclose(F["cpu"].to_numpy(), df["cpu"].to_numpy())
sh = df.sample(frac=1, random_state=0)
F2 = rf.transform(sh)
assert np.allclose(F2.to_numpy(), F.loc[sh.index].to_numpy())
print("Task 2 OK")
EOF

log "Task 3: baselines"
cat <<'EOF' > src/metricsad/model.py
"""Pipeline builders and evaluation helpers."""
import numpy as np
from sklearn.ensemble import IsolationForest, RandomForestClassifier
from sklearn.metrics import (average_precision_score, f1_score,
                             precision_recall_curve, precision_score,
                             recall_score, roc_auc_score)
from sklearn.pipeline import Pipeline
from sklearn.preprocessing import StandardScaler

from metricsad.features import RollingFeatures


def split_xy(df):
    X = df.drop(columns=["label"])
    y = df["label"].to_numpy().astype(int)
    return X, y


def build_rf_pipeline(window=12, random_state=42, **rf_params):
    params = {"n_estimators": 200, "n_jobs": 2, "random_state": random_state}
    params.update(rf_params)
    return Pipeline([
        ("features", RollingFeatures(window=window)),
        ("scale", StandardScaler()),
        ("clf", RandomForestClassifier(**params)),
    ])


def build_iforest_pipeline(window=12, contamination=0.03, random_state=42):
    return Pipeline([
        ("features", RollingFeatures(window=window)),
        ("scale", StandardScaler()),
        ("iforest", IsolationForest(n_estimators=200, contamination=contamination,
                                    random_state=random_state, n_jobs=2)),
    ])


def iforest_scores(pipe, X):
    """Higher = more anomalous, plus the threshold equivalent to pipe.predict."""
    scores = -pipe.score_samples(X)
    threshold = -pipe[-1].offset_
    return scores, float(threshold)


def best_f1_threshold(y_true, scores):
    """Return (threshold, f1) that maximises F1 on the given data."""
    p, r, t = precision_recall_curve(y_true, scores)
    f1 = 2 * p * r / np.clip(p + r, 1e-12, None)
    idx = int(np.nanargmax(f1[:-1]))
    return float(t[idx]), float(f1[idx])


def evaluate(y_true, scores, threshold):
    y_true = np.asarray(y_true).astype(int)
    y_pred = (np.asarray(scores) >= threshold).astype(int)
    return {
        "precision": float(precision_score(y_true, y_pred, zero_division=0)),
        "recall": float(recall_score(y_true, y_pred, zero_division=0)),
        "f1": float(f1_score(y_true, y_pred, zero_division=0)),
        "roc_auc": float(roc_auc_score(y_true, scores)),
        "average_precision": float(average_precision_score(y_true, scores)),
        "threshold": float(threshold),
        "n_alerts": int(y_pred.sum()),
        "n_positive": int(y_true.sum()),
    }
EOF
cat <<'EOF' > scripts/train_baseline.py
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
EOF
python scripts/train_baseline.py
cat <<'EOF' > reports/task3_notes.md
# Task 3 notes
1. The supervised model sees labelled incidents, IsolationForest does not. In production you need labelled incident history from post-mortems.
2. For paging, recall catches incidents early but precision limits alert fatigue. Lowering the threshold raises recall at the cost of precision.
3. Z-score and raw cpu/mem/latency features dominate because the injected anomalies shift those metrics away from each host's recent history.
EOF
git add src/metricsad/model.py scripts/train_baseline.py reports/baseline.json reports/task3_notes.md
git commit -qm "Task 3: baseline pipelines and evaluation"
python - <<'EOF'
import json
r = json.load(open("reports/baseline.json"))
assert r["random_forest"]["average_precision"] > 0.5, r["random_forest"]
assert r["isolation_forest"]["roc_auc"] > 0.65, r["isolation_forest"]
print("RF AP=%.3f  IF ROC-AUC=%.3f" % (r["random_forest"]["average_precision"],
                                      r["isolation_forest"]["roc_auc"]))
print("Task 3 OK")
EOF

log "Task 4: tuning"
cat <<'EOF' > scripts/tune.py
"""Tune RandomForest pipeline, pick threshold on validation, evaluate on test."""
import json
import platform
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
import joblib
import numpy as np
import pandas as pd
import sklearn
from sklearn.metrics import precision_recall_curve
from sklearn.model_selection import RandomizedSearchCV, TimeSeriesSplit

from metricsad.data import load_csv, time_split
from metricsad.model import best_f1_threshold, build_rf_pipeline, evaluate, split_xy

Path("models").mkdir(exist_ok=True)
Path("reports").mkdir(exist_ok=True)

df = load_csv("data/metrics.csv")
train, val, test = time_split(df)
X_tr, y_tr = split_xy(train)
X_val, y_val = split_xy(val)
X_te, y_te = split_xy(test)

param_dist = {
    "features__window": [6, 12, 24],
    "clf__n_estimators": [100, 200, 300],
    "clf__max_depth": [None, 8, 16],
    "clf__min_samples_leaf": [1, 3, 5],
    "clf__class_weight": [None, "balanced", "balanced_subsample"],
}

# PART 1: randomized search over the whole pipeline, time-ordered folds
search = RandomizedSearchCV(build_rf_pipeline(), param_distributions=param_dist,
                            n_iter=8, scoring="average_precision",
                            cv=TimeSeriesSplit(n_splits=3), random_state=42,
                            n_jobs=1, verbose=1, refit=True)
search.fit(X_tr, y_tr)
print("best params:", search.best_params_)
print(f"best CV average precision: {search.best_score_:.3f}")
best = search.best_estimator_

val_scores = best.predict_proba(X_val)[:, 1]
test_scores = best.predict_proba(X_te)[:, 1]

# PART 2: threshold chosen on the VALIDATION set only
thr, val_f1 = best_f1_threshold(y_val, val_scores)
print(f"chosen threshold: {thr:.3f} (validation F1 {val_f1:.3f})")

val_m = evaluate(y_val, val_scores, thr)
test_m = evaluate(y_te, test_scores, thr)
default_m = evaluate(y_te, test_scores, 0.5)
print(pd.DataFrame({"val@thr": val_m, "test@thr": test_m, "test@0.5": default_m})
      .T[["precision", "recall", "f1", "average_precision", "n_alerts"]].round(3))

# Precision-recall curve on test
p, r, _ = precision_recall_curve(y_te, test_scores)
fig, ax = plt.subplots(figsize=(6, 5))
ax.plot(r, p, label=f"RF (AP={test_m['average_precision']:.3f})")
ax.scatter([test_m["recall"]], [test_m["precision"]], color="red", zorder=3,
           label=f"threshold={thr:.2f}")
ax.set_xlabel("Recall"); ax.set_ylabel("Precision"); ax.set_title("Test PR curve")
ax.legend(); fig.tight_layout(); fig.savefig("reports/pr_curve.png", dpi=100)
plt.close(fig)

# Timeline for one host
mask = (test["host"] == "web-01").to_numpy()
h = test[mask]
fig, axes = plt.subplots(3, 1, figsize=(12, 7), sharex=True)
axes[0].plot(h["timestamp"], h["cpu"], lw=0.7); axes[0].set_ylabel("cpu %")
axes[1].plot(h["timestamp"], h["latency"], lw=0.7); axes[1].set_ylabel("latency ms")
axes[2].plot(h["timestamp"], test_scores[mask], lw=0.7, label="score")
axes[2].axhline(thr, color="red", ls="--", label="threshold")
axes[2].fill_between(h["timestamp"], 0, h["label"], color="orange", alpha=0.3,
                     step="mid", label="true anomaly")
axes[2].set_ylabel("anomaly score"); axes[2].legend(loc="upper right")
fig.suptitle("web-01 test period"); fig.tight_layout()
fig.savefig("reports/timeline_web-01.png", dpi=100); plt.close(fig)

# PART 3: persist the tuned pipeline
joblib.dump(best, "models/model.joblib", compress=3)

meta = {
    "model": "RandomForest pipeline",
    "threshold": thr,
    "best_params": {k: (v if v is None or isinstance(v, (int, float, str)) else str(v))
                    for k, v in search.best_params_.items()},
    "cv_average_precision": float(search.best_score_),
    "validation": val_m,
    "test": test_m,
    "train_period": [str(train.timestamp.min()), str(train.timestamp.max())],
    "feature_names": list(best[0].get_feature_names_out()),
    "versions": {"python": platform.python_version(), "sklearn": sklearn.__version__,
                 "numpy": np.__version__, "pandas": pd.__version__},
}
with open("models/model_meta.json", "w") as f:
    json.dump(meta, f, indent=2)
with open("reports/metrics.json", "w") as f:
    json.dump({"validation": val_m, "test": test_m, "test_default_0.5": default_m,
               "best_params": meta["best_params"], "threshold": thr}, f, indent=2)
print("saved models/model.joblib and models/model_meta.json")
EOF
grep -n "PART" scripts/tune.py
time python scripts/tune.py
ls -l reports/*.png
file reports/pr_curve.png reports/timeline_web-01.png
python -c "import matplotlib.image as m; print(m.imread('reports/pr_curve.png').shape)"
git add scripts/tune.py reports/metrics.json
git commit -qm "Task 4: hyperparameter search, threshold selection, plots"
python - <<'EOF'
import json, os
m = json.load(open("reports/metrics.json"))
meta = json.load(open("models/model_meta.json"))
assert os.path.getsize("models/model.joblib") > 10_000
assert 0 < m["threshold"] < 1
assert m["test"]["average_precision"] > 0.6, m["test"]
assert len(meta["feature_names"]) == 27
assert meta["versions"]["sklearn"] == "1.5.1"
print("test F1=%.3f AP=%.3f thr=%.3f" % (m["test"]["f1"], m["test"]["average_precision"], m["threshold"]))
print("Task 4 OK")
EOF

log "Task 5: scoring CLI"
cat <<'EOF' > src/metricsad/cli.py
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
EOF
metricsad-generate --out data/new_week.csv --days 7 --seed 7 --start 2024-02-01
metricsad-score --input data/new_week.csv --output reports/new_week_scored.csv
head -3 reports/new_week_scored.csv
cut -d, -f1-6 data/new_week.csv > /tmp/broken.csv
head -1 /tmp/broken.csv
metricsad-score --input /tmp/broken.csv --output /tmp/out.csv; echo "exit code: $?"
pip uninstall -y metricsad
python -c "import joblib; joblib.load('models/model.joblib')" 2>&1 | tail -1
retry 3 pip install -e . -q
python -c "import joblib; print(type(joblib.load('models/model.joblib')).__name__)"
git add src/metricsad/cli.py
git commit -qm "Task 5: scoring CLI with input validation"
python - <<'EOF'
import pandas as pd
s = pd.read_csv("reports/new_week_scored.csv")
assert len(s) == 12096
assert {"anomaly_score", "is_anomaly"} <= set(s.columns)
assert s.anomaly_score.between(0, 1).all()
assert s.is_anomaly.sum() > 0
print("flagged:", s.is_anomaly.sum(), " true:", s.label.sum())
print("Task 5 OK")
EOF
metricsad-score --input /tmp/broken.csv --output /tmp/x.csv 2>/dev/null; test $? -eq 2 && echo "validation OK"

log "Task 6: pytest"
cat <<'EOF' > tests/conftest.py
import json

import joblib
import pytest

from metricsad.data import generate
from metricsad.model import build_rf_pipeline, split_xy


@pytest.fixture(scope="session")
def small_df():
    return generate(n_hosts=2, days=3, seed=123)


@pytest.fixture(scope="session")
def trained_model(small_df, tmp_path_factory):
    d = tmp_path_factory.mktemp("model")
    X, y = split_xy(small_df)
    pipe = build_rf_pipeline(n_estimators=20).fit(X, y)
    model_path, meta_path = d / "model.joblib", d / "meta.json"
    joblib.dump(pipe, model_path)
    meta_path.write_text(json.dumps({"threshold": 0.5,
                                     "versions": {"sklearn": "1.5.1"}}))
    return pipe, model_path, meta_path
EOF
cat <<'EOF' > tests/test_data.py
import pandas as pd

from metricsad.data import COLUMNS, generate, time_split


def test_generate_is_deterministic():
    pd.testing.assert_frame_equal(generate(n_hosts=2, days=1, seed=1),
                                  generate(n_hosts=2, days=1, seed=1))


def test_different_seed_changes_data():
    a = generate(n_hosts=2, days=1, seed=1)
    b = generate(n_hosts=2, days=1, seed=2)
    assert not a["cpu"].equals(b["cpu"])


def test_schema_and_labels(small_df):
    assert list(small_df.columns) == COLUMNS
    assert set(small_df["label"].unique()) <= {0, 1}
    assert len(small_df) == 2 * 3 * 288


def test_time_split_is_chronological():
    df = generate(n_hosts=2, days=14, seed=5)
    tr, va, te = time_split(df)
    assert len(tr) + len(va) + len(te) == len(df)
    assert tr.timestamp.max() < va.timestamp.min()
    assert va.timestamp.max() < te.timestamp.min()
EOF
cat <<'EOF' > tests/test_model.py
import numpy as np
import pandas as pd

from metricsad.cli import main
from metricsad.model import best_f1_threshold, evaluate, split_xy


def test_best_f1_threshold_perfect_scores():
    thr, f1 = best_f1_threshold(np.array([0, 0, 1, 1]), np.array([.1, .2, .8, .9]))
    assert f1 == 1.0
    assert 0.2 < thr <= 0.8


def test_evaluate_keys():
    m = evaluate([0, 1, 0, 1], [0.1, 0.9, 0.2, 0.7], 0.5)
    assert m["precision"] == 1.0 and m["recall"] == 1.0
    assert m["n_alerts"] == 2


def test_pipeline_probabilities(trained_model, small_df):
    pipe, _, _ = trained_model
    X, _ = split_xy(small_df)
    proba = pipe.predict_proba(X)
    assert proba.shape == (len(X), 2)
    assert ((proba >= 0) & (proba <= 1)).all()


def test_cli_end_to_end(trained_model, small_df, tmp_path):
    _, model_path, meta_path = trained_model
    inp, out = tmp_path / "in.csv", tmp_path / "out.csv"
    small_df.to_csv(inp, index=False)
    rc = main(["--model", str(model_path), "--meta", str(meta_path),
               "--input", str(inp), "--output", str(out)])
    assert rc == 0
    scored = pd.read_csv(out)
    assert {"anomaly_score", "is_anomaly"} <= set(scored.columns)


def test_cli_rejects_missing_column(trained_model, small_df, tmp_path):
    _, model_path, meta_path = trained_model
    inp = tmp_path / "bad.csv"
    small_df.drop(columns=["latency"]).to_csv(inp, index=False)
    rc = main(["--model", str(model_path), "--meta", str(meta_path),
               "--input", str(inp), "--output", str(tmp_path / "o.csv")])
    assert rc == 2
EOF
cat <<'EOF' > tests/test_features.py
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
EOF
pytest -q
cp src/metricsad/features.py /tmp/features.bak
sed -i '0,/v.shift(1).rolling(w, min_periods=1).mean()/s//v.rolling(w, center=True, min_periods=1).mean()/' src/metricsad/features.py
pytest -q tests/test_features.py::test_no_lookahead_leakage 2>&1 | tail -1
cp /tmp/features.bak src/metricsad/features.py
pytest -q tests/test_features.py::test_no_lookahead_leakage 2>&1 | tail -1
git add tests
git commit -qm "Task 6: pytest suite including leakage test"
pytest -q 2>&1 | tail -1
git diff --stat src/metricsad/features.py | wc -l

log "Task 7: autoencoder"
cat <<'EOF' > scripts/autoencoder.py
"""Train a small reconstruction autoencoder on normal training rows."""
import json

import numpy as np
import pandas as pd
import torch
from sklearn.preprocessing import StandardScaler
from torch import nn
from torch.utils.data import DataLoader, TensorDataset

from metricsad.data import load_csv, time_split
from metricsad.features import RollingFeatures
from metricsad.model import (best_f1_threshold, build_iforest_pipeline, evaluate,
                             iforest_scores, split_xy)

torch.manual_seed(42)
np.random.seed(42)
torch.set_num_threads(2)

df = load_csv("data/metrics.csv")
train, val, test = time_split(df)

feat = RollingFeatures(window=12).fit(train)
F_tr = feat.transform(train).to_numpy()
F_val = feat.transform(val).to_numpy()
F_te = feat.transform(test).to_numpy()
normal = train["label"].to_numpy() == 0           # semi-supervised: normals only

scaler = StandardScaler().fit(F_tr[normal])
Z_tr = scaler.transform(F_tr[normal]).astype(np.float32)
Z_val = scaler.transform(F_val).astype(np.float32)
Z_te = scaler.transform(F_te).astype(np.float32)


class AutoEncoder(nn.Module):
    def __init__(self, d):
        super().__init__()
        self.encoder = nn.Sequential(nn.Linear(d, 16), nn.ReLU(), nn.Linear(16, 6), nn.ReLU())
        self.decoder = nn.Sequential(nn.Linear(6, 16), nn.ReLU(), nn.Linear(16, d))

    def forward(self, x):
        return self.decoder(self.encoder(x))


model = AutoEncoder(Z_tr.shape[1])
opt = torch.optim.Adam(model.parameters(), lr=1e-3)
loss_fn = nn.MSELoss()
loader = DataLoader(TensorDataset(torch.from_numpy(Z_tr)), batch_size=256, shuffle=True)

for epoch in range(1, 21):
    model.train()
    total = 0.0
    for (xb,) in loader:
        opt.zero_grad()
        loss = loss_fn(model(xb), xb)
        loss.backward()
        opt.step()
        total += loss.item() * len(xb)
    if epoch % 5 == 0:
        print(f"epoch {epoch:2d}  train MSE {total / len(Z_tr):.4f}")


def recon_error(Z):
    model.eval()
    with torch.no_grad():
        x = torch.from_numpy(Z)
        return ((model(x) - x) ** 2).mean(dim=1).numpy()


y_val, y_te = val["label"].to_numpy(), test["label"].to_numpy()
thr, _ = best_f1_threshold(y_val, recon_error(Z_val))
results = {"autoencoder": evaluate(y_te, recon_error(Z_te), thr)}

X_tr, _ = split_xy(train)
X_val, _ = split_xy(val)
X_te, _ = split_xy(test)
iso = build_iforest_pipeline().fit(X_tr)
s_val, _ = iforest_scores(iso, X_val)
iso_thr, _ = best_f1_threshold(y_val, s_val)
s_te, _ = iforest_scores(iso, X_te)
results["isolation_forest"] = evaluate(y_te, s_te, iso_thr)

results["random_forest_tuned"] = json.load(open("reports/metrics.json"))["test"]

torch.save(model.state_dict(), "models/autoencoder.pt")
with open("reports/comparison.json", "w") as f:
    json.dump(results, f, indent=2)

print("\nTest period comparison (thresholds chosen on validation):")
print(pd.DataFrame(results).T[["precision", "recall", "f1", "roc_auc",
                               "average_precision"]].round(3).to_string())
EOF
time python scripts/autoencoder.py
cat >> reports/task3_notes.md <<'EOF'
# Task 7 notes
1. Without labels, take "normal" data from periods with no incident tickets and filter obvious outliers before training.
2. A slowly rising reconstruction error indicates concept drift. Monitor it, then retrain on recent data on a schedule or when drift thresholds trip.
EOF
git add scripts/autoencoder.py reports/comparison.json reports/task3_notes.md
git commit -qm "Task 7: PyTorch autoencoder comparison"
python - <<'EOF'
import json, torch
c = json.load(open("reports/comparison.json"))
assert set(c) == {"autoencoder", "isolation_forest", "random_forest_tuned"}
assert c["autoencoder"]["roc_auc"] > 0.7, c["autoencoder"]
sd = torch.load("models/autoencoder.pt", weights_only=True)
print("autoencoder tensors:", len(sd))
print("Task 7 OK")
EOF

log "Task 8: notebook, wheel, release"
cat <<'EOF' > scripts/make_notebook.py
"""Build notebooks/report.ipynb with nbformat (no Jupyter UI needed)."""
import nbformat as nbf

nb = nbf.v4.new_notebook()
nb["metadata"]["kernelspec"] = {"name": "metricsad", "display_name": "Python (metricsad)",
                                "language": "python"}
nb["cells"] = [
    nbf.v4.new_markdown_cell("# Server-metric anomaly detection report"),
    nbf.v4.new_code_cell("""import json
import pandas as pd
from IPython.display import Image, display
meta = json.load(open('../models/model_meta.json'))
print('threshold:', round(meta['threshold'], 3))
print('versions:', meta['versions'])"""),
    nbf.v4.new_code_cell("""comp = json.load(open('../reports/comparison.json'))
pd.DataFrame(comp).T[['precision','recall','f1','roc_auc','average_precision']].round(3)"""),
    nbf.v4.new_code_cell("display(Image(filename='../reports/pr_curve.png'))"),
    nbf.v4.new_code_cell("display(Image(filename='../reports/timeline_web-01.png'))"),
]
nbf.write(nb, "notebooks/report.ipynb")
print("wrote notebooks/report.ipynb with", len(nb["cells"]), "cells")
EOF
python scripts/make_notebook.py
python -m ipykernel install --user --name metricsad --display-name "Python (metricsad)"
jupyter kernelspec list
jupyter nbconvert --to html --execute notebooks/report.ipynb --ExecutePreprocessor.kernel_name=metricsad --ExecutePreprocessor.timeout=120 --output-dir reports
ls -lh reports/report.html
grep -c "<img" reports/report.html
grep -o "random_forest_tuned" reports/report.html | head -1
retry 3 python -m build --wheel
ls dist/
python -m zipfile -l dist/metricsad-0.1.0-py3-none-any.whl | grep -E "metricsad/|entry_points"
python3 -m venv /tmp/wheeltest
retry 3 /tmp/wheeltest/bin/pip install -q dist/metricsad-0.1.0-py3-none-any.whl
cd /tmp
/tmp/wheeltest/bin/python -c "import metricsad; print('import OK', metricsad.__version__)"
/tmp/wheeltest/bin/metricsad-score --model ~/aiops-lab/metricsad-project/models/model.joblib --meta ~/aiops-lab/metricsad-project/models/model_meta.json --input ~/aiops-lab/metricsad-project/data/new_week.csv --output /tmp/wheel_scored.csv > /tmp/wheel_out.txt
head -1 /tmp/wheel_out.txt
cd ~/aiops-lab/metricsad-project
cmp <(cut -d, -f9- reports/new_week_scored.csv) <(cut -d, -f9- /tmp/wheel_scored.csv) && echo "identical scores"
rm -rf /tmp/wheeltest /tmp/wheel_scored.csv /tmp/wheel_out.txt
git add scripts/make_notebook.py notebooks/report.ipynb
git commit -qm "Task 8: headless report and packaging"
git tag -a v0.1.0 -m "metricsad 0.1.0: tuned RF pipeline, CLI, tests, report"
git log --oneline | head -10
git tag -l
test -s reports/report.html && echo "report OK"
test -f dist/metricsad-0.1.0-py3-none-any.whl && echo "wheel OK"
git describe --tags
git status --short | wc -l

log "Validation"
cat <<'EOF' > validate_lab.sh
#!/usr/bin/env bash
cd ~/aiops-lab/metricsad-project || exit 1
source .venv/bin/activate
cut -d, -f1-6 data/new_week.csv > /tmp/broken.csv
pass=0; fail=0
check() { if eval "$2" >/dev/null 2>&1; then echo "PASS  $1"; pass=$((pass+1)); else echo "FAIL  $1"; fail=$((fail+1)); fi; }

check "T0 venv python 3.12"        'python -c "import sys; assert sys.version_info[:2]==(3,12)"'
check "T0 torch CPU build"         'python -c "import torch; assert not torch.cuda.is_available()"'
check "T1 package installed"       'pip show metricsad'
check "T1 dataset 24192 rows"      'test $(wc -l < data/metrics.csv) -eq 24193'
check "T2 27 features"             'test $(python -c "import sys; from metricsad.data import load_csv as L; from metricsad.features import RollingFeatures as R; print(R().fit_transform(L(sys.argv[1]).head(2000)).shape[1])" data/metrics.csv) -eq 27'
check "T3 baseline report"         'test -s reports/baseline.json'
check "T4 tuned model + metadata"  'test -s models/model.joblib && test -s models/model_meta.json'
check "T4 plots exist"             'test -s reports/pr_curve.png && test -s reports/timeline_web-01.png'
check "T5 CLI scores new week"     'metricsad-score --input data/new_week.csv --output /tmp/v.csv'
check "T5 CLI rejects bad input"   '! metricsad-score --input /tmp/broken.csv --output /tmp/v2.csv'
check "T6 pytest all green"        'pytest -q'
check "T7 comparison + AE weights" 'test -s reports/comparison.json && test -s models/autoencoder.pt'
check "T8 HTML report with images" 'grep -q "<img" reports/report.html'
check "T8 wheel built"             'test -f dist/metricsad-0.1.0-py3-none-any.whl'
check "T8 git tag v0.1.0"          'git rev-parse v0.1.0'

echo "----"; echo "passed: $pass  failed: $fail"
[ "$fail" -eq 0 ]
EOF
chmod +x validate_lab.sh
./validate_lab.sh
echo "LAB50 DONE"
# END_OF_LAB50
