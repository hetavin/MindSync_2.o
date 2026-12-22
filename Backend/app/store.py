"""Persistence. Every read and write is scoped by account_id where the data belongs to an account."""

from __future__ import annotations

import json
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Iterator

from .db import Database


def _dump(value: Any) -> str:
    return json.dumps(value, sort_keys=True, separators=(",", ":"), default=str)


def _account(row: Any) -> dict | None:
    if row is None:
        return None
    data = dict(row)
    data["recovery_hashes"] = json.loads(data["recovery_hashes"])
    data["allowed_domains"] = json.loads(data["allowed_domains"])
    return data


def _step(row: Any) -> dict:
    data = dict(row)
    data.pop("seq", None)
    data["output"] = json.loads(data.pop("output_json")) if data["output_json"] else None
    return data


def _security_row(row: Any) -> dict:
    data = dict(row)
    data["details"] = json.loads(data.pop("details_json") or "{}")
    return data


def _security_filter(account_id: str, event_type: str | None, unread_only: bool) -> tuple[str, list]:
    clauses, params = ["account_id = ?"], [account_id]
    if event_type and event_type != "all":
        clauses.append("event_type = ?")
        params.append(event_type)
    if unread_only:
        clauses.append("read_at IS NULL")
    return " AND ".join(clauses), params


def _event(row: Any) -> dict:
    data = dict(row)
    data["data"] = json.loads(data.pop("data_json"))
    return data


def _login_event(row: Any) -> dict | None:
    if row is None:
        return None
    data = dict(row)
    data["is_online"] = bool(data["is_online"])
    return data


# Log tables pruned by Store.purge_logs. The statements run in order; the row count of the one at the given index
# is reported (the first ones only remove rows that depend on it).
_PURGE: dict[str, tuple[tuple[str, ...], int]] = {
    "login_failures": (("DELETE FROM login_failures WHERE ts < ?",), 0),
    "sessions": (("DELETE FROM sessions WHERE expires_at < ?",), 0),
    "email_codes": (("DELETE FROM email_codes WHERE expires_at < ?",), 0),
    "pending_signups": (("DELETE FROM pending_signups WHERE expires_at < ?",), 0),
    "google_logins": (("DELETE FROM google_logins WHERE created_at < ?",), 0),
    "google_connects": (("DELETE FROM google_connects WHERE created_at < ?",), 0),
    "device_activity_logs": (("DELETE FROM device_activity_logs WHERE created_at < ?",), 0),
    "security_notifications": (
        ("DELETE FROM security_deliveries WHERE notification_id IN"
         " (SELECT id FROM security_notifications WHERE created_at < ?)",
         "DELETE FROM security_notifications WHERE created_at < ?"), 1),
    "usage_events": (("DELETE FROM usage_events WHERE created_at < ?",), 0),
    "task_runs": (("DELETE FROM task_runs WHERE created_at < ?",), 0),
    "remote_file_requests": (("DELETE FROM remote_file_requests WHERE created_at < ?",), 0),
}


