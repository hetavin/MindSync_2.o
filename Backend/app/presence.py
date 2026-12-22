"""Sign-in history, live presence and the device activity log.

A sign-in is a login event, and the session it creates points at it. The app keeps its presence up with a heartbeat:
a sign-in is online while heartbeats keep arriving and goes offline after DEVICE_OFFLINE_AFTER seconds without one.
Each change (sign-in, sign-out, offline, reconnect, check-in) is written to the activity log once.

Nothing here calls a language model. It only records what the server and the app report.
"""

from __future__ import annotations

import time
import uuid
from datetime import datetime, timedelta, timezone
from typing import Any

from .store import Store

DEVICE_OFFLINE_AFTER = 90.0  # seconds without a heartbeat before a sign-in counts as offline
LAST_SEEN_LOG_INTERVAL = 300.0  # a quiet device logs a check-in at most this often
LOGIN_TO_ONLINE_DELAY = 5.0  # right after a sign-in the first heartbeat is not logged as "online" again

PLATFORM_LABELS = {
    "windows": "Windows PC",
    "linux": "Linux PC",
    "macos": "Mac",
    "android": "Android phone",
    "ios": "iPhone",
    "web": "Web browser",
}

METHOD_DESCRIPTIONS = {
    "Sign-up": "Account created and device logged in",
    "Email & password": "Device logged in with email & password",
    "Google Sign-In": "Device logged in with Google",
}


def _iso(ts: float | None) -> str | None:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat() if ts is not None else None


def device_type(platform: str | None) -> str:
    p = (platform or "").strip().lower()
    if p in {"windows", "linux", "macos"}:
        return "desktop"
    if p in {"android", "ios"}:
        return "mobile"
    if p == "web":
        return "web"
    return "unknown"


def display_name(event: dict | None) -> str:
    if event is None:
        return "Unknown device"
    name = (event.get("device_name") or "").strip()
    model = (event.get("model") or "").strip()
    if name and model and model.lower() not in name.lower():
        return f"{name} · {model}"[:100]
    if name:
        return name[:100]
    if model:
        return model[:100]
    return PLATFORM_LABELS.get(event.get("platform") or "", "Unknown device")


def log_activity(store: Store, account_id: str, event: dict | None, event_type: str, description: str, *,
                 ip: str | None = None, created_at: float | None = None) -> dict:
    """Appends one row to the device activity log. `event` is the sign-in the activity belongs to (None if unknown)."""
    row = {
        "id": uuid.uuid4().hex,
        "account_id": account_id,
        "login_event_id": event["id"] if event else None,
        "event_type": event_type,
        "description": description[:255],
        "device_name": display_name(event),
        "device_type": device_type(event.get("platform") if event else None),
        "platform": (event.get("platform") if event else None) or "unknown",
        "os_name": event.get("os_name") if event else None,
        "os_version": event.get("os_version") if event else None,
        "ip": ip if ip is not None else (event.get("ip") if event else None),
        "created_at": created_at if created_at is not None else time.time(),
    }
    store.add_activity(row)
    return row


def _new_login_event(account_id: str, *, method: str, platform: str, is_online: bool, ip: str | None,
                     user_agent: str | None, created_at: float) -> dict:
    return {
        "id": uuid.uuid4().hex, "account_id": account_id, "method": method, "platform": platform,
        "device_name": None, "model": None, "os_name": None, "os_version": None, "app_version": None,
        "ip": ip, "user_agent": user_agent, "is_online": is_online, "last_seen_at": created_at,
        "offline_at": None, "ended_at": None, "created_at": created_at,
    }


def begin_sign_in(store: Store, account_id: str, *, method: str, ip: str | None, user_agent: str | None,
                  now: float) -> dict:
    """Records a sign-in (login event plus its "login" activity). The new session is then linked to it."""
    event = _new_login_event(account_id, method=method, platform="unknown", is_online=True, ip=ip,
                             user_agent=user_agent, created_at=now)
    store.create_login_event(event)
    log_activity(store, account_id, event, "login", METHOD_DESCRIPTIONS.get(method, "Device logged in"), created_at=now)
    return event


def adopt_session(store: Store, account_id: str, token_hash: str, created_at: float) -> str:
    """Sessions made before the activity log existed get a login event the first time they are looked at."""
    event = _new_login_event(account_id, method="Earlier sign-in", platform="unknown", is_online=False, ip=None,
                             user_agent=None, created_at=created_at)
    store.create_login_event(event)
    store.set_session_login_event(token_hash, event["id"])
    return event["id"]


def end_sign_ins(store: Store, account_id: str, login_event_ids: list[str], *, now: float, ip: str | None = None,
                 description: str = "Device logged out") -> None:
    """Marks sign-ins as ended (their sessions are already gone) and logs a "logout" for each."""
    for event_id in dict.fromkeys(login_event_ids):  # each sign-in once
        event = store.login_event(account_id, event_id)
        if event is None:
            continue
        store.update_login_event(account_id, event_id, is_online=False, last_seen_at=now, offline_at=now, ended_at=now)
        log_activity(store, account_id, event, "logout", description, ip=ip, created_at=now)


def sync_presence(store: Store, account_id: str, now: float, *, exclude: str | None = None) -> None:
    """Turns sign-ins whose heartbeat has timed out offline, and logs it once per sign-in."""
    for event in store.online_login_events(account_id):
        if event["id"] == exclude:
            continue
        seen = event["last_seen_at"]
        if seen + DEVICE_OFFLINE_AFTER <= now:
            offline_at = min(now, seen + DEVICE_OFFLINE_AFTER)
            if store.mark_login_offline(account_id, event["id"], offline_at):
                log_activity(store, account_id, event, "offline", "Device became inactive (offline)",
                             created_at=offline_at)


