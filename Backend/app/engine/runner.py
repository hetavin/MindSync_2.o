"""The execution engine: validate, gate, run the DAG, retry, wait for approvals, persist every transition.

State lives in the store. `advance` is safe to call again at any time: it picks up from the saved state,
keeps succeeded steps, and never runs a step twice unless it is interrupted and marked as needing a re-run.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import random
import re
import time
import uuid
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

from ..config import Settings
from ..store import Store
from .errors import Conflict, NotFound, PermanentError, TransientError
from .models import Plan, PlanStep
from .plan import validate_plan
from .policy import PolicyEngine
from .refs import resolve
from .tools import Tool, ToolContext, ToolRegistry

TERMINAL_STEP = frozenset({"succeeded", "failed", "skipped", "cancelled"})
TERMINAL_RUN = frozenset({"succeeded", "failed", "cancelled"})
_REDACT = re.compile(r"(key=)[^&\s'\"]+")
_locks: dict[str, asyncio.Lock] = {}


def args_hash(args: dict) -> str:
    canonical = json.dumps(args, sort_keys=True, separators=(",", ":"), default=str)
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def err_text(exc: BaseException) -> str:
    """Error text for storage and logs. API keys in URLs are redacted."""
    text = str(exc) or type(exc).__name__
    return _REDACT.sub(r"\1REDACTED", text)[:300]


def _lock(run_id: str) -> asyncio.Lock:
    lock = _locks.get(run_id)
    if lock is None:
        lock = _locks[run_id] = asyncio.Lock()
    return lock


@dataclass
class RunEnv:
    store: Store
    settings: Settings
    policy: PolicyEngine
    registry: ToolRegistry
    account_id: str
    allowed_domains: list[str]
    workspace_root: Path
    search_budget: Callable[[], None]

    def tool_context(self) -> ToolContext:
        return ToolContext(
            account_id=self.account_id,
            workspace_root=self.workspace_root,
            search_key=self.settings.google_cse_key,
            search_cx=self.settings.google_cse_cx,
            search_budget=self.search_budget,
        )

    def event(self, run_id: str, type_: str, data: dict) -> None:
        self.store.add_event(self.account_id, run_id, type_, data, time.time())


def _load_run(env: RunEnv, run_id: str) -> dict:
    run = env.store.get_run(env.account_id, run_id)
    if run is None:
        raise NotFound("run not found")
    return run


async def advance(env: RunEnv, run_id: str) -> None:
    """Run every step that can run now. Returns when the run finishes or is waiting for approval."""
    async with _lock(run_id):
        await _advance_locked(env, run_id)


async def _advance_locked(env: RunEnv, run_id: str) -> None:
    run = _load_run(env, run_id)
    if run["status"] in TERMINAL_RUN:
        return
    now = time.time()
    if run["status"] == "waiting_approval":
        # Time spent waiting for a person does not count against the run's wall-time budget.
        env.store.set_run_deadline(run_id, now + env.settings.max_wall_s)
    env.store.set_run_status(run_id, "running", now)

    plan = Plan.model_validate_json(run["plan_json"])
    deps = validate_plan(plan, env.registry)
    by_id = {step.id: step for step in plan.steps}

    while True:
        run = _load_run(env, run_id)
        if run["status"] == "cancelled":
            return
        now = time.time()
        if now > run["deadline_ts"]:
            _abort(env, run_id, "wall-time budget exceeded", now)
            return

        steps = {s["step_id"]: s for s in env.store.list_steps(run_id)}
        if _settle_approvals(env, run_id, steps, by_id, now) == "abort":
            _abort(env, run_id, "a step's approval was denied or expired", now)
            return
        steps = {s["step_id"]: s for s in env.store.list_steps(run_id)}
        _skip_blocked(env, run_id, steps, deps, now)
        steps = {s["step_id"]: s for s in env.store.list_steps(run_id)}

        ready = _ready(env, run_id, plan, steps, deps)
        if not ready:
            break
        outputs = {sid: s["output"] for sid, s in steps.items() if s["status"] == "succeeded"}
        batch = ready[: env.settings.parallel_steps]
        outcomes = await asyncio.gather(
            *(_guarded(env, run_id, step, outputs) for step in batch)
        )
        if "abort" in outcomes:
            _abort(env, run_id, "a required step failed", time.time())
            return

    _finalize(env, run_id)


def _settle_approvals(env: RunEnv, run_id: str, steps: dict, by_id: dict[str, PlanStep], now: float) -> str | None:
    """Mark steps whose approval was denied or has expired. Returns 'abort' if the step's policy says abort."""
    for sid, step in steps.items():
        if step["status"] != "waiting_approval":
            continue
        ap = env.store.latest_approval(run_id, sid)
        if ap is None:
            continue
        if ap["status"] == "pending" and ap["expires_at"] <= now:
            env.store.set_approval(ap["id"], status="expired", decided_at=now, reason="no answer before expiry")
            env.event(run_id, "approval.expired", {"approval_id": ap["id"], "step_id": sid})
            ap = {**ap, "status": "expired"}
        if ap["status"] in ("denied", "expired"):
            env.store.update_step(run_id, sid, status="skipped", reason=f"approval {ap['status']}", finished_at=now)
            env.event(run_id, "step.skipped", {"step_id": sid, "reason": f"approval {ap['status']}"})
            if by_id[sid].on_failure == "abort":
                return "abort"
    return None


