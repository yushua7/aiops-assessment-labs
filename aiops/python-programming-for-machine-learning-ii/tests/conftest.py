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
