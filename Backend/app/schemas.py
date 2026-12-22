"""Request bodies for the API. Responses are plain dicts built in main.py."""

from __future__ import annotations

import re
from typing import Literal

from pydantic import BaseModel, ConfigDict, Field, field_validator

from .engine.models import Plan

EMAIL_RE = re.compile(r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
HOST_RE = re.compile(r"^[a-z0-9.-]{1,253}$")
HEX64_RE = re.compile(r"^[0-9a-f]{64}$")


class _Strict(BaseModel):
    model_config = ConfigDict(extra="forbid")


class SignUpIn(_Strict):
    email: str = Field(max_length=254)
    password: str = Field(min_length=8, max_length=256)

    @field_validator("email")
    @classmethod
    def _email(cls, value: str) -> str:
        value = value.strip().lower()
        if not EMAIL_RE.match(value):
            raise ValueError("enter a valid email address")
        return value


class SendCodeIn(_Strict):
    email: str = Field(max_length=254)
    password: str = Field(min_length=1, max_length=256)


class SignUpVerifyIn(_Strict):
    email: str = Field(max_length=254)
    password: str = Field(min_length=1, max_length=256)  # must match the password given to /signup
    code: str = Field(min_length=1, max_length=32)

    @field_validator("email")
    @classmethod
    def _email(cls, value: str) -> str:
        return value.strip().lower()


class EmailIn(_Strict):
    email: str = Field(max_length=254)

    @field_validator("email")
    @classmethod
    def _email(cls, value: str) -> str:
        return value.strip().lower()


class PasswordConfirmIn(_Strict):
    password: str = Field(min_length=1, max_length=256)


class ResetPasswordIn(_Strict):
    email: str = Field(max_length=254)
    code: str = Field(min_length=1, max_length=32)  # the 6-digit email code, or a recovery code
    new_password: str = Field(min_length=8, max_length=256)

    @field_validator("email")
    @classmethod
    def _email(cls, value: str) -> str:
        return value.strip().lower()


class SignInIn(_Strict):
    email: str = Field(max_length=254)
    password: str = Field(min_length=1, max_length=256)
    # Only an account whose email is not verified yet needs this: the first request then emails a code
    # and answers 403, and the second request sends the 6-digit code to finish. Other accounts ignore it.
    code: str = Field(default="", max_length=32)


class AllowedDomainsIn(_Strict):
    domains: list[str] = Field(max_length=50)

    @field_validator("domains")
    @classmethod
    def _hosts(cls, values: list[str]) -> list[str]:
        cleaned = sorted({v.strip().lower() for v in values})
        for host in cleaned:
            if not HOST_RE.match(host):
                raise ValueError(f"not a host name: {host!r}")
        return cleaned


class ValidateIn(_Strict):
    plan: Plan


class RunIn(_Strict):
    plan: Plan


class DecisionIn(_Strict):
    decision: Literal["approve", "deny"]
    args_hash: str | None = None  # required for approve: binds the answer to the exact arguments shown
    reason: str | None = Field(default=None, max_length=300)

    @field_validator("args_hash")
    @classmethod
    def _hash(cls, value: str | None) -> str | None:
        if value is not None and not HEX64_RE.match(value):
            raise ValueError("args_hash must be a 64-character hex digest")
        return value


class TeachIn(_Strict):
    phrase: str = Field(min_length=1, max_length=200)
    plan: Plan


class UnderstandIn(_Strict):
    text: str = Field(min_length=1, max_length=500)


class ChatIn(_Strict):
    text: str = Field(min_length=1, max_length=500)


class DeviceIn(_Strict):
    name: str = Field(min_length=1, max_length=60)
    platform: Literal["windows", "macos", "linux", "android", "ios"]
    roles: list[Literal["controller", "target"]] = Field(min_length=1, max_length=2)
    public_key: str | None = Field(default=None, max_length=512)


class FilesRequestIn(_Strict):
    op: Literal["drives", "list"]
    path: str = Field(default="", max_length=1024)  # empty for "drives"; a folder path for "list"


class DeviceApproveIn(_Strict):
    approver_device_id: str = Field(min_length=1, max_length=64)


# ---- Google sign-in and Workspace -----------------------------------------------

class GoogleIdTokenIn(_Strict):
    id_token: str = Field(min_length=20, max_length=8192)


class GoogleLoginStartIn(_Strict):
    # A secret random id the client keeps; only its hash is stored, so nobody else can collect the session.
    login_id: str = Field(min_length=32, max_length=128)


class ConnectStartIn(_Strict):
    connect_id: str = Field(min_length=32, max_length=128)
    services: list[Literal["calendar", "gmail", "contacts"]] = Field(
        default_factory=lambda: ["calendar", "gmail", "contacts"], max_length=3)


class ConnectPollIn(_Strict):
    connect_id: str = Field(min_length=32, max_length=128)


class CalendarEventIn(_Strict):
    summary: str = Field(min_length=1, max_length=250)
    start: str = Field(min_length=4, max_length=64)  # YYYY-MM-DD for all-day, or an ISO date and time
    end: str | None = Field(default=None, max_length=64)
    description: str | None = Field(default=None, max_length=4000)
    location: str | None = Field(default=None, max_length=300)
    attendees: list[str] = Field(default_factory=list, max_length=50)

    @field_validator("attendees")
    @classmethod
    def _emails(cls, values: list[str]) -> list[str]:
        for value in values:
            if not EMAIL_RE.match(value.strip()):
                raise ValueError(f"not an email address: {value!r}")
        return [v.strip() for v in values]


class GmailSendIn(_Strict):
    to: str = Field(max_length=254)
    subject: str = Field(min_length=1, max_length=300)
    body: str = Field(min_length=1, max_length=20000)
    cc: list[str] = Field(default_factory=list, max_length=50)

    @field_validator("to")
    @classmethod
    def _to(cls, value: str) -> str:
        value = value.strip()
        if not EMAIL_RE.match(value):
            raise ValueError("enter a valid email address")
        return value

    @field_validator("cc")
    @classmethod
    def _cc(cls, values: list[str]) -> list[str]:
        for value in values:
            if not EMAIL_RE.match(value.strip()):
                raise ValueError(f"not an email address: {value!r}")
        return [v.strip() for v in values]


class ContactIn(_Strict):
    name: str = Field(min_length=1, max_length=120)
    email: str | None = Field(default=None, max_length=254)
    phone: str | None = Field(default=None, max_length=40)
    organization: str | None = Field(default=None, max_length=120)

    @field_validator("email")
    @classmethod
    def _email(cls, value: str | None) -> str | None:
        if value is None or not value.strip():
            return None
        value = value.strip()
        if not EMAIL_RE.match(value):
            raise ValueError("enter a valid email address")
        return value

    @field_validator("phone", "organization")
    @classmethod
    def _clean(cls, value: str | None) -> str | None:
        value = (value or "").strip()
        return value or None


# ---- Security notifications, push tokens and task notifications ----------------------

class PushTokenIn(_Strict):
    token: str = Field(min_length=20, max_length=4096)
    platform: Literal["android"] = "android"
    provider: Literal["fcm"] = "fcm"


class PushTokenDeleteIn(_Strict):
    token: str | None = Field(default=None, min_length=1, max_length=4096)


class SecuritySettingsPatchIn(_Strict):
    login_alerts_enabled: bool | None = None
    security_alerts_enabled: bool | None = None


class TaskNotifyIn(_Strict):
    title: str = Field(min_length=1, max_length=200)
    message: str = Field(min_length=1, max_length=1000)


# ---- Personal memory (no language model) ----------------------------------------------

class AppsIn(_Strict):
    apps: list[dict] = Field(max_length=800)  # [{"name": "..."}]


class TaskRunIn(_Strict):
    goal: str = Field(min_length=1, max_length=200)
    steps: list[dict] = Field(max_length=50)  # [{label, tool, args, ok, error}]; cleaned before it is stored


class LaunchIn(_Strict):
    action: str = Field(min_length=1, max_length=40)
    url: str | None = Field(default=None, max_length=2000)
    browser: str | None = Field(default=None, max_length=40)
    app: str | None = Field(default=None, max_length=120)
    ok: bool = True


class PreferenceIn(_Strict):
    value: str = Field(min_length=1, max_length=200)


class DeviceInfoIn(_Strict):
    """What the app knows about the device it runs on. Every field is optional; empty ones are ignored."""

    platform: Literal["windows", "macos", "linux", "android", "ios"] | None = None
    device_name: str | None = Field(default=None, max_length=100)
    model: str | None = Field(default=None, max_length=100)
    os_name: str | None = Field(default=None, max_length=100)
    os_version: str | None = Field(default=None, max_length=50)
    app_version: str | None = Field(default=None, max_length=20)


class HeartbeatIn(_Strict):
    status: Literal["online", "offline", "reconnect", "last_seen"] = "online"
    device: DeviceInfoIn | None = None


class PasswordChangeIn(_Strict):
    current_password: str = Field(default="", max_length=256)  # not needed when the account has no password yet
    new_password: str = Field(min_length=8, max_length=256)
    revoke_other_sessions: bool = False


class FileRequestIn(_Strict):
    """A file operation asked of one computer. The allowed ops and their payload rules are in app/remote_files.py."""

    op: str = Field(min_length=1, max_length=24)
    payload: dict = Field(default_factory=dict)


class FileRespondIn(_Strict):
    """A computer's answer to one file request (the same fields as its socket reply)."""

    ok: bool = True
    result: dict | None = None
    error: str | None = Field(default=None, max_length=1000)


class LocalFileActivityIn(_Strict):
    """A file operation a computer did on its own, reported for the activity log. Never contents."""

    op: str = Field(min_length=1, max_length=24)
    payload: dict = Field(default_factory=dict)
    ok: bool = True
    error: str | None = Field(default=None, max_length=500)