class Store:
    def __init__(self, db_path: Path, database_url: str | None = None, schema: str | None = None) -> None:
        self.db_path = Path(db_path)
        self.db = Database(self.db_path, database_url=database_url, schema=schema)
        self.db.init()

    @contextmanager
    def tx(self) -> Iterator[Any]:
        with self.db.tx() as conn:
            yield conn

    # ---- accounts -------------------------------------------------------

    def create_account(self, *, account_id: str, email: str, password_hash: str, totp_secret: str,
                       recovery_hashes: list[str], allowed_domains: list[str], now: float) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO accounts (id, email, password_hash, totp_secret, recovery_hashes, allowed_domains, created_at)"
                " VALUES (?, ?, ?, ?, ?, ?, ?)",
                (account_id, email, password_hash, totp_secret, _dump(recovery_hashes), _dump(allowed_domains), now),
            )

    def account_by_email(self, email: str) -> dict | None:
        with self.tx() as c:
            return _account(c.execute("SELECT * FROM accounts WHERE email = ?", (email,)).fetchone())

    def is_unverified(self, account_id: str) -> bool:
        """True while the account's email is not verified. Only older accounts are marked: new ones are verified."""
        with self.tx() as c:
            return c.execute("SELECT 1 FROM email_verifications WHERE account_id = ?", (account_id,)).fetchone() is not None

    def mark_unverified(self, account_id: str, now: float) -> None:
        with self.tx() as c:
            c.execute("INSERT INTO email_verifications (account_id, created_at) VALUES (?, ?)"
                      " ON CONFLICT (account_id) DO NOTHING", (account_id, now))

    def mark_verified(self, account_id: str) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM email_verifications WHERE account_id = ?", (account_id,))

    def account(self, account_id: str) -> dict | None:
        with self.tx() as c:
            return _account(c.execute("SELECT * FROM accounts WHERE id = ?", (account_id,)).fetchone())

    def update_account(self, account_id: str, **fields: Any) -> None:
        allowed = {"recovery_hashes", "allowed_domains", "last_totp_step", "password_hash"}
        assignments, values = [], []
        for name, value in fields.items():
            if name not in allowed:
                raise ValueError(f"cannot update {name}")
            assignments.append(f"{name} = ?")
            values.append(_dump(value) if isinstance(value, list) else value)
        with self.tx() as c:
            c.execute(f"UPDATE accounts SET {', '.join(assignments)} WHERE id = ?", (*values, account_id))

    # ---- sessions and sign-in throttling ----------------------------------

    def create_session(self, token_hash: str, account_id: str, expires_at: float, now: float,
                       login_event_id: str | None = None) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM sessions WHERE expires_at < ?", (now,))
            c.execute("INSERT INTO sessions (token_hash, account_id, created_at, expires_at, login_event_id)"
                      " VALUES (?, ?, ?, ?, ?)", (token_hash, account_id, now, expires_at, login_event_id))

    def bind_session_device(self, token_hash: str, device_id: str) -> None:
        """Links a login to the device that registered with it, so removing that device ends the login."""
        with self.tx() as c:
            c.execute("UPDATE sessions SET device_id = ? WHERE token_hash = ? AND device_id IS NULL",
                      (device_id, token_hash))

    def session(self, token_hash: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM sessions WHERE token_hash = ?", (token_hash,)).fetchone()
        return dict(row) if row else None

    def delete_session(self, token_hash: str) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM sessions WHERE token_hash = ?", (token_hash,))

    def delete_sessions(self, account_id: str) -> None:
        """Ends every session of the account (sign out everywhere, password change)."""
        with self.tx() as c:
            c.execute("DELETE FROM sessions WHERE account_id = ?", (account_id,))

    def consume_recovery_code(self, account_id: str, code_hash: str) -> bool:
        """Uses one recovery code. The update only applies if the stored list is still the one that was read,
        so two requests cannot both use the same code."""
        with self.tx() as c:
            row = c.execute("SELECT recovery_hashes FROM accounts WHERE id = ?", (account_id,)).fetchone()
            if row is None:
                return False
            stored = row["recovery_hashes"]
            hashes = json.loads(stored)
            if code_hash not in hashes:
                return False
            remaining = [h for h in hashes if h != code_hash]
            cur = c.execute("UPDATE accounts SET recovery_hashes = ? WHERE id = ? AND recovery_hashes = ?",
                            (_dump(remaining), account_id, stored))
            return cur.rowcount == 1

    def add_login_failure(self, key: str, now: float) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM login_failures WHERE ts < ?", (now - 86400,))
            c.execute("INSERT INTO login_failures (key, ts) VALUES (?, ?)", (key, now))

    def count_login_failures(self, key: str, since: float) -> int:
        with self.tx() as c:
            row = c.execute("SELECT COUNT(*) AS n FROM login_failures WHERE key = ? AND ts >= ?", (key, since)).fetchone()
        return int(row["n"])

    # ---- emailed codes (one active code per account) ------------------------

    def put_email_code(self, account_id: str, code_hash: str, expires_at: float, now: float) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO email_codes (account_id, code_hash, expires_at, attempts, sent_at)"
                " VALUES (?, ?, ?, 0, ?)"
                " ON CONFLICT (account_id) DO UPDATE SET code_hash = excluded.code_hash,"
                " expires_at = excluded.expires_at, attempts = 0, sent_at = excluded.sent_at",
                (account_id, code_hash, expires_at, now),
            )

    def email_code(self, account_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM email_codes WHERE account_id = ?", (account_id,)).fetchone()
        return dict(row) if row else None

    def consume_email_code(self, account_id: str, code_hash: str, now: float) -> bool:
        # One UPDATE decides the match, so a code works once even under parallel requests. The row stays,
        # with its hash cleared, so its sent_at still holds back the next code for a minute.
        with self.tx() as c:
            cur = c.execute("UPDATE email_codes SET code_hash = '' WHERE account_id = ? AND code_hash = ?"
                            " AND expires_at >= ?", (account_id, code_hash, now))
            return cur.rowcount > 0

    def delete_email_code(self, account_id: str) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM email_codes WHERE account_id = ?", (account_id,))

    def record_wrong_email_code(self, account_id: str, max_attempts: int) -> None:
        """Counts a wrong code. After too many, the code is used up (its hash is cleared). The row stays,
        so the one-minute wait still applies. The empty hash never matches a real code."""
        with self.tx() as c:
            c.execute("UPDATE email_codes SET attempts = attempts + 1 WHERE account_id = ?", (account_id,))
            c.execute("UPDATE email_codes SET code_hash = '' WHERE account_id = ? AND attempts >= ?",
                      (account_id, max_attempts))

    # ---- sign-ups waiting for their email code -----------------------------

    def put_pending_signup(self, email: str, password_hash: str, code_hash: str, expires_at: float, now: float) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO pending_signups (email, password_hash, code_hash, expires_at, attempts, sent_at)"
                " VALUES (?, ?, ?, ?, 0, ?)"
                " ON CONFLICT (email) DO UPDATE SET password_hash = excluded.password_hash,"
                " code_hash = excluded.code_hash, expires_at = excluded.expires_at, attempts = 0,"
                " sent_at = excluded.sent_at",
                (email, password_hash, code_hash, expires_at, now),
            )

    def pending_signup(self, email: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM pending_signups WHERE email = ?", (email,)).fetchone()
        return dict(row) if row else None

    def set_pending_sent_at(self, email: str, sent_at: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE pending_signups SET sent_at = ? WHERE email = ?", (sent_at, email))

    def set_pending_password(self, email: str, password_hash: str) -> None:
        """A sign-up started again within the wait keeps its code and takes the newest password."""
        with self.tx() as c:
            c.execute("UPDATE pending_signups SET password_hash = ? WHERE email = ?", (password_hash, email))

    def consume_pending_signup(self, email: str, code_hash: str, now: float) -> bool:
        """Deletes the pending sign-up when the code matches. One statement decides, so a code works once."""
        with self.tx() as c:
            cur = c.execute("DELETE FROM pending_signups WHERE email = ? AND code_hash = ? AND expires_at >= ?",
                            (email, code_hash, now))
            return cur.rowcount > 0

    def record_wrong_pending_code(self, email: str, max_attempts: int) -> None:
        """Counts a wrong code. After too many, the code is burned (its hash cleared) but the pending
        sign-up stays, so a resend can issue a new code. The empty hash never matches a real code."""
        with self.tx() as c:
            c.execute("UPDATE pending_signups SET attempts = attempts + 1 WHERE email = ?", (email,))
            c.execute("UPDATE pending_signups SET code_hash = '' WHERE email = ? AND attempts >= ?",
                      (email, max_attempts))

    def delete_pending_signup(self, email: str) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM pending_signups WHERE email = ?", (email,))

    # ---- daily budgets ------------------------------------------------------

    def try_consume(self, account_id: str, name: str, day: str, limit: int) -> bool:
        with self.tx() as c:
            c.execute("INSERT INTO usage_counters (account_id, name, day, used) VALUES (?, ?, ?, 0)"
                      " ON CONFLICT DO NOTHING", (account_id, name, day))
            # One atomic statement: the limit check and the increment cannot race.
            cur = c.execute("UPDATE usage_counters SET used = used + 1"
                            " WHERE account_id = ? AND name = ? AND day = ? AND used < ?",
                            (account_id, name, day, limit))
            return cur.rowcount > 0

    # ---- runs and steps -------------------------------------------------------

    def create_run(self, run: dict, steps: list[dict]) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO runs (id, account_id, goal, plan_json, plan_hash, status, error, created_at, updated_at, deadline_ts)"
                " VALUES (?, ?, ?, ?, ?, ?, NULL, ?, ?, ?)",
                (run["id"], run["account_id"], run["goal"], run["plan_json"], run["plan_hash"], run["status"],
                 run["created_at"], run["created_at"], run["deadline_ts"]),
            )
            for seq, step in enumerate(steps):
                c.execute(
                    "INSERT INTO steps (run_id, step_id, seq, tool, effect, status, attempts)"
                    " VALUES (?, ?, ?, ?, ?, 'pending', 0)",
                    (run["id"], step["step_id"], seq, step["tool"], step["effect"]),
                )

    def get_run(self, account_id: str, run_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM runs WHERE id = ? AND account_id = ?", (run_id, account_id)).fetchone()
        return dict(row) if row else None

    def list_runs(self, account_id: str, limit: int = 50) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM runs WHERE account_id = ? ORDER BY created_at DESC LIMIT ?",
                             (account_id, limit)).fetchall()
        return [dict(r) for r in rows]

    def set_run_status(self, run_id: str, status: str, now: float, error: str | None = None) -> None:
        with self.tx() as c:
            c.execute("UPDATE runs SET status = ?, updated_at = ?, error = COALESCE(?, error) WHERE id = ?",
                      (status, now, error, run_id))

    def set_run_deadline(self, run_id: str, deadline_ts: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE runs SET deadline_ts = ? WHERE id = ?", (deadline_ts, run_id))

    def list_steps(self, run_id: str) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM steps WHERE run_id = ? ORDER BY seq", (run_id,)).fetchall()
        return [_step(r) for r in rows]

    def update_step(self, run_id: str, step_id: str, **fields: Any) -> None:
        allowed = {"status", "attempts", "output", "error", "reason", "started_at", "finished_at"}
        assignments, values = [], []
        for name, value in fields.items():
            if name not in allowed:
                raise ValueError(f"cannot update step field {name}")
            if name == "output":
                assignments.append("output_json = ?")
                values.append(None if value is None else _dump(value))
            else:
                assignments.append(f"{name} = ?")
                values.append(value)
        with self.tx() as c:
            c.execute(f"UPDATE steps SET {', '.join(assignments)} WHERE run_id = ? AND step_id = ?",
                      (*values, run_id, step_id))

    def add_event(self, account_id: str, run_id: str, type_: str, data: dict, now: float) -> None:
        with self.tx() as c:
            c.execute("INSERT INTO events (account_id, run_id, ts, type, data_json) VALUES (?, ?, ?, ?, ?)",
                      (account_id, run_id, now, type_, _dump(data)))

    def list_events(self, account_id: str, run_id: str, after: int = 0, limit: int = 500) -> list[dict]:
        with self.tx() as c:
            rows = c.execute(
                "SELECT * FROM events WHERE run_id = ? AND account_id = ? AND id > ? ORDER BY id LIMIT ?",
                (run_id, account_id, after, limit),
            ).fetchall()
        return [_event(r) for r in rows]

    # ---- approvals ------------------------------------------------------------

    def create_approval(self, approval: dict) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO approvals (id, account_id, run_id, step_id, tool, resolved_args_json, args_hash, status,"
                " requested_at, expires_at, used_at, decided_at, decided_by, reason)"
                " VALUES (?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, NULL, NULL, NULL, NULL)",
                (approval["id"], approval["account_id"], approval["run_id"], approval["step_id"], approval["tool"],
                 _dump(approval["resolved_args"]), approval["args_hash"], approval["requested_at"],
                 approval["expires_at"]),
            )

    def _approval(self, row: Any) -> dict | None:
        if row is None:
            return None
        data = dict(row)
        data["resolved_args"] = json.loads(data.pop("resolved_args_json"))
        return data

    def latest_approval(self, run_id: str, step_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute(
                "SELECT * FROM approvals WHERE run_id = ? AND step_id = ? ORDER BY requested_at DESC LIMIT 1",
                (run_id, step_id),
            ).fetchone()
        return self._approval(row)

    def approval(self, account_id: str, approval_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM approvals WHERE id = ? AND account_id = ?", (approval_id, account_id)).fetchone()
        return self._approval(row)

    def approvals_for_run(self, run_id: str) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM approvals WHERE run_id = ? ORDER BY requested_at", (run_id,)).fetchall()
        return [self._approval(r) for r in rows]

    def pending_approvals(self, account_id: str, now: float) -> list[dict]:
        with self.tx() as c:
            rows = c.execute(
                "SELECT * FROM approvals WHERE account_id = ? AND status = 'pending' AND expires_at > ?"
                " ORDER BY requested_at",
                (account_id, now),
            ).fetchall()
        return [self._approval(r) for r in rows]

    def set_approval(self, approval_id: str, **fields: Any) -> None:
        allowed = {"status", "used_at", "decided_at", "decided_by", "reason"}
        assignments, values = [], []
        for name, value in fields.items():
            if name not in allowed:
                raise ValueError(f"cannot update approval field {name}")
            assignments.append(f"{name} = ?")
            values.append(value)
        with self.tx() as c:
            c.execute(f"UPDATE approvals SET {', '.join(assignments)} WHERE id = ?", (*values, approval_id))

    # ---- teach-once overlay -----------------------------------------------------

    def overlay_upsert(self, *, entry_id: str, account_id: str, phrase: str, phrase_norm: str, plan_json: str,
                       now: float) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO overlay (id, account_id, phrase, phrase_norm, plan_json, created_at) VALUES (?, ?, ?, ?, ?, ?)"
                " ON CONFLICT (account_id, phrase_norm) DO UPDATE SET phrase = excluded.phrase,"
                " plan_json = excluded.plan_json, created_at = excluded.created_at",
                (entry_id, account_id, phrase, phrase_norm, plan_json, now),
            )

    def overlay_find(self, account_id: str, phrase_norm: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM overlay WHERE account_id = ? AND phrase_norm = ?",
                            (account_id, phrase_norm)).fetchone()
        return dict(row) if row else None

    def overlay_list(self, account_id: str) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM overlay WHERE account_id = ? ORDER BY created_at", (account_id,)).fetchall()
        return [dict(r) for r in rows]

    def overlay_delete(self, account_id: str, entry_id: str) -> bool:
        with self.tx() as c:
            cur = c.execute("DELETE FROM overlay WHERE id = ? AND account_id = ?", (entry_id, account_id))
            return cur.rowcount > 0

    # ---- devices --------------------------------------------------------------

    def device_insert(self, device: dict) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO devices (id, account_id, name, platform, roles, public_key, status, approved_by, created_at)"
                " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (device["id"], device["account_id"], device["name"], device["platform"], _dump(device["roles"]),
                 device.get("public_key"), device["status"], device.get("approved_by"), device["created_at"]),
            )

    def devices(self, account_id: str) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM devices WHERE account_id = ? ORDER BY created_at", (account_id,)).fetchall()
        return [self._device(r) for r in rows]

    def _device(self, row: Any) -> dict | None:
        if row is None:
            return None
        data = dict(row)
        data["roles"] = json.loads(data["roles"])
        return data

    def device(self, account_id: str, device_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM devices WHERE id = ? AND account_id = ?", (device_id, account_id)).fetchone()
        return self._device(row)

    def device_set_status(self, account_id: str, device_id: str, status: str, approved_by: str | None) -> None:
        with self.tx() as c:
            c.execute("UPDATE devices SET status = ?, approved_by = ? WHERE id = ? AND account_id = ?",
                      (status, approved_by, device_id, account_id))

    def device_delete(self, account_id: str, device_id: str) -> bool:
        """Removes the device and ends every login that was registered with it."""
        with self.tx() as c:
            cur = c.execute("DELETE FROM devices WHERE id = ? AND account_id = ?", (device_id, account_id))
            removed = cur.rowcount > 0
            if removed:
                c.execute("DELETE FROM sessions WHERE device_id = ? AND account_id = ?", (device_id, account_id))
            return removed

    def active_device_count(self, account_id: str) -> int:
        with self.tx() as c:
            row = c.execute("SELECT COUNT(*) AS n FROM devices WHERE account_id = ? AND status = 'active'",
                            (account_id,)).fetchone()
        return int(row["n"])

    # ---- Google sign-in ---------------------------------------------------------

    def google_identity(self, google_sub: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM google_identities WHERE google_sub = ?", (google_sub,)).fetchone()
        return dict(row) if row else None

    def google_identity_for_account(self, account_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM google_identities WHERE account_id = ?", (account_id,)).fetchone()
        return dict(row) if row else None

    def link_google_identity(self, google_sub: str, account_id: str, now: float) -> None:
        with self.tx() as c:
            c.execute("INSERT INTO google_identities (google_sub, account_id, created_at) VALUES (?, ?, ?)"
                      " ON CONFLICT DO NOTHING", (google_sub, account_id, now))

    def put_google_login(self, row_id: str, login_id_hash: str, state: str, code_verifier: str, now: float) -> bool:
        """Starts a sign-in. False when the client id was used before."""
        with self.tx() as c:
            cur = c.execute("INSERT INTO google_logins (id, login_id_hash, state, code_verifier, created_at)"
                            " VALUES (?, ?, ?, ?, ?) ON CONFLICT DO NOTHING",
                            (row_id, login_id_hash, state, code_verifier, now))
            return cur.rowcount == 1

    def google_login_by_state(self, state: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM google_logins WHERE state = ?", (state,)).fetchone()
        return dict(row) if row else None

    def google_login_by_hash(self, login_id_hash: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM google_logins WHERE login_id_hash = ?", (login_id_hash,)).fetchone()
        return dict(row) if row else None

    def finish_google_login(self, row_id: str, *, account_id: str | None, error: str | None, now: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE google_logins SET account_id = ?, error = ?, completed_at = ? WHERE id = ?",
                      (account_id, error, now, row_id))

    def consume_google_login(self, row_id: str, now: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE google_logins SET consumed_at = ? WHERE id = ?", (now, row_id))

    # ---- Google Workspace connection ----------------------------------------------

    def put_google_connect(self, row_id: str, account_id: str, connect_id_hash: str, state: str,
                           code_verifier: str, now: float) -> bool:
        with self.tx() as c:
            cur = c.execute("INSERT INTO google_connects (id, account_id, connect_id_hash, state, code_verifier, created_at)"
                            " VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT DO NOTHING",
                            (row_id, account_id, connect_id_hash, state, code_verifier, now))
            return cur.rowcount == 1

    def google_connect_by_state(self, state: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM google_connects WHERE state = ?", (state,)).fetchone()
        return dict(row) if row else None

    def google_connect(self, account_id: str, connect_id_hash: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM google_connects WHERE connect_id_hash = ? AND account_id = ?",
                            (connect_id_hash, account_id)).fetchone()
        return dict(row) if row else None

    def finish_google_connect(self, row_id: str, *, error: str | None, now: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE google_connects SET error = ?, completed_at = ? WHERE id = ?", (error, now, row_id))

    def consume_google_connect(self, row_id: str, now: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE google_connects SET consumed_at = ? WHERE id = ?", (now, row_id))

    def google_integration(self, account_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM google_integrations WHERE account_id = ?", (account_id,)).fetchone()
        return dict(row) if row else None

    def save_google_integration(self, account_id: str, values: dict) -> None:
        """Writes the whole connection row (insert or replace). Callers merge the old values first."""
        cols = ("google_email", "scopes", "access_token_enc", "refresh_token_enc", "token_expires_at",
                "connected_at", "updated_at")
        with self.tx() as c:
            c.execute(
                "INSERT INTO google_integrations (account_id, google_email, scopes, access_token_enc, refresh_token_enc,"
                " token_expires_at, connected_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)"
                " ON CONFLICT (account_id) DO UPDATE SET "
                + ", ".join(f"{col} = excluded.{col}" for col in cols),
                (account_id, *(values.get(col) for col in cols)),
            )

    def delete_google_integration(self, account_id: str) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM google_integrations WHERE account_id = ?", (account_id,))

    # ---- security notifications ------------------------------------------------------

    def add_security_notification(self, row: dict, device_ids: list[str]) -> None:
        """Stores a notification and one pending delivery for each recipient device."""
        with self.tx() as c:
            c.execute(
                "INSERT INTO security_notifications (id, account_id, event_type, severity, title, message,"
                " source_device_id, device_name, device_type, platform, ip, location, details_json, created_at)"
                " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
                (row["id"], row["account_id"], row["event_type"], row["severity"], row["title"], row["message"],
                 row.get("source_device_id"), row.get("device_name"), row.get("device_type"), row.get("platform"),
                 row.get("ip"), row.get("location"), _dump(row.get("details", {})), row["created_at"]),
            )
            for device_id in device_ids:
                c.execute(
                    "INSERT INTO security_deliveries (notification_id, account_id, device_id, status, created_at)"
                    " VALUES (?, ?, ?, 'pending', ?) ON CONFLICT DO NOTHING",
                    (row["id"], row["account_id"], device_id, row["created_at"]),
                )

    def security_notification(self, account_id: str, notification_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM security_notifications WHERE id = ? AND account_id = ?",
                            (notification_id, account_id)).fetchone()
        return _security_row(row) if row else None

    def security_notifications(self, account_id: str, *, event_type: str | None, unread_only: bool,
                               limit: int, offset: int) -> list[dict]:
        where, params = _security_filter(account_id, event_type, unread_only)
        with self.tx() as c:
            rows = c.execute(f"SELECT * FROM security_notifications WHERE {where}"
                             " ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?", (*params, limit, offset)).fetchall()
        return [_security_row(r) for r in rows]

    def count_security_notifications(self, account_id: str, *, event_type: str | None, unread_only: bool) -> int:
        where, params = _security_filter(account_id, event_type, unread_only)
        with self.tx() as c:
            row = c.execute(f"SELECT COUNT(*) AS n FROM security_notifications WHERE {where}", params).fetchone()
        return int(row["n"])

    def mark_security_read(self, account_id: str, notification_id: str, now: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE security_notifications SET read_at = COALESCE(read_at, ?) WHERE id = ? AND account_id = ?",
                      (now, notification_id, account_id))

    def mark_all_security_read(self, account_id: str, now: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE security_notifications SET read_at = ? WHERE account_id = ? AND read_at IS NULL",
                      (now, account_id))

    def acknowledge_security(self, account_id: str, notification_id: str, device_id: str | None, now: float) -> bool:
        """Marks the alert acknowledged ('That was me'). Returns True only the first time."""
        with self.tx() as c:
            cur = c.execute(
                "UPDATE security_notifications SET acknowledged_at = ?, acknowledged_by_device_id = ?"
                " WHERE id = ? AND account_id = ? AND acknowledged_at IS NULL",
                (now, device_id, notification_id, account_id))
            return cur.rowcount == 1

    def mark_deliveries_delivered(self, account_id: str, device_id: str, now: float,
                                  notification_id: str | None = None) -> None:
        with self.tx() as c:
            if notification_id is None:
                c.execute("UPDATE security_deliveries SET status = 'delivered', delivered_at = ?"
                          " WHERE account_id = ? AND device_id = ? AND status = 'pending'",
                          (now, account_id, device_id))
            else:
                c.execute("UPDATE security_deliveries SET status = 'delivered', delivered_at = ?"
                          " WHERE account_id = ? AND device_id = ? AND notification_id = ? AND status = 'pending'",
                          (now, account_id, device_id, notification_id))

    def delivery_status(self, account_id: str, notification_id: str, device_id: str) -> str | None:
        with self.tx() as c:
            row = c.execute("SELECT status FROM security_deliveries WHERE notification_id = ? AND account_id = ?"
                            " AND device_id = ?", (notification_id, account_id, device_id)).fetchone()
        return row["status"] if row else None

    def pending_deliveries(self, account_id: str, device_id: str, limit: int = 50) -> list[dict]:
        """Notifications queued for this device that it has not collected yet, oldest first."""
        with self.tx() as c:
            rows = c.execute(
                "SELECT n.* FROM security_deliveries d JOIN security_notifications n ON n.id = d.notification_id"
                " WHERE d.account_id = ? AND d.device_id = ? AND d.status = 'pending'"
                " ORDER BY n.created_at ASC LIMIT ?", (account_id, device_id, limit)).fetchall()
        return [_security_row(r) for r in rows]

    def recent_sign_in_ips(self, account_id: str, since: float) -> list[str | None]:
        with self.tx() as c:
            rows = c.execute("SELECT ip FROM security_notifications WHERE account_id = ? AND event_type = 'new_sign_in'"
                             " AND created_at >= ?", (account_id, since)).fetchall()
        return [r["ip"] for r in rows]

    def security_settings(self, account_id: str) -> dict:
        with self.tx() as c:
            row = c.execute("SELECT * FROM security_settings WHERE account_id = ?", (account_id,)).fetchone()
        if row is None:
            return {"login_alerts": 1, "security_alerts": 1}
        return {"login_alerts": row["login_alerts"], "security_alerts": row["security_alerts"]}

    def save_security_settings(self, account_id: str, login_alerts: bool, security_alerts: bool, now: float) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO security_settings (account_id, login_alerts, security_alerts, updated_at) VALUES (?, ?, ?, ?)"
                " ON CONFLICT (account_id) DO UPDATE SET login_alerts = excluded.login_alerts,"
                " security_alerts = excluded.security_alerts, updated_at = excluded.updated_at",
                (account_id, int(login_alerts), int(security_alerts), now),
            )

    # ---- push tokens ---------------------------------------------------------------------

    def put_push_token(self, token: str, account_id: str, device_id: str, platform: str, provider: str, now: float) -> None:
        with self.tx() as c:
            c.execute(
                "INSERT INTO push_tokens (token, account_id, device_id, platform, provider, created_at, updated_at)"
                " VALUES (?, ?, ?, ?, ?, ?, ?) ON CONFLICT (token) DO UPDATE SET account_id = excluded.account_id,"
                " device_id = excluded.device_id, platform = excluded.platform, provider = excluded.provider,"
                " updated_at = excluded.updated_at",
                (token, account_id, device_id, platform, provider, now, now),
            )

    def push_tokens(self, account_id: str, platform: str = "android") -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM push_tokens WHERE account_id = ? AND platform = ?",
                             (account_id, platform)).fetchall()
        return [dict(r) for r in rows]

    def delete_push_token(self, account_id: str, token: str | None = None, device_id: str | None = None) -> None:
        """Removes one token (by value) or every token of a device. Scoped to the account."""
        with self.tx() as c:
            if token is not None:
                c.execute("DELETE FROM push_tokens WHERE account_id = ? AND token = ?", (account_id, token))
            elif device_id is not None:
                c.execute("DELETE FROM push_tokens WHERE account_id = ? AND device_id = ?", (account_id, device_id))

    def forget_push_token(self, token: str) -> None:
        """Removes a token that FCM reported as no longer registered. Used by the sender, not by a request."""
        with self.tx() as c:
            c.execute("DELETE FROM push_tokens WHERE token = ?", (token,))

    # ---- personal memory: usage, preferences, task runs, installed apps ------------------

    def add_usage(self, row: dict) -> None:
        with self.tx() as c:
            c.execute("INSERT INTO usage_events (account_id, device_ref, platform, kind, target, category, ok, created_at)"
                      " VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                      (row["account_id"], row.get("device_ref"), row.get("platform"), row["kind"], row["target"],
                       row.get("category"), int(bool(row["ok"])), row["created_at"]))

    def usage_since(self, account_id: str, since: float) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM usage_events WHERE account_id = ? AND created_at >= ? ORDER BY created_at",
                             (account_id, since)).fetchall()
        return [{**dict(r), "ok": bool(r["ok"])} for r in rows]

    def delete_usage(self, account_id: str, kind: str | None = None, target: str | None = None) -> None:
        """Forgets usage: all of it, or one app or website when kind and target are given."""
        with self.tx() as c:
            if kind is None:
                c.execute("DELETE FROM usage_events WHERE account_id = ?", (account_id,))
            else:
                c.execute("DELETE FROM usage_events WHERE account_id = ? AND kind = ? AND target = ?",
                          (account_id, kind, target))

    def set_preference(self, account_id: str, key: str, value: str, now: float) -> None:
        with self.tx() as c:
            c.execute("INSERT INTO preferences (account_id, key, value, updated_at) VALUES (?, ?, ?, ?)"
                      " ON CONFLICT (account_id, key) DO UPDATE SET value = excluded.value,"
                      " updated_at = excluded.updated_at", (account_id, key, value, now))

    def preferences(self, account_id: str) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM preferences WHERE account_id = ? ORDER BY key", (account_id,)).fetchall()
        return [dict(r) for r in rows]

    def delete_preference(self, account_id: str, key: str) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM preferences WHERE account_id = ? AND key = ?", (account_id, key))

    def add_task_run(self, row: dict) -> str:
        with self.tx() as c:
            c.execute("INSERT INTO task_runs (id, account_id, device_ref, device_name, goal, steps_json, ok, created_at)"
                      " VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                      (row["id"], row["account_id"], row.get("device_ref"), row.get("device_name"), row["goal"],
                       row["steps_json"], int(bool(row["ok"])), row["created_at"]))
        return row["id"]

    def task_runs(self, account_id: str, *, ok: bool | None = None, since: float | None = None,
                  limit: int = 200) -> list[dict]:
        """Newest first. Filters are optional: only runs that worked (ok=True), or only the ones that did not."""
        clauses, params = ["account_id = ?"], [account_id]
        if ok is not None:
            clauses.append("ok = ?")
            params.append(int(ok))
        if since is not None:
            clauses.append("created_at >= ?")
            params.append(since)
        with self.tx() as c:
            rows = c.execute(f"SELECT * FROM task_runs WHERE {' AND '.join(clauses)}"
                             " ORDER BY created_at DESC LIMIT ?", (*params, limit)).fetchall()
        return [{**dict(r), "ok": bool(r["ok"])} for r in rows]

    def delete_task_runs(self, account_id: str, *, ok: bool | None = None, goal: str | None = None) -> None:
        clauses, params = ["account_id = ?"], [account_id]
        if ok is not None:
            clauses.append("ok = ?")
            params.append(int(ok))
        if goal is not None:
            clauses.append("LOWER(TRIM(goal)) = ?")
            params.append(goal.strip().lower())
        with self.tx() as c:
            c.execute(f"DELETE FROM task_runs WHERE {' AND '.join(clauses)}", params)

    def save_device_apps(self, account_id: str, device_ref: str, *, device_name: str | None, platform: str | None,
                         apps_json: str, now: float) -> None:
        with self.tx() as c:
            c.execute("INSERT INTO device_apps (account_id, device_ref, device_name, platform, apps_json, updated_at)"
                      " VALUES (?, ?, ?, ?, ?, ?) ON CONFLICT (account_id, device_ref) DO UPDATE SET"
                      " device_name = excluded.device_name, platform = excluded.platform,"
                      " apps_json = excluded.apps_json, updated_at = excluded.updated_at",
                      (account_id, device_ref, device_name, platform, apps_json, now))

    def device_apps(self, account_id: str) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM device_apps WHERE account_id = ? ORDER BY device_name", (account_id,)).fetchall()
        return [dict(r) for r in rows]

    # ---- sign-ins, live sessions and device activity ----------------------

    LOGIN_EVENT_FIELDS = ("platform", "device_name", "model", "os_name", "os_version", "app_version", "ip",
                          "is_online", "last_seen_at", "offline_at", "ended_at")

    def create_login_event(self, row: dict) -> None:
        cols = ("id", "account_id", "method", "platform", "device_name", "model", "os_name", "os_version",
                "app_version", "ip", "user_agent", "is_online", "last_seen_at", "offline_at", "ended_at", "created_at")
        values = [int(row[c]) if c == "is_online" else row.get(c) for c in cols]
        with self.tx() as c:
            c.execute(f"INSERT INTO login_events ({', '.join(cols)}) VALUES ({', '.join('?' * len(cols))})", values)

    def login_event(self, account_id: str, event_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM login_events WHERE id = ? AND account_id = ?", (event_id, account_id)).fetchone()
        return _login_event(row)

    def login_events_recent(self, account_id: str, limit: int = 20) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM login_events WHERE account_id = ? ORDER BY created_at DESC, id DESC LIMIT ?",
                             (account_id, limit)).fetchall()
        return [_login_event(r) for r in rows]

    def online_login_events(self, account_id: str) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT * FROM login_events WHERE account_id = ? AND is_online = 1", (account_id,)).fetchall()
        return [_login_event(r) for r in rows]

    def update_login_event(self, account_id: str, event_id: str, **fields: Any) -> None:
        assignments, values = [], []
        for name, value in fields.items():
            if name not in self.LOGIN_EVENT_FIELDS:
                raise ValueError(f"cannot update {name}")
            assignments.append(f"{name} = ?")
            values.append(int(value) if name == "is_online" else value)
        if not assignments:
            return
        with self.tx() as c:
            c.execute(f"UPDATE login_events SET {', '.join(assignments)} WHERE id = ? AND account_id = ?",
                      (*values, event_id, account_id))

    def mark_login_offline(self, account_id: str, event_id: str, offline_at: float) -> bool:
        """Turns a sign-in offline only if it is still online, so two checks never log the same change twice."""
        with self.tx() as c:
            cur = c.execute("UPDATE login_events SET is_online = 0, offline_at = ? WHERE id = ? AND account_id = ?"
                            " AND is_online = 1", (offline_at, event_id, account_id))
            return cur.rowcount == 1

    def live_sessions(self, account_id: str, now: float) -> list[dict]:
        with self.tx() as c:
            rows = c.execute("SELECT token_hash, login_event_id, device_id, created_at FROM sessions"
                             " WHERE account_id = ? AND expires_at > ? ORDER BY created_at DESC, token_hash",
                             (account_id, now)).fetchall()
        return [dict(r) for r in rows]

    def set_session_login_event(self, token_hash: str, login_event_id: str) -> None:
        with self.tx() as c:
            c.execute("UPDATE sessions SET login_event_id = ? WHERE token_hash = ? AND login_event_id IS NULL",
                      (login_event_id, token_hash))

    def end_login_session(self, account_id: str, login_event_id: str) -> list[str]:
        """Ends the sessions of one sign-in. Returns the device ids they were registered with (None when not)."""
        with self.tx() as c:
            rows = c.execute("SELECT device_id FROM sessions WHERE account_id = ? AND login_event_id = ?",
                             (account_id, login_event_id)).fetchall()
            c.execute("DELETE FROM sessions WHERE account_id = ? AND login_event_id = ?", (account_id, login_event_id))
        return [r["device_id"] for r in rows]

    def end_sessions(self, account_id: str, keep_token_hash: str | None = None) -> list[dict]:
        """Ends every session of the account, except the one given. Returns the sign-in and device of each one ended."""
        clause, params = "account_id = ?", [account_id]
        if keep_token_hash is not None:
            clause += " AND token_hash <> ?"
            params.append(keep_token_hash)
        with self.tx() as c:
            rows = c.execute(f"SELECT login_event_id, device_id FROM sessions WHERE {clause}", params).fetchall()
            c.execute(f"DELETE FROM sessions WHERE {clause}", params)
        return [dict(r) for r in rows]

    def login_ids_for_device(self, account_id: str, device_id: str) -> list[str]:
        with self.tx() as c:
            rows = c.execute("SELECT login_event_id FROM sessions WHERE account_id = ? AND device_id = ?"
                             " AND login_event_id IS NOT NULL", (account_id, device_id)).fetchall()
        return [r["login_event_id"] for r in rows]

    def add_activity(self, row: dict) -> None:
        cols = ("id", "account_id", "login_event_id", "event_type", "description", "device_name", "device_type",
                "platform", "os_name", "os_version", "ip", "created_at")
        with self.tx() as c:
            c.execute(f"INSERT INTO device_activity_logs ({', '.join(cols)}) VALUES ({', '.join('?' * len(cols))})",
                      [row.get(k) for k in cols])

    def latest_activity(self, account_id: str, login_event_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM device_activity_logs WHERE account_id = ? AND login_event_id = ?"
                            " ORDER BY created_at DESC, id DESC LIMIT 1", (account_id, login_event_id)).fetchone()
        return dict(row) if row else None

    def activity_row(self, account_id: str, row_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM device_activity_logs WHERE id = ? AND account_id = ?",
                            (row_id, account_id)).fetchone()
        return dict(row) if row else None

    def activity_logs(self, account_id: str, *, types: list[str] | None = None, since: float | None = None,
                      until: float | None = None, login_event_ids: list[str] | None = None, query: str | None = None,
                      before: dict | None = None, limit: int = 25, offset: int = 0) -> tuple[list[dict], int]:
        """Newest first. Returns (page, total matching). `before` is an earlier row: the page continues after it."""
        clauses, params = ["account_id = ?"], [account_id]
        if types:
            clauses.append(f"event_type IN ({', '.join('?' * len(types))})")
            params.extend(types)
        if since is not None:
            clauses.append("created_at >= ?")
            params.append(since)
        if until is not None:
            clauses.append("created_at <= ?")
            params.append(until)
        if login_event_ids:
            clauses.append(f"login_event_id IN ({', '.join('?' * len(login_event_ids))})")
            params.extend(login_event_ids)
        if query:
            # The search text is literal: % and _ are escaped so they do not act as wildcards.
            escaped = query.lower().replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
            like = f"%{escaped}%"
            clauses.append("(LOWER(COALESCE(device_name, '')) LIKE ? ESCAPE '\\' OR LOWER(description) LIKE ? ESCAPE '\\'"
                           " OR LOWER(event_type) LIKE ? ESCAPE '\\' OR LOWER(COALESCE(os_name, '')) LIKE ? ESCAPE '\\')")
            params.extend([like, like, like, like])
        where = " AND ".join(clauses)
        with self.tx() as c:
            total = int(c.execute(f"SELECT COUNT(*) AS n FROM device_activity_logs WHERE {where}", params).fetchone()["n"])
            page_where, page_params = where, list(params)
            if before is not None:
                page_where += " AND (created_at < ? OR (created_at = ? AND id < ?))"
                page_params.extend([before["created_at"], before["created_at"], before["id"]])
                offset = 0
            rows = c.execute(f"SELECT * FROM device_activity_logs WHERE {page_where}"
                             " ORDER BY created_at DESC, id DESC LIMIT ? OFFSET ?",
                             [*page_params, limit, offset]).fetchall()
        return [dict(r) for r in rows], total

    def has_recent_activity(self, account_id: str, login_event_id: str, event_type: str, description: str,
                            since: float) -> bool:
        with self.tx() as c:
            row = c.execute("SELECT id FROM device_activity_logs WHERE account_id = ? AND login_event_id = ?"
                            " AND event_type = ? AND description = ? AND created_at >= ? LIMIT 1",
                            (account_id, login_event_id, event_type, description, since)).fetchone()
        return row is not None

    # ---- remote file requests -------------------------------------------------

    def create_file_request(self, row: dict) -> None:
        cols = ("id", "account_id", "target_device_id", "requester_device_id", "requester_login_event_id", "op",
                "payload_json", "status", "result_json", "error", "created_at", "updated_at", "completed_at")
        with self.tx() as c:
            c.execute(f"INSERT INTO remote_file_requests ({', '.join(cols)}) VALUES ({', '.join('?' * len(cols))})",
                      [row.get(k) for k in cols])

    def file_request(self, account_id: str, request_id: str) -> dict | None:
        with self.tx() as c:
            row = c.execute("SELECT * FROM remote_file_requests WHERE id = ? AND account_id = ?",
                            (request_id, account_id)).fetchone()
        return dict(row) if row else None

    def file_requests_for_target(self, account_id: str, device_id: str, *, created_after: float,
                                 stale_before: float, limit: int) -> list[dict]:
        """Requests a computer has not claimed yet, or claimed but has not answered for a while."""
        with self.tx() as c:
            rows = c.execute(
                "SELECT * FROM remote_file_requests WHERE account_id = ? AND target_device_id = ? AND created_at >= ?"
                " AND completed_at IS NULL AND (status = 'pending' OR (status = 'processing' AND updated_at < ?))"
                " ORDER BY created_at ASC LIMIT ?",
                (account_id, device_id, created_after, stale_before, limit)).fetchall()
        return [dict(r) for r in rows]

    def claim_file_request(self, account_id: str, request_id: str, now: float, *, stale_before: float) -> bool:
        with self.tx() as c:
            cur = c.execute("UPDATE remote_file_requests SET status = 'processing', updated_at = ?"
                            " WHERE id = ? AND account_id = ? AND completed_at IS NULL"
                            " AND (status = 'pending' OR (status = 'processing' AND updated_at < ?))",
                            (now, request_id, account_id, stale_before))
            return cur.rowcount == 1

    def set_file_request_status(self, account_id: str, request_id: str, status: str, now: float) -> None:
        with self.tx() as c:
            c.execute("UPDATE remote_file_requests SET status = ?, updated_at = ? WHERE id = ? AND account_id = ?",
                      (status, now, request_id, account_id))

    def finish_file_request(self, account_id: str, request_id: str, status: str, result_json: str | None,
                            error: str | None, now: float) -> bool:
        """Records the answer once. False when the request was already answered (so it is not applied twice)."""
        with self.tx() as c:
            cur = c.execute("UPDATE remote_file_requests SET status = ?, result_json = ?, error = ?, updated_at = ?,"
                            " completed_at = ? WHERE id = ? AND account_id = ? AND completed_at IS NULL",
                            (status, result_json, error, now, now, request_id, account_id))
            return cur.rowcount == 1

    def purge_logs(self, cutoffs: dict[str, float]) -> dict[str, int]:
        """Deletes rows older than each cutoff (epoch seconds, keyed by table name). Returns the counts that were removed."""
        removed: dict[str, int] = {}
        with self.tx() as c:
            for name, (statements, count_last) in _PURGE.items():
                if name not in cutoffs:
                    continue
                count = 0
                for index, sql in enumerate(statements):
                    cur = c.execute(sql, (cutoffs[name],))
                    if index == count_last:
                        count = cur.rowcount or 0
                removed[name] = count
        return {k: v for k, v in removed.items() if v}
