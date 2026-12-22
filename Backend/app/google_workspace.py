"""Google Workspace: the account's Google tokens (encrypted at rest) and the Calendar, Gmail and Contacts calls.

Times are Unix seconds (floats), as elsewhere in the store. Errors are GoogleAuthError, with an HTTP status.
"""

from __future__ import annotations

import base64
import hashlib
import html
import re
from datetime import datetime, timedelta, timezone
from email.message import EmailMessage
from urllib.parse import urlencode

import httpx
from cryptography.fernet import Fernet, InvalidToken

from . import google_auth
from .config import Settings
from .google_auth import GoogleAuthError

BASE_SCOPES = [
    "openid",
    "https://www.googleapis.com/auth/userinfo.email",
]

SERVICE_SCOPES: dict[str, list[str]] = {
    "calendar": [
        "https://www.googleapis.com/auth/calendar.events",
        "https://www.googleapis.com/auth/calendar.readonly",
    ],
    "gmail": [
        "https://www.googleapis.com/auth/gmail.readonly",
        "https://www.googleapis.com/auth/gmail.send",
    ],
    "contacts": [
        "https://www.googleapis.com/auth/contacts",
    ],
}
SERVICES = tuple(SERVICE_SCOPES)

CALENDAR_API = "https://www.googleapis.com/calendar/v3"
GMAIL_API = "https://gmail.googleapis.com/gmail/v1/users/me"
PEOPLE_API = "https://people.googleapis.com/v1"
USERINFO_URL = "https://www.googleapis.com/oauth2/v2/userinfo"
REVOKE_URL = "https://oauth2.googleapis.com/revoke"


def _now() -> float:
    return datetime.now(timezone.utc).timestamp()


def _fernet(encryption_key: str) -> Fernet:
    digest = hashlib.sha256(b"mindsync-google-workspace:" + encryption_key.encode("utf-8")).digest()
    return Fernet(base64.urlsafe_b64encode(digest))


def encrypt_token(encryption_key: str, token: str | None) -> str | None:
    if not token:
        return None
    return _fernet(encryption_key).encrypt(token.encode("utf-8")).decode("ascii")


def decrypt_token(encryption_key: str | None, cipher: str | None) -> str | None:
    if not cipher or not encryption_key:  # without the key a stored token cannot be read, so it counts as absent
        return None
    try:
        return _fernet(encryption_key).decrypt(cipher.encode("ascii")).decode("utf-8")
    except (InvalidToken, ValueError):
        return None


def scopes_for_services(services: list[str] | None = None) -> list[str]:
    chosen = services or list(SERVICES)
    scopes = list(BASE_SCOPES)
    for svc in chosen:
        for sc in SERVICE_SCOPES.get(svc, ()):
            if sc not in scopes:
                scopes.append(sc)
    return scopes


def service_flags(scopes_raw: str | None) -> dict[str, bool]:
    granted = set((scopes_raw or "").split())
    return {
        "calendar": bool(granted & {
            "https://www.googleapis.com/auth/calendar",
            "https://www.googleapis.com/auth/calendar.events",
            "https://www.googleapis.com/auth/calendar.readonly",
        }),
        "gmail": bool(granted & {
            "https://www.googleapis.com/auth/gmail.readonly",
            "https://www.googleapis.com/auth/gmail.modify",
            "https://www.googleapis.com/auth/gmail.send",
            "https://mail.google.com/",
        }),
        "contacts": bool(granted & {
            "https://www.googleapis.com/auth/contacts",
            "https://www.googleapis.com/auth/contacts.readonly",
        }),
    }


def integration_status(row: dict | None, configured: bool) -> dict:
    """What the apps show on the Google settings screen. Never includes a token."""
    if row is None:
        return {
            "configured": configured,
            "connected": False,
            "google_email": None,
            "services": {"calendar": False, "gmail": False, "contacts": False},
            "scopes": [],
            "connected_at": None,
            "updated_at": None,
        }
    scopes_list = [sc for sc in (row["scopes"] or "").split() if sc]
    return {
        "configured": configured,
        "connected": bool(row["refresh_token_enc"] or row["access_token_enc"]),
        "google_email": row["google_email"],
        "services": service_flags(row["scopes"]),
        "scopes": scopes_list,
        "connected_at": _iso(row["connected_at"]),
        "updated_at": _iso(row["updated_at"]),
    }


