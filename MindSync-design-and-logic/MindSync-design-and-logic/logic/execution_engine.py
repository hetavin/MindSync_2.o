"""
Minimal reference Execution Engine for LLM-generated plan JSON.

Flow:  validate -> resolve {{refs}} -> policy gate -> run DAG (parallel,
retries, timeouts) -> persist every transition -> return a run report.

The LLM only PLANS. This engine is a deterministic interpreter: it can call
only tools that are registered, with args that pass validation.

Stdlib only, Python 3.10+.   Run the demo:  python execution_engine.py
"""
from __future__ import annotations

import asyncio
import inspect
import json
import re
import tempfile
import uuid
from collections import Counter
from dataclasses import dataclass
from pathlib import Path
from typing import Any, Awaitable, Callable

# --------------------------------------------------------------------------
# 1. Tool registry: the ONLY things a plan is allowed to call
# --------------------------------------------------------------------------


class PermanentError(Exception):
    """Raise from a tool when retrying cannot help (bad input, 4xx, auth)."""


class PlanError(Exception):
    def __init__(self, errors: list[str]):
        super().__init__("; ".join(errors))
        self.errors = errors


@dataclass
class Tool:
    name: str
    fn: Callable[..., Awaitable[Any]]
    required: tuple[str, ...] = ()
    effect: str = "read"  # read | write | destructive
    timeout_s: float = 30.0


REGISTRY: dict[str, Tool] = {}


def tool(name: str, required: tuple[str, ...] = (), effect: str = "read", timeout_s: float = 30.0):
    def deco(fn):
        REGISTRY[name] = Tool(name, fn, required, effect, timeout_s)
        return fn

    return deco


# --------------------------------------------------------------------------
# 2. Plan validation (static: nothing has run yet)
# --------------------------------------------------------------------------

REF = re.compile(r"\{\{\s*steps\.([\w-]+)\.output((?:\.[\w-]+)*)\s*\}\}")


def refs_in(value: Any) -> set[str]:
    """Step ids referenced by {{steps.<id>.output...}} templates."""
    if isinstance(value, str):
        return {m.group(1) for m in REF.finditer(value)}
    if isinstance(value, dict):
        value = list(value.values())
    if isinstance(value, list):
        return set().union(*[refs_in(v) for v in value])
    return set()


def step_deps(step: dict) -> set[str]:
    # explicit depends_on + implicit deps created by references
    return set(step.get("depends_on", [])) | refs_in(step.get("args", {}))


def validate(plan: dict) -> list[str]:
    steps = plan.get("steps")
    if not isinstance(steps, list) or not steps:
        return ["plan.steps must be a non-empty list"]
    errors: list[str] = []
    ids = [s.get("id") for s in steps]
    for dup in {i for i in ids if ids.count(i) > 1}:
        errors.append(f"duplicate step id: {dup}")
    known = {i for i in ids if i}
    for s in steps:
        sid = s.get("id")
        if not sid:
            errors.append(f"step without id: {s}")
            continue
        t = REGISTRY.get(s.get("tool"))
        if t is None:
            errors.append(f"{sid}: unknown tool '{s.get('tool')}'")
        else:
            args = s.get("args", {})
            for k in t.required:
                if k not in args:
                    errors.append(f"{sid}: missing arg '{k}' for {t.name}")
            params = inspect.signature(t.fn).parameters
            if not any(p.kind is p.VAR_KEYWORD for p in params.values()):
                for k in args:
                    if k not in params:
                        errors.append(f"{sid}: unexpected arg '{k}' for {t.name}")
        for d in step_deps(s):
            if d not in known:
                errors.append(f"{sid}: depends on unknown step '{d}'")

    # cycle check (Kahn's algorithm)
    waiting = {s["id"]: step_deps(s) & known for s in steps if s.get("id")}
    queue = [k for k, v in waiting.items() if not v]
    done = 0
    while queue:
        n = queue.pop()
        done += 1
        for k, v in waiting.items():
            if n in v:
                v.discard(n)
                if not v:
                    queue.append(k)
    if done < len(waiting):
        errors.append("dependency cycle detected")
    return errors


# --------------------------------------------------------------------------
# 3. Reference resolution: data flows between steps only through templates
#    (no eval, no code execution)
# --------------------------------------------------------------------------


def _lookup(outputs: dict, m: re.Match) -> Any:
    cur = outputs[m.group(1)]
    for key in filter(None, m.group(2).split(".")):
        cur = cur[int(key)] if isinstance(cur, list) else cur[key]
    return cur


