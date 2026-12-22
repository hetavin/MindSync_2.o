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


def _event(row: Any) -> dict:
    data = dict(row)
    data["data"] = json.loads(data.pop("data_json"))
    return data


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

    def create_session(self, token_hash: str, account_id: str, expires_at: float, now: float) -> None:
        with self.tx() as c:
            c.execute("DELETE FROM sessions WHERE expires_at < ?", (now,))
            c.execute("INSERT INTO sessions (token_hash, account_id, created_at, expires_at) VALUES (?, ?, ?, ?)",
                      (token_hash, account_id, now, expires_at))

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
