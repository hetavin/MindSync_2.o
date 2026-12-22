"""A database made before a column existed gets that column when the server starts."""

import sqlite3
import tempfile
import unittest
from pathlib import Path

from app.store import Store


class SchemaUpgradeTests(unittest.TestCase):
    def test_a_sessions_table_from_the_first_release_gains_device_id(self):
        with tempfile.TemporaryDirectory(ignore_cleanup_errors=True) as tmp:
            path = Path(tmp) / "old.db"
            conn = sqlite3.connect(path)
            conn.execute("CREATE TABLE sessions (token_hash TEXT PRIMARY KEY, account_id TEXT NOT NULL, "
                         "created_at REAL NOT NULL, expires_at REAL NOT NULL)")
            conn.commit()
            conn.close()

            Store(path)  # the server's start-up: creates what is missing and upgrades the rest
            Store(path)  # a second start changes nothing

            conn = sqlite3.connect(path)
            columns = [row[1] for row in conn.execute("PRAGMA table_info(sessions)")]
            conn.close()
            self.assertIn("device_id", columns)


if __name__ == "__main__":
    unittest.main()