def resolve(value: Any, outputs: dict) -> Any:
    if isinstance(value, str):
        whole = REF.fullmatch(value.strip())
        if whole:  # "{{...}}" on its own keeps the original type
            return _lookup(outputs, whole)
        return REF.sub(lambda m: str(_lookup(outputs, m)), value)
    if isinstance(value, dict):
        return {k: resolve(v, outputs) for k, v in value.items()}
    if isinstance(value, list):
        return [resolve(v, outputs) for v in value]
    return value


# --------------------------------------------------------------------------
# 4. The engine
# --------------------------------------------------------------------------

Approver = Callable[[dict, dict], Awaitable[bool]]


class Engine:
    def __init__(self, state_dir: str | Path, max_parallel: int = 4, approve: Approver | None = None):
        self.dir = Path(state_dir)
        self.dir.mkdir(parents=True, exist_ok=True)
        self.max_parallel = max_parallel
        self.approve = approve

    # ---- persistence: snapshot + append-only event log -------------------
    def _load(self, run_id: str) -> dict:
        p = self.dir / f"{run_id}.state.json"
        if not p.exists():
            return {}
        saved = json.loads(p.read_text())
        # resume: keep only finished work, redo everything else
        return {k: v for k, v in saved.items() if v["status"] == "succeeded"}

    def _set(self, run_id: str, state: dict, sid: str, **fields: Any) -> None:
        state[sid] = {**state.get(sid, {}), **fields}
        with (self.dir / f"{run_id}.events.jsonl").open("a") as f:
            f.write(json.dumps({"step": sid, **fields}, default=str) + "\n")
        (self.dir / f"{run_id}.state.json").write_text(json.dumps(state, default=str, indent=2))

    # ---- scheduler -------------------------------------------------------
    async def run(self, plan: dict, run_id: str | None = None) -> dict:
        errors = validate(plan)
        if errors:
            raise PlanError(errors)
        run_id = run_id or uuid.uuid4().hex[:8]
        self.sem = asyncio.Semaphore(self.max_parallel)
        state = self._load(run_id)
        steps = {s["id"]: s for s in plan["steps"]}
        deps = {sid: step_deps(s) for sid, s in steps.items()}
        running: dict[str, asyncio.Task] = {}
        aborted = False

        while True:
            progressed = False
            for sid, step in steps.items():
                if sid in state or sid in running:
                    continue
                dep_status = [state.get(d, {}).get("status") for d in deps[sid]]
                if any(s in ("failed", "skipped") for s in dep_status):
                    self._set(run_id, state, sid, status="skipped", error="upstream step did not succeed")
                    progressed = True
                elif not aborted and all(s == "succeeded" for s in dep_status):
                    self._set(run_id, state, sid, status="running")
                    running[sid] = asyncio.create_task(self._run_step(run_id, state, step))
                    progressed = True
            if not running:
                if progressed:
                    continue  # skips may unblock more skips
                break
            done, _ = await asyncio.wait(running.values(), return_when=asyncio.FIRST_COMPLETED)
            for sid in [k for k, t in running.items() if t in done]:
                running.pop(sid)
                if state[sid]["status"] == "failed" and steps[sid].get("on_failure", "abort") == "abort":
                    aborted = True  # stop launching new steps; let running ones finish

        for sid in steps:
            if sid not in state:
                self._set(run_id, state, sid, status="cancelled")
        ok = all(v["status"] == "succeeded" for v in state.values())
        return {"run_id": run_id, "ok": ok, "steps": state}

    # ---- one step: resolve -> policy -> retry/timeout -> record ----------
    async def _run_step(self, run_id: str, state: dict, step: dict) -> None:
        sid, t = step["id"], REGISTRY[step["tool"]]
        outputs = {k: v["output"] for k, v in state.items() if v["status"] == "succeeded"}
        try:
            args = resolve(step.get("args", {}), outputs)
        except (KeyError, IndexError, TypeError, ValueError) as e:
            return self._set(run_id, state, sid, status="failed", error=f"bad reference: {e!r}")

        if t.effect == "destructive" and not (self.approve and await self.approve(step, args)):
            return self._set(run_id, state, sid, status="skipped", error="approval denied")

        retry = step.get("retry", {})
        # never blindly retry side effects: only reads, or steps marked idempotent
        attempts = retry.get("max_attempts", 1) if (t.effect == "read" or retry.get("idempotent")) else 1
        backoff = retry.get("backoff_s", 0.5)
        error, attempt = "", 0
        for attempt in range(1, attempts + 1):
            try:
                async with self.sem:
                    out = await asyncio.wait_for(t.fn(**args), step.get("timeout_s", t.timeout_s))
                return self._set(run_id, state, sid, status="succeeded", output=out, attempts=attempt)
            except PermanentError as e:
                error = f"PermanentError: {e}"
                break
            except Exception as e:  # transient: back off and retry
                error = f"{type(e).__name__}: {e}"
                if attempt < attempts:
                    await asyncio.sleep(backoff * 2 ** (attempt - 1))
        self._set(run_id, state, sid, status="failed", error=error, attempts=attempt)


