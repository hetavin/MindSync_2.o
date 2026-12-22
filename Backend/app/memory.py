"""Personal memory without a language model: what was opened and whether it worked, the preferences the user set,
the apps installed on each computer, multi-step task runs, and the routines and habits learned from them.

Learning is simple and explainable. A successful open adds a point that fades with a 14-day half-life, a failure
takes some away, and a preference the user states always wins over what was learned. Nothing here calls a model.
Times are Unix seconds (floats). Functions take plain row dicts from the Store, so they are easy to test.
"""

from __future__ import annotations

import json
import math
import re
import uuid
from collections import defaultdict
from datetime import datetime, timezone
from typing import Any

HALF_LIFE_DAYS = 14.0
LOOKBACK_DAYS = 120
FAILURE_PENALTY = 0.5
ROUTINES_SHOWN = 5
FAILURES_SHOWN = 5
FAILURE_MEMORY_DAYS = 14
HABIT_LOOKBACK_DAYS = 56
HABIT_MIN_DAYS = 3
HABIT_MIN_ROUTINE_DAYS = 2
HABIT_HOUR_WINDOW = 1
RECENT_HOURS = 3
MAX_SUGGESTIONS = 3
DESKTOP_PLATFORMS = {"windows", "macos", "linux"}
STEP_TOOLS = {"open_on_pc", "close_on_pc", "open_website", "open_app"}  # device actions a task step may name
STEP_ARGS = {"action", "app", "url", "browser", "name", "label"}
MAX_STEPS = 12
APP_ENTRY_LIMIT = 800

# Browsers MindSync can open, with the platforms they exist on.
BROWSERS: dict[str, dict] = {
    "chrome": {"label": "Google Chrome", "platforms": {"windows", "macos", "linux"}},
    "edge": {"label": "Microsoft Edge", "platforms": {"windows", "macos"}},
    "brave": {"label": "Brave", "platforms": {"windows", "macos", "linux"}},
    "firefox": {"label": "Firefox", "platforms": {"windows", "macos", "linux"}},
    "safari": {"label": "Safari", "platforms": {"macos"}},
}
BROWSER_ALIASES = {
    "google chrome": "chrome", "microsoft edge": "edge", "brave browser": "brave",
    "brave": "brave", "firefox": "firefox", "mozilla firefox": "firefox", "safari": "safari",
}
# Preference keys a user may set, and the values each accepts (None = free text).
PREFERENCE_KEYS: dict[str, set[str] | None] = {
    "browser": set(BROWSERS),
    "editor": {"vscode", "explorer"},
    "default_device": None,
}
# Labels for the device actions a suggestion can name (plain data, copied from the older assistant).
PC_ACTION_LABELS = {
    "settings": "Settings", "wifi": "Wi-Fi settings", "bluetooth": "Bluetooth settings",
    "display": "Display settings", "sound": "Sound settings", "battery": "Power & battery settings",
    "update": "System updates", "apps": "Installed apps", "notepad": "Notepad", "calculator": "Calculator",
    "explorer": "File Explorer", "task_manager": "Task Manager", "control_panel": "Control Panel",
    "browser": "Web browser", "lock": "Lock screen", "chrome": "Google Chrome", "edge": "Microsoft Edge",
    "vscode": "VS Code", "terminal": "Terminal", "docker_desktop": "Docker Desktop", "brave": "Brave",
    "firefox": "Firefox", "safari": "Safari",
}


def now_ts() -> float:
    return datetime.now(timezone.utc).timestamp()


def _utc(ts: float) -> datetime:
    return datetime.fromtimestamp(ts, tz=timezone.utc)


def domain_of(url: str) -> str:
    """'https://www.YouTube.com/watch?v=1' -> 'youtube.com'."""
    host = re.sub(r"^[a-z][a-z0-9+.-]*://", "", url.strip().lower()).split("/")[0].split("?")[0].split("#")[0]
    host = host.split("@")[-1].split(":")[0]
    return host[4:] if host.startswith("www.") else host


