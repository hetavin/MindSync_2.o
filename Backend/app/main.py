"""HTTP API. Every request that touches user data takes its account id from the session token and nowhere else."""

import asyncio
import json
import logging
import re
import secrets
import time
import uuid
from contextlib import contextmanager
from dataclasses import dataclass
from datetime import datetime, timezone
from html import escape

from fastapi import BackgroundTasks, Depends, FastAPI, Header, HTTPException, Query, Request, Response, WebSocket, WebSocketDisconnect
from fastapi.responses import HTMLResponse, JSONResponse

from . import fcm, google_auth, memory, presence, remote_files, security
from . import google_workspace as gw
from . import security_notifications as sn
from .security_notifications import dispatch as dispatch_notification
from .config import Settings, load_settings
from .engine import runner
from .engine.errors import Conflict, NotConfigured, NotFound, PermanentError, PlanError, RateLimited, TransientError
from .engine.models import Plan
from .engine.plan import plan_hash, plan_preview, validate_plan
from .engine.policy import PolicyEngine
from .engine.runner import RunEnv
from .engine.tools import ToolContext, ToolRegistry
from .engine.tools_builtin import default_registry, web_search
from . import chat
from .nlu_model import ThinNluService
from .schemas import ChatIn
from .google_auth import GoogleAuthError
from .mailer import EmailError, Mailer, build_mailer, code_email
from .relay import NotOnline, Relay, RelayTimeout
from .schemas import (
    CalendarEventIn,
    ConnectPollIn,
    ConnectStartIn,
    ContactIn,
    AppsIn,
    FilesRequestIn,
    AllowedDomainsIn,
    LaunchIn,
    LocalFileActivityIn,
    PreferenceIn,
    TaskRunIn,
    DecisionIn,
    DeviceApproveIn,
    DeviceIn,
    EmailIn,
    FileRequestIn,
    FileRespondIn,
    GmailSendIn,
    GoogleIdTokenIn,
    GoogleLoginStartIn,
    HeartbeatIn,
    PasswordChangeIn,
    PasswordConfirmIn,
    PushTokenDeleteIn,
    PushTokenIn,
    SecuritySettingsPatchIn,
    TaskNotifyIn,
    ResetPasswordIn,
    RunIn,
    SendCodeIn,
    SignInIn,
    SignUpIn,
    SignUpVerifyIn,
    TeachIn,
    UnderstandIn,
    ValidateIn,
)
from .store import Store

RELAY_TIMEOUT_S = 20.0  # how long a phone waits for a computer to answer
GOOGLE_FLOW_TTL_S = 600.0  # a Google sign-in or connection must finish within 10 minutes
TASK_NOTIFY_LIMIT_PER_HOUR = 60  # "task finished" pushes per account
LOCAL_HOSTS = {"localhost", "127.0.0.1", "0.0.0.0", "::1"}
log = logging.getLogger("mindsync.auth")
ACCOUNT_ALREADY_CREATED = "this account was already created. Sign in with your password."
CODE_NO_LONGER_USABLE = "that code can no longer be used. Ask for a new code."
RESET_REFUSED = "that code is wrong, has expired, or was used up. Ask for a new code."
CODE_EXPIRED = "that code has expired. Ask for a new code."


@dataclass(frozen=True)
class Account:
    id: str
    email: str
    allowed_domains: tuple[str, ...]
    device_id: str | None = None  # the device this session belongs to, when it was registered with one
    token_hash: str | None = None  # this session's token hash (the token itself is never kept)
    login_event_id: str | None = None  # the sign-in this session belongs to


def iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat()


def today_utc() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%d")


def normalize_phrase(text: str) -> str:
    return " ".join(re.sub(r"[^\w\s]", " ", text.casefold()).split())


def _is_local(host: str) -> bool:
    return host.split(":")[0] in LOCAL_HOSTS


def _host_of(url: str) -> str:
    return url.split("://", 1)[-1].split("/", 1)[0]


def _public_origin(request: Request) -> tuple[str, str]:
    """(scheme, host) as the client sees this server, honouring a reverse proxy's forwarded headers."""
    host = (request.headers.get("x-forwarded-host") or request.headers.get("host") or "").split(",")[0].strip()
    proto = (request.headers.get("x-forwarded-proto") or request.url.scheme or "https").split(",")[0].strip()
    if not _is_local(host):
        proto = "https"  # public hosts always serve HTTPS
    return proto, host


def _use_configured(configured: str, host: str) -> bool:
    """A configured callback wins, except a localhost setting on a deployed server, which the browser cannot reach."""
    return bool(configured) and not (_is_local(_host_of(configured)) and bool(host) and not _is_local(host))


@contextmanager
def google_errors():
    """Turns a Google error into the HTTP answer the apps show."""
    try:
        yield
    except GoogleAuthError as exc:
        raise HTTPException(exc.status_code, exc.message) from None


def result_page(ok: bool, message: str) -> str:
    """The page a browser sees after Google sends it back. Kept plain, so it works on any device."""
    accent = "#34c759" if ok else "#ff3b30"
    title = "Connected" if ok else "Sign-in failed"
    return (
        '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
        f"<title>MindSync · {escape(title)}</title></head>"
        '<body style="margin:0;min-height:100vh;display:grid;place-items:center;padding:16px;box-sizing:border-box;'
        'background:#f2f2f7;color:#1c1c1e;font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Roboto,Arial,sans-serif">'
        '<div style="width:100%;max-width:420px;padding:28px;box-sizing:border-box;background:#ffffff;border-radius:12px;'
        'text-align:center"><div style="font-size:15px;font-weight:600">MindSync</div>'
        f'<h1 style="font-size:20px;font-weight:600;color:{accent}">{escape(title)}</h1>'
        f'<p style="font-size:15px;line-height:1.5">{escape(message)}</p></div></body></html>'
    )


