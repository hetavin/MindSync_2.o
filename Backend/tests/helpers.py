"""Shared test helpers. Every test gets its own temporary data directory and database."""

from __future__ import annotations

import atexit
import os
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

# Set MINDSYNC_TEST_DATABASE_URL to run the suite against PostgreSQL.
# Each test then gets its own schema, and the schemas are dropped at exit.
_TEST_PG_SCHEMAS: list[tuple[str, str]] = []


def _test_database() -> dict:
    url = os.environ.get("MINDSYNC_TEST_DATABASE_URL")
    if not url:
        return {}
    schema = "mt_" + uuid.uuid4().hex[:16]
    _TEST_PG_SCHEMAS.append((url, schema))
    # Each database call crosses the network, so the 10 s test budget is too tight.
    return {"database_url": url, "database_schema": schema, "max_wall_s": 300.0}


def _drop_test_schemas() -> None:
    if not _TEST_PG_SCHEMAS:
        return
    import psycopg
    from psycopg import sql

    for url, schema in _TEST_PG_SCHEMAS:
        with psycopg.connect(url, autocommit=True, connect_timeout=30) as conn:
            conn.execute(sql.SQL("DROP SCHEMA IF EXISTS {} CASCADE").format(sql.Identifier(schema)))


atexit.register(_drop_test_schemas)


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
    base.update(_test_database())
    base.update(overrides)
    return Settings(**base)


class EngineHarness:
    """Runs plans against a custom tool registry, without the HTTP layer."""

    def __init__(self, tmp: Path, registry: ToolRegistry, **settings_overrides) -> None:
        self.settings = make_settings(tmp, **settings_overrides)
        self.store = Store(self.settings.db_path, database_url=self.settings.database_url,
                           schema=self.settings.database_schema)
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
