"""Remote files and remote actions: a phone (or another computer) asks a computer to list, read or change files,
or to open an app there. A request goes down the computer's open connection (or waits in a queue the computer
claims from), and the answer comes back to the requester through GET /v1/file-requests/{id}.

Nothing here calls a language model: the operations are the ones the apps send, and this module only checks them
against the allowlists below and writes the activity log.
"""

from __future__ import annotations

import json

from .presence import log_activity
from .store import Store

MAX_PAYLOAD_BYTES = 12_000_000
REQUEST_TTL_S = 120.0  # how long a request may wait for its answer
BUILD_TTL_S = 600.0  # building an Android APK takes minutes
PUSH_RECLAIM_AFTER_S = 8.0  # a request sent but not answered is handed out again after this
FOLDER_OPEN_DEDUP_S = 120.0  # re-listing a folder after every action is logged once per window
DESKTOP_PLATFORMS = {"windows", "macos", "linux"}

# Operations a phone may ask a computer for. "computer_task" is not here: it runs a model-driven loop.
OPS = {
    "drives", "list", "search", "read", "write_text", "upload", "mkdir", "rename", "copy", "move", "delete",
    "launch", "open_project", "check_service", "screenshot", "build_apk", "system", "close_app",
}

# Only these fields of a payload go into the activity log (never file contents).
LOGGED_PAYLOAD_KEYS = (
    "path", "new_name", "src_path", "dest_dir", "query", "root_path", "offset", "overwrite", "action", "project",
    "editor", "service", "mode", "url", "browser", "app",
)

SYSTEM_ACTIONS = {
    "wifi_on", "wifi_off", "bluetooth_on", "bluetooth_off", "volume_up", "volume_down", "mute",
    "play_pause", "next_track", "previous_track", "sleep", "restart", "shutdown",
}

# "launch": what may be opened on a computer. The computer app keeps the same list and refuses anything else.
PC_LAUNCH_ACTIONS = {
    "settings", "wifi", "bluetooth", "display", "sound", "battery", "update", "apps",
    "notepad", "calculator", "explorer", "task_manager", "control_panel", "browser", "lock",
    "chrome", "edge", "vscode", "terminal", "docker_desktop", "brave", "firefox", "safari",
    "open_folder", "close",
    "open_url", "open_app",
}

# Browsers "open_url" may use ("" = the computer's default browser).
PC_URL_BROWSERS = {"", "chrome", "edge", "brave", "firefox", "safari"}

# "close X": apps that may be closed (never explorer).
PC_CLOSABLE_APPS = {
    "settings", "wifi", "bluetooth", "display", "sound", "battery", "update", "apps",
    "notepad", "calculator", "task_manager", "chrome", "edge", "brave", "vscode", "terminal", "docker_desktop",
    "firefox", "safari",
}


def ttl_for(op: str) -> float:
    return BUILD_TTL_S if op == "build_apk" else REQUEST_TTL_S


def can_serve(device: dict | None) -> bool:
    """Only an approved computer that shares its files can answer requests."""
    return bool(device) and device["status"] == "active" and device["platform"] in DESKTOP_PLATFORMS \
        and "target" in device["roles"]


def _url_error(payload: dict) -> str | None:
    """Only plain web pages: http(s) addresses, no local files or app links."""
    url = str(payload.get("url") or "").strip()
    if not url or len(url) > 2000:
        return "Which website should be opened?"
    low = url.lower()
    if not (low.startswith("https://") or low.startswith("http://")):
        return "Only http and https web addresses can be opened."
    if any(c in url for c in ' "<>\\^`{|}') or any(ord(c) < 32 for c in url):
        return "That web address isn't valid."
    if str(payload.get("browser") or "").lower() not in PC_URL_BROWSERS:
        return f"'{payload.get('browser')}' is not a browser that can be used."
    return None


def payload_error(op: str, payload: dict) -> str | None:
    """Why this operation's payload is refused, or None when it is fine."""
    if op == "launch":
        action = str(payload.get("action") or "")
        if action not in PC_LAUNCH_ACTIONS:
            return f"'{action}' is not an action that can be run on a computer."
        if set(payload) - {"action", "path", "app", "url", "browser"}:
            return "Unexpected fields for launch."
        if action == "open_url":
            return _url_error(payload)
        if action == "open_app":
            app = str(payload.get("app") or "").strip()
            if not app or len(app) > 120 or any(c in app for c in '/\\:*?"<>|') or ".." in app:
                return "Which app should be opened?"
        if action == "close" and str(payload.get("app") or "") not in PC_CLOSABLE_APPS:
            return f"'{payload.get('app') or ''}' can't be closed remotely."
        if action == "open_folder" and not str(payload.get("path") or "").strip():
            return "Which folder should be opened?"
    elif op == "open_project":
        if set(payload) - {"project", "editor", "path"}:
            return "Unexpected fields for open_project."
        if not str(payload.get("project") or "").strip() and not str(payload.get("path") or "").strip():
            return "Which project should be opened?"
        editor = str(payload.get("editor") or "vscode").strip().lower()
        if editor not in {"vscode", "code", "explorer"}:
            return f"Unsupported editor '{editor}'."
    elif op == "system":
        if set(payload) - {"action"} or payload.get("action") not in SYSTEM_ACTIONS:
            return "Unknown system action."
    elif op == "close_app":
        if set(payload) - {"name"}:
            return "Unexpected fields for close_app."
        name = str(payload.get("name") or "").strip()
        if not name or len(name) > 120:
            return "Which app should be closed?"
    elif op == "check_service":
        if set(payload) - {"service"}:
            return "Unexpected fields for check_service."
        svc = str(payload.get("service") or "").strip()
        if not svc or len(svc) > 40 or not all(c.isalnum() or c in "_-." for c in svc):
            return "Invalid service name."
    elif op == "screenshot":
        if set(payload) - {"save", "dir"}:
            return "Unexpected fields for screenshot."
        d = payload.get("dir")
        if d is not None and (not isinstance(d, str) or len(d) > 400 or ".." in d.replace("\\", "/").split("/")):
            return "Invalid screenshot folder."
    elif op == "build_apk":
        if set(payload) - {"project", "mode", "path"}:
            return "Unexpected fields for build_apk."
        mode = str(payload.get("mode") or "release").strip().lower()
        if mode not in {"debug", "release"}:
            return "APK build mode must be debug or release."
    return None


