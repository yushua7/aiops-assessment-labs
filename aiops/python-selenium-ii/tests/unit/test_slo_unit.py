from framework.slo import evaluate_slo

SLO = {"login_s": 3.0, "metrics_s": 2.0}


def test_healthy():
    assert evaluate_slo({"login_s": 1.0, "metrics_s": 1.5}, SLO) == []


def test_breach():
    assert evaluate_slo({"login_s": 1.0, "metrics_s": 3.4}, SLO) == [
        {"step": "metrics_s", "value": 3.4, "threshold": 2.0}]


def test_missing_step_is_breach():
    assert evaluate_slo({"login_s": 1.0}, SLO) == [
        {"step": "metrics_s", "value": None, "threshold": 2.0}]


def test_boundary_is_not_breach():
    assert evaluate_slo({"login_s": 3.0, "metrics_s": 2.0}, SLO) == []