def category_of(kind: str, target: str) -> str | None:
    if kind == "app" and target in BROWSERS:
        return "browser"
    if kind == "website":
        return "website"
    return None


def normalize_preference(key: str, value: str) -> tuple[str, str] | None:
    """(key, value) when the key is known and the value is allowed for it, else None."""
    key = (key or "").strip().lower()
    value = (value or "").strip().lower()
    if key not in PREFERENCE_KEYS or not value:
        return None
    if key == "browser":
        value = BROWSER_ALIASES.get(value, value)
    allowed = PREFERENCE_KEYS[key]
    if allowed is not None and value not in allowed:
        return None
    return key, value[:200]


def usage_rows(account_id: str, device: dict | None, kind: str, target: str, ok: bool, when: float) -> dict | None:
    """One usage row ready for the store, or None when there is nothing to remember."""
    target = (target or "").strip().lower()[:200]
    if not target or kind not in {"app", "website"}:
        return None
    return {
        "account_id": account_id,
        "device_ref": device["id"] if device else None,
        "platform": (device.get("platform") or "").lower()[:20] if device else None,
        "kind": kind,
        "target": target,
        "category": category_of(kind, target),
        "ok": ok,
        "created_at": when,
    }


def launch_usage(account_id: str, device: dict | None, payload: dict, ok: bool, when: float) -> list[dict]:
    """Usage rows for a finished launch reported by a device: {action, url?, browser?, app?}."""
    action = str(payload.get("action") or "").lower()
    rows: list[dict] = []
    if action == "open_url":
        url = str(payload.get("url") or "")
        if url:
            rows.append(usage_rows(account_id, device, "website", domain_of(url), ok, when))
        browser = str(payload.get("browser") or "").lower()
        if browser in BROWSERS:
            rows.append(usage_rows(account_id, device, "app", browser, ok, when))
    elif action == "open_app":
        name = str(payload.get("app") or "").strip().lower()
        if name:
            rows.append(usage_rows(account_id, device, "app", BROWSER_ALIASES.get(name, name), ok, when))
    elif action and action not in {"close", "lock", "open_folder", "browser"}:
        rows.append(usage_rows(account_id, device, "app", action, ok, when))
    return [r for r in rows if r is not None]


def clean_steps(raw_steps: list) -> list[dict]:
    """Keeps only what learning needs from each reported step."""
    out = []
    for st in raw_steps[:MAX_STEPS]:
        if not isinstance(st, dict):
            continue
        tool = str(st.get("tool") or "")
        if tool not in STEP_TOOLS:
            continue
        raw_args = st.get("args") if isinstance(st.get("args"), dict) else {}
        args = {k: str(v)[:300] for k, v in raw_args.items() if k in STEP_ARGS and v is not None}
        out.append({
            "label": str(st.get("label") or args.get("label") or tool)[:120],
            "tool": tool,
            "args": args,
            "ok": bool(st.get("ok")),
            "error": str(st.get("error") or "")[:200] or None,
        })
    return out


def task_run_row(account_id: str, device: dict | None, goal: str, steps: list, now: float) -> dict | None:
    goal = (goal or "").strip()[:120]
    clean = clean_steps(steps)
    if not goal or not clean:
        return None
    return {
        "id": uuid.uuid4().hex,
        "account_id": account_id,
        "device_ref": device["id"] if device else None,
        "device_name": (device.get("name") or "")[:120] if device else None,
        "goal": goal,
        "steps_json": json.dumps(clean, separators=(",", ":")),
        "ok": all(s["ok"] for s in clean),
        "created_at": now,
    }


def run_steps(run: dict) -> list[dict]:
    try:
        value = json.loads(run["steps_json"])
    except (ValueError, TypeError):
        return []
    return value if isinstance(value, list) else []


