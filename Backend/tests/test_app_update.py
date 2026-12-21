"""The public app-update endpoint: which build is newest per platform, and where to download it."""

import tempfile
import unittest
from pathlib import Path

from fastapi.testclient import TestClient

from app.main import create_app
from tests.helpers import make_settings


class AppUpdateTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        settings = make_settings(
            Path(self.tmp.name),
            app_latest={"windows": "1.0.2"},
            app_download={"windows": "https://downloads.example.com/mindsync-setup-1.0.2.exe"},
        )
        self.client = TestClient(create_app(settings))

    def tearDown(self):
        self.client.close()
        self.tmp.cleanup()

    def test_returns_the_latest_version_and_download_for_a_configured_platform(self):
        res = self.client.get("/v1/app/update", params={"platform": "windows"})
        self.assertEqual(res.status_code, 200)
        self.assertEqual(res.json(), {
            "platform": "windows",
            "latest": "1.0.2",
            "download_url": "https://downloads.example.com/mindsync-setup-1.0.2.exe",
        })

    def test_platform_is_case_insensitive(self):
        res = self.client.get("/v1/app/update", params={"platform": "Windows"})
        self.assertEqual(res.json()["latest"], "1.0.2")

    def test_unconfigured_platform_has_no_update(self):
        res = self.client.get("/v1/app/update", params={"platform": "android"})
        self.assertEqual(res.status_code, 200)
        self.assertIsNone(res.json()["latest"])
        self.assertIsNone(res.json()["download_url"])

    def test_needs_no_sign_in(self):
        res = self.client.get("/v1/app/update", params={"platform": "windows"})
        self.assertNotEqual(res.status_code, 401)

    def test_platform_is_required(self):
        self.assertEqual(self.client.get("/v1/app/update").status_code, 422)


if __name__ == "__main__":
    unittest.main()
