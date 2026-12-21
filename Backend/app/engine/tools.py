"""Tool registry: the only operations a plan is allowed to call. Effect classes live here, never in a plan."""

from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
from typing import Any, Awaitable, Callable, Literal

Effect = Literal["read", "write", "destructive"]
EFFECTS = ("read", "write", "destructive")


@dataclass(frozen=True)
class ToolContext:
    """What a tool may use while it runs. Nothing else is reachable from a tool."""

    account_id: str
    workspace_root: Path
    search_key: str | None = None
    search_cx: str | None = None
    search_budget: Callable[[], None] = lambda: None  # raises when the daily search limit is reached


ToolFn = Callable[..., Awaitable[dict[str, Any]]]


@dataclass(frozen=True)
class Tool:
    name: str
    fn: ToolFn
    effect: Effect
    required: tuple[str, ...] = ()
    optional: tuple[str, ...] = ()
    timeout_s: float = 20.0
    description: str = ""


class ToolRegistry:
    def __init__(self, tools: list[Tool] | None = None) -> None:
        self._tools: dict[str, Tool] = {}
        for tool in tools or []:
            self.register(tool)

    def register(self, tool: Tool) -> None:
        if tool.effect not in EFFECTS:
            raise ValueError(f"tool {tool.name}: unknown effect {tool.effect!r}")
        if tool.name in self._tools:
            raise ValueError(f"duplicate tool {tool.name}")
        self._tools[tool.name] = tool

    def get(self, name: str) -> Tool | None:
        return self._tools.get(name)

    def describe(self) -> list[dict[str, Any]]:
        return [
            {
                "name": t.name,
                "effect": t.effect,
                "required": list(t.required),
                "optional": list(t.optional),
                "timeout_s": t.timeout_s,
                "description": t.description,
            }
            for t in sorted(self._tools.values(), key=lambda t: t.name)
        ]
