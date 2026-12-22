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
