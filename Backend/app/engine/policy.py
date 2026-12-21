"""Policy gate. Deterministic rules only, no model. Deny beats approval, approval beats allow, default deny.

Rules are data (policy_rules.json). Conditions use a fixed set of operators. Nothing is evaluated as code.
"""

from __future__ import annotations

import json
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.parse import urlparse

ACTIONS = ("allow", "deny", "require_approval")
MISSING = object()


@dataclass(frozen=True)
class Decision:
    action: str
    rule_id: str | None
    reason: str


def _get(ctx: dict, path: str) -> Any:
    current: Any = ctx
    for segment in path.split("."):
        if isinstance(current, dict) and segment in current:
            current = current[segment]
        else:
            return MISSING
    return current


def _safe_relpath(value: Any) -> bool:
    if not isinstance(value, str) or not value or value.startswith(("/", "\\")) or ":" in value or "\x00" in value:
        return False
    return all(part not in ("", ".", "..") for part in value.replace("\\", "/").split("/"))


def _host(url: Any) -> str | None:
    if not isinstance(url, str):
        return None
    try:
        return (urlparse(url).hostname or "").lower() or None
    except ValueError:
        return None


def _holds(cond: dict, ctx: dict) -> bool:
    op = cond["op"]
    if op in ("host_in_ref", "host_not_in_ref"):
        allowed = _get(ctx, cond["value_ref"])
        allowed = [str(item).lower() for item in allowed] if isinstance(allowed, list) else []
        host = _host(_get(ctx, cond["path"]))
        inside = host is not None and host in allowed
        return inside if op == "host_in_ref" else not inside
    value = _get(ctx, cond["path"])
    if value is MISSING:
        return False
    if op == "eq":
        return value == cond["value"]
    if op == "in":
        return value in cond["value"]
    if op == "startswith":
        return isinstance(value, str) and value.startswith(cond["value"])
    if op == "safe_relpath":
        return _safe_relpath(value)
    if op in ("lt", "le", "gt", "ge"):
        if not isinstance(value, (int, float)) or isinstance(value, bool):
            return False
        target = cond["value"]
        return {"lt": value < target, "le": value <= target, "gt": value > target, "ge": value >= target}[op]
    return False


OPS = {"eq", "in", "startswith", "safe_relpath", "lt", "le", "gt", "ge", "host_in_ref", "host_not_in_ref"}


class PolicyEngine:
    def __init__(self, rules: list[dict]) -> None:
        seen: set[str] = set()
        self.rules: list[dict] = []
        for rule in rules:
            rid = rule.get("id")
            if not isinstance(rid, str) or not rid or rid in seen:
                raise ValueError(f"rule id missing or duplicated: {rid!r}")
            seen.add(rid)
            if rule.get("action") not in ACTIONS:
                raise ValueError(f"rule {rid}: action must be one of {ACTIONS}")
            if not set(rule.get("match", {})) <= {"tool", "effect"}:
                raise ValueError(f"rule {rid}: match may only use 'tool' and 'effect'")
            for cond in rule.get("when", []):
                if cond.get("op") not in OPS or "path" not in cond:
                    raise ValueError(f"rule {rid}: bad condition {cond}")
            self.rules.append(rule)

    @classmethod
    def from_file(cls, path: Path) -> "PolicyEngine":
        data = json.loads(Path(path).read_text(encoding="utf-8"))
        return cls(data["rules"])

    def decide(self, ctx: dict, tool: str, effect: str, requires_approval: bool = False) -> Decision:
        matched = [
            rule
            for rule in self.rules
            if _matches(rule.get("match", {}), tool, effect)
            and all(_holds(cond, ctx) for cond in rule.get("when", []))
        ]
        for action in ("deny", "require_approval"):
            for rule in matched:
                if rule["action"] == action:
                    return Decision(action, rule["id"], rule.get("reason", action))
        if requires_approval:
            return Decision("require_approval", "plan-requires-approval", "the plan asks for approval of this step")
        for rule in matched:
            if rule["action"] == "allow":
                return Decision("allow", rule["id"], rule.get("reason", "allowed by rule"))
        return Decision("deny", None, "no rule allows this tool (default deny)")


def _matches(match: dict, tool: str, effect: str) -> bool:
    if "tool" in match and match["tool"] != tool:
        return False
    if "effect" in match and match["effect"] != effect:
        return False
    return True
