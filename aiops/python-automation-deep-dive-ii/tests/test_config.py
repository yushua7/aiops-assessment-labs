import copy

import pytest
import yaml
from pydantic import ValidationError

from aiops_bot.config import AppConfig, load_config

BASE = {
    "prometheus_url": "http://127.0.0.1:9090",
    "http": {"timeout_seconds": 2.0, "retries": 3, "backoff_base": 0.2},
    "services": [
        {"name": "a", "container": "a", "health_url": "http://127.0.0.1:8001/health"},
        {"name": "b", "container": "b", "health_url": "http://127.0.0.1:8002/health"},
    ],
}


def variant(mutate):
    data = copy.deepcopy(BASE)
    mutate(data)
    return data


def test_valid_config_loads_with_defaults(tmp_path):
    path = tmp_path / "config.yaml"
    path.write_text(yaml.safe_dump(BASE))
    cfg = load_config(path)
    assert cfg.http.retries == 3
    assert cfg.remediation.dry_run is True
    assert [s.name for s in cfg.services] == ["a", "b"]


@pytest.mark.parametrize("retries", [0, 11])
def test_retries_must_be_between_1_and_10(retries):
    with pytest.raises(ValidationError):
        AppConfig.model_validate(variant(lambda d: d["http"].update(retries=retries)))


def test_health_url_requires_scheme():
    data = variant(lambda d: d["services"][1].update(health_url="127.0.0.1:8002/health"))
    with pytest.raises(ValidationError, match="must start with http"):
        AppConfig.model_validate(data)


def test_duplicate_service_names_rejected():
    with pytest.raises(ValidationError, match="duplicate service names"):
        AppConfig.model_validate(variant(lambda d: d["services"][1].update(name="a")))


def test_unknown_keys_rejected():
    with pytest.raises(ValidationError, match="Extra inputs"):
        AppConfig.model_validate(variant(lambda d: d["http"].update(retires=3)))
