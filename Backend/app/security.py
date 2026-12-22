"""Passwords, session tokens and recovery codes. Standard library only."""

from __future__ import annotations

import base64
import hashlib
import hmac
import os
import re
import secrets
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

def new_recovery_codes(count: int = 8) -> list[str]:
    codes = []
    for _ in range(count):
        raw = secrets.token_hex(6).upper()
        codes.append(f"{raw[0:4]}-{raw[4:8]}-{raw[8:12]}")
    return codes

def hash_recovery(code: str) -> str:
    return sha256_hex(re.sub(r"[^A-Z0-9]", "", code.upper()))
