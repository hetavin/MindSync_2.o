"""Push delivery: FCM sends (skipped without settings, high-priority data messages, dead tokens reported) and
task-finished notifications to the account's other Android phones, with the hourly limit."""

import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import httpx

from app import fcm, google_auth
from app.store import Store
from tests.helpers import make_settings
from tests.test_api import ApiTestCase

FCM_OVERRIDES = {"fcm_project_id": "mindsync-test",
                 "fcm_service_account_json": json.dumps({"project_id": "mindsync-test", "client_email": "x@y.z"})}


class FakeCredentials:
    token = "fake-access-token"
    valid = True


class FcmSendTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        self.plain = make_settings(Path(self.tmp.name))
        self.configured = make_settings(Path(self.tmp.name), **FCM_OVERRIDES)
        self.requests: list[httpx.Request] = []
        self.reply = httpx.Response(200, json={"name": "projects/mindsync-test/messages/1"})

        def handler(request):
            self.requests.append(request)
            return self.reply

        patcher = mock.patch.object(google_auth, "_TRANSPORT", httpx.MockTransport(handler))
        patcher.start()
        self.addCleanup(patcher.stop)

    def test_without_fcm_settings_nothing_is_sent_and_nothing_fails(self):
        self.assertFalse(fcm.is_configured(self.plain))
        self.assertEqual(fcm.send_data_push(self.plain, "token-abc", {"kind": "task"}), "skipped")
        self.assertEqual(self.requests, [])

    def test_a_service_account_file_counts_as_configured(self):
        path = Path(self.tmp.name) / "service.json"
        path.write_text(json.dumps({"project_id": "mindsync-test"}), encoding="utf-8")
        settings = make_settings(Path(self.tmp.name), fcm_project_id="mindsync-test", fcm_service_account_file=str(path))
        self.assertTrue(fcm.is_configured(settings))

    def test_an_invalid_service_account_json_is_not_configured(self):
        settings = make_settings(Path(self.tmp.name), fcm_project_id="p", fcm_service_account_json="{not json")
        self.assertFalse(fcm.is_configured(settings))

    def test_a_data_message_goes_to_fcm_with_string_values_and_high_priority(self):
        with mock.patch.object(fcm, "_credentials", return_value=(FakeCredentials(), "mindsync-test")):
            result = fcm.send_data_push(self.configured, "token-abc", {"kind": "task", "count": 3, "empty": None})
        self.assertEqual(result, "sent")
        request = self.requests[0]
        self.assertEqual(str(request.url), "https://fcm.googleapis.com/v1/projects/mindsync-test/messages:send")
        self.assertEqual(request.headers["authorization"], "Bearer fake-access-token")
        message = json.loads(request.content)["message"]
        self.assertEqual(message["token"], "token-abc")
        self.assertEqual(message["data"], {"kind": "task", "count": "3", "empty": ""})
        self.assertEqual(message["android"]["priority"], "HIGH")

    def test_a_token_fcm_no_longer_knows_is_reported_as_unregistered(self):
        self.reply = httpx.Response(404, json={"error": {"status": "NOT_FOUND", "details": [{"errorCode": "UNREGISTERED"}]}})
        with mock.patch.object(fcm, "_credentials", return_value=(FakeCredentials(), "mindsync-test")):
            self.assertEqual(fcm.send_data_push(self.configured, "old-token", {"kind": "task"}), "unregistered")

    def test_a_server_error_is_failed_not_raised(self):
        self.reply = httpx.Response(500, text="boom")
        with mock.patch.object(fcm, "_credentials", return_value=(FakeCredentials(), "mindsync-test")):
            self.assertEqual(fcm.send_data_push(self.configured, "token-abc", {"kind": "task"}), "failed")

    def test_a_credentials_error_is_failed_not_raised(self):
        with mock.patch.object(fcm, "_credentials", side_effect=ValueError("bad key")):
            self.assertEqual(fcm.send_data_push(self.configured, "token-abc", {"kind": "task"}), "failed")