def scores(rows: list[dict], now: float, *, category: str | None = None, kind: str | None = None,
           platform: str | None = None) -> dict[str, float]:
    out: dict[str, float] = defaultdict(float)
    for row in rows:
        if category and row["category"] != category:
            continue
        if kind and row["kind"] != kind:
            continue
        if platform and row["platform"] != platform:
            continue
        age_days = max(0.0, (now - row["created_at"]) / 86400)
        weight = math.pow(0.5, age_days / HALF_LIFE_DAYS)
        out[row["target"]] += weight if row["ok"] else -FAILURE_PENALTY * weight
    return {k: v for k, v in out.items() if v > 0}


def preferred_browser(stated: str | None, rows: list[dict], now: float,
                      platform: str | None = None) -> tuple[str, str] | None:
    """(browser id, why). The stated preference wins, else the most used browser. Only browsers that exist on
    [platform] count, so no Safari on Windows."""
    platform = (platform or "").lower() or None

    def available(b: str) -> bool:
        return platform is None or platform in BROWSERS.get(b, {}).get("platforms", set())

    if stated and stated in BROWSERS and available(stated):
        return stated, "you asked me to use it"
    ranked_scores = scores(rows, now, category="browser", platform=platform) or scores(rows, now, category="browser")
    ranked = sorted((b for b in ranked_scores if available(b)), key=lambda b: ranked_scores[b], reverse=True)
    if ranked:
        return ranked[0], "it's the browser you use most"
    return None


def top_targets(rows: list[dict], now: float, kind: str, limit: int = 5) -> list[str]:
    ranked = sorted(scores(rows, now, kind=kind).items(), key=lambda kv: kv[1], reverse=True)
    return [t for t, _ in ranked[:limit]]


def routines(runs: list[dict], limit: int = ROUTINES_SHOWN) -> list[dict]:
    """Plans that fully worked, one per goal (the newest wins). runs are newest first."""
    seen: set[str] = set()
    out: list[dict] = []
    for run in runs:
        key = run["goal"].strip().lower()
        if key in seen:
            continue
        seen.add(key)
        out.append({
            "goal": run["goal"],
            "steps": [s.get("label") for s in run_steps(run)],
            "times": sum(1 for r in runs if r["goal"].strip().lower() == key),
            "last": _utc(run["created_at"]).isoformat(),
        })
        if len(out) >= limit:
            break
    return out


def recent_failures(failed_runs: list[dict], limit: int = FAILURES_SHOWN) -> list[dict]:
    """Steps that failed recently, newest first, one per step label."""
    seen: set[str] = set()
    out: list[dict] = []
    for run in failed_runs:
        for step in run_steps(run):
            if step.get("ok"):
                continue
            key = (step.get("label") or "").lower()
            if not key or key in seen:
                continue
            seen.add(key)
            out.append({"step": step.get("label"), "error": step.get("error"), "device": run.get("device_name")})
            if len(out) >= limit:
                return out
    return out


def _near(h1: int, h2: int) -> bool:
    d = abs(h1 - h2) % 24
    return min(d, 24 - d) <= HABIT_HOUR_WINDOW


def _weekend(weekday: int) -> bool:
    return weekday >= 5


