from framework.anomaly import zscore_anomalies

BASE = [1.0, 1.1, 0.9, 1.0, 1.05, 0.95, 1.0, 1.1, 0.9, 1.0]


def test_length_matches_input():
    assert len(zscore_anomalies(BASE + [1.0, 1.0])) == 12


def test_first_window_is_never_flagged():
    assert zscore_anomalies([1, 1, 1, 1, 1, 100], window=10) == [False] * 6


def test_spike_is_flagged():
    flags = zscore_anomalies(BASE + [3.0])
    assert flags[-1] is True and not any(flags[:-1])


def test_normal_value_is_not_flagged():
    assert zscore_anomalies(BASE + [1.02])[-1] is False


def test_std_zero_same_value_not_flagged():
    assert zscore_anomalies([1.0] * 10 + [1.0])[-1] is False


def test_std_zero_different_value_flagged():
    assert zscore_anomalies([1.0] * 10 + [1.01])[-1] is True


def test_threshold_is_respected():
    assert zscore_anomalies(BASE + [1.3], threshold=1.0)[-1] is True
    assert zscore_anomalies(BASE + [1.3], threshold=10.0)[-1] is False
