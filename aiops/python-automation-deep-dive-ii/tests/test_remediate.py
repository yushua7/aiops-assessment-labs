import json

import pytest
from docker.errors import NotFound

from aiops_bot.config import RemediationConfig
from aiops_bot.remediate import Remediator


class FakeContainer:
    def __init__(self, name, managed=True):
        self.name = name
        self.labels = {"aiops.managed": "true"} if managed else {}
        self.status = "running"
        self.restarts = 0

    def restart(self, timeout=10):
        self.restarts += 1

    def reload(self):
        pass


class FakeContainers:
    def __init__(self, items):
        self.items = {c.name: c for c in items}

    def get(self, name):
        if name not in self.items:
            raise NotFound(f"No such container: {name}")
        return self.items[name]


class FakeDocker:
    def __init__(self, *items):
        self.containers = FakeContainers(items)


class Clock:
    def __init__(self, t=1_000_000.0):
        self.t = t

    def __call__(self):
        return self.t


@pytest.fixture
def clock():
    return Clock()


@pytest.fixture
def web():
    return FakeContainer("web")


def make(tmp_path, clock, *containers, **overrides):
    settings = {"dry_run": False, "cooldown_seconds": 300, "max_restarts_per_hour": 3,
                "state_file": str(tmp_path / "state.json")}
    settings.update(overrides)
    return Remediator(RemediationConfig(**settings), client=FakeDocker(*containers), clock=clock)


def test_dry_run_never_restarts(tmp_path, clock, web):
    result = make(tmp_path, clock, web, dry_run=True).remediate("web", "test")
    assert result["action"] == "dry-run"
    assert web.restarts == 0
    assert not (tmp_path / "state.json").exists()


def test_restart_is_recorded(tmp_path, clock, web):
    result = make(tmp_path, clock, web).remediate("web", "test")
    assert result["action"] == "restarted" and web.restarts == 1
    state = json.loads((tmp_path / "state.json").read_text())
    assert state["restarts"]["web"] == [clock.t]


def test_cooldown_blocks_then_expires(tmp_path, clock, web):
    r = make(tmp_path, clock, web)
    r.remediate("web", "first")
    clock.t += 60
    second = r.remediate("web", "second")
    assert second["action"] == "suppressed" and "cooldown" in second["detail"]
    clock.t += 300
    assert r.remediate("web", "third")["action"] == "restarted"
    assert web.restarts == 2


def test_hourly_budget(tmp_path, clock, web):
    r = make(tmp_path, clock, web, cooldown_seconds=0, max_restarts_per_hour=3)
    for _ in range(3):
        assert r.remediate("web", "x")["action"] == "restarted"
        clock.t += 10
    blocked = r.remediate("web", "x")
    assert blocked["action"] == "suppressed" and "budget" in blocked["detail"]
    clock.t += 3600
    assert r.remediate("web", "x")["action"] == "restarted"


def test_unmanaged_container_refused(tmp_path, clock):
    lb = FakeContainer("loadgen", managed=False)
    assert make(tmp_path, clock, lb).remediate("loadgen", "x")["action"] == "refused"
    assert lb.restarts == 0


def test_missing_container_skipped(tmp_path, clock):
    assert make(tmp_path, clock).remediate("ghost", "x")["action"] == "skipped"
