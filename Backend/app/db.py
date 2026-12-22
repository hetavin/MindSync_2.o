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
"""

# Columns and indexes added after the first release. A new database gets them from SCHEMA above; these bring
# an existing database up to date. They run at every start, so they must be safe to repeat.
ADDED_COLUMNS = (("sessions", "device_id", "TEXT"),)
ADDED_INDEXES = ("CREATE INDEX IF NOT EXISTS ix_sessions_device ON sessions (device_id)",)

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