def _iso(ts: float | None) -> str | None:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat() if ts else None


def authorization_url(settings: Settings, *, state: str, code_challenge: str, redirect_uri: str,
                      services: list[str] | None = None) -> str:
    return google_auth.AUTH_URL + "?" + urlencode({
        "client_id": settings.google_client_id,
        "redirect_uri": redirect_uri,
        "response_type": "code",
        "scope": " ".join(scopes_for_services(services)),
        "state": state,
        "code_challenge": code_challenge,
        "code_challenge_method": "S256",
        "access_type": "offline",
        "include_granted_scopes": "true",
        "prompt": "consent select_account",
    })


def _fetch_google_email(access_token: str, id_token: str | None, settings: Settings) -> str | None:
    if id_token:
        try:
            claims = google_auth.verify_id_token(id_token, settings)
            if claims.get("email"):
                return str(claims["email"]).strip().lower()
        except GoogleAuthError:
            pass
    try:
        with google_auth.http_client() as client:
            resp = client.get(USERINFO_URL, headers={"Authorization": f"Bearer {access_token}"})
        if resp.status_code == 200:
            data = resp.json()
            if isinstance(data, dict) and data.get("email"):
                return str(data["email"]).strip().lower()
    except (httpx.HTTPError, ValueError):
        pass
    return None


def exchange_code(settings: Settings, code: str, code_verifier: str, redirect_uri: str) -> dict:
    """Swaps the code for tokens. Returns the access token, refresh token (when Google gives one), expiry and email."""
    status, data = google_auth.token_endpoint({
        "code": code,
        "client_id": settings.google_client_id,
        "client_secret": settings.google_client_secret or "",
        "redirect_uri": redirect_uri,
        "grant_type": "authorization_code",
        "code_verifier": code_verifier,
    })
    if status != 200 or not data or not data.get("access_token"):
        detail = (data.get("error_description") or data.get("error")) if data else None
        raise GoogleAuthError(f"Google rejected the authorization ({detail or status}).", 400)
    email = _fetch_google_email(data["access_token"], data.get("id_token"), settings)
    return {
        "access_token": data["access_token"],
        "refresh_token": data.get("refresh_token"),
        "expires_in": int(data.get("expires_in") or 3600),
        "scope": str(data.get("scope") or ""),
        "email": email,
    }


def refresh_access_token(settings: Settings, refresh_token: str) -> dict:
    status, data = google_auth.token_endpoint({
        "client_id": settings.google_client_id,
        "client_secret": settings.google_client_secret or "",
        "refresh_token": refresh_token,
        "grant_type": "refresh_token",
    })
    if status != 200 or not data or not data.get("access_token"):
        if data and data.get("error") == "invalid_grant":
            raise GoogleAuthError("Your Google connection expired or was revoked. Reconnect Google in Settings.", 401)
        raise GoogleAuthError(f"Failed to refresh Google access ({status}).", 502)
    return {
        "access_token": data["access_token"],
        "expires_in": int(data.get("expires_in") or 3600),
        "refresh_token": data.get("refresh_token"),
        "scope": str(data.get("scope") or ""),
    }


def revoke_token(token: str | None) -> None:
    if not token:
        return
    try:
        with google_auth.http_client() as client:
            client.post(REVOKE_URL, params={"token": token})
    except httpx.HTTPError:
        pass  # the local connection is removed either way


def refresh_if_needed(settings: Settings, row: dict, now: float) -> tuple[str, dict | None]:
    """Returns (access token, changes to save). The changes are None when the stored token is still fresh."""
    access_token = decrypt_token(settings.encryption_key, row["access_token_enc"])
    if access_token and row["token_expires_at"] and row["token_expires_at"] > now + 60:
        return access_token, None
    refresh_token = decrypt_token(settings.encryption_key, row["refresh_token_enc"])
    if not refresh_token:
        raise GoogleAuthError("Google connection needs to be reconnected in Settings.", 401)
    refreshed = refresh_access_token(settings, refresh_token)
    changes: dict = {
        "access_token_enc": encrypt_token(settings.encryption_key, refreshed["access_token"]),
        "token_expires_at": now + refreshed["expires_in"],
        "updated_at": now,
    }
    if refreshed.get("refresh_token"):
        changes["refresh_token_enc"] = encrypt_token(settings.encryption_key, refreshed["refresh_token"])
    if refreshed.get("scope"):
        merged = set((row["scopes"] or "").split()) | set(refreshed["scope"].split())
        changes["scopes"] = " ".join(sorted(merged))
    return refreshed["access_token"], changes


