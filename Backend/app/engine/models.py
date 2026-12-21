"""Plan JSON (plan_version "1"). Plans are data: no code, no scripts, no eval."""

from __future__ import annotations

import re
from typing import Any, Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

MAX_STEPS = 50
STEP_ID_RE = re.compile(r"^[A-Za-z][A-Za-z0-9_]{0,31}$")


class RetryPolicy(BaseModel):
    model_config = ConfigDict(extra="forbid")

    max_attempts: int = Field(default=1, ge=1, le=5)
    backoff_s: float = Field(default=0.5, ge=0, le=60)
    # Reads are retried. Writes are retried only when the step says it is idempotent.
    idempotent: bool = False


class PlanStep(BaseModel):
    model_config = ConfigDict(extra="forbid")

    id: str
    tool: str = Field(min_length=1, max_length=64)
    args: dict[str, Any] = Field(default_factory=dict)
    depends_on: list[str] = Field(default_factory=list, max_length=MAX_STEPS)
    retry: RetryPolicy = Field(default_factory=RetryPolicy)
    timeout_s: float | None = Field(default=None, gt=0, le=300)
    on_failure: Literal["abort", "continue"] = "abort"
    # A plan may ask for more control (an approval), but can never lower it.
    requires_approval: bool = False

    @field_validator("id")
    @classmethod
    def _valid_id(cls, value: str) -> str:
        if not STEP_ID_RE.match(value):
            raise ValueError("step id must start with a letter and use only letters, digits and _ (max 32)")
        return value


class Plan(BaseModel):
    model_config = ConfigDict(extra="forbid")

    plan_version: Literal["1"]
    goal: str = Field(default="", max_length=300)
    steps: list[PlanStep] = Field(min_length=1, max_length=MAX_STEPS)
