"""Passwords, session tokens, TOTP (RFC 6238) and recovery codes. Standard library only."""

from __future__ import annotations

import base64
import hashlib
import hmac
import os
import re
import secrets
import struct
from urllib.parse import quote

_SCRYPT_N, _SCRYPT_R, _SCRYPT_P = 2**14, 8, 1


def _b64(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def hash_password(password: str) -> str:
    salt = os.urandom(16)
    digest = hashlib.scrypt(password.encode("utf-8"), salt=salt, n=_SCRYPT_N, r=_SCRYPT_R, p=_SCRYPT_P, dklen=32)
    return f"scrypt${_SCRYPT_N}${_SCRYPT_R}${_SCRYPT_P}${_b64(salt)}${_b64(digest)}"


def verify_password(password: str, stored: str) -> bool:
    try:
        _, n, r, p, salt_b64, digest_b64 = stored.split("$")
        salt = base64.b64decode(salt_b64)
        expected = base64.b64decode(digest_b64)
    except ValueError:
        return False
    actual = hashlib.scrypt(password.encode("utf-8"), salt=salt, n=int(n), r=int(r), p=int(p), dklen=len(expected))
    return hmac.compare_digest(actual, expected)


def new_token() -> str:
    return secrets.token_urlsafe(32)


def sha256_hex(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


# ---- TOTP ---------------------------------------------------------------

def new_totp_secret() -> str:
    return base64.b32encode(os.urandom(20)).decode("ascii").rstrip("=")


def _key(secret: str) -> bytes:
    padded = secret.upper() + "=" * (-len(secret) % 8)
    return base64.b32decode(padded)


def totp_at(secret: str, timestamp: float, step: int = 30, digits: int = 6) -> str:
    counter = struct.pack(">Q", int(timestamp // step))
    digest = hmac.new(_key(secret), counter, hashlib.sha1).digest()
    offset = digest[-1] & 0x0F
    value = struct.unpack(">I", digest[offset : offset + 4])[0] & 0x7FFFFFFF
    return f"{value % 10 ** digits:0{digits}d}"


def verify_totp(secret: str, code: str, now: float, last_step: int = -1, window: int = 1) -> int | None:
    """Return the matched time step, or None. Steps at or before last_step are rejected (no replay)."""
    current = int(now // 30)
    for drift in range(-window, window + 1):
        step = current + drift
        if step <= last_step:
            continue
        if hmac.compare_digest(totp_at(secret, step * 30), code):
            return step
    return None


def otpauth_uri(secret: str, email: str) -> str:
    return f"otpauth://totp/MindSync:{quote(email)}?secret={secret}&issuer=MindSync"


# ---- recovery codes -----------------------------------------------------

def new_recovery_codes(count: int = 8) -> list[str]:
    codes = []
    for _ in range(count):
        raw = secrets.token_hex(6).upper()
        codes.append(f"{raw[0:4]}-{raw[4:8]}-{raw[8:12]}")
    return codes


def hash_recovery(code: str) -> str:
    return sha256_hex(re.sub(r"[^A-Z0-9]", "", code.upper()))
