"""HTTP API end to end: accounts, sign-in, runs, approvals, isolation, teach-once, devices and budgets."""

import tempfile
import time
import unittest
from pathlib import Path

from fastapi.testclient import TestClient

from app import security
from app.config import BACKEND_DIR
from app.main import create_app
from tests.helpers import make_settings

PASSWORD = "correct horse battery staple"


class ApiTestCase(unittest.TestCase):
    overrides: dict = {}

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.settings = make_settings(Path(self.tmp.name), **self.overrides)
        self.client = TestClient(create_app(self.settings))

    def tearDown(self):
        self.client.close()
        self.tmp.cleanup()

    def sign_up(self, email):
        res = self.client.post("/v1/auth/signup", json={"email": email, "password": PASSWORD})
        self.assertEqual(res.status_code, 201, res.text)
        return res.json()

    def sign_in(self, email, secret):
        code = security.totp_at(secret, time.time())
        res = self.client.post("/v1/auth/signin", json={"email": email, "password": PASSWORD, "code": code})
        self.assertEqual(res.status_code, 200, res.text)
        return {"Authorization": f"Bearer {res.json()['token']}"}

    def account(self, email="alice@example.com"):
        data = self.sign_up(email)
        return {"id": data["account_id"], "headers": self.sign_in(email, data["totp_secret"]), "data": data}


class AuthTests(ApiTestCase):
    def test_signin_needs_password_and_code(self):
        data = self.sign_up("bob@example.com")
        code = security.totp_at(data["totp_secret"], time.time())
        bad_password = self.client.post("/v1/auth/signin",
                                        json={"email": "bob@example.com", "password": "wrong password here", "code": code})
        self.assertEqual(bad_password.status_code, 401)
        bad_code = self.client.post("/v1/auth/signin",
                                    json={"email": "bob@example.com", "password": PASSWORD, "code": "000000"})
        self.assertIn(bad_code.status_code, (401,))
        ok = self.client.post("/v1/auth/signin", json={"email": "bob@example.com", "password": PASSWORD, "code": code})
        self.assertEqual(ok.status_code, 200)

    def test_an_authenticator_code_cannot_be_replayed(self):
        data = self.sign_up("carol@example.com")
        code = security.totp_at(data["totp_secret"], time.time())
        body = {"email": "carol@example.com", "password": PASSWORD, "code": code}
        self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 200)
        self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 401)

    def test_recovery_code_works_once(self):
        data = self.sign_up("dave@example.com")
        code = data["recovery_codes"][0]
        body = {"email": "dave@example.com", "password": PASSWORD, "code": code.lower()}
        self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 200)
        self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 401)

    def test_failed_sign_ins_are_throttled(self):
        self.sign_up("erin@example.com")
        body = {"email": "erin@example.com", "password": "not the password", "code": "123456"}
        for _ in range(self.settings.signin_max_failures):
            self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 429)

    def test_protected_routes_need_a_session(self):
        self.assertEqual(self.client.get("/v1/runs").status_code, 401)
        self.assertEqual(self.client.get("/v1/runs", headers={"Authorization": "Bearer nope"}).status_code, 401)

    def test_signout_ends_the_session(self):
        acc = self.account()
        self.assertEqual(self.client.get("/v1/me", headers=acc["headers"]).status_code, 200)
        self.client.post("/v1/auth/signout", headers=acc["headers"])
        self.assertEqual(self.client.get("/v1/me", headers=acc["headers"]).status_code, 401)

    def test_signup_rejects_short_passwords_and_duplicates(self):
        self.assertEqual(self.client.post("/v1/auth/signup",
                                          json={"email": "x@example.com", "password": "short"}).status_code, 422)
        self.sign_up("dup@example.com")
        self.assertEqual(self.client.post("/v1/auth/signup",
                                          json={"email": "dup@example.com", "password": PASSWORD}).status_code, 409)


