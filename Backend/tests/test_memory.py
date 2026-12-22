"""Personal memory without a model: usage that fades, stated preferences that win, routines and habits learned from
finished task runs, installed apps per computer, and the forget rules."""

import time
import unittest
from datetime import datetime, timezone

from app import memory
from app.store import Store
from tests.test_api import PASSWORD, ApiTestCase

DAY = 86400


def usage(kind, target, ok, when, platform="windows", device_ref="d1"):
    return {"kind": kind, "target": target, "ok": ok, "created_at": when, "platform": platform,
            "device_ref": device_ref, "category": memory.category_of(kind, target)}


class MemoryLogicTests(unittest.TestCase):
    def test_domains_are_reduced_to_the_site_name(self):
        self.assertEqual(memory.domain_of("https://www.YouTube.com/watch?v=1"), "youtube.com")
        self.assertEqual(memory.domain_of("docs.python.org:443/3/"), "docs.python.org")

    def test_preferences_are_checked_against_what_is_allowed(self):
        self.assertEqual(memory.normalize_preference("browser", "Google Chrome"), ("browser", "chrome"))
        self.assertIsNone(memory.normalize_preference("browser", "netscape"))
        self.assertIsNone(memory.normalize_preference("unknown", "x"))
        self.assertEqual(memory.normalize_preference("default_device", "Office PC"), ("default_device", "office pc"))

    def test_steps_keep_only_device_actions_and_their_safe_fields(self):
        steps = memory.clean_steps([
            {"tool": "open_website", "label": "Open GitHub", "args": {"url": "https://github.com", "secret": "x"}, "ok": True},
            {"tool": "run_shell", "label": "Bad", "ok": True},
            "not a dict",
        ])
        self.assertEqual(len(steps), 1)
        self.assertEqual(steps[0]["args"], {"url": "https://github.com"})

    def test_a_run_is_ok_only_when_every_step_worked(self):
        good = memory.task_run_row("acc", None, "Work setup", [{"tool": "open_app", "ok": True}], 1.0)
        mixed = memory.task_run_row("acc", None, "Work setup", [{"tool": "open_app", "ok": True},
                                                               {"tool": "open_website", "ok": False, "error": "x"}], 1.0)
        self.assertTrue(good["ok"])
        self.assertFalse(mixed["ok"])
        self.assertIsNone(memory.task_run_row("acc", None, "", [{"tool": "open_app", "ok": True}], 1.0))

    def test_a_success_fades_with_a_fourteen_day_half_life_and_a_failure_takes_points_away(self):
        now = 100 * DAY
        rows = [usage("app", "chrome", True, now), usage("app", "edge", True, now - 14 * DAY),
                usage("app", "brave", False, now)]
        s = memory.scores(rows, now, kind="app")
        self.assertAlmostEqual(s["chrome"], 1.0)
        self.assertAlmostEqual(s["edge"], 0.5)
        self.assertNotIn("brave", s)  # a failure with nothing else is not a positive score
        self.assertEqual(memory.top_targets(rows, now, "app"), ["chrome", "edge"])

    def test_a_stated_browser_wins_and_a_learned_one_needs_the_platform(self):
        now = 50 * DAY
        rows = [usage("app", "safari", True, now, platform="macos"), usage("app", "safari", True, now, platform="macos"),
                usage("app", "firefox", True, now, platform="windows")]
        self.assertEqual(memory.preferred_browser(None, rows, now, platform="windows"), ("firefox", "it's the browser you use most"))
        self.assertEqual(memory.preferred_browser("edge", rows, now, platform="windows"), ("edge", "you asked me to use it"))
        # Safari is not on Windows, so a stated Safari falls back to the learned choice there.
        self.assertEqual(memory.preferred_browser("safari", rows, now, platform="windows")[0], "firefox")

    def test_routines_show_each_goal_once_with_how_often_it_ran(self):
        runs = [
            {"goal": "Work setup", "steps_json": '[{"label": "Open mail", "ok": true}]', "created_at": 3.0, "ok": True},
            {"goal": "work setup", "steps_json": '[{"label": "Open mail", "ok": true}]', "created_at": 2.0, "ok": True},
            {"goal": "Music", "steps_json": '[{"label": "Open player", "ok": true}]', "created_at": 1.0, "ok": True},
        ]
        out = memory.routines(runs)
        self.assertEqual([r["goal"] for r in out], ["Work setup", "Music"])
        self.assertEqual(out[0]["times"], 2)
        self.assertEqual(out[0]["steps"], ["Open mail"])

    def test_recent_failures_name_each_step_once(self):
        runs = [{"steps_json": '[{"label": "Open Teams", "ok": false, "error": "not installed"}]', "device_name": "PC", "created_at": 2.0},
                {"steps_json": '[{"label": "Open Teams", "ok": false, "error": "again"}, {"label": "Open Edge", "ok": true}]', "device_name": "PC", "created_at": 1.0}]
        out = memory.recent_failures(runs)
        self.assertEqual(out, [{"step": "Open Teams", "error": "not installed", "device": "PC"}])

    def test_a_habit_needs_the_same_time_of_day_on_several_days(self):
        now = 200 * DAY + 9 * 3600  # 09:00 UTC on a day with weekday class fixed by the offsets below
        same_slot = [usage("website", "github.com", True, now - k * 7 * DAY) for k in (1, 2, 3)]
        habits = memory.habits_now(same_slot, [], now)
        self.assertEqual([h["target"] for h in habits], ["github.com"])
        self.assertEqual(habits[0]["days"], 3)
        too_few = memory.habits_now(same_slot[:2], [], now)
        self.assertEqual(too_few, [])

    def test_an_app_opened_in_the_last_hours_is_not_suggested_again(self):
        now = 200 * DAY + 9 * 3600
        rows = [usage("website", "github.com", True, now - k * 7 * DAY) for k in (1, 2, 3)]
        rows.append(usage("website", "github.com", True, now - 600))  # just opened
        self.assertEqual(memory.habits_now(rows, [], now), [])

    def test_suggestions_name_the_device_action_and_the_preferred_browser(self):
        habits = [{"kind": "website", "target": "github.com", "days": 3, "score": 1.0}]
        out = memory.suggestions(habits, "firefox")
        self.assertEqual(out[0]["action"]["tool"], "open_website")
        self.assertEqual(out[0]["action"]["args"]["url"], "https://github.com")
        self.assertEqual(out[0]["action"]["args"]["browser"], "firefox")
        self.assertEqual(out[0]["why"], "You usually do this around now (3 days lately)")

    def test_app_names_from_a_computer_are_cleaned(self):
        clean = memory.clean_app_list([{"name": "Zoom"}, {"name": "zoom"}, {"name": "  "}, "junk", {"name": "Excel"}])
        self.assertEqual(clean, [{"name": "Excel"}, {"name": "Zoom"}])


