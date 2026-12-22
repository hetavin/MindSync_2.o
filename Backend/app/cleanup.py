"""Deletes old log rows so the database does not grow without limit.

Kept forever: accounts, devices, sign-in history (login events), chat history, preferences and installed-app lists.
Only logs are removed. Run it from the Backend folder with:

    python -m scripts.cleanup

Nothing runs it on a timer here. Schedule that command (cron, a hosting cron job) if you want it daily.
"""

from __future__ import annotations

import time

from .store import Store

DAY = 86400.0

# Days each log is kept after it was written (or, for sessions, after it expired).
RETENTION_DAYS = {
    "login_failures": 7,  # rate limiting only looks back minutes
    "sessions": 7,  # expired sessions
    "device_activity_logs": 90,  # online and offline changes, sign-outs, acknowledgements
    "security_notifications": 180,  # and their deliveries
    "usage_events": 120,  # memory learning only looks back 120 days
    "task_runs": 180,
    "remote_file_requests": 30,  # phone to computer file operations
}

# Short-lived flows: codes and sign-in attempts are useless once they expire or start.
SHORT_LIVED = ("email_codes", "pending_signups", "google_logins", "google_connects")


def run_cleanup(store: Store, now: float | None = None) -> dict[str, int]:
    """Deletes the expired rows. Returns how many rows were removed per table (tables with none are left out)."""
    now = time.time() if now is None else now
    cutoffs = {name: now - days * DAY for name, days in RETENTION_DAYS.items()}
    cutoffs.update({name: now - DAY for name in SHORT_LIVED})
    return store.purge_logs(cutoffs)