class RunTests(ApiTestCase):
    def test_write_read_then_approved_delete(self):
        acc = self.account()
        plan = {"plan_version": "1", "goal": "notes", "steps": [
            {"id": "w", "tool": "fs.write", "args": {"path": "notes/hello.txt", "content": "hi there"}},
            {"id": "r", "tool": "fs.read", "args": {"path": "notes/hello.txt"}},
            {"id": "d", "tool": "fs.delete", "args": {"path": "notes/hello.txt"}, "depends_on": ["r"]},
        ]}
        res = self.client.post("/v1/runs", json={"plan": plan}, headers=acc["headers"])
        self.assertEqual(res.status_code, 201, res.text)
        run = res.json()
        self.assertEqual(run["status"], "waiting_approval")
        steps = {s["id"]: s for s in run["steps"]}
        self.assertEqual(steps["r"]["output"]["text"], "hi there")
        self.assertEqual(steps["d"]["status"], "waiting_approval")
        self.assertEqual(run["preview"]["destructive_steps"], [{"step_id": "d", "tool": "fs.delete"}])

        pending = self.client.get("/v1/approvals", headers=acc["headers"]).json()
        self.assertEqual(len(pending), 1)
        approval = pending[0]
        self.assertEqual(approval["resolved_args"], {"path": "notes/hello.txt"})

        done = self.client.post(f"/v1/approvals/{approval['approval_id']}/decision",
                                json={"decision": "approve", "args_hash": approval["args_hash"]},
                                headers=acc["headers"]).json()
        self.assertEqual(done["status"], "succeeded")
        self.assertFalse((self.settings.workspaces_dir / acc["id"] / "notes" / "hello.txt").exists())

        events = self.client.get(f"/v1/runs/{run['run_id']}/events", headers=acc["headers"]).json()
        types = [e["type"] for e in events]
        self.assertIn("approval.requested", types)
        self.assertIn("approval.approved", types)
        self.assertIn("run.finished", types)

    def test_path_escape_is_refused(self):
        acc = self.account()
        res = self.client.post("/v1/runs", json={"plan": {"plan_version": "1", "steps": [
            {"id": "r", "tool": "fs.read", "args": {"path": "../secret.txt"}},
        ]}}, headers=acc["headers"])
        run = res.json()
        self.assertEqual(run["status"], "failed")
        self.assertIn("'..'", run["steps"][0]["error"])

    def test_http_get_needs_an_allowlisted_host(self):
        acc = self.account()
        plan = {"plan_version": "1", "steps": [{"id": "h", "tool": "http.get", "args": {"url": "http://127.0.0.1:9/"}}]}
        run = self.client.post("/v1/runs", json={"plan": plan}, headers=acc["headers"]).json()
        self.assertIn("denied by policy", run["steps"][0]["error"])

        self.client.put("/v1/me/allowed-domains", json={"domains": ["127.0.0.1"]}, headers=acc["headers"])
        run = self.client.post("/v1/runs", json={"plan": plan}, headers=acc["headers"]).json()
        self.assertEqual(run["status"], "failed")
        self.assertIn("private", run["steps"][0]["error"])

    def test_web_search_reports_when_not_configured(self):
        acc = self.account()
        run = self.client.post("/v1/runs", json={"plan": {"plan_version": "1", "steps": [
            {"id": "s", "tool": "web.search", "args": {"query": "mountains"}},
        ]}}, headers=acc["headers"]).json()
        self.assertEqual(run["status"], "failed")
        self.assertIn("not configured", run["steps"][0]["error"])

    def test_invalid_plans_return_422_with_every_error(self):
        acc = self.account()
        res = self.client.post("/v1/runs", json={"plan": {"plan_version": "1", "steps": [
            {"id": "a", "tool": "shell.exec"},
            {"id": "b", "tool": "respond", "args": {"answer": "{{steps.zz.output.v}}"}},
        ]}}, headers=acc["headers"])
        self.assertEqual(res.status_code, 422)
        errors = res.json()["detail"]["errors"]
        self.assertTrue(any("unknown tool" in e for e in errors))
        self.assertTrue(any("unknown step 'zz'" in e for e in errors))

    def test_daily_run_limit(self):
        acc = self.account()
        body = {"plan": {"plan_version": "1", "steps": [{"id": "r", "tool": "respond", "args": {"answer": "ok"}}]}}
        for _ in range(self.settings.daily_run_limit):
            self.assertEqual(self.client.post("/v1/runs", json=body, headers=acc["headers"]).status_code, 201)
        self.assertEqual(self.client.post("/v1/runs", json=body, headers=acc["headers"]).status_code, 429)

    def test_cancel_a_waiting_run(self):
        acc = self.account()
        run = self.client.post("/v1/runs", json={"plan": {"plan_version": "1", "steps": [
            {"id": "d", "tool": "fs.delete", "args": {"path": "x.txt"}},
        ]}}, headers=acc["headers"]).json()
        cancelled = self.client.post(f"/v1/runs/{run['run_id']}/cancel", headers=acc["headers"]).json()
        self.assertEqual(cancelled["status"], "cancelled")
        self.assertEqual(self.client.get("/v1/approvals", headers=acc["headers"]).json(), [])

    def test_wrong_approval_hash_is_rejected(self):
        acc = self.account()
        self.client.post("/v1/runs", json={"plan": {"plan_version": "1", "steps": [
            {"id": "d", "tool": "fs.delete", "args": {"path": "x.txt"}},
        ]}}, headers=acc["headers"])
        approval = self.client.get("/v1/approvals", headers=acc["headers"]).json()[0]
        res = self.client.post(f"/v1/approvals/{approval['approval_id']}/decision",
                               json={"decision": "approve", "args_hash": "0" * 64}, headers=acc["headers"])
        self.assertEqual(res.status_code, 409)
        self.assertEqual(len(self.client.get("/v1/approvals", headers=acc["headers"]).json()), 1)


