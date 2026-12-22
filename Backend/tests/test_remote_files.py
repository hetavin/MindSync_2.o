"""Remote files: a phone asks a computer for a file operation, the computer answers, and the activity log records it."""

import time
import unittest

from app.store import Store
from tests.test_api import ApiTestCase


class FakeComputer:
    """Stands in for a computer's open connection. Records the frames sent to it, or fails like a closed socket."""

    def __init__(self, fail: bool = False) -> None:
        self.sent: list[dict] = []
        self.fail = fail

    async def send_json(self, message: dict) -> None:
        if self.fail:
            raise RuntimeError("connection closed")
        self.sent.append(message)


class RemoteFileTests(ApiTestCase):
    def setUp(self):
        super().setUp()
        self.owner = self.account("owner@example.com")
        self.pc = self.register(self.owner["headers"], "Work PC", "windows", ["controller", "target"])
        self.phone_headers = self.sign_in("owner@example.com")
        self.phone = self.register(self.phone_headers, "Phone", "android", ["controller"])
        self.store = Store(self.settings.db_path, database_url=self.settings.database_url,
                           schema=self.settings.database_schema)

    def register(self, headers, name, platform, roles):
        res = self.client.post("/v1/devices", headers=headers,
                               json={"name": name, "platform": platform, "roles": roles})
        self.assertEqual(res.status_code, 201, res.text)
        return res.json()

    def relay(self):
        return self.client.app.state.relay

    def connect_computer(self, computer: FakeComputer | None = None) -> FakeComputer:
        computer = computer or FakeComputer()
        self.relay().attach(self.pc["device_id"], self.owner["id"], computer)
        return computer

    def ask(self, op, payload=None, headers=None, device_id=None):
        return self.client.post(f"/v1/devices/{device_id or self.pc['device_id']}/file-requests",
                                headers=headers or self.phone_headers, json={"op": op, "payload": payload or {}})

    def answer(self, request_id, ok=True, result=None, error=None):
        return self.client.post(f"/v1/file-requests/{request_id}/respond", headers=self.owner["headers"],
                                json={"ok": ok, "result": result, "error": error})

    def status(self, request_id, headers=None):
        res = self.client.get(f"/v1/file-requests/{request_id}", headers=headers or self.phone_headers)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def activity(self, **params):
        res = self.client.get("/v1/devices/activity", headers=self.owner["headers"], params=params)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()["events"]

    def queue_row(self, **fields):
        now = time.time()
        row = {"id": fields.pop("id", "req-1"), "account_id": self.owner["id"], "target_device_id": self.pc["device_id"],
               "requester_device_id": self.phone["device_id"], "requester_login_event_id": None, "op": "list",
               "payload_json": '{"path":"C:\\\\"}', "status": "pending", "result_json": None, "error": None,
               "created_at": now, "updated_at": now, "completed_at": None}
        row.update(fields)
        self.store.create_file_request(row)
        return row["id"]

    # ---- asking ------------------------------------------------------------------

    def test_a_computer_that_is_offline_refuses_the_request(self):
        res = self.ask("list", {"path": "C:\\"})
        self.assertEqual(res.status_code, 409)
        self.assertIn("offline", res.json()["detail"])

    def test_a_phone_cannot_be_asked_for_files(self):
        self.connect_computer()
        res = self.ask("list", {"path": "/"}, device_id=self.phone["device_id"])
        self.assertEqual(res.status_code, 400, res.text)

    def test_a_computer_that_is_not_approved_yet_refuses(self):
        second = self.register(self.owner["headers"], "Second PC", "windows", ["controller", "target"])
        self.assertEqual(second["status"], "pending")
        self.relay().attach(second["device_id"], self.owner["id"], FakeComputer())
        res = self.ask("list", {"path": "C:\\"}, device_id=second["device_id"])
        self.assertEqual(res.status_code, 409)

    def test_unknown_operations_and_bad_payloads_are_refused(self):
        self.connect_computer()
        self.assertEqual(self.ask("computer_task", {"goal": "x"}).status_code, 422)
        self.assertEqual(self.ask("launch", {"action": "shutdown"}).status_code, 422)
        self.assertEqual(self.ask("system", {"action": "explode"}).status_code, 422)
        self.assertEqual(self.ask("launch", {"action": "open_url", "url": "file:///C:/x"}).status_code, 422)

    def test_a_request_goes_down_the_open_connection_and_is_processing(self):
        computer = self.connect_computer()
        res = self.ask("list", {"path": "C:\\"})
        self.assertEqual(res.status_code, 201, res.text)
        body = res.json()
        self.assertEqual(body["status"], "processing")
        self.assertEqual(computer.sent, [{"id": body["request_id"], "op": "list", "args": {"path": "C:\\"}}])
        self.assertEqual(self.status(body["request_id"])["status"], "processing")

    def test_a_request_that_cannot_be_delivered_waits_for_the_computer_to_claim_it(self):
        self.relay().attach(self.pc["device_id"], self.owner["id"], FakeComputer(fail=True))
        body = self.ask("list", {"path": "C:\\"}).json()
        self.assertEqual(body["status"], "pending")
        queued = self.client.get("/v1/file-requests/pending", headers=self.owner["headers"]).json()["requests"]
        self.assertEqual([(r["request_id"], r["op"]) for r in queued], [(body["request_id"], "list")])
        again = self.client.get("/v1/file-requests/pending", headers=self.owner["headers"]).json()["requests"]
        self.assertEqual(again, [])  # handed out once

    def test_only_the_computer_itself_claims_its_queue(self):
        self.queue_row()
        res = self.client.get("/v1/file-requests/pending", headers=self.phone_headers)
        self.assertEqual(res.json()["requests"], [])

    # ---- answering -----------------------------------------------------------------

    def test_the_answer_is_readable_by_the_phone(self):
        self.connect_computer()
        request_id = self.ask("list", {"path": "C:\\"}).json()["request_id"]
        res = self.answer(request_id, result={"entries": [{"name": "a.txt"}]})
        self.assertEqual(res.json(), {"status": "completed"})
        done = self.status(request_id)
        self.assertEqual((done["status"], done["op"], done["result"]), ("completed", "list", {"entries": [{"name": "a.txt"}]}))

    def test_only_the_target_computer_may_answer(self):
        self.connect_computer()
        request_id = self.ask("list", {"path": "C:\\"}).json()["request_id"]
        res = self.client.post(f"/v1/file-requests/{request_id}/respond", headers=self.phone_headers,
                               json={"ok": True, "result": {}})
        self.assertEqual(res.status_code, 403)
        self.assertEqual(self.status(request_id)["status"], "processing")

    def test_answering_twice_changes_nothing_the_second_time(self):
        self.connect_computer()
        request_id = self.ask("list", {"path": "C:\\"}).json()["request_id"]
        self.answer(request_id, result={})
        self.assertEqual(self.answer(request_id, ok=False, error="late").json(), {"status": "completed"})
        self.assertEqual(self.status(request_id)["status"], "completed")

    def test_a_computer_answers_a_queued_request_on_its_connection(self):
        now = time.time()
        request_id = self.queue_row(created_at=now, updated_at=now)
        with self.client.websocket_connect(f"/v1/relay?device_id={self.pc['device_id']}",
                                           headers=self.owner["headers"]) as ws:
            # device list, device list again, the sign-in alert the phone's login caused, then the queued request
            frames = [ws.receive_json() for _ in range(4)]
            queued = [f for f in frames if f.get("id") == request_id]
            self.assertEqual([(f["op"], f["args"]) for f in queued], [("list", {"path": "C:\\"})])
            ws.send_json({"id": request_id, "ok": True, "result": {"entries": []}})
        self.assertEqual(self.status(request_id)["status"], "completed")

    def test_a_failed_operation_is_recorded_with_its_error(self):
        self.connect_computer()
        request_id = self.ask("read", {"path": "C:\\secret.txt"}).json()["request_id"]
        self.answer(request_id, ok=False, error="Access denied")
        done = self.status(request_id)
        self.assertEqual((done["status"], done["error"]), ("failed", "Access denied"))
        [entry] = self.activity(type="file_open")
        self.assertIn("failed: Access denied", entry["description"])
        self.assertIn("Work PC", entry["description"])

    def test_an_unanswered_request_times_out(self):
        old = time.time() - 600
        request_id = self.queue_row(created_at=old, updated_at=old, status="processing")
        done = self.status(request_id)
        self.assertEqual(done["status"], "failed")
        self.assertIn("Timed out", done["error"])

    def test_a_request_is_visible_only_to_its_account(self):
        self.connect_computer()
        request_id = self.ask("list", {"path": "C:\\"}).json()["request_id"]
        other = self.account("other@example.com")
        res = self.client.get(f"/v1/file-requests/{request_id}", headers=other["headers"])
        self.assertEqual(res.status_code, 404)

    # ---- activity and memory ----------------------------------------------------

    def test_folder_opens_are_logged_once_per_window(self):
        self.connect_computer()
        for _ in range(2):
            request_id = self.ask("list", {"path": "D:\\Photos"}).json()["request_id"]
            self.answer(request_id, result={"entries": []})
        self.assertEqual(len(self.activity(type="folder_open")), 1)

    def test_a_successful_launch_teaches_memory_the_app(self):
        self.connect_computer()
        request_id = self.ask("launch", {"action": "open_app", "app": "Spotify"}).json()["request_id"]
        self.answer(request_id, result={})
        targets = [row["target"] for row in self.store.usage_since(self.owner["id"], 0)]
        self.assertIn("spotify", targets)

    def test_a_computer_can_log_what_it_did_on_its_own(self):
        res = self.client.post("/v1/file-activity", headers=self.owner["headers"],
                               json={"op": "delete", "payload": {"path": "C:\\old.txt", "content": "secret"}, "ok": True})
        self.assertEqual(res.status_code, 204, res.text)
        [entry] = self.activity(type="file_delete")
        self.assertEqual(entry["description"], "Deleted C:\\old.txt on Work PC")
        self.assertNotIn("secret", str(entry))

    def test_a_phone_cannot_log_file_operations_as_a_computer(self):
        res = self.client.post("/v1/file-activity", headers=self.phone_headers,
                               json={"op": "delete", "payload": {"path": "x"}})
        self.assertEqual(res.status_code, 403)

    def test_the_relay_path_is_described(self):
        res = self.client.get("/v1/relay/info", headers=self.owner["headers"])
        self.assertEqual(res.json()["relay_path"], "/v1/relay")

    def test_the_existing_listing_endpoint_is_unchanged(self):
        res = self.client.post(f"/v1/devices/{self.pc['device_id']}/files", headers=self.phone_headers, json={"op": "drives"})
        self.assertEqual(res.status_code, 409)  # still refused while the computer is offline


if __name__ == "__main__":
    unittest.main()
