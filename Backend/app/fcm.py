"""Firebase Cloud Messaging (HTTP v1) for Android data pushes.

Optional. Without FCM_PROJECT_ID and a service account (FCM_SERVICE_ACCOUNT_JSON or FCM_SERVICE_ACCOUNT_FILE),
nothing is sent and every send returns "skipped", so the rest of the server behaves the same.
"""

from __future__ import annotations

import json
import logging
import threading
from pathlib import Path
from typing import Any

import httpx
from google.oauth2 import service_account

from . import google_auth
from .config import Settings

log = logging.getLogger("mindsync.fcm")
FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging"
_lock = threading.Lock()
_cache: dict[str, Any] = {}  # {"key": ..., "creds": ..., "project_id": ...}


def service_account_info(settings: Settings) -> dict | None:
    raw = (settings.fcm_service_account_json or "").strip()
    if raw:
        try:
            data = json.loads(raw)
        except ValueError:
            log.warning("FCM_SERVICE_ACCOUNT_JSON is not valid JSON")
            return None
        return data if isinstance(data, dict) else None
    path = (settings.fcm_service_account_file or "").strip()
    if path and Path(path).is_file():
        try:
            data = json.loads(Path(path).read_text(encoding="utf-8"))
        except (OSError, ValueError) as exc:
            log.warning("Could not read FCM_SERVICE_ACCOUNT_FILE: %s", type(exc).__name__)
            return None
        return data if isinstance(data, dict) else None
    return None


def is_configured(settings: Settings) -> bool:
    return settings.fcm_enabled and service_account_info(settings) is not None


def _credentials(settings: Settings) -> tuple[Any, str] | None:
    info = service_account_info(settings)
    if not info:
        return None
    project_id = (settings.fcm_project_id or str(info.get("project_id") or "")).strip()
    if not project_id:
        return None
    key = f"{project_id}:{info.get('private_key_id', '')}:{info.get('client_email', '')}"
    with _lock:
        if _cache.get("key") != key:
            _cache.update(
                key=key,
                creds=service_account.Credentials.from_service_account_info(info, scopes=[FCM_SCOPE]),
                project_id=project_id,
            )
        creds = _cache["creds"]
        if not creds.valid:
            creds.refresh(google_auth.HttpxRequest())
        return creds, _cache["project_id"]


def send_data_push(settings: Settings, token: str, data: dict[str, Any], *, high_priority: bool = True) -> str:
    """Sends one data message to an Android device. Returns "sent", "unregistered", "skipped" or "failed".

    "unregistered" means the token is dead and should be forgotten. Nothing here raises.
    """
    clean_token = (token or "").strip()
    if not clean_token:
        return "skipped"
    try:
        loaded = _credentials(settings)
    except Exception as exc:  # noqa: BLE001 - a bad key must not break the request that triggered the push
        log.warning("FCM credentials unavailable: %s", type(exc).__name__)
        return "failed"
    if loaded is None:
        return "skipped"
    creds, project_id = loaded
    # FCM requires every value in message.data to be a string.
    safe_data = {str(k): ("" if v is None else str(v))[:1000] for k, v in data.items()}
    body = {"message": {"token": clean_token, "data": safe_data,
                        "android": {"priority": "HIGH" if high_priority else "NORMAL", "ttl": "86400s"}}}
    try:
        with google_auth.http_client() as client:
            res = client.post(
                f"https://fcm.googleapis.com/v1/projects/{project_id}/messages:send",
                headers={"Authorization": f"Bearer {creds.token}", "Content-Type": "application/json"},
                json=body,
            )
    except httpx.HTTPError as exc:
        log.warning("FCM request error: %s", type(exc).__name__)
        return "failed"
    if 200 <= res.status_code < 300:
        return "sent"
    text = res.text or ""
    if res.status_code in (404, 410) or "UNREGISTERED" in text or "Requested entity was not found" in text:
        return "unregistered"
    log.warning("FCM HTTP %s", res.status_code)
    return "failed"