class IsolationTests(ApiTestCase):
    def test_accounts_cannot_see_or_touch_each_other(self):
        a = self.account("a@example.com")
        b = self.account("b@example.com")

        run = self.client.post("/v1/runs", json={"plan": {"plan_version": "1", "steps": [
            {"id": "d", "tool": "fs.delete", "args": {"path": "mine.txt"}},
        ]}}, headers=a["headers"]).json()
        approval = self.client.get("/v1/approvals", headers=a["headers"]).json()[0]

        self.assertEqual(self.client.get(f"/v1/runs/{run['run_id']}", headers=b["headers"]).status_code, 404)
        self.assertEqual(self.client.get(f"/v1/runs/{run['run_id']}/events", headers=b["headers"]).status_code, 404)
        self.assertEqual(self.client.post(f"/v1/runs/{run['run_id']}/cancel", headers=b["headers"]).status_code, 404)
        self.assertEqual(self.client.get("/v1/approvals", headers=b["headers"]).json(), [])
        res = self.client.post(f"/v1/approvals/{approval['approval_id']}/decision",
                               json={"decision": "deny"}, headers=b["headers"])
        self.assertEqual(res.status_code, 404)
        self.assertEqual(self.client.get("/v1/runs", headers=b["headers"]).json(), [])

    def test_names_resolve_only_inside_the_callers_account(self):
        a = self.account("a2@example.com")
        b = self.account("b2@example.com")
        for acc in (a, b):
            self.client.post("/v1/devices", json={"name": "office PC", "platform": "windows", "roles": ["target"]},
                             headers=acc["headers"])
        self.assertEqual(len(self.client.get("/v1/devices", headers=a["headers"]).json()), 1)
        self.assertEqual(len(self.client.get("/v1/devices", headers=b["headers"]).json()), 1)
        a_device = self.client.get("/v1/devices", headers=a["headers"]).json()[0]["device_id"]
        res = self.client.delete(f"/v1/devices/{a_device}", headers=b["headers"])
        self.assertEqual(res.status_code, 404)

    def test_workspaces_are_separate(self):
        a = self.account("ws-a@example.com")
        b = self.account("ws-b@example.com")
        self.client.post("/v1/runs", json={"plan": {"plan_version": "1", "steps": [
            {"id": "w", "tool": "fs.write", "args": {"path": "shared.txt", "content": "A only"}},
        ]}}, headers=a["headers"])
        res = self.client.post("/v1/runs", json={"plan": {"plan_version": "1", "steps": [
            {"id": "r", "tool": "fs.read", "args": {"path": "shared.txt"}},
        ]}}, headers=b["headers"]).json()
        self.assertEqual(res["status"], "failed")
        self.assertIn("no such file", res["steps"][0]["error"])


