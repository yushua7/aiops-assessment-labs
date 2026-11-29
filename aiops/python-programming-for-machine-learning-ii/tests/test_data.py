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