def _google_request(method: str, url: str, access_token: str, **kwargs) -> dict:
    headers = {"Authorization": f"Bearer {access_token}"}
    try:
        with google_auth.http_client() as client:
            r = client.request(method, url, headers=headers, **kwargs)
    except httpx.HTTPError as exc:
        raise GoogleAuthError(f"Could not reach Google API: {type(exc).__name__}", 502) from None
    if r.status_code == 204:
        return {}
    try:
        data = r.json()
    except ValueError:
        data = None
    if not (200 <= r.status_code < 300):
        msg = None
        if isinstance(data, dict):
            err = data.get("error")
            if isinstance(err, dict):
                msg = err.get("message")
            elif isinstance(err, str):
                msg = err
        if r.status_code == 401:
            raise GoogleAuthError("Google authorization expired. Reconnect Google in Settings.", 401)
        if r.status_code == 403:
            raise GoogleAuthError(msg or "Google permission missing. Reconnect Google and grant access.", 403)
        raise GoogleAuthError(msg or f"Google API returned {r.status_code}.", 502 if r.status_code >= 500 else 400)
    return data if isinstance(data, dict) else {}


# ---- Google Calendar -------------------------------------------------------------


def _format_event(ev: dict) -> dict:
    start_obj = ev.get("start") or {}
    end_obj = ev.get("end") or {}
    all_day = "date" in start_obj and "dateTime" not in start_obj
    return {
        "id": ev.get("id") or "",
        "summary": ev.get("summary") or "(No title)",
        "description": ev.get("description") or "",
        "location": ev.get("location") or "",
        "start": start_obj.get("dateTime") or start_obj.get("date") or "",
        "end": end_obj.get("dateTime") or end_obj.get("date") or "",
        "all_day": all_day,
        "status": ev.get("status") or "confirmed",
        "html_link": ev.get("htmlLink") or "",
        "attendees": [
            {
                "email": a.get("email") or "",
                "name": a.get("displayName") or "",
                "status": a.get("responseStatus") or "",
            }
            for a in (ev.get("attendees") or [])
            if isinstance(a, dict) and a.get("email")
        ],
    }


def list_calendar_events(access_token: str, *, time_min: str | None = None, time_max: str | None = None,
                         query: str | None = None, max_results: int = 15) -> list[dict]:
    params: dict[str, str | int] = {
        "singleEvents": "true",
        "orderBy": "startTime",
        "maxResults": max(1, min(int(max_results), 50)),
        "timeMin": time_min or datetime.now(timezone.utc).isoformat(),
    }
    if time_max:
        params["timeMax"] = time_max
    if query and query.strip():
        params["q"] = query.strip()
    data = _google_request("GET", f"{CALENDAR_API}/calendars/primary/events", access_token, params=params)
    items = data.get("items") or []
    return [_format_event(ev) for ev in items if isinstance(ev, dict)]


def _normalize_event_time(raw: str) -> tuple[dict, bool]:
    val = raw.strip()
    if re.fullmatch(r"\d{4}-\d{2}-\d{2}", val):
        return {"date": val}, True
    try:
        dt = datetime.fromisoformat(val.replace("Z", "+00:00"))
    except ValueError:
        raise GoogleAuthError(f"Invalid event date/time: {raw}", 422) from None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return {"dateTime": dt.isoformat()}, False


