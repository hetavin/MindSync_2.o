"""Database schema and connections.

SQLite (a file under the data folder) is the default. When DATABASE_URL is set,
PostgreSQL is used instead. The store writes SQL with `?` placeholders; the
PostgreSQL path rewrites them to `%s`. All tables that hold user data carry account_id.
"""

from __future__ import annotations

import re
import sqlite3
from contextlib import contextmanager
from pathlib import Path
from typing import Any, Iterator

SCHEMA = """
CREATE TABLE IF NOT EXISTS accounts (
    id              TEXT PRIMARY KEY,
    email           TEXT NOT NULL UNIQUE,
    password_hash   TEXT NOT NULL,
    totp_secret     TEXT NOT NULL,
    last_totp_step  INTEGER NOT NULL DEFAULT -1,
    recovery_hashes TEXT NOT NULL DEFAULT '[]',
    allowed_domains TEXT NOT NULL DEFAULT '[]',
    created_at      REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS sessions (
    token_hash  TEXT PRIMARY KEY,
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_id   TEXT,
    created_at  REAL NOT NULL,
    expires_at  REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS login_failures (
    key TEXT NOT NULL,
    ts  REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_login_failures ON login_failures (key, ts);

CREATE TABLE IF NOT EXISTS usage_counters (
    account_id TEXT NOT NULL,
    name       TEXT NOT NULL,
    day        TEXT NOT NULL,
    used       INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (account_id, name, day)
);

CREATE TABLE IF NOT EXISTS runs (
    id          TEXT PRIMARY KEY,
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    goal        TEXT NOT NULL DEFAULT '',
    plan_json   TEXT NOT NULL,
    plan_hash   TEXT NOT NULL,
    status      TEXT NOT NULL,
    error       TEXT,
    created_at  REAL NOT NULL,
    updated_at  REAL NOT NULL,
    deadline_ts REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_runs_account ON runs (account_id, created_at);

CREATE TABLE IF NOT EXISTS steps (
    run_id      TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
    step_id     TEXT NOT NULL,
    seq         INTEGER NOT NULL DEFAULT 0,
    tool        TEXT NOT NULL,
    effect      TEXT NOT NULL,
    status      TEXT NOT NULL,
    attempts    INTEGER NOT NULL DEFAULT 0,
    output_json TEXT,
    error       TEXT,
    reason      TEXT,
    started_at  REAL,
    finished_at REAL,
    PRIMARY KEY (run_id, step_id)
);

CREATE TABLE IF NOT EXISTS events (
    id         INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id TEXT NOT NULL,
    run_id     TEXT NOT NULL,
    ts         REAL NOT NULL,
    type       TEXT NOT NULL,
    data_json  TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_events_run ON events (run_id, id);

CREATE TABLE IF NOT EXISTS approvals (
    id                 TEXT PRIMARY KEY,
    account_id         TEXT NOT NULL,
    run_id             TEXT NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
    step_id            TEXT NOT NULL,
    tool               TEXT NOT NULL,
    resolved_args_json TEXT NOT NULL,
    args_hash          TEXT NOT NULL,
    status             TEXT NOT NULL,
    requested_at       REAL NOT NULL,
    expires_at         REAL NOT NULL,
    used_at            REAL,
    decided_at         REAL,
    decided_by         TEXT,
    reason             TEXT
);
CREATE INDEX IF NOT EXISTS ix_approvals_run ON approvals (run_id, step_id);

CREATE TABLE IF NOT EXISTS overlay (
    id          TEXT PRIMARY KEY,
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    phrase      TEXT NOT NULL,
    phrase_norm TEXT NOT NULL,
    plan_json   TEXT NOT NULL,
    created_at  REAL NOT NULL,
    UNIQUE (account_id, phrase_norm)
);

CREATE TABLE IF NOT EXISTS devices (
    id          TEXT PRIMARY KEY,
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    name        TEXT NOT NULL,
    platform    TEXT NOT NULL,
    roles       TEXT NOT NULL,
    public_key  TEXT,
    status      TEXT NOT NULL,
    approved_by TEXT,
    created_at  REAL NOT NULL
);

-- One row for each account whose email is not verified yet (older accounts). Sign-up verifies before it creates the account.
CREATE TABLE IF NOT EXISTS email_verifications (
    account_id  TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    created_at  REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS email_codes (
    account_id  TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    code_hash   TEXT NOT NULL,
    expires_at  REAL NOT NULL,
    attempts    INTEGER NOT NULL DEFAULT 0,
    sent_at     REAL NOT NULL
);

-- A sign-up waits here until its email code is entered. No account exists until then,
-- so nobody can claim an address that they do not control.
CREATE TABLE IF NOT EXISTS pending_signups (
    email         TEXT PRIMARY KEY,
    password_hash TEXT NOT NULL,
    code_hash     TEXT NOT NULL,
    expires_at    REAL NOT NULL,
    attempts      INTEGER NOT NULL DEFAULT 0,
    sent_at       REAL NOT NULL
);

-- Google sign-in: one Google subject per MindSync account, and one account per Google subject.
CREATE TABLE IF NOT EXISTS google_identities (
    google_sub  TEXT PRIMARY KEY,
    account_id  TEXT NOT NULL UNIQUE REFERENCES accounts(id) ON DELETE CASCADE,
    created_at  REAL NOT NULL
);

-- A Google sign-in started by a client, until the client collects its session. Only hashes of the client's id are stored.
CREATE TABLE IF NOT EXISTS google_logins (
    id            TEXT PRIMARY KEY,
    login_id_hash TEXT NOT NULL UNIQUE,
    state         TEXT NOT NULL UNIQUE,
    code_verifier TEXT NOT NULL,
    account_id    TEXT,
    error         TEXT,
    created_at    REAL NOT NULL,
    completed_at  REAL,
    consumed_at   REAL
);

-- A Google Workspace connection started by an account, until the client collects the result.
CREATE TABLE IF NOT EXISTS google_connects (
    id              TEXT PRIMARY KEY,
    account_id      TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    connect_id_hash TEXT NOT NULL UNIQUE,
    state           TEXT NOT NULL UNIQUE,
    code_verifier   TEXT NOT NULL,
    error           TEXT,
    created_at      REAL NOT NULL,
    completed_at    REAL,
    consumed_at     REAL
);

-- The tokens of an account's Google Workspace connection. Both tokens are encrypted before they are stored.
CREATE TABLE IF NOT EXISTS google_integrations (
    account_id        TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    google_email      TEXT,
    scopes            TEXT NOT NULL DEFAULT '',
    access_token_enc  TEXT,
    refresh_token_enc TEXT,
    token_expires_at  REAL,
    connected_at      REAL NOT NULL,
    updated_at        REAL NOT NULL
);

-- Security notifications: sign-ins, password changes, settings changes and removed sessions, shared with the
-- account's other active devices. The source device is kept as a name snapshot, so the history stays readable.
CREATE TABLE IF NOT EXISTS security_notifications (
    id                        TEXT PRIMARY KEY,
    account_id                TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    event_type                TEXT NOT NULL,
    severity                  TEXT NOT NULL,
    title                     TEXT NOT NULL,
    message                   TEXT NOT NULL,
    source_device_id          TEXT,
    device_name               TEXT,
    device_type               TEXT,
    platform                  TEXT,
    ip                        TEXT,
    location                  TEXT,
    details_json              TEXT NOT NULL DEFAULT '{}',
    created_at                REAL NOT NULL,
    read_at                   REAL,
    acknowledged_at           REAL,
    acknowledged_by_device_id TEXT
);
CREATE INDEX IF NOT EXISTS ix_secnotif_account ON security_notifications (account_id, created_at);

-- One row per notification and recipient device. It stays pending until the device collects or reads it.
CREATE TABLE IF NOT EXISTS security_deliveries (
    notification_id TEXT NOT NULL REFERENCES security_notifications(id) ON DELETE CASCADE,
    account_id      TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_id       TEXT NOT NULL REFERENCES devices(id) ON DELETE CASCADE,
    status          TEXT NOT NULL,
    created_at      REAL NOT NULL,
    delivered_at    REAL,
    PRIMARY KEY (notification_id, device_id)
);
CREATE INDEX IF NOT EXISTS ix_secdeliv_device ON security_deliveries (account_id, device_id, status);

-- Which alerts an account receives. Both default to on, as before.
CREATE TABLE IF NOT EXISTS security_settings (
    account_id      TEXT PRIMARY KEY REFERENCES accounts(id) ON DELETE CASCADE,
    login_alerts    INTEGER NOT NULL DEFAULT 1,
    security_alerts INTEGER NOT NULL DEFAULT 1,
    updated_at      REAL NOT NULL
);

-- Android push tokens (FCM). A token belongs to one device, and is removed with the device or on sign-out.
CREATE TABLE IF NOT EXISTS push_tokens (
    token       TEXT PRIMARY KEY,
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_id   TEXT REFERENCES devices(id) ON DELETE CASCADE,
    platform    TEXT NOT NULL,
    provider    TEXT NOT NULL DEFAULT 'fcm',
    created_at  REAL NOT NULL,
    updated_at  REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_push_tokens_account ON push_tokens (account_id, device_id);

-- Personal memory: what was opened on which device and whether it worked. Read only for counts and decay.
CREATE TABLE IF NOT EXISTS usage_events (
    id          INTEGER PRIMARY KEY AUTOINCREMENT,
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_ref  TEXT,
    platform    TEXT,
    kind        TEXT NOT NULL,
    target      TEXT NOT NULL,
    category    TEXT,
    ok          INTEGER NOT NULL,
    created_at  REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_usage_account ON usage_events (account_id, created_at);

-- Preferences the user set themselves. Learned values are not stored here.
CREATE TABLE IF NOT EXISTS preferences (
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    key         TEXT NOT NULL,
    value       TEXT NOT NULL,
    updated_at  REAL NOT NULL,
    PRIMARY KEY (account_id, key)
);

-- A finished multi-step task, with how each step went. A run where every step worked becomes a routine.
CREATE TABLE IF NOT EXISTS task_runs (
    id          TEXT PRIMARY KEY,
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_ref  TEXT,
    device_name TEXT,
    goal        TEXT NOT NULL,
    steps_json  TEXT NOT NULL,
    ok          INTEGER NOT NULL,
    created_at  REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_task_runs_account ON task_runs (account_id, created_at);

-- The installed app names a computer reported, one row per computer.
CREATE TABLE IF NOT EXISTS device_apps (
    account_id  TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    device_ref  TEXT NOT NULL,
    device_name TEXT,
    platform    TEXT,
    apps_json   TEXT NOT NULL,
    updated_at  REAL NOT NULL,
    PRIMARY KEY (account_id, device_ref)
);

-- One row per sign-in. The session that the sign-in created points here (sessions.login_event_id).
CREATE TABLE IF NOT EXISTS login_events (
    id            TEXT PRIMARY KEY,
    account_id    TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    method        TEXT NOT NULL,
    platform      TEXT NOT NULL DEFAULT 'unknown',
    device_name   TEXT,
    model         TEXT,
    os_name       TEXT,
    os_version    TEXT,
    app_version   TEXT,
    ip            TEXT,
    user_agent    TEXT,
    is_online     INTEGER NOT NULL DEFAULT 1,
    last_seen_at  REAL NOT NULL,
    offline_at    REAL,
    ended_at      REAL,
    created_at    REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_login_events_account ON login_events (account_id, created_at);

-- What happened on each device: sign-ins, sign-outs, presence changes and security acknowledgements.
CREATE TABLE IF NOT EXISTS device_activity_logs (
    id              TEXT PRIMARY KEY,
    account_id      TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    login_event_id  TEXT REFERENCES login_events(id) ON DELETE SET NULL,
    event_type      TEXT NOT NULL,
    description     TEXT NOT NULL,
    device_name     TEXT,
    device_type     TEXT NOT NULL DEFAULT 'unknown',
    platform        TEXT NOT NULL DEFAULT 'unknown',
    os_name         TEXT,
    os_version      TEXT,
    ip              TEXT,
    created_at      REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS ix_activity_account_time ON device_activity_logs (account_id, created_at);
CREATE INDEX IF NOT EXISTS ix_activity_login_event ON device_activity_logs (login_event_id);

-- A file operation a phone (or another computer) asked a computer for, until its answer comes back.
CREATE TABLE IF NOT EXISTS remote_file_requests (
    id                      TEXT PRIMARY KEY,
    account_id              TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    target_device_id        TEXT NOT NULL,
    requester_device_id     TEXT,
    requester_login_event_id TEXT,
    op                      TEXT NOT NULL,
    payload_json            TEXT NOT NULL,
    status                  TEXT NOT NULL,
    result_json             TEXT,
    error                   TEXT,
    created_at              REAL NOT NULL,
    updated_at              REAL NOT NULL,
    completed_at            REAL
);
CREATE INDEX IF NOT EXISTS ix_file_requests_target ON remote_file_requests (account_id, target_device_id, status, created_at);
"""

