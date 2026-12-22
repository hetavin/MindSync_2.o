"""HTTP API. Every request that touches user data takes its account id from the session token and nowhere else."""

import json
import logging
import re
import secrets
import time
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone

from fastapi import BackgroundTasks, Depends, FastAPI, Header, HTTPException, Query, Request, Response, WebSocket, WebSocketDisconnect
from fastapi.responses import JSONResponse

from . import security
from .config import Settings, load_settings
from .engine import runner
from .engine.errors import Conflict, NotFound, PermanentError, PlanError, RateLimited
from .engine.models import Plan
from .engine.plan import plan_hash, plan_preview, validate_plan
from .engine.policy import PolicyEngine
from .engine.runner import RunEnv
from .engine.tools import ToolRegistry
from .engine.tools_builtin import default_registry
from .mailer import EmailError, Mailer, build_mailer, code_email
from .relay import NotOnline, Relay, RelayTimeout
from .schemas import (
    FilesRequestIn,
    AllowedDomainsIn,
    DecisionIn,
    DeviceApproveIn,
    DeviceIn,
    EmailIn,
    PasswordConfirmIn,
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


def iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat()


def today_utc() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%d")


def normalize_phrase(text: str) -> str:
    return " ".join(re.sub(r"[^\w\s]", " ", text.casefold()).split())


def create_app(settings: Settings | None = None, registry: ToolRegistry | None = None,
               mailer: Mailer | None = None) -> FastAPI:
    settings = settings or load_settings()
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

    def account_for_token(token: str | None) -> Account | None:
        if not token:
            return None
        session = store.session(security.sha256_hex(token.strip()))
        if session is None or session["expires_at"] < time.time():
            return None
        acc = store.account(session["account_id"])
        if acc is None or store.is_unverified(acc["id"]):
            # An account must verify its email before it gets into the app, even with an older session.
            return None
        return Account(acc["id"], acc["email"], tuple(acc["allowed_domains"]))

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

    def start_session(account_id: str, now: float) -> tuple[str, float]:
        token = security.new_token()
        expires = now + settings.session_ttl_s
        store.create_session(security.sha256_hex(token), account_id, expires, now)
        return token, expires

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
    def signup_verify(body: SignUpVerifyIn):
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
        token, expires = start_session(account_id, now)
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
    def signin(body: SignInIn):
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
            token, expires = start_session(acc["id"], now)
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
        token, expires = start_session(acc["id"], now)
        return {"token": token, "expires_at": iso(expires)}

    @app.post("/v1/auth/password/forgot")
    def password_forgot(body: EmailIn, background: BackgroundTasks):
        # Same answer whether or not the address has an account. The code is sent after the response.
        acc = store.account_by_email(body.email)
        if acc is not None:
            background.add_task(send_reset_code, acc["id"], acc["email"])
        return {"sent": True, "expires_in": int(settings.code_ttl_s)}

    @app.post("/v1/auth/password/reset")
    def password_reset(body: ResetPasswordIn):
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
        store.delete_sessions(acc["id"])
        return {"changed": True}

    @app.post("/v1/auth/signout", status_code=204)
    def signout(authorization: str | None = Header(default=None)):
        if authorization and authorization.startswith("Bearer "):
            store.delete_session(security.sha256_hex(authorization[len("Bearer "):].strip()))
        return Response(status_code=204)

    @app.post("/v1/auth/signout-all", status_code=204)
    def signout_all(acc: Account = Depends(current_account)):
        """Ends every session of the account, on every device."""
        store.delete_sessions(acc.id)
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
            while True:
                message = await websocket.receive_json()
                if isinstance(message, dict):
                    relay.deliver(device_id, message)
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
        if not store.device_delete(acc.id, device_id):
            raise NotFound("device not found")
        await relay.drop(device_id)
        await push_devices(acc.id)
        return Response(status_code=204)

    return app