class MemoryApiTests(ApiTestCase):
    def setUp(self):
        super().setUp()
        self.store = Store(self.settings.db_path, database_url=self.settings.database_url,
                           schema=self.settings.database_schema)
        self.owner = self.account("dana@example.com")
        self.laptop = self.client.post("/v1/devices", headers=self.owner["headers"], json={
            "name": "Laptop", "platform": "windows", "roles": ["controller", "target"]}).json()
        self.headers = self.owner["headers"]  # bound to the laptop

    def second_device(self, platform):
        """A second device with its own session, approved by the laptop."""
        res = self.client.post("/v1/auth/signin", headers={"X-Forwarded-For": f"198.51.100.{len(platform)}"},
                               json={"email": "dana@example.com", "password": PASSWORD})
        headers = {"Authorization": f"Bearer {res.json()['token']}"}
        device = self.client.post("/v1/devices", headers=headers, json={"name": "Phone", "platform": platform, "roles": ["controller"]}).json()
        self.client.post(f"/v1/devices/{device['device_id']}/approve", headers=self.headers,
                         json={"approver_device_id": self.laptop["device_id"]})
        return headers

    def test_a_launch_teaches_the_most_used_sites_and_browser(self):
        res = self.client.post("/v1/memory/launches", headers=self.headers, json={
            "action": "open_url", "url": "https://www.github.com/x", "browser": "chrome"})
        self.assertEqual(res.status_code, 201, res.text)
        self.assertEqual(res.json(), {"recorded": 2})
        summary = self.client.get("/v1/memory", headers=self.headers).json()
        self.assertEqual(summary["top_websites"], ["github.com"])
        self.assertEqual(summary["preferred_browser"]["id"], "chrome")
        self.assertNotIn("https://www.github.com/x", str(summary))  # the page address itself is not kept

    def test_a_stated_browser_wins_until_it_is_cleared(self):
        self.client.post("/v1/memory/launches", headers=self.headers, json={"action": "open_url", "url": "https://a.test", "browser": "chrome"})
        res = self.client.put("/v1/memory/preferences/browser", headers=self.headers, json={"value": "Firefox"})
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json(), {"key": "browser", "value": "firefox", "source": "explicit"})
        summary = self.client.get("/v1/memory", headers=self.headers).json()
        self.assertEqual(summary["preferred_browser"], {"id": "firefox", "label": "Firefox", "why": "you asked me to use it"})
        self.assertEqual(self.client.delete("/v1/memory/preferences/browser", headers=self.headers).status_code, 204)
        self.assertEqual(self.client.get("/v1/memory", headers=self.headers).json()["preferred_browser"]["id"], "chrome")

    def test_an_invalid_preference_is_refused(self):
        res = self.client.put("/v1/memory/preferences/browser", headers=self.headers, json={"value": "netscape"})
        self.assertEqual(res.status_code, 422)

    def test_a_computer_reports_its_apps_and_a_phone_cannot(self):
        res = self.client.post("/v1/memory/apps", headers=self.headers, json={"apps": [{"name": "Excel"}, {"name": "Teams"}]})
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json()["count"], 2)
        devices = self.client.get("/v1/memory", headers=self.headers).json()["devices"]
        self.assertEqual(devices[0]["app_count"], 2)
        phone = self.second_device("android")
        self.assertEqual(self.client.post("/v1/memory/apps", headers=phone, json={"apps": []}).status_code, 403)
        session_only = self.account("erin@example.com")
        self.assertEqual(self.client.post("/v1/memory/apps", headers=session_only["headers"], json={"apps": []}).status_code, 403)

    def test_a_finished_task_becomes_a_routine_and_a_failed_one_a_failure(self):
        ok_steps = [{"label": "Open mail", "tool": "open_app", "args": {"name": "mail"}, "ok": True}]
        self.assertEqual(self.client.post("/v1/memory/task-runs", headers=self.headers,
                                          json={"goal": "Morning", "steps": ok_steps}).status_code, 201)
        bad_steps = [{"label": "Open Teams", "tool": "open_app", "ok": False, "error": "not installed"}]
        self.client.post("/v1/memory/task-runs", headers=self.headers, json={"goal": "Calls", "steps": bad_steps})
        summary = self.client.get("/v1/memory", headers=self.headers).json()
        self.assertEqual([r["goal"] for r in summary["routines"]], ["Morning"])
        self.assertEqual(summary["recent_failures"][0]["step"], "Open Teams")
        self.client.delete("/v1/memory/routines?goal=Morning", headers=self.headers)
        self.client.delete("/v1/memory/failures", headers=self.headers)
        summary = self.client.get("/v1/memory", headers=self.headers).json()
        self.assertEqual(summary["routines"], [])
        self.assertEqual(summary["recent_failures"], [])

    def test_a_task_run_needs_a_goal_and_a_valid_step(self):
        res = self.client.post("/v1/memory/task-runs", headers=self.headers,
                               json={"goal": "Nothing", "steps": [{"tool": "run_shell", "ok": True}]})
        self.assertEqual(res.status_code, 422)

    def test_forgetting_history_keeps_the_preferences_the_user_set(self):
        self.client.post("/v1/memory/launches", headers=self.headers, json={"action": "open_url", "url": "https://a.test", "browser": "chrome"})
        self.client.put("/v1/memory/preferences/editor", headers=self.headers, json={"value": "vscode"})
        self.assertEqual(self.client.delete("/v1/memory/history", headers=self.headers).status_code, 204)
        summary = self.client.get("/v1/memory", headers=self.headers).json()
        self.assertEqual(summary["top_websites"], [])
        self.assertEqual([p["key"] for p in summary["preferences"]], ["editor"])

    def test_forgetting_one_site_removes_only_that_site(self):
        self.client.post("/v1/memory/launches", headers=self.headers, json={"action": "open_url", "url": "https://a.test"})
        self.client.post("/v1/memory/launches", headers=self.headers, json={"action": "open_url", "url": "https://b.test"})
        self.client.delete("/v1/memory/usage?kind=website&target=A.TEST", headers=self.headers)
        self.assertEqual(self.client.get("/v1/memory", headers=self.headers).json()["top_websites"], ["b.test"])
        self.assertEqual(self.client.delete("/v1/memory/usage?kind=other&target=x", headers=self.headers).status_code, 422)

    def test_suggestions_come_from_a_habit_seen_on_three_days_at_this_time(self):
        now = time.time()
        for days in (7, 14, 21):  # the same weekday, so the same kind of day, and the same hour
            self.store.add_usage({"account_id": self.owner["id"], "device_ref": self.laptop["device_id"],
                                  "platform": "windows", "kind": "website", "target": "github.com",
                                  "category": "website", "ok": True, "created_at": now - days * DAY})
        out = self.client.get("/v1/memory/suggestions", headers=self.headers).json()["suggestions"]
        self.assertEqual([s["id"] for s in out], ["website:github.com"])
        self.assertEqual(out[0]["action"]["tool"], "open_website")

    def test_another_account_sees_none_of_this(self):
        self.client.post("/v1/memory/launches", headers=self.headers, json={"action": "open_url", "url": "https://a.test"})
        other = self.account("bob@example.com")
        summary = self.client.get("/v1/memory", headers=other["headers"]).json()
        self.assertEqual(summary["top_websites"], [])
        self.assertEqual(summary["devices"], [])

    def test_memory_needs_a_session(self):
        self.assertEqual(self.client.get("/v1/memory").status_code, 401)
        self.assertEqual(self.client.get("/v1/memory/suggestions").status_code, 401)


if __name__ == "__main__":
    unittest.main()
