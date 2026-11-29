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