def describe(op: str, payload: dict) -> tuple[str, str] | None:
    """(event_type, what happened) for an operation, or None when it is not worth a log entry."""
    path = str(payload.get("path") or "")
    if op == "read":
        offset = payload.get("offset")
        if offset is None:
            return "file_open", f"Opened {path}"
        # A chunked download is logged once, for its first piece. The offset comes from the client: never trust its type.
        try:
            first_piece = int(offset) == 0
        except (TypeError, ValueError, OverflowError):
            return None
        return ("file_download", f"Downloaded {path}") if first_piece else None
    if op == "write_text":
        return "file_edit", f"Edited and saved {path}"
    if op == "upload":
        verb = "Uploaded (replaced)" if payload.get("overwrite") else "Uploaded"
        return "file_upload", f"{verb} {path}"
    if op == "rename":
        return "file_rename", f"Renamed {path} → {payload.get('new_name') or ''}"
    if op == "copy":
        return "file_copy", f"Copied {payload.get('src_path') or ''} → {payload.get('dest_dir') or ''}"
    if op == "move":
        return "file_move", f"Moved {payload.get('src_path') or ''} → {payload.get('dest_dir') or ''}"
    if op == "delete":
        return "file_delete", f"Deleted {path}"
    if op == "mkdir":
        return "folder_create", f"Created folder {path}"
    if op == "list":
        return "folder_open", f"Opened folder {path}"
    if op == "search":
        where = payload.get("root_path") or "all drives"
        return "file_search", f"Searched “{payload.get('query') or ''}” in {where}"
    if op == "launch":
        action = payload.get("action")
        if action == "open_url":
            browser = f" in {payload['browser']}" if payload.get("browser") else ""
            return "pc_launch", f"Opened {payload.get('url') or 'a website'}{browser}"
        if action == "open_app":
            return "pc_launch", f"Opened {payload.get('app') or 'an app'}"
        what = payload.get("path") if action == "open_folder" else action
        return "pc_launch", f"Opened {what or ''} on the computer"
    if op == "open_project":
        proj = payload.get("project") or payload.get("path") or "project"
        return "pc_control", f"Opened {proj} in {payload.get('editor') or 'vscode'}"
    if op == "check_service":
        return "pc_control", f"Checked status of {payload.get('service') or 'service'}"
    if op == "screenshot":
        return "pc_control", "Took a desktop screenshot"
    if op == "build_apk":
        return "pc_control", f"Built {payload.get('project') or 'Android'} Android APK ({payload.get('mode') or 'release'})"
    return None  # "drives" (the drive list) and the rest are not logged


def logged_payload(payload: dict) -> dict:
    return {k: payload[k] for k in LOGGED_PAYLOAD_KEYS if k in payload}


def message_for(req: dict) -> dict:
    """The frame a computer receives for one request. It has the same shape as a live call (id, op, args), so the
    computer answers it the same way: {"id", "ok", "result" | "error"} on its connection."""
    return {"id": req["request_id"], "op": req["op"], "args": req["payload"]}


def status_view(row: dict) -> dict:
    result = None
    if row["result_json"]:
        try:
            result = json.loads(row["result_json"])
        except ValueError:
            result = None
    return {"request_id": row["id"], "status": row["status"], "op": row["op"], "result": result, "error": row["error"]}


def claim(store: Store, account_id: str, device_id: str, now: float) -> list[dict]:
    """Hands the computer the requests waiting for it. Each one is handed out once (it becomes "processing"); a
    request that was handed out but not answered within PUSH_RECLAIM_AFTER_S is handed out again."""
    rows = store.file_requests_for_target(account_id, device_id, created_after=now - BUILD_TTL_S,
                                          stale_before=now - PUSH_RECLAIM_AFTER_S, limit=10)
    out = []
    for row in rows:
        if row["created_at"] + ttl_for(row["op"]) < now:
            continue
        if not store.claim_file_request(account_id, row["id"], now, stale_before=now - PUSH_RECLAIM_AFTER_S):
            continue
        out.append({"request_id": row["id"], "requester_device_id": row["requester_device_id"], "op": row["op"],
                    "payload": json.loads(row["payload_json"] or "{}")})
    return out


def record_activity(store: Store, account_id: str, login_event: dict | None, device_name: str | None, op: str,
                    payload: dict, ok: bool, error: str | None, now: float) -> None:
    """Adds the activity log entry for an operation, under the sign-in that asked for it."""
    what = describe(op, payload)
    if what is None:
        return
    event_type, text = what
    text = f"{text} on {device_name or 'a computer'}"
    if event_type == "folder_open" and ok and login_event is not None and store.has_recent_activity(
            account_id, login_event["id"], event_type, text[:255], now - FOLDER_OPEN_DEDUP_S):
        return  # the apps re-list a folder after every action: one entry is enough
    if not ok:
        text = f"{text} — failed: {error or 'error'}"
    log_activity(store, account_id, login_event, event_type, text[:255], created_at=now)