class TaskNotifyTests(ApiTestCase):
    overrides = FCM_OVERRIDES

    def setUp(self):
        super().setUp()
        self.owner = self.account("dana@example.com")
        self.laptop = self.register(self.owner["headers"], "Laptop", "windows", ["controller", "target"])
        self.phone = self.add_phone("Phone", "android", "phone-push-token-0001")
        self.tablet = self.add_phone("Tablet", "android", "tablet-push-token-0002")

    def register(self, headers, name, platform, roles):
        res = self.client.post("/v1/devices", headers=headers, json={"name": name, "platform": platform, "roles": roles})
        self.assertEqual(res.status_code, 201, res.text)
        return res.json()

    def add_phone(self, name, platform, token):
        headers = self.sign_in("dana@example.com")
        device = self.register(headers, name, platform, ["controller"])
        res = self.client.post(f"/v1/devices/{device['device_id']}/approve", headers=self.owner["headers"],
                               json={"approver_device_id": self.laptop["device_id"]})
        self.assertEqual(res.status_code, 200, res.text)
        res = self.client.post("/v1/push-tokens", headers=headers, json={"token": token, "platform": "android"})
        self.assertEqual(res.status_code, 200, res.text)
        return {"headers": headers, "device_id": device["device_id"], "token": token}

    def task(self, headers, title="Download finished", message="report.pdf is ready"):
        return self.client.post("/v1/notify/task", headers=headers, json={"title": title, "message": message})

    def test_a_finished_task_pushes_to_the_other_android_phones_only(self):
        sent = []

        def fake_send(settings, token, data, high_priority=True):
            sent.append((token, data))
            return "sent"

        with mock.patch.object(fcm, "send_data_push", side_effect=fake_send):
            res = self.task(self.laptop_headers())
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json(), {"queued": 2})
        self.assertEqual(sorted(t for t, _ in sent), ["phone-push-token-0001", "tablet-push-token-0002"])
        self.assertEqual(sent[0][1]["kind"], "task")
        self.assertEqual(sent[0][1]["title"], "Download finished")

    def test_the_device_that_did_the_task_is_never_pushed(self):
        sent = []
        with mock.patch.object(fcm, "send_data_push", side_effect=lambda s, t, d, high_priority=True: sent.append(t) or "sent"):
            self.task(self.laptop_headers())
        self.assertNotIn("laptop", " ".join(sent))
        self.assertEqual(len(sent), 2)

    def test_a_dead_push_token_is_forgotten(self):
        def fake_send(settings, token, data, high_priority=True):
            return "unregistered" if token == "tablet-push-token-0002" else "sent"

        with mock.patch.object(fcm, "send_data_push", side_effect=fake_send):
            self.task(self.laptop_headers())
        remaining = [t["token"] for t in self.store().push_tokens(self.owner["id"])]
        self.assertEqual(remaining, ["phone-push-token-0001"])

    def test_the_hourly_limit_is_enforced(self):
        with mock.patch("app.main.TASK_NOTIFY_LIMIT_PER_HOUR", 2), \
                mock.patch.object(fcm, "send_data_push", return_value="sent"):
            self.assertEqual(self.task(self.laptop_headers()).status_code, 200)
            self.assertEqual(self.task(self.laptop_headers()).status_code, 200)
            self.assertEqual(self.task(self.laptop_headers()).status_code, 429)

    def laptop_headers(self):
        return self.owner["headers"]

    def store(self):
        return Store(self.settings.db_path, database_url=self.settings.database_url, schema=self.settings.database_schema)


class TaskNotifyWithoutFcmTests(ApiTestCase):
    def test_without_fcm_settings_the_task_is_not_queued_but_is_still_allowed(self):
        owner = self.account("dana@example.com")
        laptop = self.client.post("/v1/devices", headers=owner["headers"], json={
            "name": "Laptop", "platform": "windows", "roles": ["controller", "target"]}).json()
        self.assertEqual(laptop["status"], "active")
        res = self.client.post("/v1/notify/task", headers=owner["headers"], json={"title": "Done", "message": "Finished"})
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json(), {"queued": 0})


if __name__ == "__main__":
    unittest.main()
