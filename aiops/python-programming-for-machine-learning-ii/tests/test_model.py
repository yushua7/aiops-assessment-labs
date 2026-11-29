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