def _skip_blocked(env: RunEnv, run_id: str, steps: dict, deps: dict[str, set[str]], now: float) -> None:
    """Skip pending steps whose dependencies failed, were skipped or were cancelled (repeats until stable)."""
    changed = True
    while changed:
        changed = False
        for sid, step in steps.items():
            if step["status"] != "pending":
                continue
            if any(steps[d]["status"] in ("failed", "skipped", "cancelled") for d in deps[sid]):
                env.store.update_step(run_id, sid, status="skipped", reason="a dependency did not succeed", finished_at=now)
                env.event(run_id, "step.skipped", {"step_id": sid, "reason": "a dependency did not succeed"})
                steps[sid] = {**step, "status": "skipped"}
                changed = True


def _ready(env: RunEnv, run_id: str, plan: Plan, steps: dict, deps: dict[str, set[str]]) -> list[PlanStep]:
    ready: list[PlanStep] = []
    for pstep in plan.steps:
        status = steps[pstep.id]["status"]
        if status == "pending" and all(steps[d]["status"] == "succeeded" for d in deps[pstep.id]):
            ready.append(pstep)
        elif status == "waiting_approval":
            ap = env.store.latest_approval(run_id, pstep.id)
            if ap and ap["status"] == "approved" and ap["used_at"] is None:
                ready.append(pstep)
    return ready


async def _guarded(env: RunEnv, run_id: str, pstep: PlanStep, outputs: dict) -> str:
    try:
        return await _run_step(env, run_id, pstep, outputs)
    except Exception as exc:  # an engine bug must fail one step, not the whole process
        return await _fail(env, run_id, pstep, f"internal error: {type(exc).__name__}")


