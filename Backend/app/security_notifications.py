"""Security notifications: what is recorded when an account signs in, changes its password or settings, or removes
a session, and which of its devices are told.

Recipients are the account's other active devices. A notification is stored once, with one pending delivery per
recipient device. A device that is online gets it on its WebSocket at once; a device that is offline collects it
when it connects or asks for its pending list. Live pushes and FCM are sent after the response, in the background.
"""

from __future__ import annotations

import asyncio
import ipaddress
import json
import uuid
from datetime import datetime, timezone
from typing import Any, Mapping
from urllib.parse import unquote

from . import fcm
from .config import Settings
from .relay import Relay
from .store import Store

# Keys that must never be stored or pushed, wherever they appear in a notification's details.
SENSITIVE_KEY_PARTS = ("password", "passwd", "token", "secret", "code", "hash", "authorization", "cookie",
                       "private_key", "credential")
LOGIN_DEDUP_WINDOW_S = 20.0
DEVICE_TYPE_LABELS = {"windows": "Windows", "linux": "Linux", "macos": "macOS", "android": "Android", "ios": "iOS"}


def _iso(ts: float | None) -> str | None:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat() if ts else None


def friendly_device_type(platform: str | None) -> str:
    p = (platform or "").strip().lower()
    return DEVICE_TYPE_LABELS.get(p, p.capitalize() if p else "Unknown")


def device_label(device: dict | None) -> str:
    """'Name · Platform' for a device, or a fallback when the device is unknown."""
    if device is None:
        return "Unknown device"
    name = (device.get("name") or "").strip()
    return f"{name} · {friendly_device_type(device.get('platform'))}"[:120] if name else f"{friendly_device_type(device.get('platform'))} device"


def client_ip(request: Any) -> str | None:
    forwarded = (request.headers.get("x-forwarded-for") or "").split(",")[0].strip()
    if forwarded:
        return forwarded[:64]
    return request.client.host if request.client else None


def approx_location(headers: Mapping[str, str], ip: str | None) -> str | None:
    """A rough place from the proxy's geo headers, or 'Local network' for private addresses. Never looks anything up."""
    city = unquote((headers.get("x-vercel-ip-city") or headers.get("cf-ipcity") or "").strip())
    region = unquote((headers.get("x-vercel-ip-country-region") or headers.get("cf-region") or "").strip())
    country = unquote((headers.get("x-vercel-ip-country") or headers.get("cf-ipcountry") or "").strip())
    parts = [p for p in (city, region, country) if p and p.upper() != "XX"]
    if parts:
        return ", ".join(parts)[:160]
    raw = (ip or "").strip()
    if not raw or raw.lower() == "unknown":
        return None
    try:
        addr = ipaddress.ip_address(raw)
    except ValueError:
        return None
    return "Local network" if (addr.is_loopback or addr.is_private or addr.is_link_local) else None


def sanitize_details(details: Any) -> dict:
    """Drops every key that looks like a secret, and clips what is left."""
    if not isinstance(details, dict):
        return {}
    clean: dict = {}
    for key, value in details.items():
        name = str(key).strip()
        if any(part in name.lower() for part in SENSITIVE_KEY_PARTS):
            continue
        if isinstance(value, dict):
            clean[name] = sanitize_details(value)
        elif isinstance(value, list):
            clean[name] = [sanitize_details(x) if isinstance(x, dict) else str(x)[:200] for x in value[:20]]
        elif isinstance(value, (bool, int, float)) or value is None:
            clean[name] = value
        else:
            clean[name] = str(value)[:300]
    return clean


def serialize(row: dict, *, current_device_id: str | None = None, delivery_status: str | None = None) -> dict:
    return {
        "id": row["id"],
        "event_type": row["event_type"],
        "severity": row["severity"],
        "title": row["title"],
        "message": row["message"],
        "source_device_id": row["source_device_id"],
        "device_name": row["device_name"],
        "device_type": row["device_type"],
        "platform": row["platform"],
        "ip": row["ip"],
        "location": row["location"],
        "details": row["details"],
        "read": row["read_at"] is not None,
        "read_at": _iso(row["read_at"]),
        "acknowledged": row["acknowledged_at"] is not None,
        "acknowledged_at": _iso(row["acknowledged_at"]),
        "is_current_device": current_device_id is not None and row["source_device_id"] == current_device_id,
        "delivery_status": delivery_status,
        "created_at": _iso(row["created_at"]),
    }