def habits_now(usage: list[dict], runs: list[dict], now: float) -> list[dict]:
    """What the user usually opens around this time of day, best first.

    A thing is a habit for a time slot when it was opened successfully within an hour of now, on the same kind of
    day (weekday or weekend), on at least HABIT_MIN_DAYS different days. Anything opened in the last few hours, or
    that failed in the last week, is left out.
    """
    now_dt = _utc(now)
    recent = now - RECENT_HOURS * 3600
    failed_since = now - 7 * 86400
    days: dict[tuple, set] = defaultdict(set)
    score: dict[tuple, float] = defaultdict(float)
    skip: set[tuple] = set()
    for ev in usage:
        key = (ev["kind"], ev["target"])
        when = ev["created_at"]
        if when >= recent or (not ev["ok"] and when >= failed_since):
            skip.add(key)
            continue
        when_dt = _utc(when)
        if not _near(when_dt.hour, now_dt.hour) or _weekend(when_dt.weekday()) != _weekend(now_dt.weekday()):
            continue
        days[key].add(when_dt.date())
        score[key] += math.pow(0.5, (now - when) / 86400 / HALF_LIFE_DAYS)
    out = [
        {"kind": k[0], "target": k[1], "days": len(d), "score": round(score[k], 3)}
        for k, d in days.items()
        if len(d) >= HABIT_MIN_DAYS and k not in skip and not (k[0] == "app" and k[1] in {"lock", "close"})
    ]

    # Routines (multi-step plans that worked) run at this time of day on several days.
    run_days: dict[str, set] = defaultdict(set)
    latest: dict[str, dict] = {}
    for run in runs:
        key = run["goal"].strip().lower()
        when = _utc(run["created_at"])
        if run["created_at"] >= recent:
            skip.add(("routine", key))
            continue
        if not _near(when.hour, now_dt.hour) or _weekend(when.weekday()) != _weekend(now_dt.weekday()):
            continue
        run_days[key].add(when.date())
        if key not in latest or latest[key]["created_at"] < run["created_at"]:
            latest[key] = run
    for key, dates in run_days.items():
        if len(dates) >= HABIT_MIN_ROUTINE_DAYS and ("routine", key) not in skip:
            out.append({"kind": "routine", "target": latest[key]["goal"], "days": len(dates),
                        "score": 100.0 + len(dates), "run": latest[key]})
    out.sort(key=lambda x: x["score"], reverse=True)  # a routine covers several apps, so it comes first
    return out


def routine_steps(run: dict) -> list[dict]:
    return [{"tool": s["tool"], "args": dict(s.get("args") or {})}
            for s in run_steps(run) if isinstance(s, dict) and s.get("tool")]


def _habit_action(habit: dict, browser: str | None) -> dict | None:
    """The device action a habit suggests. Names follow the device action vocabulary of the apps."""
    if habit["kind"] == "website":
        return {"tool": "open_website", "args": {"url": f"https://{habit['target']}", "browser": browser or "", "device": ""}}
    if habit["kind"] == "app":
        if habit["target"] in PC_ACTION_LABELS:
            return {"tool": "open_on_pc", "args": {"action": habit["target"], "label": PC_ACTION_LABELS[habit["target"]], "device": ""}}
        return {"tool": "open_app", "args": {"name": habit["target"], "device": ""}}
    if habit["kind"] == "routine":
        return {"tool": "plan_task", "args": {"goal": habit["target"], "steps": routine_steps(habit["run"]), "device": ""}}
    return None


def suggestions(habits: list[dict], browser: str | None) -> list[dict]:
    """[{id, label, why, action}], at most MAX_SUGGESTIONS. The action is not run by the server."""
    out = []
    for habit in habits:
        action = _habit_action(habit, browser)
        if action is None:
            continue
        if habit["kind"] == "routine":
            label = f'Run "{habit["target"]}"'
        elif habit["kind"] == "website":
            label = habit["target"]
        else:
            label = PC_ACTION_LABELS.get(habit["target"], habit["target"])
        out.append({
            "id": f"{habit['kind']}:{habit['target'].lower()}",
            "label": label,
            "why": f"You usually do this around now ({habit['days']} days lately)",
            "action": action,
        })
        if len(out) >= MAX_SUGGESTIONS:
            break
    return out


def device_app_names(apps_json: str) -> list[str]:
    try:
        return [a["name"] for a in json.loads(apps_json) if isinstance(a, dict) and a.get("name")]
    except (ValueError, TypeError, KeyError):
        return []


def clean_app_list(apps: list[Any]) -> list[dict]:
    """Installed-app names, de-duplicated, sorted, and capped."""
    clean: list[dict] = []
    seen: set[str] = set()
    for item in apps[:APP_ENTRY_LIMIT]:
        if not isinstance(item, dict):
            continue
        name = str(item.get("name") or "").strip()[:120]
        if not name or name.lower() in seen:
            continue
        seen.add(name.lower())
        clean.append({"name": name})
    clean.sort(key=lambda a: a["name"].lower())
    return clean