class TeachOnceTests(ApiTestCase):
    def test_taught_phrase_is_understood_next_time(self):
        acc = self.account()
        taught = self.client.post("/v1/teach", json={"phrase": "Say hello!", "plan": {"plan_version": "1", "steps": [
            {"id": "r", "tool": "respond", "args": {"answer": "hello"}},
        ]}}, headers=acc["headers"])
        self.assertEqual(taught.status_code, 201, taught.text)

        again = self.client.post("/v1/understand", json={"text": "  say hello "}, headers=acc["headers"]).json()
        self.assertEqual(again["status"], "matched")
        run = self.client.post("/v1/runs", json={"plan": again["plan"]}, headers=acc["headers"]).json()
        self.assertEqual(run["status"], "succeeded")

    def test_unknown_phrase_is_not_guessed(self):
        acc = self.account()
        res = self.client.post("/v1/understand", json={"text": "order my usual coffee"}, headers=acc["headers"]).json()
        self.assertEqual(res["status"], "no_match")
        self.assertIsNone(res["source"])

    def test_a_taught_destructive_plan_still_needs_approval(self):
        acc = self.account()
        self.client.post("/v1/teach", json={"phrase": "clean up", "plan": {"plan_version": "1", "steps": [
            {"id": "d", "tool": "fs.delete", "args": {"path": "tmp.txt"}},
        ]}}, headers=acc["headers"])
        plan = self.client.post("/v1/understand", json={"text": "clean up"}, headers=acc["headers"]).json()["plan"]
        run = self.client.post("/v1/runs", json={"plan": plan}, headers=acc["headers"]).json()
        self.assertEqual(run["status"], "waiting_approval")

    def test_forget_and_isolation(self):
        a = self.account("t-a@example.com")
        b = self.account("t-b@example.com")
        plan = {"plan_version": "1", "steps": [{"id": "r", "tool": "respond", "args": {"answer": "x"}}]}
        entry = self.client.post("/v1/teach", json={"phrase": "private words", "plan": plan},
                                 headers=a["headers"]).json()
        self.assertEqual(self.client.post("/v1/understand", json={"text": "private words"},
                                          headers=b["headers"]).json()["status"], "no_match")
        self.assertEqual(self.client.delete(f"/v1/overlay/{entry['entry_id']}", headers=b["headers"]).status_code, 404)
        self.assertEqual(self.client.delete(f"/v1/overlay/{entry['entry_id']}", headers=a["headers"]).status_code, 204)
        self.assertEqual(self.client.post("/v1/understand", json={"text": "private words"},
                                          headers=a["headers"]).json()["status"], "no_match")


class DeviceTests(ApiTestCase):
    def test_first_device_is_active_then_others_wait_for_approval(self):
        acc = self.account("dev@example.com")
        first = self.client.post("/v1/devices", json={"name": "Office PC", "platform": "windows",
                                                      "roles": ["controller", "target"]},
                                 headers=acc["headers"]).json()
        second = self.client.post("/v1/devices", json={"name": "Phone", "platform": "android",
                                                       "roles": ["controller"]},
                                  headers=acc["headers"]).json()
        self.assertEqual(first["status"], "active")
        self.assertEqual(second["status"], "pending")

        approved = self.client.post(f"/v1/devices/{second['device_id']}/approve",
                                    json={"approver_device_id": first["device_id"]}, headers=acc["headers"]).json()
        self.assertEqual(approved["status"], "active")
        self.assertEqual(approved["approved_by"], first["device_id"])

    def test_pending_device_cannot_approve_others(self):
        acc = self.account("dev2@example.com")
        self.client.post("/v1/devices", json={"name": "A", "platform": "windows", "roles": ["target"]},
                         headers=acc["headers"])
        pending = self.client.post("/v1/devices", json={"name": "B", "platform": "ios", "roles": ["controller"]},
                                   headers=acc["headers"]).json()
        third = self.client.post("/v1/devices", json={"name": "C", "platform": "macos", "roles": ["controller"]},
                                 headers=acc["headers"]).json()
        res = self.client.post(f"/v1/devices/{third['device_id']}/approve",
                               json={"approver_device_id": pending["device_id"]}, headers=acc["headers"])
        self.assertEqual(res.status_code, 403)


class ToolCatalogTests(ApiTestCase):
    def test_tool_list_matches_the_policy_file_effects(self):
        acc = self.account("tools@example.com")
        tools = {t["name"]: t for t in self.client.get("/v1/tools", headers=acc["headers"]).json()}
        self.assertEqual(tools["fs.delete"]["effect"], "destructive")
        self.assertEqual(tools["http.get"]["effect"], "read")
        self.assertEqual(tools["fs.write"]["effect"], "write")
        self.assertTrue((BACKEND_DIR / "app" / "policy_rules.json").exists())


if __name__ == "__main__":
    unittest.main()