def device_fields(info: Any) -> dict:
    """The non-empty device details from a heartbeat (a DeviceInfoIn or None)."""
    if info is None:
        return {}
    return {name: getattr(info, name) for name in ("platform", "device_name", "model", "os_name", "os_version",
                                                   "app_version") if getattr(info, name)}


def heartbeat(store: Store, account_id: str, event: dict, status: str, info: Any, ip: str | None, now: float) -> None:
    """Applies one heartbeat from the app: online, offline, reconnect or last_seen, with its device details."""
    prev_seen = event["last_seen_at"]
    timed_out = bool(event["is_online"]) and prev_seen + DEVICE_OFFLINE_AFTER <= now
    was_offline = (not event["is_online"]) or timed_out
    fields = device_fields(info)
    if ip:
        fields["ip"] = ip
    if fields:
        store.update_login_event(account_id, event["id"], **fields)
        event = {**event, **fields}

    if status == "offline":
        if event["is_online"]:
            at = min(now, prev_seen + DEVICE_OFFLINE_AFTER) if timed_out else now
            log_activity(store, account_id, event, "offline", "Device became inactive (offline)", ip=ip, created_at=at)
        store.update_login_event(account_id, event["id"], is_online=False, last_seen_at=now, offline_at=now)
        return

    if timed_out:
        log_activity(store, account_id, event, "offline", "Device became inactive (offline)", ip=ip,
                     created_at=min(now, prev_seen + DEVICE_OFFLINE_AFTER))
    store.update_login_event(account_id, event["id"], is_online=True, last_seen_at=now, offline_at=None)

    if status == "reconnect" or was_offline:
        log_activity(store, account_id, event, "reconnect", "Device reconnected and is active", ip=ip, created_at=now)
    elif status == "last_seen":
        log_activity(store, account_id, event, "last_seen", "Device last seen updated", ip=ip, created_at=now)
    else:
        recent = store.latest_activity(account_id, event["id"])
        if recent is None or recent["event_type"] in {"offline", "logout"}:
            log_activity(store, account_id, event, "online", "Device is active (online)", ip=ip, created_at=now)
        elif recent["event_type"] == "login" and recent["created_at"] + LOGIN_TO_ONLINE_DELAY <= now:
            log_activity(store, account_id, event, "online", "Device is active (online)", ip=ip, created_at=now)
        elif recent["created_at"] + LAST_SEEN_LOG_INTERVAL <= now:
            log_activity(store, account_id, event, "last_seen", "Device last seen · active check-in", ip=ip,
                         created_at=now)


def sessions_view(store: Store, account_id: str, current_token_hash: str | None, now: float) -> list[dict]:
    """The sign-ins that are live now, newest first, one entry per session. `current` marks the caller's own."""
    rows = store.live_sessions(account_id, now)
    current_event = next((r["login_event_id"] for r in rows if r["token_hash"] == current_token_hash), None)
    sync_presence(store, account_id, now, exclude=current_event)
    out = []
    for row in rows:
        event_id = row["login_event_id"] or adopt_session(store, account_id, row["token_hash"], row["created_at"])
        event = store.login_event(account_id, event_id)
        if event is None:
            continue
        device = store.device(account_id, row["device_id"]) if row["device_id"] else None
        is_current = row["token_hash"] == current_token_hash
        seen = event["last_seen_at"]
        online = bool(event["is_online"]) and (is_current or seen + DEVICE_OFFLINE_AFTER > now)
        platform = device["platform"] if device else event["platform"]
        out.append({
            "session_id": event_id,
            "device_id": row["device_id"],
            "name": device["name"] if device else display_name(event),
            "platform": platform,
            "device_type": device_type(platform),
            "method": event["method"],
            "online": online,
            "status": "online" if online else "offline",
            "signed_in_at": _iso(event["created_at"]),
            "last_seen_at": _iso(seen),
            "current": is_current,
        })
    return out


def activity_out(row: dict, current_event_id: str | None) -> dict:
    return {
        "id": row["id"],
        "session_id": row["login_event_id"],
        "event_type": row["event_type"],
        "description": row["description"],
        "device_name": row["device_name"],
        "device_type": row["device_type"],
        "platform": row["platform"],
        "os_name": row["os_name"],
        "os_version": row["os_version"],
        "ip": row["ip"],
        "created_at": _iso(row["created_at"]),
        "is_current": current_event_id is not None and row["login_event_id"] == current_event_id,
    }


def login_out(event: dict) -> dict:
    return {
        "id": event["id"],
        "method": event["method"],
        "platform": event["platform"],
        "device_name": event["device_name"],
        "model": event["model"],
        "os_name": event["os_name"],
        "os_version": event["os_version"],
        "app_version": event["app_version"],
        "ip": event["ip"],
        "is_online": event["is_online"],
        "created_at": _iso(event["created_at"]),
        "ended_at": _iso(event["ended_at"]),
    }


def parse_bound(raw: str | None, *, end_of_day: bool = False) -> float | None:
    """An ISO date (YYYY-MM-DD, the whole day when it is an end) or date and time, as epoch seconds. Raises ValueError."""
    if raw is None or not raw.strip():
        return None
    s = raw.strip()
    if len(s) == 10 and s[4] == "-" and s[7] == "-":
        day = datetime.fromisoformat(s).replace(tzinfo=timezone.utc)
        return (day + timedelta(days=1) - timedelta(microseconds=1) if end_of_day else day).timestamp()
    if s.endswith("Z"):
        s = s[:-1] + "+00:00"
    dt = datetime.fromisoformat(s)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.timestamp()