async def _run_step(env: RunEnv, run_id: str, pstep: PlanStep, outputs: dict) -> str:
    """Returns 'ok', 'wait', 'fail' or 'abort'."""
    tool = env.registry.get(pstep.tool)
    if tool is None:  # cannot happen after validation; kept as a safety net
        return await _fail(env, run_id, pstep, f"unknown tool '{pstep.tool}'")
    try:
        args = resolve(pstep.args, outputs)
    except PermanentError as exc:
        return await _fail(env, run_id, pstep, f"unresolved reference: {err_text(exc)}")

    h = args_hash(args)
    now = time.time()
    decision = env.policy.decide(
        {"account": {"id": env.account_id, "allowed_domains": env.allowed_domains},
         "args": args, "tool": {"name": tool.name, "effect": tool.effect}},
        tool.name, tool.effect, requires_approval=pstep.requires_approval,
    )
    env.event(run_id, "policy.decision", {
        "step_id": pstep.id, "tool": tool.name, "effect": tool.effect, "action": decision.action,
        "rule_id": decision.rule_id, "reason": decision.reason, "args_hash": h,
    })
    if decision.action == "deny":
        return await _fail(env, run_id, pstep, f"denied by policy: {decision.reason}")

    if decision.action == "require_approval":
        ap = env.store.latest_approval(run_id, pstep.id)
        if ap and ap["status"] == "approved" and ap["args_hash"] == h and ap["used_at"] is None:
            env.store.set_approval(ap["id"], used_at=now)  # single use
            env.event(run_id, "approval.used", {"approval_id": ap["id"], "step_id": pstep.id})
        else:
            still_waiting = ap and ap["status"] == "pending" and ap["args_hash"] == h and ap["expires_at"] > now
            if not still_waiting:
                if ap and ap["status"] == "pending":
                    env.store.set_approval(ap["id"], status="superseded", decided_at=now, reason="arguments changed")
                _request_approval(env, run_id, pstep, tool, args, h, now)
            env.store.update_step(run_id, pstep.id, status="waiting_approval",
                                  reason=f"needs approval ({decision.rule_id})")
            env.event(run_id, "step.waiting_approval", {"step_id": pstep.id, "rule_id": decision.rule_id})
            return "wait"

    env.store.update_step(run_id, pstep.id, status="running", started_at=now, reason=None, error=None)
    env.event(run_id, "step.running", {"step_id": pstep.id, "tool": tool.name})
    ok, output, error = await _execute(env, run_id, tool, pstep, args)
    if ok:
        env.store.update_step(run_id, pstep.id, status="succeeded", output=output, finished_at=time.time())
        env.event(run_id, "step.succeeded", {"step_id": pstep.id})
        return "ok"
    return await _fail(env, run_id, pstep, error or "failed")


def _request_approval(env: RunEnv, run_id: str, pstep: PlanStep, tool: Tool, args: dict, h: str, now: float) -> None:
    approval_id = uuid.uuid4().hex
    expires_at = now + env.settings.approval_ttl_s
    env.store.create_approval({
        "id": approval_id, "account_id": env.account_id, "run_id": run_id, "step_id": pstep.id,
        "tool": tool.name, "resolved_args": args, "args_hash": h, "requested_at": now, "expires_at": expires_at,
    })
    env.event(run_id, "approval.requested", {
        "approval_id": approval_id, "step_id": pstep.id, "tool": tool.name, "args_hash": h, "expires_at": expires_at,
    })


async def _execute(env: RunEnv, run_id: str, tool: Tool, pstep: PlanStep, args: dict) -> tuple[bool, dict | None, str | None]:
    retry = pstep.retry
    can_retry = tool.effect == "read" or retry.idempotent  # writes are retried only when marked idempotent
    max_attempts = retry.max_attempts if can_retry else 1
    timeout = pstep.timeout_s or tool.timeout_s
    attempt = 0
    while True:
        attempt += 1
        env.store.update_step(run_id, pstep.id, attempts=attempt)
        try:
            output = await asyncio.wait_for(tool.fn(env.tool_context(), **args), timeout=timeout)
            if not isinstance(output, dict):
                output = {"value": output}
            return True, output, None
        except PermanentError as exc:
            return False, None, err_text(exc)
        except (TransientError, asyncio.TimeoutError) as exc:
            reason = "timed out" if isinstance(exc, asyncio.TimeoutError) else err_text(exc)
            if attempt >= max_attempts:
                return False, None, f"{reason} (after {attempt} attempt{'s' if attempt != 1 else ''})"
            delay = retry.backoff_s * (2 ** (attempt - 1))
            delay += random.uniform(0, delay * 0.2)  # jitter
            env.event(run_id, "step.retry", {"step_id": pstep.id, "attempt": attempt, "reason": reason,
                                             "delay_s": round(delay, 3)})
            await asyncio.sleep(delay)
        except Exception as exc:  # unexpected failure inside a tool: do not retry
            return False, None, f"{type(exc).__name__}: {err_text(exc)}"


