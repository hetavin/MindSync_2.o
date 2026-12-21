"""Data flow between steps: {{steps.<id>.output.<path>}} references. No expressions, no code."""

from __future__ import annotations

import re
from typing import Any

from .errors import PermanentError

_STEP_ID = r"[A-Za-z][A-Za-z0-9_]{0,31}"
REF_RE = re.compile(r"\{\{\s*steps\.(" + _STEP_ID + r")\.output((?:\.[A-Za-z0-9_]+)*)\s*\}\}")


class RefSyntaxError(ValueError):
    """A '{{' that is not a valid reference."""


def _strings(value: Any):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for item in value.values():
            yield from _strings(item)
    elif isinstance(value, list):
        for item in value:
            yield from _strings(item)


def find_refs(value: Any) -> set[str]:
    """Step ids referenced anywhere inside `value`. Raises RefSyntaxError on a malformed reference."""
    refs: set[str] = set()
    for text in _strings(value):
        matches = list(REF_RE.finditer(text))
        if text.count("{{") != len(matches):
            raise RefSyntaxError(f"malformed reference in {text[:60]!r}")
        refs.update(m.group(1) for m in matches)
    return refs


def _lookup(outputs: dict[str, Any], step_id: str, path: str) -> Any:
    if step_id not in outputs:
        raise PermanentError(f"step '{step_id}' has no output")
    current: Any = outputs[step_id]
    for segment in (p for p in path.split(".") if p):
        if isinstance(current, dict) and segment in current:
            current = current[segment]
        elif isinstance(current, list) and segment.isdigit() and int(segment) < len(current):
            current = current[int(segment)]
        else:
            raise PermanentError(f"reference path '{path}' not found in step '{step_id}'")
    return current


def resolve(value: Any, outputs: dict[str, Any]) -> Any:
    """Replace references with values. A reference that is the whole string keeps its type."""
    if isinstance(value, dict):
        return {key: resolve(item, outputs) for key, item in value.items()}
    if isinstance(value, list):
        return [resolve(item, outputs) for item in value]
    if not isinstance(value, str):
        return value
    whole = REF_RE.fullmatch(value)
    if whole:
        return _lookup(outputs, whole.group(1), whole.group(2))
    return REF_RE.sub(lambda m: str(_lookup(outputs, m.group(1), m.group(2))), value)