def create_calendar_event(access_token: str, *, summary: str, start: str, end: str | None = None,
                          description: str | None = None, location: str | None = None,
                          attendees: list[str] | None = None) -> dict:
    start_obj, all_day = _normalize_event_time(start)
    if end and end.strip():
        end_obj, _ = _normalize_event_time(end)
    elif all_day:
        start_date = datetime.strptime(start_obj["date"], "%Y-%m-%d").date()
        end_obj = {"date": (start_date + timedelta(days=1)).isoformat()}
    else:
        dt = datetime.fromisoformat(start_obj["dateTime"])
        end_obj = {"dateTime": (dt + timedelta(hours=1)).isoformat()}

    payload: dict = {"summary": summary.strip(), "start": start_obj, "end": end_obj}
    if description and description.strip():
        payload["description"] = description.strip()
    if location and location.strip():
        payload["location"] = location.strip()
    if attendees:
        payload["attendees"] = [{"email": a.strip()} for a in attendees if a and a.strip()]
    created = _google_request("POST", f"{CALENDAR_API}/calendars/primary/events", access_token, json=payload)
    return _format_event(created)


# ---- Gmail -------------------------------------------------------------------------


def _header_map(headers: list[dict] | None) -> dict[str, str]:
    out: dict[str, str] = {}
    for h in headers or []:
        if isinstance(h, dict) and h.get("name"):
            out[str(h["name"]).lower()] = str(h.get("value") or "")
    return out


def _b64url_decode(raw: str | None) -> str:
    if not raw:
        return ""
    padded = raw + "=" * (-len(raw) % 4)
    try:
        return base64.urlsafe_b64decode(padded.encode("ascii")).decode("utf-8", errors="replace")
    except Exception:
        return ""


def _extract_body(payload: dict | None) -> str:
    if not isinstance(payload, dict):
        return ""
    mime = (payload.get("mimeType") or "").lower()
    body_data = (payload.get("body") or {}).get("data")
    if mime == "text/plain" and body_data:
        return _b64url_decode(body_data).strip()
    plain_parts: list[str] = []
    html_parts: list[str] = []
    for part in payload.get("parts") or []:
        if not isinstance(part, dict):
            continue
        pmime = (part.get("mimeType") or "").lower()
        if pmime == "text/plain":
            text = _b64url_decode((part.get("body") or {}).get("data"))
            if text:
                plain_parts.append(text.strip())
        elif pmime == "text/html":
            raw_html = _b64url_decode((part.get("body") or {}).get("data"))
            if raw_html:
                cleaned = re.sub(r"<(script|style)[^>]*>.*?</\1>", "", raw_html, flags=re.S | re.I)
                cleaned = re.sub(r"<[^>]+>", " ", cleaned)
                html_parts.append(re.sub(r"\s+", " ", html.unescape(cleaned)).strip())
        elif part.get("parts"):
            nested = _extract_body(part)
            if nested:
                plain_parts.append(nested)
    if plain_parts:
        return "\n\n".join(plain_parts)
    if html_parts:
        return "\n\n".join(html_parts)
    if body_data:
        raw_text = _b64url_decode(body_data)
        if mime == "text/html":
            raw_text = re.sub(r"<[^>]+>", " ", raw_text)
            return re.sub(r"\s+", " ", html.unescape(raw_text)).strip()
        return raw_text.strip()
    return ""


def _format_gmail_summary(msg: dict) -> dict:
    headers = _header_map((msg.get("payload") or {}).get("headers"))
    return {
        "id": msg.get("id") or "",
        "thread_id": msg.get("threadId") or "",
        "from": headers.get("from") or "",
        "to": headers.get("to") or "",
        "subject": headers.get("subject") or "(No subject)",
        "date": headers.get("date") or "",
        "snippet": html.unescape(msg.get("snippet") or ""),
        "unread": "UNREAD" in (msg.get("labelIds") or []),
    }


def list_gmail_messages(access_token: str, *, query: str | None = None, max_results: int = 10) -> list[dict]:
    params: dict[str, str | int] = {"maxResults": max(1, min(int(max_results), 25))}
    if query and query.strip():
        params["q"] = query.strip()
    listing = _google_request("GET", f"{GMAIL_API}/messages", access_token, params=params)
    out: list[dict] = []
    for ref in listing.get("messages") or []:
        mid = ref.get("id") if isinstance(ref, dict) else None
        if not mid:
            continue
        detail = _google_request(
            "GET", f"{GMAIL_API}/messages/{mid}", access_token,
            params=[("format", "metadata"), ("metadataHeaders", "From"), ("metadataHeaders", "To"),
                    ("metadataHeaders", "Subject"), ("metadataHeaders", "Date")],
        )
        out.append(_format_gmail_summary(detail))
    return out


