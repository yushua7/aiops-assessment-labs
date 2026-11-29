"""Guard-railed container remediation using the Docker SDK."""
import json
import logging
import os
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Callable, Dict, List, Optional, Tuple

import docker
from docker.errors import NotFound

from aiops_bot.config import RemediationConfig
from aiops_bot.logging_setup import kv

log = logging.getLogger("aiops_bot.remediate")
MANAGED_LABEL = "aiops.managed"
HOUR = 3600


class Remediator:
    def __init__(self, cfg: RemediationConfig, client=None, clock: Callable[[], float] = time.time):
        self.cfg = cfg
        self._client = client
        self.clock = clock
        self.state_path = Path(cfg.state_file)

    @property
    def client(self):
        if self._client is None:          # connect lazily: no Docker needed unless we act
            self._client = docker.from_env()
        return self._client

    def _load_state(self) -> Dict:
        if not self.state_path.exists():
            return {"restarts": {}}
        return json.loads(self.state_path.read_text())

    def _save_state(self, state: Dict) -> None:
        self.state_path.parent.mkdir(parents=True, exist_ok=True)
        tmp = self.state_path.with_suffix(".tmp")
        tmp.write_text(json.dumps(state, indent=2))
        os.replace(tmp, self.state_path)  # atomic on POSIX: never a half-written state file

    def check_guardrails(self, history: List[float], now: float) -> Tuple[bool, str, List[float]]:
        """Return (allowed, reason, recent_history)."""
        recent = [t for t in history if now - t < HOUR]
        if recent and now - max(recent) < self.cfg.cooldown_seconds:
            remaining = int(self.cfg.cooldown_seconds - (now - max(recent)))
            return False, f"cooldown active ({remaining}s remaining)", recent
        if len(recent) >= self.cfg.max_restarts_per_hour:
            return False, (f"restart budget exhausted ({len(recent)}/"
                           f"{self.cfg.max_restarts_per_hour} in last hour)"), recent
        return True, "ok", recent

    def remediate(self, container_name: str, reason: str, dry_run: Optional[bool] = None) -> Dict:
        dry_run = self.cfg.dry_run if dry_run is None else dry_run
        now = self.clock()
        result = {
            "container": container_name,
            "reason": reason,
            "dry_run": dry_run,
            "decided_at": datetime.fromtimestamp(now, tz=timezone.utc).isoformat(timespec="seconds"),
        }
        try:
            container = self.client.containers.get(container_name)
        except NotFound:
            return self._finish(result, "skipped", "container not found")

        if container.labels.get(MANAGED_LABEL) != "true":
            return self._finish(result, "refused", f"container lacks label {MANAGED_LABEL}=true")

        state = self._load_state()
        allowed, why, recent = self.check_guardrails(state["restarts"].get(container_name, []), now)
        if not allowed:
            return self._finish(result, "suppressed", why)

        if dry_run:
            return self._finish(result, "dry-run", "would restart container (dry-run)")

        container.restart(timeout=5)
        container.reload()
        recent.append(now)
        state["restarts"][container_name] = recent
        self._save_state(state)
        return self._finish(result, "restarted", f"container status after restart: {container.status}")

    def _finish(self, result: Dict, action: str, detail: str) -> Dict:
        result.update(action=action, detail=detail)
        level = logging.WARNING if action in ("refused", "skipped", "suppressed") else logging.INFO
        log.log(level, "remediation action", extra=kv(**result))
        return result
