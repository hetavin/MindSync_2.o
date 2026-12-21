"""Static validation of a plan. Runs before anything executes."""

from __future__ import annotations

import hashlib
import json

from .errors import PlanError
from .models import Plan
from .refs import RefSyntaxError, find_refs
from .tools import ToolRegistry


def validate_plan(plan: Plan, registry: ToolRegistry) -> dict[str, set[str]]:
    """Check ids, tools, arguments, dependencies and cycles.

    Returns the full dependency map: explicit depends_on plus every step a reference points at.
    Raises PlanError listing all problems found.
    """
    errors: list[str] = []
    ids = [step.id for step in plan.steps]
    for dup in sorted({i for i in ids if ids.count(i) > 1}):
        errors.append(f"duplicate step id '{dup}'")
    known = set(ids)

    deps: dict[str, set[str]] = {}
    for step in plan.steps:
        where = f"step '{step.id}'"
        tool = registry.get(step.tool)
        if tool is None:
            errors.append(f"{where}: unknown tool '{step.tool}'")
        else:
            for name in tool.required:
                if name not in step.args:
                    errors.append(f"{where}: missing required argument '{name}'")
            allowed = set(tool.required) | set(tool.optional)
            for name in step.args:
                if name not in allowed:
                    errors.append(f"{where}: unexpected argument '{name}'")

        needs: set[str] = set()
        for dep in step.depends_on:
            if dep == step.id:
                errors.append(f"{where}: depends on itself")
            elif dep not in known:
                errors.append(f"{where}: depends_on unknown step '{dep}'")
            else:
                needs.add(dep)
        try:
            refs = find_refs(step.args)
        except RefSyntaxError as exc:
            errors.append(f"{where}: {exc}")
            refs = set()
        for ref in sorted(refs):
            if ref == step.id:
                errors.append(f"{where}: references its own output")
            elif ref not in known:
                errors.append(f"{where}: reference to unknown step '{ref}'")
            else:
                needs.add(ref)
        deps[step.id] = needs

    if not errors:
        cycle = _find_cycle(deps)
        if cycle:
            errors.append("dependency cycle: " + " -> ".join(cycle))
    if errors:
        raise PlanError(errors)
    return deps


def _find_cycle(deps: dict[str, set[str]]) -> list[str] | None:
    white, grey, black = 0, 1, 2
    color = {node: white for node in deps}
    stack: list[str] = []

    def visit(node: str) -> list[str] | None:
        color[node] = grey
        stack.append(node)
        for nxt in sorted(deps[node]):
            if color[nxt] == grey:
                return stack[stack.index(nxt):] + [nxt]
            if color[nxt] == white:
                found = visit(nxt)
                if found:
                    return found
        color[node] = black
        stack.pop()
        return None

    for node in sorted(deps):
        if color[node] == white:
            found = visit(node)
            if found:
                return found
    return None


def plan_hash(plan: Plan) -> str:
    canonical = json.dumps(plan.model_dump(mode="json"), sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def plan_preview(plan: Plan, registry: ToolRegistry) -> dict:
    """What a person should see before approving: effect counts and the destructive steps."""
    counts = {"read": 0, "write": 0, "destructive": 0}
    destructive: list[dict] = []
    for step in plan.steps:
        tool = registry.get(step.tool)
        effect = tool.effect if tool else "unknown"
        counts[effect] = counts.get(effect, 0) + 1
        if effect == "destructive":
            destructive.append({"step_id": step.id, "tool": step.tool})
    return {"steps": len(plan.steps), "effects": counts, "destructive_steps": destructive}