def get_gmail_message(access_token: str, message_id: str) -> dict:
    detail = _google_request("GET", f"{GMAIL_API}/messages/{message_id}", access_token, params={"format": "full"})
    summary = _format_gmail_summary(detail)
    summary["body"] = _extract_body(detail.get("payload"))[:12000]
    return summary


def send_gmail_message(access_token: str, *, to: str, subject: str, body: str,
                       cc: list[str] | None = None) -> dict:
    msg = EmailMessage()
    msg["To"] = to.strip()
    cleaned_cc = [c.strip() for c in (cc or []) if c and c.strip()]
    if cleaned_cc:
        msg["Cc"] = ", ".join(cleaned_cc)
    msg["Subject"] = subject.strip()
    msg.set_content(body)
    raw = base64.urlsafe_b64encode(msg.as_bytes()).decode("ascii").rstrip("=")
    res = _google_request("POST", f"{GMAIL_API}/messages/send", access_token, json={"raw": raw})
    return {"ok": True, "id": res.get("id") or "", "thread_id": res.get("threadId") or ""}


# ---- Google Contacts (People API) ----------------------------------------------------


def _format_contact(person: dict) -> dict:
    names = person.get("names") or []
    emails = person.get("emailAddresses") or []
    phones = person.get("phoneNumbers") or []
    orgs = person.get("organizations") or []
    display_name = ""
    if names and isinstance(names[0], dict):
        display_name = names[0].get("displayName") or f"{names[0].get('givenName', '')} {names[0].get('familyName', '')}".strip()
    email_list = [e.get("value") for e in emails if isinstance(e, dict) and e.get("value")]
    phone_list = [p.get("value") for p in phones if isinstance(p, dict) and p.get("value")]
    org_name = ""
    if orgs and isinstance(orgs[0], dict):
        org_name = " · ".join(x for x in (orgs[0].get("title"), orgs[0].get("name")) if x)
    return {
        "resource_name": person.get("resourceName") or "",
        "name": display_name or (email_list[0] if email_list else (phone_list[0] if phone_list else "Unnamed contact")),
        "emails": email_list,
        "phones": phone_list,
        "organization": org_name,
    }


def list_or_search_contacts(access_token: str, *, query: str | None = None, page_size: int = 20) -> list[dict]:
    size = max(1, min(int(page_size), 50))
    q = (query or "").strip()
    if q:
        data = _google_request(
            "GET", f"{PEOPLE_API}/people:searchContacts", access_token,
            params={"query": q, "pageSize": min(size, 30), "readMask": "names,emailAddresses,phoneNumbers,organizations"},
        )
        results = data.get("results") or []
        return [_format_contact(r["person"]) for r in results if isinstance(r, dict) and isinstance(r.get("person"), dict)]
    data = _google_request(
        "GET", f"{PEOPLE_API}/people/me/connections", access_token,
        params={"pageSize": size, "sortOrder": "FIRST_NAME_ASCENDING",
                "personFields": "names,emailAddresses,phoneNumbers,organizations"},
    )
    return [_format_contact(p) for p in data.get("connections") or [] if isinstance(p, dict)]


def create_contact(access_token: str, *, name: str, email: str | None = None, phone: str | None = None,
                   organization: str | None = None) -> dict:
    parts = name.strip().split(None, 1)
    name_obj = {"givenName": parts[0]}
    if len(parts) > 1:
        name_obj["familyName"] = parts[1]
    payload: dict = {"names": [name_obj]}
    if email and email.strip():
        payload["emailAddresses"] = [{"value": email.strip()}]
    if phone and phone.strip():
        payload["phoneNumbers"] = [{"value": phone.strip()}]
    if organization and organization.strip():
        payload["organizations"] = [{"name": organization.strip()}]
    person = _google_request(
        "POST", f"{PEOPLE_API}/people:createContact", access_token,
        params={"personFields": "names,emailAddresses,phoneNumbers,organizations"}, json=payload,
    )
    return _format_contact(person)