async def _fail(env: RunEnv, run_id: str, pstep: PlanStep, error: str) -> str:
    env.store.update_step(run_id, pstep.id, status="failed", error=error, finished_at=time.time())
    env.event(run_id, "step.failed", {"step_id": pstep.id, "error": error})
    return "abort" if pstep.on_failure == "abort" else "fail"


def _abort(env: RunEnv, run_id: str, reason: str, now: float) -> None:
    for step in env.store.list_steps(run_id):
        if step["status"] in ("pending", "waiting_approval"):
            env.store.update_step(run_id, step["step_id"], status="skipped", reason="run aborted", finished_at=now)
    for ap in env.store.approvals_for_run(run_id):
        if ap["status"] == "pending":
            env.store.set_approval(ap["id"], status="cancelled", decided_at=now, reason="run aborted")
    env.store.set_run_status(run_id, "failed", now, error=reason)
    env.event(run_id, "run.aborted", {"reason": reason})


def _finalize(env: RunEnv, run_id: str) -> None:
    steps = env.store.list_steps(run_id)
    statuses = {s["status"] for s in steps}
    if "waiting_approval" in statuses:
        status, error = "waiting_approval", None
    elif statuses == {"succeeded"}:
        status, error = "succeeded", None
    else:
        status, error = "failed", "one or more steps did not succeed"
    now = time.time()
    env.store.set_run_status(run_id, status, now, error=error)
    env.event(run_id, "run.finished", {"status": status})


async def cancel(env: RunEnv, run_id: str) -> None:
    async with _lock(run_id):
        run = _load_run(env, run_id)
        if run["status"] in TERMINAL_RUN:
            return
        now = time.time()
        env.store.set_run_status(run_id, "cancelled", now, error="cancelled by the user")
        for step in env.store.list_steps(run_id):
            if step["status"] not in TERMINAL_STEP:
                env.store.update_step(run_id, step["step_id"], status="cancelled", reason="run cancelled", finished_at=now)
        for ap in env.store.approvals_for_run(run_id):
            if ap["status"] == "pending":
                env.store.set_approval(ap["id"], status="cancelled", decided_at=now, reason="run cancelled")
        env.event(run_id, "run.cancelled", {})


async def decide_approval(env: RunEnv, approval_id: str, decision: str, supplied_hash: str | None,
                          reason: str | None) -> str:
    """Approve or deny one request. Returns the run id after the run has moved on."""
    ap = env.store.approval(env.account_id, approval_id)
    if ap is None:
        raise NotFound("approval not found")
    run_id = ap["run_id"]
    async with _lock(run_id):
        ap = env.store.approval(env.account_id, approval_id)
        now = time.time()
        if ap["status"] != "pending":
            raise Conflict(f"approval is already {ap['status']}")
        if ap["expires_at"] <= now:
            env.store.set_approval(approval_id, status="expired", decided_at=now, reason="no answer before expiry")
            raise Conflict("approval has expired")
        if decision == "approve":
            if supplied_hash != ap["args_hash"]:
                raise Conflict("the arguments changed since this approval was requested; a new approval is needed")
            env.store.set_approval(approval_id, status="approved", decided_at=now,
                                   decided_by=env.account_id, reason=reason)
            env.event(run_id, "approval.approved", {"approval_id": approval_id, "step_id": ap["step_id"]})
        else:
            env.store.set_approval(approval_id, status="denied", decided_at=now,
                                   decided_by=env.account_id, reason=reason)
            env.event(run_id, "approval.denied", {"approval_id": approval_id, "step_id": ap["step_id"]})
    await advance(env, run_id)
    return run_id