def record(store: Store, account_id: str, *, event_type: str, severity: str, title: str, message: str,
           source_device: dict | None = None, ip: str | None = None, location: str | None = None,
           details: dict | None = None, exclude_device_ids: set[str] | None = None,
           now: float) -> tuple[dict, list[str]]:
    """Stores a notification and queues it for the recipient devices. Returns (stored row, recipient device ids).

    Sign-in alerts follow the login-alerts setting, every other alert follows the security-alerts setting. The row is
    stored either way, so the history stays complete; only the deliveries depend on the setting.
    """
    settings = store.security_settings(account_id)
    enabled = settings["login_alerts"] if event_type == "new_sign_in" else settings["security_alerts"]
    skip = set(exclude_device_ids or ())
    if source_device is not None:
        skip.add(source_device["id"])
    recipients = []
    if enabled:
        recipients = [d["id"] for d in store.devices(account_id) if d["status"] == "active" and d["id"] not in skip]
    row = {
        "id": uuid.uuid4().hex,
        "account_id": account_id,
        "event_type": event_type[:32],
        "severity": severity[:16],
        "title": title[:140],
        "message": message[:500],
        "source_device_id": source_device["id"] if source_device else None,
        "device_name": device_label(source_device) if source_device else "MindSync account",
        "device_type": friendly_device_type(source_device.get("platform")) if source_device else "Account",
        "platform": (source_device.get("platform") or "unknown").lower() if source_device else "unknown",
        "ip": ip,
        "location": location,
        "details": sanitize_details(details),
        "created_at": now,
    }
    store.add_security_notification(row, recipients)
    stored = store.security_notification(account_id, row["id"])
    return stored, recipients


def sign_in_alert(store: Store, account_id: str, *, method: str, ip: str | None, headers: Mapping[str, str],
                  now: float) -> tuple[dict, list[str]] | None:
    """The new sign-in alert. Repeats from the same address within 20 seconds count as one sign-in, and an account
    with no other active device has nobody to tell, so no alert is made."""
    if not any(d["status"] == "active" for d in store.devices(account_id)):
        return None
    if ip is not None and ip in store.recent_sign_in_ips(account_id, now - LOGIN_DEDUP_WINDOW_S):
        return None
    location = approx_location(headers, ip)
    where = location or ip or "an unknown place"
    return record(
        store, account_id, event_type="new_sign_in", severity="critical", title="New sign-in",
        message=f"A new sign-in to your MindSync account from {where}. "
                "If this was not you, change your password and remove the session.",
        ip=ip, location=location, details={"via": method}, now=now,
    )


async def dispatch(relay: Relay, settings: Settings, store: Store, account_id: str, stored: dict,
                   device_ids: list[str]) -> None:
    """Sends a stored notification live: to each recipient's socket, to the account's history view on every
    socket, and by FCM to the recipients' Android tokens. Failures are skipped, never raised."""
    payload = serialize(stored)
    for device_id in device_ids:
        await relay.send(device_id, {"type": "security_notification", "notification": payload})
    await relay.push(account_id, {"type": "security_notification_sync", "notification": payload})
    if device_ids and fcm.is_configured(settings):
        data = {"kind": "security_notification", "notification_id": payload["id"], "event_type": payload["event_type"],
                "severity": payload["severity"], "title": payload["title"], "message": payload["message"],
                "device_name": payload["device_name"] or "", "device_type": payload["device_type"] or "",
                "location": payload["location"] or "", "created_at": payload["created_at"] or ""}
        for token in store.push_tokens(account_id):
            if token["device_id"] not in device_ids:
                continue
            status = await asyncio.to_thread(fcm.send_data_push, settings, token["token"], data)
            if status == "unregistered":
                store.forget_push_token(token["token"])


async def dispatch_pending(relay: Relay, store: Store, account_id: str, device_id: str) -> None:
    """Sends a device the notifications it missed while it was offline. Called when its socket connects."""
    for stored in store.pending_deliveries(account_id, device_id):
        await relay.send(device_id, {"type": "security_notification", "notification": serialize(
            stored, current_device_id=device_id, delivery_status="pending")})
