"""SQLite schema and connection setup. All tables that hold user data carry account_id."""

from __future__ import annotations

import sqlite3
from pathlib import Path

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
"""


def connect(path: Path) -> sqlite3.Connection:
    conn = sqlite3.connect(str(path), timeout=10)
    conn.row_factory = sqlite3.Row
    conn.execute("PRAGMA foreign_keys = ON")
    conn.execute("PRAGMA journal_mode = WAL")
    return conn


def init_db(path: Path) -> None:
    conn = connect(path)
    try:
        conn.executescript(SCHEMA)
        conn.commit()
    finally:
        conn.close()
