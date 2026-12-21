"""Shared test helpers. Every test gets its own temporary data directory and database."""

from __future__ import annotations

import time
import uuid
from pathlib import Path

from app.config import Settings
from app.engine.plan import plan_hash, validate_plan
from app.engine.models import Plan
from app.engine.policy import PolicyEngine
from app.engine.runner import RunEnv
from app.engine.tools import ToolRegistry
from app.store import Store


def make_settings(root: Path, **overrides) -> Settings:
    base = dict(
        data_dir=root,
        db_path=root / "test.db",
        session_ttl_s=3600,
        max_wall_s=10.0,
        max_steps=50,
        parallel_steps=4,
        daily_run_limit=3,
        daily_search_limit=2,
        approval_ttl_s=300.0,
        signin_max_failures=3,
        signin_window_s=900.0,
    )
    base.update(overrides)
    return Settings(**base)


class EngineHarness:
    """Runs plans against a custom tool registry, without the HTTP layer."""

    def __init__(self, tmp: Path, registry: ToolRegistry, **settings_overrides) -> None:
        self.settings = make_settings(tmp, **settings_overrides)
        self.store = Store(self.settings.db_path)
        self.account_id = uuid.uuid4().hex
        self.store.create_account(
            account_id=self.account_id, email=f"{self.account_id}@example.com", password_hash="unused",
            totp_secret="JBSWY3DPEHPK3PXP", recovery_hashes=[], allowed_domains=[], now=time.time(),
        )
        self.registry = registry
        self.env = RunEnv(
            store=self.store,
            settings=self.settings,
            policy=PolicyEngine.from_file(self.settings.policy_path),
            registry=registry,
            account_id=self.account_id,
            allowed_domains=[],
            workspace_root=self.settings.workspaces_dir / self.account_id,
            search_budget=lambda: None,
        )

    def create_run(self, plan_dict: dict) -> str:
        plan = Plan.model_validate(plan_dict)
        validate_plan(plan, self.registry)
        now = time.time()
        run_id = uuid.uuid4().hex
        steps = [{"step_id": s.id, "tool": s.tool, "effect": self.registry.get(s.tool).effect} for s in plan.steps]
        self.store.create_run(
            {
                "id": run_id, "account_id": self.account_id, "goal": "", "plan_json": plan.model_dump_json(),
                "plan_hash": plan_hash(plan), "status": "running", "created_at": now,
                "deadline_ts": now + self.settings.max_wall_s,
            },
            steps,
        )
        return run_id

    def steps(self, run_id: str) -> dict:
        return {s["step_id"]: s for s in self.store.list_steps(run_id)}

    def run(self, run_id: str) -> dict:
        import asyncio

        from app.engine import runner

        asyncio.run(runner.advance(self.env, run_id))
        return self.store.get_run(self.account_id, run_id)

    def decide(self, approval_id: str, decision: str, supplied_hash: str | None = None):
        import asyncio

        from app.engine import runner

        return asyncio.run(runner.decide_approval(self.env, approval_id, decision, supplied_hash, None))

    def cancel(self, run_id: str) -> None:
        import asyncio

        from app.engine import runner

        asyncio.run(runner.cancel(self.env, run_id))
