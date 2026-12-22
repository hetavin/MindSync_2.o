"""Cleanup deletes old logs and keeps accounts, devices, sign-in history and chat-free data that is still in use."""

import contextlib
import io
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

from app import cleanup, presence
from app.store import Store
from scripts import cleanup as cleanup_script
from tests.helpers import make_settings
from tests.test_api import ApiTestCase

DAY = 86400.0


class CleanupTests(ApiTestCase):
    def test_removes_only_the_expired_logs(self):
        owner = self.account("c@example.com")
        store = Store(self.settings.db_path, database_url=self.settings.database_url, schema=self.settings.database_schema)
        now = time.time()
        old = now - 400 * DAY
        account_id = owner["id"]
        presence.begin_sign_in(store, account_id, method="Email & password", ip=None, user_agent=None, now=old)
        store.add_login_failure("some-key", old)
        store.add_usage({"account_id": account_id, "kind": "app", "target": "chrome", "ok": True, "created_at": old})
        store.add_usage({"account_id": account_id, "kind": "app", "target": "edge", "ok": True, "created_at": now})
        store.add_task_run({"id": "old-run", "account_id": account_id, "goal": "old", "steps_json": "[]", "ok": True,
                            "created_at": old})
        store.add_task_run({"id": "new-run", "account_id": account_id, "goal": "new", "steps_json": "[]", "ok": True,
                            "created_at": now})
        store.create_session("expired-hash", account_id, old + 1, old)
        store.put_email_code(account_id, "old-code", old + 1, old)
        logins_before = len(store.login_events_recent(account_id, 50))

        removed = cleanup.run_cleanup(store, now)

        self.assertEqual(removed["device_activity_logs"], 1)
        self.assertEqual(removed["login_failures"], 1)
        self.assertEqual(removed["usage_events"], 1)
        self.assertEqual(removed["task_runs"], 1)
        self.assertEqual(removed["sessions"], 1)
        self.assertEqual(removed["email_codes"], 1)
        self.assertEqual(len(store.login_events_recent(account_id, 50)), logins_before)  # sign-in history stays
        self.assertEqual(store.account(account_id)["email"], "c@example.com")
        self.assertEqual(self.client.get("/v1/me", headers=owner["headers"]).status_code, 200)
        self.assertEqual(cleanup.run_cleanup(store, now), {})  # nothing left to do

    def test_recent_logs_are_not_touched(self):
        owner = self.account("d@example.com")
        store = Store(self.settings.db_path, database_url=self.settings.database_url, schema=self.settings.database_schema)
        self.assertEqual(cleanup.run_cleanup(store), {})
        rows, total = store.activity_logs(owner["id"], limit=10)
        self.assertEqual(total, 1)
        self.assertEqual(rows[0]["event_type"], "login")


class CleanupScriptTests(unittest.TestCase):
    def test_the_script_cleans_the_configured_database(self):
        with tempfile.TemporaryDirectory() as tmp:
            settings = make_settings(Path(tmp))
            out = io.StringIO()
            with mock.patch.object(cleanup_script, "load_settings", return_value=settings), \
                    contextlib.redirect_stdout(out):
                self.assertEqual(cleanup_script.main(), 0)
        self.assertEqual(out.getvalue().strip(), "Removed: nothing")


if __name__ == "__main__":
    unittest.main()
