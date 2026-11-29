"""Strictly validated configuration for aiops-bot."""
from pathlib import Path
from typing import List, Union

import yaml
from pydantic import BaseModel, ConfigDict, Field, field_validator, model_validator


class StrictModel(BaseModel):
    # Reject unknown keys: a typo such as 'retires' must fail loudly, not be ignored.
    model_config = ConfigDict(extra="forbid")


class HttpConfig(StrictModel):
    timeout_seconds: float = Field(2.0, gt=0, le=30)
    retries: int = Field(3, ge=1, le=10)
    backoff_base: float = Field(0.2, gt=0, le=5)


class ServiceTarget(StrictModel):
    name: str = Field(min_length=1)
    container: str = Field(min_length=1)
    health_url: str

    @field_validator("health_url")
    @classmethod
    def _check_scheme(cls, value: str) -> str:
        if not value.startswith(("http://", "https://")):
            raise ValueError("health_url must start with http:// or https://")
        return value


class AnomalyConfig(StrictModel):
    window: int = Field(12, ge=5)
    z_threshold: float = Field(3.0, gt=0)
    min_latency_seconds: float = Field(0.5, ge=0)
    error_rate_threshold: float = Field(0.2, gt=0, le=1)


class RemediationConfig(StrictModel):
    dry_run: bool = True
    cooldown_seconds: int = Field(300, ge=0)
    max_restarts_per_hour: int = Field(3, ge=1)
    state_file: str = "state/remediation.json"


class AppConfig(StrictModel):
    prometheus_url: str
    http: HttpConfig = Field(default_factory=HttpConfig)
    services: List[ServiceTarget] = Field(min_length=1)
    anomaly: AnomalyConfig = Field(default_factory=AnomalyConfig)
    remediation: RemediationConfig = Field(default_factory=RemediationConfig)

    @model_validator(mode="after")
    def _unique_names(self):
        names = [s.name for s in self.services]
        dupes = sorted({n for n in names if names.count(n) > 1})
        if dupes:
            raise ValueError(f"duplicate service names: {dupes}")
        return self


def load_config(path: Union[str, Path]) -> AppConfig:
    with open(path, encoding="utf-8") as fh:
        data = yaml.safe_load(fh) or {}
    return AppConfig.model_validate(data)