def create_app(settings: Settings | None = None, registry: ToolRegistry | None = None,
               mailer: Mailer | None = None, nlu: ThinNluService | None = None) -> FastAPI:
    settings = settings or load_settings()
    nlu = nlu or ThinNluService()
    store = Store(settings.db_path, database_url=settings.database_url, schema=settings.database_schema)
    policy = PolicyEngine.from_file(settings.policy_path)
    registry = registry or default_registry()
    mailer = mailer or build_mailer(settings)

    app = FastAPI(title="MindSync backend", version="0.1.0")

    @app.exception_handler(PlanError)
    async def _plan_error(_: Request, exc: PlanError):
        return Response(
            status_code=422,
            media_type="application/json",
            content=json.dumps({"detail": {"errors": exc.errors}}),
        )

    @app.exception_handler(NotFound)
    async def _not_found(_: Request, exc: NotFound):
        return JSONResponse(status_code=404, content={"detail": str(exc) or "not found"})

    @app.exception_handler(Conflict)
    async def _conflict(_: Request, exc: Conflict):
        return JSONResponse(status_code=409, content={"detail": str(exc)})

    @app.exception_handler(RateLimited)
    async def _limited(_: Request, exc: RateLimited):
        return JSONResponse(status_code=429, content={"detail": str(exc)})

    relay = Relay()
    app.state.relay = relay  # the live connections (tests attach fake computers here)

    def account_for_token(token: str | None) -> Account | None:
        if not token:
            return None
        token_hash = security.sha256_hex(token.strip())
        session = store.session(token_hash)
        if session is None or session["expires_at"] < time.time():
            return None
        acc = store.account(session["account_id"])
        if acc is None or store.is_unverified(acc["id"]):
            # An account must verify its email before it gets into the app, even with an older session.
            return None
        return Account(acc["id"], acc["email"], tuple(acc["allowed_domains"]), session.get("device_id"),
                       token_hash=token_hash, login_event_id=session.get("login_event_id"))

    def current_account(authorization: str | None = Header(default=None)) -> Account:
        if not authorization or not authorization.startswith("Bearer "):
            raise HTTPException(401, "sign in required")
        acc = account_for_token(authorization[len("Bearer "):])
        if acc is None:
            raise HTTPException(401, "session expired or invalid")
        return acc

    def make_env(acc: Account) -> RunEnv:
        day = today_utc()

        def search_budget() -> None:
            if not store.try_consume(acc.id, "searches", day, settings.daily_search_limit):
                raise PermanentError("the daily web search limit has been reached")

        return RunEnv(
            store=store,
            settings=settings,
            policy=policy,
            registry=registry,
            account_id=acc.id,
            allowed_domains=list(acc.allowed_domains),
            workspace_root=settings.workspaces_dir / acc.id,
            search_budget=search_budget,
        )

    def run_view(account_id: str, run_id: str) -> dict:
        run = store.get_run(account_id, run_id)
        if run is None:
            raise NotFound("run not found")
        plan = Plan.model_validate_json(run["plan_json"])
        deps = validate_plan(plan, registry)
        steps = store.list_steps(run_id)
        waiting = []
        for ap in store.approvals_for_run(run_id):
            if ap["status"] == "pending":
                waiting.append(approval_view(ap))
        return {
            "run_id": run["id"],
            "status": run["status"],
            "goal": run["goal"],
            "error": run["error"],
            "plan_hash": run["plan_hash"],
            "created_at": iso(run["created_at"]),
            "updated_at": iso(run["updated_at"]),
            "deadline": iso(run["deadline_ts"]),
            "preview": plan_preview(plan, registry),
            "steps": [
                {
                    "id": s["step_id"],
                    "tool": s["tool"],
                    "effect": s["effect"],
                    "status": s["status"],
                    "attempts": s["attempts"],
                    "output": s["output"],
                    "error": s["error"],
                    "reason": s["reason"],
                    "depends_on": sorted(deps.get(s["step_id"], set())),
                }
                for s in steps
            ],
            "approvals": waiting,
        }

    def approval_view(ap: dict) -> dict:
        return {
            "approval_id": ap["id"],
            "run_id": ap["run_id"],
            "step_id": ap["step_id"],
            "tool": ap["tool"],
            "status": ap["status"],
            "resolved_args": ap["resolved_args"],
            "args_hash": ap["args_hash"],
            "requested_at": iso(ap["requested_at"]),
            "expires_at": iso(ap["expires_at"]),
        }

    # ---- health and account ---------------------------------------------------

    @app.get("/v1/health")
    def health():
        return {"status": "ok"}

    @app.get("/v1/app/update")
    def app_update(platform: str = Query(min_length=1, max_length=16)):
        # Public: installed apps ask this before they sign in, to show that a newer build exists.
        key = platform.lower()
        return {
            "platform": key,
            "latest": settings.app_latest.get(key),
            "download_url": settings.app_download.get(key),
        }

    # A password that is never stored. Checking it for an unknown email keeps the answer time the same.
    dummy_hash = security.hash_password(secrets.token_urlsafe(16))
    code_minutes = max(1, int(settings.code_ttl_s // 60))

    def check_password(acc: dict | None, password: str) -> bool:
        ok = security.verify_password(password, acc["password_hash"] if acc else dummy_hash)
        return acc is not None and ok

    def failure_key(kind: str, email: str) -> str:
        return security.sha256_hex(f"{kind}:{email}")

    def throttled(key: str, now: float) -> bool:
        return store.count_login_failures(key, now - settings.signin_window_s) >= settings.signin_max_failures

    def start_session(account_id: str, now: float, *, method: str = "Email & password",
                      request: Request | None = None) -> tuple[str, float]:
        """A new session, and the sign-in it belongs to (shown in the sessions list and the activity log)."""
        token = security.new_token()
        expires = now + settings.session_ttl_s
        ip = sn.client_ip(request) if request is not None else None
        agent = ((request.headers.get("user-agent") or "")[:255] or None) if request is not None else None
        event = presence.begin_sign_in(store, account_id, method=method, ip=ip, user_agent=agent, now=now)
        store.create_session(security.sha256_hex(token), account_id, expires, now, login_event_id=event["id"])
        return token, expires

    def end_sessions_logged(account_id: str, ip: str | None, *, keep_token_hash: str | None = None,
                            description: str = "Device logged out") -> int:
        """Ends the account's sessions (all of them, or all but one) and logs each sign-out. Returns how many ended."""
        ended = store.end_sessions(account_id, keep_token_hash)
        presence.end_sign_ins(store, account_id, [s["login_event_id"] for s in ended if s["login_event_id"]],
                              now=time.time(), ip=ip, description=description)
        return len(ended)

    async def send_alert(account_id: str, stored: dict, device_ids: list[str]) -> None:
        """Pushes a stored security notification live and by FCM. Runs after the response; never fails a request."""
        try:
            await dispatch_notification(relay, settings, store, account_id, stored, device_ids)
        except Exception:  # noqa: BLE001
            log.exception("security notification not sent")

    async def alert_sign_in(account_id: str, method: str, ip: str | None, headers: dict) -> None:
        try:
            found = sn.sign_in_alert(store, account_id, method=method, ip=ip, headers=headers, now=time.time())
        except Exception:  # noqa: BLE001
            log.exception("sign-in alert not recorded")
            return
        if found is not None:
            await send_alert(account_id, *found)

    def queue_sign_in_alert(background: BackgroundTasks, request: Request, account_id: str, method: str) -> None:
        background.add_task(alert_sign_in, account_id, method, sn.client_ip(request), dict(request.headers))

    async def deliver_pending(account_id: str, device_id: str) -> None:
        """Sends a device the security notifications it missed while offline, when its socket connects."""
        try:
            await sn.dispatch_pending(relay, store, account_id, device_id)
        except Exception:  # noqa: BLE001
            log.exception("pending notifications not sent")

    def settle_file_request(account_id: str, row: dict, ok: bool, result: dict | None, error: str | None) -> str:
        """Records a computer's answer once, adds the activity entry and feeds launches to memory. Returns the status."""
        now = time.time()
        if ok:
            status, result_json, error_text = "completed", json.dumps(result or {}, separators=(",", ":")), None
        else:
            status, result_json, error_text = "failed", None, (error or "Operation failed on the computer.")[:1000]
        if not store.finish_file_request(account_id, row["id"], status, result_json, error_text, now):
            return store.file_request(account_id, row["id"])["status"]  # answered already: not applied twice
        target = store.device(account_id, row["target_device_id"])
        payload = json.loads(row["payload_json"] or "{}")
        requester_event = (store.login_event(account_id, row["requester_login_event_id"])
                           if row["requester_login_event_id"] else None)
        remote_files.record_activity(store, account_id, requester_event, target["name"] if target else None,
                                     row["op"], payload, ok, error_text, now)
        if row["op"] == "launch":
            for usage in memory.launch_usage(account_id, target, payload, ok, now):
                store.add_usage(usage)
        return status

    def socket_file_reply(account_id: str, device_id: str, message: dict) -> None:
        """A computer's answer to a queued request, sent on its connection with the request's id. Anything else is ignored."""
        request_id = str(message.get("id") or "")
        if not request_id or "ok" not in message:
            return
        row = store.file_request(account_id, request_id)
        if row is None or row["target_device_id"] != device_id:
            return
        result = message.get("result") if isinstance(message.get("result"), dict) else None
        error = message.get("error") if isinstance(message.get("error"), str) else None
        settle_file_request(account_id, row, bool(message.get("ok")), result, error)

    async def deliver_file_requests(account_id: str, device_id: str) -> None:
        """Sends a computer the file requests queued for it, when its connection opens."""
        device = store.device(account_id, device_id)
        if not remote_files.can_serve(device):
            return
        for req in remote_files.claim(store, account_id, device_id, time.time()):
            try:
                await relay.send(device_id, remote_files.message_for(req))
            except Exception:  # noqa: BLE001
                log.exception("queued file request not sent")

    def new_code() -> str:
        return f"{secrets.randbelow(1_000_000):06d}"

    def email_code_hash(account_id: str, code: str) -> str:
        return security.sha256_hex(f"{account_id}:{code}")

    def pending_code_hash(email: str, code: str) -> str:
        return security.sha256_hex(f"pending:{email}:{code}")

    def email_code_refusal(account_id: str, now: float) -> str:
        """Why the account's email code was refused: used up, expired, or wrong. Only the sign-in step that
        has the password uses this; the reset step always answers RESET_REFUSED."""
        row = store.email_code(account_id)
        if row is None or row["code_hash"] == "":
            return CODE_NO_LONGER_USABLE  # none was sent, or it was used up (too many wrong tries, or already used)
        if row["expires_at"] < now:
            return CODE_EXPIRED
        return "invalid code"

    def issue_email_code(account_id: str, email: str, now: float, purpose: str) -> None:
        """Make a new 6-digit code for an account, store only its hash, and email it."""
        active = store.email_code(account_id)
        if active and active["sent_at"] > now - settings.code_resend_s:
            raise RateLimited("a code was sent a moment ago; wait a minute and try again")
        code = new_code()
        store.put_email_code(account_id, email_code_hash(account_id, code), now + settings.code_ttl_s, now)
        subject, body = code_email(purpose, code, code_minutes)
        try:
            mailer.send(email, subject, body)
        except EmailError as exc:
            # Nothing reached the user, so drop the code and let them ask again straight away.
            store.delete_email_code(account_id)
            raise HTTPException(503, str(exc))

    def issue_signup_code(email: str, password_hash: str, now: float) -> None:
        """Store a pending sign-up with a new code and email the code. Raises RateLimited or EmailError."""
        pending = store.pending_signup(email)
        if pending and pending["sent_at"] > now - settings.code_resend_s:
            store.set_pending_password(email, password_hash)  # the newest password wins; the code sent stays valid
            raise RateLimited("a code was sent a moment ago; wait a minute and try again")
        code = new_code()
        store.put_pending_signup(email, password_hash, pending_code_hash(email, code),
                                 now + settings.code_ttl_s, now)
        subject, body = code_email("sign-up", code, code_minutes)
        try:
            mailer.send(email, subject, body)
        except EmailError:
            store.set_pending_sent_at(email, 0)  # the user never got it: allow an immediate retry
            raise

    def send_signup_code(email: str, password_hash: str) -> None:
        """Runs after the response has gone out, so a new and an existing address answer equally fast."""
        try:
            issue_signup_code(email, password_hash, time.time())
        except RateLimited:
            pass
        except EmailError as exc:
            log.warning("sign-up code not sent: %s", exc)

    def send_reset_code(account_id: str, email: str) -> None:
        try:
            issue_email_code(account_id, email, time.time(), "password reset")
        except (RateLimited, HTTPException) as exc:
            log.warning("password reset code not sent: %s", exc)

    @app.post("/v1/auth/signup", status_code=201)
    def signup(body: SignUpIn, background: BackgroundTasks):
        # The answer is the same for a new and an existing address, so it does not reveal which
        # addresses have accounts. Only a new address gets a code, and the code is sent after the response.
        password_hash = security.hash_password(body.password)
        if store.account_by_email(body.email) is None:
            background.add_task(send_signup_code, body.email, password_hash)
        return {
            "email": body.email,
            "code_sent": True,
            "expires_in": int(settings.code_ttl_s),
            "note": "If this email is new, a 6-digit code was sent to it. If you already have an account, sign in instead.",
        }

    @app.post("/v1/auth/signup/verify", status_code=201)
    def signup_verify(body: SignUpVerifyIn, request: Request):
        """Creates the account once its email code is right. Returns the first session and the recovery codes (once)."""
        email = body.email
        now = time.time()
        key = failure_key("signup", email)
        if throttled(key, now):
            raise HTTPException(429, "too many failed attempts; try again later")
        pending = store.pending_signup(email)
        if pending is None:
            # Nothing is waiting. A finished sign-up is said so only to someone with the right password. Every
            # other case gets the same answer as a wrong password, so the answer does not reveal which addresses
            # have accounts.
            acc = store.account_by_email(email)
            if acc is not None and security.verify_password(body.password, acc["password_hash"]):
                raise HTTPException(409, ACCOUNT_ALREADY_CREATED)
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid email, password or code")
        # The password must be the one the sign-up was started with, so a code alone cannot create an account.
        if not security.verify_password(body.password, pending["password_hash"]):
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid email, password or code")
        code = body.code.strip()
        if not re.fullmatch(r"\d{6}", code):
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid code")
        if pending["code_hash"] == "":
            store.add_login_failure(key, now)
            raise HTTPException(401, CODE_NO_LONGER_USABLE)
        if pending["expires_at"] < now:
            store.add_login_failure(key, now)
            raise HTTPException(401, CODE_EXPIRED)
        if not store.consume_pending_signup(email, pending_code_hash(email, code), now):
            store.record_wrong_pending_code(email, settings.code_max_attempts)
            store.add_login_failure(key, now)
            after = store.pending_signup(email)
            if after is not None and after["code_hash"] == "":
                raise HTTPException(401, CODE_NO_LONGER_USABLE)  # this wrong try used the code up
            raise HTTPException(401, "invalid code")
        account_id = uuid.uuid4().hex
        codes = security.new_recovery_codes()
        store.create_account(
            account_id=account_id,
            email=email,
            password_hash=pending["password_hash"],
            totp_secret="",  # column kept for existing databases; no longer used
            recovery_hashes=[security.hash_recovery(c) for c in codes],
            allowed_domains=[],
            now=now,
        )
        token, expires = start_session(account_id, now, method="Sign-up", request=request)
        return {
            "account_id": account_id,
            "email": email,
            "token": token,
            "expires_at": iso(expires),
            "recovery_codes": codes,
            "note": "The recovery codes are shown only once. Each works once.",
        }

    @app.post("/v1/auth/signup/resend")
    def signup_resend(body: SendCodeIn):
        email = body.email.strip().lower()
        now = time.time()
        key = failure_key("signup", email)
        if throttled(key, now):
            raise HTTPException(429, "too many failed attempts; try again later")
        pending = store.pending_signup(email)
        if pending is None:
            # Nothing to resend. A finished sign-up is said so only to someone with the right password.
            acc = store.account_by_email(email)
            if acc is not None and security.verify_password(body.password, acc["password_hash"]):
                raise HTTPException(409, ACCOUNT_ALREADY_CREATED)
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid email or password")
        if not security.verify_password(body.password, pending["password_hash"]):
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid email or password")
        try:
            issue_signup_code(email, pending["password_hash"], now)
        except EmailError as exc:
            raise HTTPException(503, str(exc))
        return {"sent": True, "expires_in": int(settings.code_ttl_s)}

    @app.post("/v1/auth/code/send")
    def send_code(body: SendCodeIn):
        email = body.email.strip().lower()
        now = time.time()
        key = failure_key("signin", email)
        if throttled(key, now):
            raise HTTPException(429, "too many failed sign-in attempts; try again later")
        acc = store.account_by_email(email)
        if not check_password(acc, body.password):
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid email or password")
        if not store.is_unverified(acc["id"]):
            raise HTTPException(409, "this email is already verified. Sign in with your password.")
        issue_email_code(acc["id"], acc["email"], now, "email verification")
        return {"sent": True, "expires_in": int(settings.code_ttl_s)}

    @app.post("/v1/auth/signin")
    def signin(body: SignInIn, request: Request, background: BackgroundTasks):
        """Signs in with the password. An account with a verified email gets its session at once.

        An account whose email is not verified yet (only older accounts) must prove the address first.
        Its first request emails a code and answers 403; the second request sends that code, which then
        marks the email verified. A recovery code does not count for that step.
        """
        email = body.email.strip().lower()
        now = time.time()
        key = failure_key("signin", email)
        if throttled(key, now):
            raise HTTPException(429, "too many failed sign-in attempts; try again later")
        acc = store.account_by_email(email)
        if not check_password(acc, body.password):
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid email or password")
        if not store.is_unverified(acc["id"]):
            token, expires = start_session(acc["id"], now, request=request)
            queue_sign_in_alert(background, request, acc["id"], "Email & password")
            return {"token": token, "expires_at": iso(expires)}
        code = body.code.strip()
        if not code:
            try:
                issue_email_code(acc["id"], acc["email"], now, "email verification")
            except RateLimited:
                pass  # a code from the last minute is still valid; the user needs no new one
            raise HTTPException(403, "this email is not verified yet. We emailed a 6-digit code to it. Enter the code to finish signing in.")
        if not re.fullmatch(r"\d{6}", code):
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid code")
        if not store.consume_email_code(acc["id"], email_code_hash(acc["id"], code), now):
            store.record_wrong_email_code(acc["id"], settings.code_max_attempts)
            store.add_login_failure(key, now)
            raise HTTPException(401, email_code_refusal(acc["id"], now))
        store.mark_verified(acc["id"])
        token, expires = start_session(acc["id"], now, request=request)
        queue_sign_in_alert(background, request, acc["id"], "Email & password")
        return {"token": token, "expires_at": iso(expires)}

    @app.post("/v1/auth/password/forgot")
    def password_forgot(body: EmailIn, background: BackgroundTasks):
        # Same answer whether or not the address has an account. The code is sent after the response.
        acc = store.account_by_email(body.email)
        if acc is not None:
            background.add_task(send_reset_code, acc["id"], acc["email"])
        return {"sent": True, "expires_in": int(settings.code_ttl_s)}

    @app.post("/v1/auth/password/reset")
    def password_reset(body: ResetPasswordIn, request: Request):
        """Sets a new password with the emailed code or a recovery code, and ends every session of the account.
        Either code also verifies the address: the code proves the owner, and a recovery code is already enough
        to sign in with the new password. Every refused code gets the same answer, so the answer does not reveal
        which addresses have accounts."""
        email = body.email
        now = time.time()
        key = failure_key("reset", email)
        if throttled(key, now):
            raise HTTPException(429, "too many failed attempts; try again later")
        acc = store.account_by_email(email)
        code = body.code.strip()
        ok = False
        if acc is not None:
            if re.fullmatch(r"\d{6}", code):
                ok = store.consume_email_code(acc["id"], email_code_hash(acc["id"], code), now)
                if not ok:
                    store.record_wrong_email_code(acc["id"], settings.code_max_attempts)
            else:
                ok = store.consume_recovery_code(acc["id"], security.hash_recovery(code))
        if not ok:
            store.add_login_failure(key, now)
            raise HTTPException(401, RESET_REFUSED)
        store.update_account(acc["id"], password_hash=security.hash_password(body.new_password))
        store.mark_verified(acc["id"])
        end_sessions_logged(acc["id"], sn.client_ip(request), description="Device logged out after a password reset")
        return {"changed": True}

    @app.post("/v1/auth/signout", status_code=204)
    def signout(request: Request, authorization: str | None = Header(default=None)):
        if authorization and authorization.startswith("Bearer "):
            token_hash = security.sha256_hex(authorization[len("Bearer "):].strip())
            session = store.session(token_hash)
            store.delete_session(token_hash)
            if session and session.get("login_event_id"):
                presence.end_sign_ins(store, session["account_id"], [session["login_event_id"]],
                                      now=time.time(), ip=sn.client_ip(request))
        return Response(status_code=204)

    @app.post("/v1/auth/signout-all", status_code=204)
    def signout_all(request: Request, acc: Account = Depends(current_account)):
        """Ends every session of the account, on every device."""
        end_sessions_logged(acc.id, sn.client_ip(request))
        return Response(status_code=204)

    @app.post("/v1/auth/recovery-codes")
    def regenerate_recovery_codes(body: PasswordConfirmIn, acc: Account = Depends(current_account)):
        """Replaces every recovery code with new ones, shown once. Needs the password, so a stolen
        session alone cannot change the codes."""
        now = time.time()
        key = failure_key("recovery", acc.email)
        if throttled(key, now):
            raise HTTPException(429, "too many failed attempts; try again later")
        row = store.account(acc.id)
        if row is None or not security.verify_password(body.password, row["password_hash"]):
            store.add_login_failure(key, now)
            raise HTTPException(401, "invalid password")
        codes = security.new_recovery_codes()
        store.update_account(acc.id, recovery_hashes=[security.hash_recovery(c) for c in codes])
        return {"recovery_codes": codes, "note": "The old recovery codes no longer work. These are shown only once."}

    @app.get("/v1/me")
    def me(acc: Account = Depends(current_account)):
        return {"account_id": acc.id, "email": acc.email, "allowed_domains": list(acc.allowed_domains)}

    @app.put("/v1/me/allowed-domains")
    def set_allowed_domains(body: AllowedDomainsIn, acc: Account = Depends(current_account)):
        store.update_account(acc.id, allowed_domains=body.domains)
        return {"allowed_domains": body.domains}

    # ---- Google sign-in ---------------------------------------------------------------

    def google_ready() -> None:
        if not settings.google_enabled:
            raise HTTPException(503, "Google sign-in is not set up on the server yet (GOOGLE_CLIENT_ID is missing).")

    def sign_in_redirect(request: Request) -> str:
        """Where Google sends the browser back to: this server's /v1/auth/google/callback."""
        proto, host = _public_origin(request)
        if _use_configured(settings.google_redirect_uri.strip(), host):
            return settings.google_redirect_uri.strip()
        return f"{proto}://{host}/v1/auth/google/callback"

    def google_account(claims: dict, now: float) -> dict:
        """The account for verified Google claims: found by the Google id, linked by email, or created."""
        sub = str(claims["sub"])
        email = str(claims["email"]).strip().lower()
        link = store.google_identity(sub)
        if link is not None:
            acc = store.account(link["account_id"])
        else:
            acc = store.account_by_email(email)
            if acc is not None:
                other = store.google_identity_for_account(acc["id"])
                if other is not None and other["google_sub"] != sub:
                    raise HTTPException(409, "This email is already linked to a different Google account.")
                if store.is_unverified(acc["id"]):
                    # Nobody proved they own this email when the account was made, so whoever chose its password
                    # may not be the owner. Google just proved ownership: drop that password and end its sessions.
                    store.update_account(acc["id"], password_hash="")
                    end_sessions_logged(acc["id"], None)
                store.link_google_identity(sub, acc["id"], now)
            else:
                # A Google-only account has no password: an empty hash never verifies, so password sign-in refuses it.
                account_id = uuid.uuid4().hex
                store.create_account(account_id=account_id, email=email, password_hash="", totp_secret="",
                                     recovery_hashes=[], allowed_domains=[], now=now)
                store.link_google_identity(sub, account_id, now)
                acc = store.account(account_id)
        store.mark_verified(acc["id"])  # Google has verified the address
        return acc

    @app.get("/v1/auth/config")
    def auth_config():
        """Public settings the apps need. Carries no secrets."""
        return {"google_enabled": settings.google_enabled, "google_client_id": settings.google_client_id}

    @app.post("/v1/auth/google")
    def google_sign_in(body: GoogleIdTokenIn, request: Request, background: BackgroundTasks):
        """Signs in with an ID token from Google's sign-in SDK (mobile and desktop apps that hold the token)."""
        google_ready()
        now = time.time()
        try:
            claims = google_auth.verify_id_token(body.id_token, settings)
        except GoogleAuthError as exc:
            raise HTTPException(401, exc.message) from None
        acc = google_account(claims, now)
        token, expires = start_session(acc["id"], now, method="Google Sign-In", request=request)
        queue_sign_in_alert(background, request, acc["id"], "Google Sign-In")
        return {"token": token, "expires_at": iso(expires)}

    @app.post("/v1/auth/google/start")
    def google_start(body: GoogleLoginStartIn, request: Request):
        """Step 1 of the browser sign-in: returns the Google URL to open in the system browser."""
        google_ready()
        verifier, challenge = google_auth.new_pkce()
        state = secrets.token_urlsafe(32)
        now = time.time()
        if not store.put_google_login(uuid.uuid4().hex, security.sha256_hex(body.login_id), state, verifier, now):
            raise HTTPException(409, "This sign-in was already started. Try again.")
        url = google_auth.authorization_url(
            settings, state=state, code_challenge=challenge, redirect_uri=sign_in_redirect(request),
            scope=google_auth.SIGN_IN_SCOPE, extra={"prompt": "select_account"},
        )
        return {"auth_url": url, "expires_in": int(GOOGLE_FLOW_TTL_S)}

    @app.get("/v1/auth/google/callback", response_class=HTMLResponse)
    def google_callback(request: Request, state: str = "", code: str = "", error: str | None = None):
        """Step 2: Google redirects the browser here. The page tells the user the outcome."""
        google_ready()
        now = time.time()
        row = store.google_login_by_state(state) if state else None
        if row is None or row["completed_at"] is not None or row["created_at"] + GOOGLE_FLOW_TTL_S < now:
            return HTMLResponse(result_page(False, "This sign-in link has expired. Go back to MindSync and try again."), 400)
        if error:
            store.finish_google_login(row["id"], account_id=None, error="Google sign-in was cancelled.", now=now)
            return HTMLResponse(result_page(False, "Sign-in was cancelled. You can close this tab."))
        try:
            id_token = google_auth.exchange_for_id_token(settings, code, row["code_verifier"], sign_in_redirect(request))
            acc = google_account(google_auth.verify_id_token(id_token, settings), now)
        except GoogleAuthError as exc:
            message = exc.message[:255]
        except HTTPException as exc:
            message = str(exc.detail)[:255]
        else:
            store.finish_google_login(row["id"], account_id=acc["id"], error=None, now=now)
            return HTMLResponse(result_page(True, f"Signed in as {acc['email']}. You can close this tab and return to MindSync."))
        store.finish_google_login(row["id"], account_id=None, error=message, now=now)
        return HTMLResponse(result_page(False, message), 400)

    @app.post("/v1/auth/google/poll")
    def google_poll(body: GoogleLoginStartIn, request: Request, background: BackgroundTasks):
        """Step 3: the client polls until the browser sign-in finishes. 202 still waiting, 200 signed in, 400 failed, 410 expired."""
        now = time.time()
        row = store.google_login_by_hash(security.sha256_hex(body.login_id))
        if row is None or row["consumed_at"] is not None or row["created_at"] + GOOGLE_FLOW_TTL_S < now:
            raise HTTPException(410, "Sign-in expired. Please try again.")
        if row["completed_at"] is None:
            return JSONResponse({"status": "pending"}, status_code=202)
        store.consume_google_login(row["id"], now)
        if row["error"] or not row["account_id"]:
            raise HTTPException(400, row["error"] or "Google sign-in failed.")
        acc = store.account(row["account_id"])
        if acc is None:
            raise HTTPException(401, "session expired or invalid")
        token, expires = start_session(acc["id"], now, method="Google Sign-In", request=request)
        queue_sign_in_alert(background, request, acc["id"], "Google Sign-In")
        return {"token": token, "expires_at": iso(expires)}

    # ---- tools and plans ----------------------------------------------------------

    @app.get("/v1/tools")
    def tools(_: Account = Depends(current_account)):
        return registry.describe()

    @app.post("/v1/plans/validate")
    def validate(body: ValidateIn, _: Account = Depends(current_account)):
        validate_plan(body.plan, registry)  # raises PlanError -> 422
        return {"valid": True, "preview": plan_preview(body.plan, registry)}

    # ---- runs ----------------------------------------------------------------------

    @app.post("/v1/runs", status_code=201)
    async def create_run(body: RunIn, acc: Account = Depends(current_account)):
        validate_plan(body.plan, registry)  # raises PlanError -> 422
        if len(body.plan.steps) > settings.max_steps:
            raise PlanError([f"a plan may have at most {settings.max_steps} steps"])
        if not store.try_consume(acc.id, "runs", today_utc(), settings.daily_run_limit):
            raise RateLimited("the daily run limit has been reached")
        run_id = uuid.uuid4().hex
        now = time.time()
        steps = [
            {"step_id": s.id, "tool": s.tool, "effect": registry.get(s.tool).effect}
            for s in body.plan.steps
        ]
        store.create_run(
            {
                "id": run_id,
                "account_id": acc.id,
                "goal": body.plan.goal,
                "plan_json": body.plan.model_dump_json(),
                "plan_hash": plan_hash(body.plan),
                "status": "running",
                "created_at": now,
                "deadline_ts": now + settings.max_wall_s,
            },
            steps,
        )
        store.add_event(acc.id, run_id, "run.created", {"plan_hash": plan_hash(body.plan), "steps": len(steps)}, now)
        await runner.advance(make_env(acc), run_id)
        return run_view(acc.id, run_id)

    @app.get("/v1/runs")
    def list_runs(limit: int = Query(default=50, ge=1, le=200), acc: Account = Depends(current_account)):
        return [
            {"run_id": r["id"], "status": r["status"], "goal": r["goal"], "created_at": iso(r["created_at"])}
            for r in store.list_runs(acc.id, limit)
        ]

    @app.get("/v1/runs/{run_id}")
    def get_run(run_id: str, acc: Account = Depends(current_account)):
        return run_view(acc.id, run_id)

    @app.get("/v1/runs/{run_id}/events")
    def run_events(run_id: str, after: int = Query(default=0, ge=0), acc: Account = Depends(current_account)):
        if store.get_run(acc.id, run_id) is None:
            raise NotFound("run not found")
        return [
            {"id": e["id"], "ts": iso(e["ts"]), "type": e["type"], "data": e["data"]}
            for e in store.list_events(acc.id, run_id, after)
        ]

    @app.post("/v1/runs/{run_id}/cancel")
    async def cancel_run(run_id: str, acc: Account = Depends(current_account)):
        if store.get_run(acc.id, run_id) is None:
            raise NotFound("run not found")
        await runner.cancel(make_env(acc), run_id)
        return run_view(acc.id, run_id)

    # ---- approvals -------------------------------------------------------------------

    @app.get("/v1/approvals")
    def pending_approvals(acc: Account = Depends(current_account)):
        return [approval_view(ap) for ap in store.pending_approvals(acc.id, time.time())]

    @app.post("/v1/approvals/{approval_id}/decision")
    async def decide(approval_id: str, body: DecisionIn, acc: Account = Depends(current_account)):
        if body.decision == "approve" and body.args_hash is None:
            raise HTTPException(422, "args_hash is required to approve")
        run_id = await runner.decide_approval(make_env(acc), approval_id, body.decision, body.args_hash, body.reason)
        return run_view(acc.id, run_id)

    # ---- teach once ------------------------------------------------------------------

    def overlay_view(entry: dict) -> dict:
        return {
            "entry_id": entry["id"],
            "phrase": entry["phrase"],
            "plan": json.loads(entry["plan_json"]),
            "created_at": iso(entry["created_at"]),
        }

    @app.post("/v1/teach", status_code=201)
    def teach(body: TeachIn, acc: Account = Depends(current_account)):
        validate_plan(body.plan, registry)  # raises PlanError -> 422
        norm = normalize_phrase(body.phrase)
        if not norm:
            raise HTTPException(422, "the phrase has no words in it")
        now = time.time()
        store.overlay_upsert(
            entry_id=uuid.uuid4().hex,
            account_id=acc.id,
            phrase=body.phrase.strip(),
            phrase_norm=norm,
            plan_json=body.plan.model_dump_json(),
            now=now,
        )
        return overlay_view(store.overlay_find(acc.id, norm))

    @app.get("/v1/overlay")
    def overlay(acc: Account = Depends(current_account)):
        return [overlay_view(e) for e in store.overlay_list(acc.id)]

    @app.delete("/v1/overlay/{entry_id}", status_code=204)
    def forget(entry_id: str, acc: Account = Depends(current_account)):
        if not store.overlay_delete(acc.id, entry_id):
            raise NotFound("entry not found")
        return Response(status_code=204)

    @app.post("/v1/understand")
    def understand(body: UnderstandIn, acc: Account = Depends(current_account)):
        entry = store.overlay_find(acc.id, normalize_phrase(body.text))
        if entry is not None:
            # A taught phrase skips the model. Its plan still goes through validation and the policy gate.
            return {"source": "overlay", "status": "matched", "entry_id": entry["id"],
                    "plan": json.loads(entry["plan_json"])}
        return {
            "source": None,
            "status": "no_match",
            "message": "No taught phrase matches, and the thin NLU model is not installed on this server. "
                       "Teach this phrase with POST /v1/teach.",
        }

    @app.post("/v1/chat")
    async def chat_turn(body: ChatIn, acc: Account = Depends(current_account)):
        """One chat message. The NLU model reads it; the reply is a fixed template, a search result list,
        or one desktop action that the app runs through its own policy gate."""
        # The first call loads the model, which takes seconds; keep that off the event loop.
        parse = await asyncio.to_thread(nlu.parse, body.text)
        decision = chat.decide(body.text, parse)
        reply: dict = {"kind": decision["kind"], "text": decision.get("text", "")}
        plan = chat.plan_for(decision)  # the plan JSON the app shows and runs; null when nothing runs

        if decision["kind"] == "search":
            env = make_env(acc)
            ctx = ToolContext(account_id=acc.id, workspace_root=settings.workspaces_dir / acc.id,
                              search_key=settings.serpapi_key, search_budget=env.search_budget)
            try:
                found = await web_search(ctx, decision["query"], 5)
            except NotConfigured:
                reply = {"kind": "text", "text": "Web search is not set up on this server yet."}
            except TransientError:
                reply = {"kind": "text", "text": "The search service did not answer. Try again in a moment."}
            except PermanentError as exc:
                reply = {"kind": "text", "text": str(exc)}
            else:
                reply = {"kind": "results", "text": f"Here is what I found for \"{decision['query']}\".",
                         "query": decision["query"], "results": found["results"]}

        nlu_info = {
            "available": parse is not None,
            "intent": parse["intent"] if parse else None,
            "actions": parse["actions"] if parse else [],
            "confidence": parse["confidence"] if parse else None,
        }
        return {"nlu": nlu_info, "plan": plan, "reply": reply}

    # ---- devices ---------------------------------------------------------------------

    def devices_message(account_id: str) -> dict:
        return {"type": "devices", "devices": [device_view(d) for d in store.devices(account_id)]}

    async def push_devices(account_id: str) -> None:
        await relay.push(account_id, devices_message(account_id))

    def device_view(d: dict) -> dict:
        return {
            "device_id": d["id"],
            "online": relay.online(d["id"]),
            "name": d["name"],
            "platform": d["platform"],
            "roles": d["roles"],
            "status": d["status"],
            "approved_by": d["approved_by"],
            "created_at": iso(d["created_at"]),
        }

    @app.post("/v1/devices", status_code=201)
    async def add_device(body: DeviceIn, acc: Account = Depends(current_account),
                         authorization: str | None = Header(default=None)):
        # The first device of an account is trusted. Later devices wait for an existing device to approve them.
        status = "pending" if store.active_device_count(acc.id) > 0 else "active"
        device = {
            "id": uuid.uuid4().hex, "account_id": acc.id, "name": body.name, "platform": body.platform,
            "roles": list(body.roles), "public_key": body.public_key, "status": status, "created_at": time.time(),
        }
        store.device_insert(device)
        # This login now belongs to the new device: removing the device ends this login too.
        store.bind_session_device(security.sha256_hex(authorization[len("Bearer "):].strip()), device["id"])
        if acc.login_event_id:  # the sign-in now shows this device's name and platform
            store.update_login_event(acc.id, acc.login_event_id, platform=body.platform, device_name=body.name)
        await push_devices(acc.id)
        return device_view(store.device(acc.id, device["id"]))

    @app.get("/v1/devices")
    def list_devices(acc: Account = Depends(current_account)):
        return [device_view(d) for d in store.devices(acc.id)]

    @app.post("/v1/devices/{device_id}/files")
    async def device_files(device_id: str, body: FilesRequestIn, acc: Account = Depends(current_account)):
        """Lists drives or a folder on one of the account's computers, through its open connection."""
        device = store.device(acc.id, device_id)
        if device is None:
            raise NotFound("device not found")
        if device["status"] != "active":
            raise HTTPException(409, "this computer is not approved yet")
        if "target" not in device["roles"]:
            raise HTTPException(409, "this device does not share files")
        try:
            reply = await relay.call(device_id, body.op, {"path": body.path}, RELAY_TIMEOUT_S)
        except NotOnline:
            raise HTTPException(409, "This computer is offline. Open MindSync on it and try again.")
        except RelayTimeout:
            raise HTTPException(504, "This computer did not answer in time. Try again.")
        if not reply.get("ok"):
            raise HTTPException(403, str(reply.get("error") or "This computer refused the request."))
        result = reply.get("result")
        return result if isinstance(result, dict) else {}

    @app.websocket("/v1/relay")
    async def relay_socket(websocket: WebSocket, device_id: str = Query(min_length=1, max_length=64)):
        """A device's open connection. It stays open while MindSync runs there, and it is how the
        server knows the device is online. Only computers with the target role receive file requests."""
        header = websocket.headers.get("authorization") or ""
        acc = account_for_token(header[len("Bearer "):] if header.startswith("Bearer ") else None)
        device = store.device(acc.id, device_id) if acc else None
        if device is None:
            await websocket.close(code=4403)
            return
        await websocket.accept()
        relay.attach(device_id, acc.id, websocket)
        try:
            await websocket.send_json(devices_message(acc.id))
            await push_devices(acc.id)  # everyone else learns this device is online
            await deliver_pending(acc.id, device_id)  # security alerts this device missed while offline
            await deliver_file_requests(acc.id, device_id)  # file requests queued while it was offline
            while True:
                message = await websocket.receive_json()
                if isinstance(message, dict):
                    relay.deliver(device_id, message)
                    socket_file_reply(acc.id, device_id, message)  # answers to queued file requests
        except WebSocketDisconnect:
            pass
        except Exception:
            # Bad frames or a broken connection: drop this connection; the device reconnects.
            pass
        finally:
            relay.detach(device_id, websocket)
            await push_devices(acc.id)

    @app.post("/v1/devices/{device_id}/approve")
    async def approve_device(device_id: str, body: DeviceApproveIn, acc: Account = Depends(current_account)):
        device = store.device(acc.id, device_id)
        if device is None:
            raise NotFound("device not found")
        if device["status"] != "pending":
            raise Conflict(f"device is {device['status']}")
        approver = store.device(acc.id, body.approver_device_id)
        if approver is None or approver["status"] != "active":
            raise HTTPException(403, "the approver must be an active device of this account")
        store.device_set_status(acc.id, device_id, "active", approver["id"])
        await push_devices(acc.id)
        return device_view(store.device(acc.id, device_id))

    @app.delete("/v1/devices/{device_id}", status_code=204)
    async def remove_device(device_id: str, acc: Account = Depends(current_account)):
        login_ids = store.login_ids_for_device(acc.id, device_id)
        if not store.device_delete(acc.id, device_id):
            raise NotFound("device not found")
        presence.end_sign_ins(store, acc.id, login_ids, now=time.time(), description="Device removed from the account")
        await relay.drop(device_id)
        await push_devices(acc.id)
        return Response(status_code=204)

    # ---- sessions, presence, device activity, password change -----------------------

    @app.post("/v1/sessions/heartbeat")
    def session_heartbeat(body: HeartbeatIn, request: Request, acc: Account = Depends(current_account)):
        """The app's presence check: online, offline, reconnect or last_seen, with its device details."""
        now = time.time()
        presence.sync_presence(store, acc.id, now, exclude=acc.login_event_id)
        event_id = acc.login_event_id or presence.adopt_session(store, acc.id, acc.token_hash, now)
        presence.heartbeat(store, acc.id, store.login_event(acc.id, event_id), body.status, body.device,
                           sn.client_ip(request), now)
        event = store.login_event(acc.id, event_id)
        return {"status": "ok", "online": event["is_online"], "session_id": event_id,
                "last_seen_at": iso(event["last_seen_at"])}

    @app.get("/v1/sessions")
    def list_sessions(acc: Account = Depends(current_account)):
        """Where the account is signed in right now: one entry per session, newest first. `current` marks this one."""
        return {"sessions": presence.sessions_view(store, acc.id, acc.token_hash, time.time())}

    @app.post("/v1/sessions/{session_id}/revoke")
    async def revoke_session(session_id: str, request: Request, background: BackgroundTasks,
                             acc: Account = Depends(current_account)):
        """Signs one other session out, so its device loses access. The account's other devices are told."""
        target = store.login_event(acc.id, session_id)
        if target is None:
            raise NotFound("session not found")
        if session_id == acc.login_event_id:
            raise HTTPException(400, "Use sign out to end your current session.")
        now = time.time()
        device_ids = [d for d in store.end_login_session(acc.id, session_id) if d]
        presence.end_sign_ins(store, acc.id, [session_id], now=now, ip=sn.client_ip(request),
                              description="Session remotely revoked")
        for device_id in device_ids:
            await relay.drop(device_id)
        revoked = store.device(acc.id, device_ids[0]) if device_ids else None
        name = revoked["name"] if revoked else presence.display_name(target)
        source = store.device(acc.id, acc.device_id) if acc.device_id else None
        where = f" from {sn.device_label(source)}" if source else ""
        skip = set(device_ids) | ({acc.device_id} if acc.device_id else set())
        stored, recipients = sn.record(
            store, acc.id, event_type="device_removed", severity="warn", title="Device Session Removed",
            message=f"Access for {name} was remotely revoked{where}.", source_device=revoked,
            ip=sn.client_ip(request), details={"removed_device": name, "revoked_count": 1},
            exclude_device_ids=skip, now=now)
        background.add_task(send_alert, acc.id, stored, recipients)
        return {"status": "revoked", "revoked_session_id": session_id}

    @app.get("/v1/devices/activity")
    def device_activity(kind: str = Query(default="all", alias="type", max_length=200),
                        from_: str | None = Query(default=None, alias="from", max_length=64),
                        to: str | None = Query(default=None, max_length=64),
                        session_ids: str = Query(default="", alias="device_id", max_length=4000),
                        q: str = Query(default="", max_length=200),
                        limit: int = Query(default=25, ge=1, le=500),
                        offset: int = Query(default=0, ge=0),
                        before_id: str = Query(default="", max_length=64),
                        acc: Account = Depends(current_account)):
        """The device activity log, newest first: sign-ins, sign-outs, online and offline changes, acknowledged alerts.
        Filters: type (comma list, or all), from and to (dates), device_id (comma list of session ids), q (plain text).
        before_id continues the list after the last row the app has, so rows that arrive meanwhile cannot repeat."""
        presence.sync_presence(store, acc.id, time.time())
        try:
            since = presence.parse_bound(from_)
            until = presence.parse_bound(to, end_of_day=True)
        except ValueError:
            raise HTTPException(422, "Invalid date/time filter.") from None
        types = [t.strip() for t in kind.lower().split(",") if t.strip()]
        types = None if not types or types == ["all"] else types
        ids = [x.strip() for x in session_ids.split(",") if x.strip()][:200]
        ids = None if not ids or ids == ["all"] else ids
        before = store.activity_row(acc.id, before_id.strip()) if before_id.strip() else None
        rows, total = store.activity_logs(acc.id, types=types, since=since, until=until, login_event_ids=ids,
                                          query=q.strip() or None, before=before, limit=limit, offset=offset)
        return {"events": [presence.activity_out(r, acc.login_event_id) for r in rows], "total": total,
                "limit": limit, "offset": offset}

    @app.get("/v1/activity")
    def login_activity(acc: Account = Depends(current_account)):
        """Where the account was signed in: the last 20 sign-ins, newest first."""
        return {"events": [presence.login_out(e) for e in store.login_events_recent(acc.id, 20)]}

    @app.post("/v1/auth/password/change")
    def change_password(body: PasswordChangeIn, request: Request, background: BackgroundTasks,
                        acc: Account = Depends(current_account)):
        """Changes the password while signed in, and alerts the account's other devices. The current password is
        asked for unless the account has none yet (a Google-only account adds one this way). Can end the other sessions."""
        now = time.time()
        row = store.account(acc.id)
        key = failure_key("change", acc.email)
        if row["password_hash"]:
            if throttled(key, now):
                raise HTTPException(429, "too many failed attempts; try again later")
            if not body.current_password or not security.verify_password(body.current_password, row["password_hash"]):
                store.add_login_failure(key, now)
                raise HTTPException(400, "current password is incorrect")
            if body.current_password == body.new_password:
                raise HTTPException(400, "new password must be different from your current password")
        store.update_account(acc.id, password_hash=security.hash_password(body.new_password))
        ip = sn.client_ip(request)
        ended = 0
        if body.revoke_other_sessions:
            ended = end_sessions_logged(acc.id, ip, keep_token_hash=acc.token_hash,
                                        description="Session ended after a password change")
        source = store.device(acc.id, acc.device_id) if acc.device_id else None
        where = f" on {sn.device_label(source)}" if source else ""
        stored, recipients = sn.record(
            store, acc.id, event_type="password_change", severity="critical", title="Password Changed",
            message=f"Your MindSync password was changed{where}.", source_device=source, ip=ip,
            details={"revoked_other_sessions": body.revoke_other_sessions, "revoked_count": ended}, now=now)
        background.add_task(send_alert, acc.id, stored, recipients)
        return {"changed": True, "revoked_sessions": ended}

    # ---- remote files: a phone asks a computer, the computer answers ------------------

    def remote_device(acc: Account, device_id: str) -> dict:
        """An approved computer that shares its files, on a desktop platform."""
        device = store.device(acc.id, device_id)
        if device is None:
            raise NotFound("device not found")
        if device["platform"] not in remote_files.DESKTOP_PLATFORMS:
            raise HTTPException(400, "Remote files only support desktop computers (Windows, macOS or Linux).")
        if device["status"] != "active":
            raise HTTPException(409, "this computer is not approved yet")
        if "target" not in device["roles"]:
            raise HTTPException(409, "this device does not share files")
        return device

    @app.post("/v1/devices/{device_id}/file-requests", status_code=201)
    async def create_file_request(device_id: str, body: FileRequestIn, acc: Account = Depends(current_account)):
        """Asks a computer to run one file operation. The computer answers on its connection, and the answer is read
        with GET /v1/file-requests/{request_id}. An offline computer refuses; a request the connection could not
        deliver waits for the computer to claim it. Which folders a computer shares, and its pause switch, are
        enforced by the computer itself."""
        device = remote_device(acc, device_id)
        op = body.op.strip().lower()
        if op not in remote_files.OPS:
            raise HTTPException(422, f"Unsupported remote file operation: {op}")
        problem = remote_files.payload_error(op, body.payload)
        if problem:
            raise HTTPException(422, problem)
        if len(json.dumps(body.payload, separators=(",", ":"))) > remote_files.MAX_PAYLOAD_BYTES:
            raise HTTPException(413, "File payload is too large for remote transfer (max ~8 MB).")
        if not relay.online(device["id"]):
            raise HTTPException(409, "This computer is offline. Open MindSync on it and try again.")
        now = time.time()
        request_id = uuid.uuid4().hex
        store.create_file_request({
            "id": request_id, "account_id": acc.id, "target_device_id": device["id"],
            "requester_device_id": acc.device_id, "requester_login_event_id": acc.login_event_id, "op": op,
            "payload_json": json.dumps(body.payload, separators=(",", ":")), "status": "pending",
            "result_json": None, "error": None, "created_at": now, "updated_at": now, "completed_at": None,
        })
        sent = await relay.send(device["id"], remote_files.message_for(
            {"request_id": request_id, "op": op, "payload": body.payload}))
        if sent:
            store.set_file_request_status(acc.id, request_id, "processing", now)
        return {"request_id": request_id, "status": "processing" if sent else "pending"}

    @app.get("/v1/file-requests/pending")
    def pending_file_requests(acc: Account = Depends(current_account)):
        """The computer's own queue, for one that polls instead of keeping its connection open. Each request is handed
        out once; one not answered within a few seconds is handed out again."""
        device = store.device(acc.id, acc.device_id) if acc.device_id else None
        if not remote_files.can_serve(device):
            return {"requests": []}
        return {"requests": remote_files.claim(store, acc.id, device["id"], time.time())}

    @app.get("/v1/file-requests/{request_id}")
    def file_request_status(request_id: str, acc: Account = Depends(current_account)):
        """Where a file request stands: pending, processing, completed or failed, with its result or error."""
        row = store.file_request(acc.id, request_id)
        if row is None:
            raise NotFound("remote file request not found")
        now = time.time()
        if row["status"] in ("pending", "processing") and row["created_at"] + remote_files.ttl_for(row["op"]) < now:
            store.finish_file_request(acc.id, request_id, "failed", None,
                                      "Timed out waiting for the computer to respond.", now)
            row = store.file_request(acc.id, request_id)
        return remote_files.status_view(row)

    @app.post("/v1/file-requests/{request_id}/respond")
    def respond_file_request(request_id: str, body: FileRespondIn, acc: Account = Depends(current_account)):
        """The target computer's answer, for a computer that polls rather than answering on its connection."""
        row = store.file_request(acc.id, request_id)
        if row is None:
            raise NotFound("remote file request not found")
        if acc.device_id is None or acc.device_id != row["target_device_id"]:
            raise HTTPException(403, "Only the target computer may respond to this request.")
        if row["status"] in ("completed", "failed"):
            return {"status": row["status"]}
        return {"status": settle_file_request(acc.id, row, body.ok, body.result, body.error)}

    @app.post("/v1/file-activity", status_code=204)
    def log_local_file_activity(body: LocalFileActivityIn, acc: Account = Depends(current_account)):
        """A computer that did a file operation on its own (no phone asked for it) reports it for the activity log.
        Only the operation and the fields in remote_files.LOGGED_PAYLOAD_KEYS are kept, never file contents."""
        device = store.device(acc.id, acc.device_id) if acc.device_id else None
        if device is None or device["platform"] not in remote_files.DESKTOP_PLATFORMS:
            raise HTTPException(403, "Only a signed-in desktop computer can log its own file operations.")
        op = body.op.strip().lower()
        if op not in remote_files.OPS:
            raise HTTPException(422, f"Unsupported remote file operation: {op}")
        event = store.login_event(acc.id, acc.login_event_id) if acc.login_event_id else None
        remote_files.record_activity(store, acc.id, event, device["name"], op,
                                     remote_files.logged_payload(body.payload), body.ok, body.error or None,
                                     time.time())
        return Response(status_code=204)

    @app.get("/v1/relay/info")
    def relay_info(_: Account = Depends(current_account)):
        """Where the live connection is: the WebSocket at /v1/relay, with the computer's device_id as a query
        parameter and the session token in the Authorization header."""
        return {"relay_path": "/v1/relay", "device_param": "device_id", "auth": "Authorization: Bearer <session token>"}

    # ---- security notifications, push tokens, security settings, task notifications ----

    def notification_out(acc: Account, row: dict) -> dict:
        status = store.delivery_status(acc.id, row["id"], acc.device_id) if acc.device_id else None
        return sn.serialize(row, current_device_id=acc.device_id, delivery_status=status)

    def mark_seen(acc: Account, notification_id: str, now: float) -> None:
        """Collecting or reading a notification also settles this device's delivery of it."""
        if acc.device_id:
            store.mark_deliveries_delivered(acc.id, acc.device_id, now, notification_id)

    def visible_notification(acc: Account, notification_id: str) -> dict:
        row = store.security_notification(acc.id, notification_id)
        if row is None:
            raise NotFound("security notification not found")
        return row

    @app.get("/v1/security-notifications")
    def list_security_notifications(event_type: str | None = Query(default=None, max_length=32),
                                    unread_only: bool = False,
                                    limit: int = Query(default=50, ge=1, le=200),
                                    offset: int = Query(default=0, ge=0),
                                    acc: Account = Depends(current_account)):
        """The account's shared security history, newest first, for every device."""
        rows = store.security_notifications(acc.id, event_type=event_type, unread_only=unread_only, limit=limit, offset=offset)
        return {
            "notifications": [notification_out(acc, r) for r in rows],
            "total": store.count_security_notifications(acc.id, event_type=event_type, unread_only=unread_only),
            "unread_count": store.count_security_notifications(acc.id, event_type=None, unread_only=True),
            "limit": limit,
            "offset": offset,
        }

    @app.get("/v1/security-notifications/pending")
    def pending_security_notifications(mark_delivered: bool = False, acc: Account = Depends(current_account)):
        """Notifications queued for this device while it was offline."""
        if acc.device_id is None:
            return {"notifications": []}
        rows = store.pending_deliveries(acc.id, acc.device_id)
        if mark_delivered and rows:
            store.mark_deliveries_delivered(acc.id, acc.device_id, time.time())
        status = "delivered" if mark_delivered else "pending"
        return {"notifications": [sn.serialize(r, current_device_id=acc.device_id, delivery_status=status) for r in rows]}

    @app.get("/v1/security-notifications/{notification_id}")
    def get_security_notification(notification_id: str, acc: Account = Depends(current_account)):
        return {"notification": notification_out(acc, visible_notification(acc, notification_id))}

    @app.post("/v1/security-notifications/{notification_id}/deliver")
    def deliver_security_notification(notification_id: str, acc: Account = Depends(current_account)):
        visible_notification(acc, notification_id)
        mark_seen(acc, notification_id, time.time())
        return {"status": "delivered"}

    @app.post("/v1/security-notifications/{notification_id}/read")
    def read_security_notification(notification_id: str, acc: Account = Depends(current_account)):
        visible_notification(acc, notification_id)
        now = time.time()
        store.mark_security_read(acc.id, notification_id, now)
        mark_seen(acc, notification_id, now)
        return {"notification": notification_out(acc, visible_notification(acc, notification_id))}

    @app.post("/v1/security-notifications/read-all")
    def read_all_security_notifications(acc: Account = Depends(current_account)):
        now = time.time()
        store.mark_all_security_read(acc.id, now)
        if acc.device_id:
            store.mark_deliveries_delivered(acc.id, acc.device_id, now)
        return {"status": "ok"}

    @app.post("/v1/security-notifications/{notification_id}/acknowledge")
    def acknowledge_security_notification(notification_id: str, acc: Account = Depends(current_account)):
        """'That was me': confirms a security alert."""
        visible_notification(acc, notification_id)
        now = time.time()
        if store.acknowledge_security(acc.id, notification_id, acc.device_id, now) and acc.login_event_id:
            presence.log_activity(store, acc.id, store.login_event(acc.id, acc.login_event_id), "security_ack",
                                  "Security alert acknowledged", created_at=now)
        store.mark_security_read(acc.id, notification_id, now)
        mark_seen(acc, notification_id, now)
        return {"notification": notification_out(acc, visible_notification(acc, notification_id))}

    @app.post("/v1/push-tokens")
    def register_push_token(body: PushTokenIn, acc: Account = Depends(current_account)):
        """Registers this device's Android push token. The device must already be registered."""
        if acc.device_id is None:
            raise HTTPException(409, "Register this device before you register for push.")
        store.put_push_token(body.token, acc.id, acc.device_id, body.platform, body.provider, time.time())
        return {"status": "registered"}

    @app.delete("/v1/push-tokens", status_code=204)
    def unregister_push_token(body: PushTokenDeleteIn | None = None, acc: Account = Depends(current_account)):
        """Removes a push token. Sent on sign-out, so a signed-out device stops receiving pushes."""
        if body is not None and body.token:
            store.delete_push_token(acc.id, token=body.token.strip())
        elif acc.device_id is not None:
            store.delete_push_token(acc.id, device_id=acc.device_id)
        return Response(status_code=204)

    def security_settings_view(account_id: str) -> dict:
        current = store.security_settings(account_id)
        return {"login_alerts_enabled": bool(current["login_alerts"]),
                "security_alerts_enabled": bool(current["security_alerts"])}

    @app.get("/v1/security-settings")
    def get_security_settings(acc: Account = Depends(current_account)):
        return {"settings": security_settings_view(acc.id)}

    @app.patch("/v1/security-settings")
    def update_security_settings(body: SecuritySettingsPatchIn, request: Request, background: BackgroundTasks,
                                 acc: Account = Depends(current_account)):
        """Turns the sign-in and security alerts on or off. A change is itself announced to the other devices."""
        current = store.security_settings(acc.id)
        login = bool(current["login_alerts"]) if body.login_alerts_enabled is None else body.login_alerts_enabled
        security_on = bool(current["security_alerts"]) if body.security_alerts_enabled is None else body.security_alerts_enabled
        changed = []
        if login != bool(current["login_alerts"]):
            changed.append(f"New sign-in alerts {'enabled' if login else 'disabled'}")
        if security_on != bool(current["security_alerts"]):
            changed.append(f"Security event alerts {'enabled' if security_on else 'disabled'}")
        now = time.time()
        store.save_security_settings(acc.id, login, security_on, now)
        if changed:
            source = store.device(acc.id, acc.device_id) if acc.device_id else None
            summary = "; ".join(changed)
            message = f"{summary} from {sn.device_label(source)}." if source else f"{summary}."
            stored, device_ids = sn.record(store, acc.id, event_type="security_settings_change", severity="warn",
                                           title="Security settings changed", message=message, source_device=source,
                                           ip=sn.client_ip(request), details={"changes": changed}, now=now)
            background.add_task(send_alert, acc.id, stored, device_ids)
        return {"settings": security_settings_view(acc.id)}

    @app.post("/v1/notify/task")
    def notify_task(body: TaskNotifyIn, background: BackgroundTasks, acc: Account = Depends(current_account)):
        """A device says a task it did finished. The account's other Android phones get a push. This device is never told."""
        hour = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H")
        if not store.try_consume(acc.id, "task_notify", hour, TASK_NOTIFY_LIMIT_PER_HOUR):
            raise RateLimited("too many task notifications this hour")
        if not fcm.is_configured(settings):
            return {"queued": 0}
        tokens = [t["token"] for t in store.push_tokens(acc.id) if t["device_id"] != acc.device_id]
        background.add_task(send_task_pushes, tokens, body.title, body.message)
        return {"queued": len(tokens)}

    async def send_task_pushes(tokens: list[str], title: str, message: str) -> None:
        data = {"kind": "task", "id": uuid.uuid4().hex, "title": title[:80], "message": message[:240]}
        for token in tokens:
            status = await asyncio.to_thread(fcm.send_data_push, settings, token, data)
            if status == "unregistered":
                store.forget_push_token(token)

    # ---- personal memory: what is learned from use, without a language model ------------

    def memory_usage(account_id: str, now: float) -> list[dict]:
        return store.usage_since(account_id, now - memory.LOOKBACK_DAYS * 86400)

    def stated_preferences(account_id: str) -> dict[str, str]:
        return {p["key"]: p["value"] for p in store.preferences(account_id)}

    @app.post("/v1/memory/apps")
    def report_apps(body: AppsIn, acc: Account = Depends(current_account)):
        """A computer reports the apps installed on it. Only an active desktop device can do this."""
        device = store.device(acc.id, acc.device_id) if acc.device_id else None
        if device is None or device["status"] != "active" or device["platform"] not in memory.DESKTOP_PLATFORMS:
            raise HTTPException(403, "Only a signed-in computer can report its apps.")
        clean = memory.clean_app_list(body.apps)
        store.save_device_apps(acc.id, device["id"], device_name=device["name"], platform=device["platform"],
                               apps_json=json.dumps(clean), now=time.time())
        return {"ok": True, "count": len(clean), "device_ref": device["id"]}

    @app.post("/v1/memory/launches", status_code=201)
    def report_launch(body: LaunchIn, acc: Account = Depends(current_account)):
        """A device reports how a launch it ran finished. Only the app or site name is kept, never the page."""
        device = store.device(acc.id, acc.device_id) if acc.device_id else None
        rows = memory.launch_usage(acc.id, device, body.model_dump(exclude={"ok"}), body.ok, time.time())
        for row in rows:
            store.add_usage(row)
        return {"recorded": len(rows)}

    @app.post("/v1/memory/task-runs", status_code=201)
    def report_task_run(body: TaskRunIn, acc: Account = Depends(current_account)):
        """A finished multi-step task with how each step went. Fully working runs become routines."""
        device = store.device(acc.id, acc.device_id) if acc.device_id else None
        row = memory.task_run_row(acc.id, device, body.goal, body.steps, time.time())
        if row is None:
            raise HTTPException(422, "A goal and at least one valid step are needed.")
        store.add_task_run(row)
        return {"ok": row["ok"], "id": row["id"]}

    @app.get("/v1/memory")
    def memory_summary(acc: Account = Depends(current_account)):
        """What personal memory knows: preferences, the most used apps and sites, routines, recent failures, and the
        apps on each computer. No raw history."""
        now = time.time()
        usage = memory_usage(acc.id, now)
        browser = memory.preferred_browser(stated_preferences(acc.id).get("browser"), usage, now)
        return {
            "preferences": [{"key": p["key"], "value": p["value"], "source": "explicit",
                             "updated_at": iso(p["updated_at"])} for p in store.preferences(acc.id)],
            "preferred_browser": ({"id": browser[0], "label": memory.BROWSERS[browser[0]]["label"], "why": browser[1]}
                                  if browser else None),
            "top_apps": memory.top_targets(usage, now, "app", 10),
            "top_websites": memory.top_targets(usage, now, "website", 10),
            "routines": memory.routines(store.task_runs(acc.id, ok=True, limit=50)),
            "recent_failures": memory.recent_failures(store.task_runs(
                acc.id, ok=False, since=now - memory.FAILURE_MEMORY_DAYS * 86400, limit=30)),
            "devices": [{"device_name": d["device_name"], "platform": d["platform"],
                         "app_count": len(memory.device_app_names(d["apps_json"])),
                         "updated_at": iso(d["updated_at"])} for d in store.device_apps(acc.id)],
        }

    @app.get("/v1/memory/suggestions")
    def memory_suggestions(acc: Account = Depends(current_account)):
        """What the user usually does around this time of day, as ready-to-run device actions."""
        now = time.time()
        usage = memory_usage(acc.id, now)
        since = now - memory.HABIT_LOOKBACK_DAYS * 86400
        habit_rows = [r for r in usage if r["created_at"] >= since]
        runs = store.task_runs(acc.id, ok=True, since=since, limit=500)
        browser = memory.preferred_browser(stated_preferences(acc.id).get("browser"), usage, now)
        habits = memory.habits_now(habit_rows, runs, now)
        return {"suggestions": memory.suggestions(habits, browser[0] if browser else None)}

    @app.put("/v1/memory/preferences/{key}")
    def set_preference(key: str, body: PreferenceIn, acc: Account = Depends(current_account)):
        norm = memory.normalize_preference(key, body.value)
        if norm is None:
            raise HTTPException(422, f"'{body.value}' is not a valid {key}.")
        store.set_preference(acc.id, norm[0], norm[1], time.time())
        return {"key": norm[0], "value": norm[1], "source": "explicit"}

    @app.delete("/v1/memory/preferences/{key}", status_code=204)
    def clear_preference(key: str, acc: Account = Depends(current_account)):
        store.delete_preference(acc.id, key.strip().lower())
        return Response(status_code=204)

    @app.delete("/v1/memory/history", status_code=204)
    def forget_history(acc: Account = Depends(current_account)):
        """Forgets what was learned from use and from task runs. Preferences the user set stay."""
        store.delete_usage(acc.id)
        store.delete_task_runs(acc.id)
        return Response(status_code=204)

    @app.delete("/v1/memory/usage", status_code=204)
    def forget_target(kind: str = Query(...), target: str = Query(..., min_length=1, max_length=200),
                      acc: Account = Depends(current_account)):
        """Forgets one app or website, for example ?kind=website&target=github.com."""
        if kind not in {"app", "website"}:
            raise HTTPException(422, "Give kind (app or website) and target.")
        store.delete_usage(acc.id, kind, target.strip().lower())
        return Response(status_code=204)

    @app.delete("/v1/memory/routines", status_code=204)
    def forget_routine(goal: str = Query(..., min_length=1, max_length=200), acc: Account = Depends(current_account)):
        """Forgets a routine, every run of it."""
        store.delete_task_runs(acc.id, goal=goal)
        return Response(status_code=204)

    @app.delete("/v1/memory/failures", status_code=204)
    def forget_failures(acc: Account = Depends(current_account)):
        """Forgets recent failures, so those steps may be suggested again."""
        store.delete_task_runs(acc.id, ok=False)
        return Response(status_code=204)

    # ---- Google Workspace: Calendar, Gmail, Contacts ---------------------------------

    def workspace_ready() -> None:
        if not settings.google_workspace_enabled:
            raise HTTPException(503, "Google Workspace is not set up on the server yet "
                                     "(GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET and MINDSYNC_ENCRYPTION_KEY are required).")

    def integrations_redirect(request: Request) -> str:
        """Where Google sends the browser after a Workspace connection. Mirrors the sign-in callback's origin."""
        proto, host = _public_origin(request)
        configured = (settings.google_integrations_redirect_uri or "").strip()
        if _use_configured(configured, host):
            return configured
        auth_uri = settings.google_redirect_uri.strip()
        if auth_uri and not (_is_local(_host_of(auth_uri)) and host and not _is_local(host)):
            base = auth_uri.rsplit("/v1/auth/google/callback", 1)[0].rstrip("/")
            if base != auth_uri.rstrip("/"):
                return f"{base}/v1/integrations/google/callback"
        return f"{proto}://{host}/v1/integrations/google/callback"

    def workspace_token(acc: Account, service: str | None = None) -> str:
        """A fresh access token for the account's connection. Refreshes it and saves the new one when it has expired."""
        row = store.google_integration(acc.id)
        if row is None:
            raise HTTPException(400, "Google Calendar, Gmail, and Contacts are not connected yet. Connect Google in Settings first.")
        if service and not gw.service_flags(row["scopes"]).get(service):
            raise HTTPException(403, f"Google {service.title()} permission wasn't granted. Reconnect Google in Settings.")
        with google_errors():
            token, changes = gw.refresh_if_needed(settings, row, time.time())
        if changes:
            store.save_google_integration(acc.id, {**row, **changes})
        return token

    def save_connection(account_id: str, tok: dict, now: float) -> None:
        existing = store.google_integration(account_id) or {}
        granted = set((existing.get("scopes") or "").split()) | set((tok.get("scope") or "").split())
        store.save_google_integration(account_id, {
            "google_email": tok.get("email") or existing.get("google_email"),
            "scopes": " ".join(sorted(s for s in granted if s)),
            "access_token_enc": gw.encrypt_token(settings.encryption_key, tok["access_token"]),
            "refresh_token_enc": gw.encrypt_token(settings.encryption_key, tok.get("refresh_token"))
                                 or existing.get("refresh_token_enc"),
            "token_expires_at": now + tok["expires_in"],
            "connected_at": existing.get("connected_at") or now,
            "updated_at": now,
        })

    @app.get("/v1/integrations/google/status")
    def google_status(acc: Account = Depends(current_account)):
        return gw.integration_status(store.google_integration(acc.id), settings.google_workspace_enabled)

    @app.post("/v1/integrations/google/connect/start")
    def google_connect_start(body: ConnectStartIn, request: Request, acc: Account = Depends(current_account)):
        """Starts connecting Calendar, Gmail and Contacts. Returns the Google URL to open in the browser."""
        workspace_ready()
        verifier, challenge = google_auth.new_pkce()
        state = secrets.token_urlsafe(32)
        if not store.put_google_connect(uuid.uuid4().hex, acc.id, security.sha256_hex(body.connect_id), state,
                                        verifier, time.time()):
            raise HTTPException(409, "This Google connection was already started. Try again.")
        url = gw.authorization_url(settings, state=state, code_challenge=challenge,
                                   redirect_uri=integrations_redirect(request), services=body.services)
        return {"auth_url": url, "expires_in": int(GOOGLE_FLOW_TTL_S)}

    @app.get("/v1/integrations/google/callback", response_class=HTMLResponse)
    def google_connect_callback(request: Request, state: str = "", code: str = "", error: str | None = None):
        workspace_ready()
        now = time.time()
        row = store.google_connect_by_state(state) if state else None
        if row is None or row["completed_at"] is not None or row["created_at"] + GOOGLE_FLOW_TTL_S < now:
            return HTMLResponse(result_page(False, "This Google link has expired. Go back to MindSync and try again."), 400)
        if error:
            store.finish_google_connect(row["id"], error="Google authorization was cancelled.", now=now)
            return HTMLResponse(result_page(False, "Google authorization was cancelled. You can close this tab."))
        try:
            tok = gw.exchange_code(settings, code, row["code_verifier"], integrations_redirect(request))
        except GoogleAuthError as exc:
            message = exc.message[:255]
            store.finish_google_connect(row["id"], error=message, now=now)
            return HTMLResponse(result_page(False, message), 400)
        save_connection(row["account_id"], tok, now)
        store.finish_google_connect(row["id"], error=None, now=now)
        who = tok.get("email") or "your Google account"
        return HTMLResponse(result_page(True, f"Connected {who} (Calendar, Gmail & Contacts). "
                                              "You can close this tab and return to MindSync."))

    @app.post("/v1/integrations/google/connect/poll")
    def google_connect_poll(body: ConnectPollIn, acc: Account = Depends(current_account)):
        now = time.time()
        row = store.google_connect(acc.id, security.sha256_hex(body.connect_id))
        if row is None or row["consumed_at"] is not None or row["created_at"] + GOOGLE_FLOW_TTL_S < now:
            raise HTTPException(410, "Google connection expired. Please try again.")
        if row["completed_at"] is None:
            return JSONResponse({"status": "pending"}, status_code=202)
        store.consume_google_connect(row["id"], now)
        if row["error"]:
            raise HTTPException(400, row["error"])
        return gw.integration_status(store.google_integration(acc.id), settings.google_workspace_enabled)

    @app.post("/v1/integrations/google/disconnect")
    def google_disconnect(acc: Account = Depends(current_account)):
        row = store.google_integration(acc.id)
        if row is not None:
            key = settings.encryption_key
            gw.revoke_token(gw.decrypt_token(key, row["refresh_token_enc"]) or gw.decrypt_token(key, row["access_token_enc"]))
            store.delete_google_integration(acc.id)
        return {"ok": True, **gw.integration_status(None, settings.google_workspace_enabled)}

    @app.get("/v1/integrations/google/calendar/events")
    def calendar_events(time_min: str | None = None, time_max: str | None = None, q: str | None = None,
                        max_results: int = Query(default=15, ge=1, le=50), acc: Account = Depends(current_account)):
        workspace_ready()
        token = workspace_token(acc, "calendar")
        with google_errors():
            events = gw.list_calendar_events(token, time_min=time_min, time_max=time_max, query=q, max_results=max_results)
        return {"events": events}

    @app.post("/v1/integrations/google/calendar/events", status_code=201)
    def calendar_create(body: CalendarEventIn, acc: Account = Depends(current_account)):
        workspace_ready()
        token = workspace_token(acc, "calendar")
        with google_errors():
            event = gw.create_calendar_event(token, summary=body.summary, start=body.start, end=body.end,
                                             description=body.description, location=body.location,
                                             attendees=body.attendees)
        return {"event": event}

    @app.get("/v1/integrations/google/gmail/messages")
    def gmail_messages(q: str | None = None, max_results: int = Query(default=10, ge=1, le=25),
                       acc: Account = Depends(current_account)):
        workspace_ready()
        token = workspace_token(acc, "gmail")
        with google_errors():
            messages = gw.list_gmail_messages(token, query=q, max_results=max_results)
        return {"messages": messages}

    @app.get("/v1/integrations/google/gmail/messages/{message_id}")
    def gmail_message(message_id: str, acc: Account = Depends(current_account)):
        workspace_ready()
        token = workspace_token(acc, "gmail")
        with google_errors():
            message = gw.get_gmail_message(token, message_id)
        return {"message": message}

    @app.post("/v1/integrations/google/gmail/send")
    def gmail_send(body: GmailSendIn, acc: Account = Depends(current_account)):
        workspace_ready()
        token = workspace_token(acc, "gmail")
        with google_errors():
            return gw.send_gmail_message(token, to=body.to, subject=body.subject, body=body.body, cc=body.cc)

    @app.get("/v1/integrations/google/contacts")
    def contacts_list(q: str | None = None, page_size: int = Query(default=20, ge=1, le=50),
                      acc: Account = Depends(current_account)):
        workspace_ready()
        token = workspace_token(acc, "contacts")
        with google_errors():
            contacts = gw.list_or_search_contacts(token, query=q, page_size=page_size)
        return {"contacts": contacts}

    @app.post("/v1/integrations/google/contacts", status_code=201)
    def contacts_create(body: ContactIn, acc: Account = Depends(current_account)):
        workspace_ready()
        token = workspace_token(acc, "contacts")
        with google_errors():
            contact = gw.create_contact(token, name=body.name, email=body.email, phone=body.phone,
                                        organization=body.organization)
        return {"contact": contact}

    return app