# --------------------------------------------------------------------------
# Demo: fake tools + a plan like the one an LLM planner would emit
# --------------------------------------------------------------------------

CALLS: Counter = Counter()
PUBLISH_OK = {"v": False}
_flaky = {"n": 0}


@tool("http.get", required=("url",))
async def http_get(url: str):
    CALLS["http.get"] += 1
    await asyncio.sleep(0.05)
    return {"url": url, "items": ["alpha", "beta", "gamma"]}


@tool("llm.summarize", required=("text",))
async def summarize(text: str):
    CALLS["llm.summarize"] += 1
    await asyncio.sleep(0.05)
    return {"summary": f"summary of '{text}'"}


@tool("flaky.lookup", required=("key",))
async def flaky_lookup(key: str):
    CALLS["flaky.lookup"] += 1
    _flaky["n"] += 1
    if _flaky["n"] <= 2:
        raise ConnectionError("upstream hiccup")
    return {"value": key.upper()}


@tool("fs.write", required=("path", "content"), effect="write")
async def fs_write(path: str, content: str):
    CALLS["fs.write"] += 1
    return {"path": path, "bytes": len(content)}


@tool("net.publish", required=("path",), effect="write")
async def publish(path: str):
    CALLS["net.publish"] += 1
    if not PUBLISH_OK["v"]:
        raise PermanentError("publish credentials missing")
    return {"url": f"https://example.com/{path}"}


@tool("fs.delete", required=("path",), effect="destructive")
async def fs_delete(path: str):
    CALLS["fs.delete"] += 1
    return {"deleted": path}


PLAN = {
    "plan_version": "1",
    "goal": "Fetch data, summarise, write report, publish, clean up",
    "steps": [
        {"id": "fetch", "tool": "http.get", "args": {"url": "https://example.com/data"}},
        {"id": "sum", "tool": "llm.summarize", "args": {"text": "first item: {{steps.fetch.output.items.0}}"}},
        {"id": "lookup", "tool": "flaky.lookup", "args": {"key": "{{steps.fetch.output.items.1}}"},
         "retry": {"max_attempts": 4, "backoff_s": 0.05}},
        {"id": "report", "tool": "fs.write",
         "args": {"path": "report.md", "content": "{{steps.sum.output.summary}} / {{steps.lookup.output.value}}"}},
        {"id": "publish", "tool": "net.publish", "args": {"path": "{{steps.report.output.path}}"},
         "on_failure": "continue"},
        {"id": "announce", "tool": "fs.write",
         "args": {"path": "announce.txt", "content": "Live at {{steps.publish.output.url}}"}},
        {"id": "cleanup", "tool": "fs.delete", "args": {"path": "tmp/"}, "depends_on": ["report"]},
    ],
}

BAD_PLAN = {
    "steps": [
        {"id": "a", "tool": "rm.everything", "args": {}},
        {"id": "b", "tool": "fs.write", "args": {"path": "x"}, "depends_on": ["zzz"]},
        {"id": "c", "tool": "http.get", "args": {"url": "u", "evil": 1}, "depends_on": ["d"]},
        {"id": "d", "tool": "http.get", "args": {"url": "u"}, "depends_on": ["c"]},
    ]
}


def show(report: dict) -> None:
    print(f"  ok={report['ok']}")
    for sid, s in report["steps"].items():
        print(f"  {sid:<9}{s['status']:<10}attempts={s.get('attempts', '-')}  {s.get('error', '')}")


async def main() -> None:
    tmp = tempfile.mkdtemp(prefix="engine-")

    async def deny(step, args):
        return False

    async def allow(step, args):
        return True

    print("== 1. invalid plan is rejected before anything runs ==")
    try:
        await Engine(tmp).run(BAD_PLAN)
    except PlanError as e:
        for err in e.errors:
            print("  -", err)

    print("\n== 2. run 1: publish creds missing, delete not approved ==")
    show(await Engine(tmp, approve=deny).run(PLAN, run_id="demo"))

    print("\n== 3. run 2: SAME run_id resumes - only unfinished steps execute ==")
    PUBLISH_OK["v"] = True
    show(await Engine(tmp, approve=allow).run(PLAN, run_id="demo"))
    print("  tool calls in total:", dict(CALLS))


if __name__ == "__main__":
    asyncio.run(main())