# Columns and indexes added after the first release. A new database gets them from SCHEMA above; these bring
# an existing database up to date. They run at every start, so they must be safe to repeat.
ADDED_COLUMNS = (("sessions", "device_id", "TEXT"), ("sessions", "login_event_id", "TEXT"))
ADDED_INDEXES = (
    "CREATE INDEX IF NOT EXISTS ix_sessions_device ON sessions (device_id)",
    "CREATE INDEX IF NOT EXISTS ix_sessions_login_event ON sessions (login_event_id)",
)

_SCHEMA_NAME = re.compile(r"^[a-z_][a-z0-9_]{0,62}$")


def _postgres_statements(script: str) -> list[str]:
    """Translate the SQLite schema to PostgreSQL and split it into statements."""
    script = script.replace("INTEGER PRIMARY KEY AUTOINCREMENT", "BIGSERIAL PRIMARY KEY")
    script = re.sub(r"\bREAL\b", "DOUBLE PRECISION", script)
    return [s.strip() for s in script.split(";") if s.strip()]


def _sqlite_connect(path: Path) -> sqlite3.Connection:
    conn = sqlite3.connect(str(path), timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    return conn


class _PostgresTx:
    """Gives PostgreSQL connections the same execute() call the SQLite code uses."""

    def __init__(self, conn: Any) -> None:
        self._conn = conn

    def execute(self, sql: str, params: tuple | list = ()) -> Any:
        return self._conn.execute(sql.replace("?", "%s"), params)


class Database:
    """Opens connections. SQLite file by default; PostgreSQL when a URL is given.

    `schema` is for tests only: each test gets its own PostgreSQL schema so
    tests do not see each other's rows. It is set per transaction with
    SET LOCAL, which also works through connection poolers.
    """

    def __init__(self, path: Path, database_url: str | None = None, schema: str | None = None) -> None:
        self.path = Path(path)
        self.schema = schema
        self._pool = None
        if schema and not _SCHEMA_NAME.match(schema):
            raise ValueError(f"invalid schema name: {schema!r}")
        if database_url:
            self._pool = self._open_pool(database_url)

    @property
    def is_postgres(self) -> bool:
        return self._pool is not None

    def _open_pool(self, database_url: str) -> Any:
        import psycopg
        from psycopg import sql
        from psycopg.rows import dict_row
        from psycopg_pool import ConnectionPool

        if self.schema:
            with psycopg.connect(database_url, autocommit=True, connect_timeout=30) as conn:
                conn.execute(sql.SQL("CREATE SCHEMA IF NOT EXISTS {}").format(sql.Identifier(self.schema)))

        def configure(conn: Any) -> None:
            conn.row_factory = dict_row
            conn.prepare_threshold = None  # no server-side prepared statements (safe with poolers)
            conn.commit()

        return ConnectionPool(database_url, min_size=1, max_size=5, timeout=30, configure=configure, open=True)

    def _use_schema(self, conn: Any) -> None:
        if self.schema:
            from psycopg import sql
            conn.execute(sql.SQL("SET LOCAL search_path TO {}").format(sql.Identifier(self.schema)))

    def init(self) -> None:
        if self.is_postgres:
            with self._pool.connection() as conn:
                self._use_schema(conn)
                for statement in _postgres_statements(SCHEMA):
                    conn.execute(statement)
                for table, column, kind in ADDED_COLUMNS:
                    conn.execute(f"ALTER TABLE {table} ADD COLUMN IF NOT EXISTS {column} {kind}")
                for statement in ADDED_INDEXES:
                    conn.execute(statement)
            return
        conn = _sqlite_connect(self.path)
        try:
            conn.executescript(SCHEMA)
            for table, column, kind in ADDED_COLUMNS:
                present = {row["name"] for row in conn.execute(f"PRAGMA table_info({table})")}
                if column not in present:
                    conn.execute(f"ALTER TABLE {table} ADD COLUMN {column} {kind}")
            for statement in ADDED_INDEXES:
                conn.execute(statement)
            conn.commit()
        finally:
            conn.close()

    @contextmanager
    def tx(self) -> Iterator[Any]:
        if self.is_postgres:
            with self._pool.connection() as conn:
                self._use_schema(conn)
                yield _PostgresTx(conn)
            return
        conn = _sqlite_connect(self.path)
        try:
            yield conn
            conn.commit()
        except BaseException:
            conn.rollback()
            raise
        finally:
            conn.close()

    def close(self) -> None:
        if self._pool is not None:
            self._pool.close()
