"""Talking to Google: ID-token verification and the OAuth code flow.

Kept separate so tests can replace the network calls. Tests set `_TRANSPORT` to an httpx.MockTransport;
ID-token checks go through the same transport because google-auth fetches Google's signing keys with it.
"""

from __future__ import annotations

import base64
import hashlib
import secrets
from types import SimpleNamespace
from urllib.parse import urlencode

import httpx
from google.auth import exceptions as google_exceptions
from google.auth import transport as google_transport
from google.oauth2 import id_token as google_id_token

from .config import Settings

AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
TOKEN_URL = "https://oauth2.googleapis.com/token"
ISSUERS = ("accounts.google.com", "https://accounts.google.com")
SIGN_IN_SCOPE = "openid email profile"
TIMEOUT_S = 15.0
_TRANSPORT: httpx.BaseTransport | None = None  # tests only


class GoogleAuthError(Exception):
    """Google refused, or could not be reached. `message` is safe to show to the user."""

    def __init__(self, message: str, status_code: int = 400) -> None:
        super().__init__(message)
        self.message = message
        self.status_code = status_code


def http_client() -> httpx.Client:
    return httpx.Client(timeout=TIMEOUT_S, transport=_TRANSPORT)


class HttpxRequest(google_transport.Request):
    """google-auth's request callable, over httpx. Used to fetch Google's public keys and to refresh service-account tokens."""

    def __call__(self, url, method="GET", body=None, headers=None, timeout=None, **kwargs):
        try:
            with httpx.Client(timeout=timeout or TIMEOUT_S, transport=_TRANSPORT) as client:
                resp = client.request(method, url, content=body, headers=headers)
        except httpx.HTTPError as exc:
            raise google_exceptions.TransportError(f"could not reach {url}") from exc
        return SimpleNamespace(status=resp.status_code, headers=dict(resp.headers), data=resp.content)


def verify_id_token(token: str, settings: Settings) -> dict:
    """Validate a Google ID token (signature, expiry, issuer, audience).

    Returns the claims. Raises GoogleAuthError when the token is invalid or Google has not verified the email.
    """
    try:
        claims = google_id_token.verify_oauth2_token(
            token, HttpxRequest(), audience=settings.google_client_id, clock_skew_in_seconds=10,
        )
    except (ValueError, google_exceptions.GoogleAuthError) as exc:
        raise GoogleAuthError(f"Invalid Google token: {exc}") from None
    if claims.get("iss") not in ISSUERS:
        raise GoogleAuthError("Invalid Google token issuer.")
    if not claims.get("email") or not claims.get("email_verified"):
        raise GoogleAuthError("Your Google account's email is not verified.")
    return claims


def new_pkce() -> tuple[str, str]:
    """Returns (code_verifier, code_challenge) for PKCE (S256)."""
    verifier = secrets.token_urlsafe(64)[:96]
    challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
    return verifier, challenge


def authorization_url(settings: Settings, *, state: str, code_challenge: str, redirect_uri: str,
                      scope: str, extra: dict[str, str] | None = None) -> str:
    params = {
        "client_id": settings.google_client_id,
        "redirect_uri": redirect_uri,
        "response_type": "code",
        "scope": scope,
        "state": state,
        "code_challenge": code_challenge,
        "code_challenge_method": "S256",
        **(extra or {}),
    }
    return AUTH_URL + "?" + urlencode(params)


def token_endpoint(data: dict) -> tuple[int, dict | None]:
    """POSTs to Google's token endpoint. Returns (status, JSON body or None when the reply is not JSON)."""
    try:
        with http_client() as client:
            resp = client.post(TOKEN_URL, data=data)
    except httpx.HTTPError as exc:
        raise GoogleAuthError(f"Could not reach Google: {type(exc).__name__}", 502) from None
    try:
        body = resp.json()
    except ValueError:  # not JSON, for example an HTML error page from a proxy
        body = None
    return resp.status_code, body if isinstance(body, dict) else None


def exchange_for_id_token(settings: Settings, code: str, code_verifier: str, redirect_uri: str) -> str:
    """Swaps the authorization code for an ID token (sign-in)."""
    status, body = token_endpoint({
        "code": code,
        "client_id": settings.google_client_id,
        "client_secret": settings.google_client_secret or "",
        "redirect_uri": redirect_uri,
        "grant_type": "authorization_code",
        "code_verifier": code_verifier,
    })
    if status != 200 or not body or not body.get("id_token"):
        raise GoogleAuthError(f"Google rejected the sign-in ({status}).")
    return body["id_token"]
