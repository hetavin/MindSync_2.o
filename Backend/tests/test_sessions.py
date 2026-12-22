"""Sessions, presence, the device activity log and password change."""

import tempfile
import time
import unittest
from pathlib import Path

from app import presence, security
from app.store import Store
from tests.test_api import NEW_PASSWORD, PASSWORD, ApiTestCase


def listed(self, headers):
    res = self.client.get("/v1/sessions", headers=headers)
    self.assertEqual(res.status_code, 200, res.text)
    return res.json()["sessions"]


def current_session(self, headers):
    return next(s for s in listed(self, headers) if s["current"])


def activity(self, headers, **params):
    res = self.client.get("/v1/devices/activity", headers=headers, params=params)
    self.assertEqual(res.status_code, 200, res.text)
    return res.json()


def register(self, headers, name, platform="windows", roles=("controller",)):
    res = self.client.post("/v1/devices", headers=headers, json={"name": name, "platform": platform, "roles": list(roles)})
    self.assertEqual(res.status_code, 201, res.text)
    return res.json()


class SessionListTests(ApiTestCase):
    def test_each_sign_in_is_listed_and_the_caller_is_marked(self):
        first = self.account("alice@example.com")
        second = self.sign_in("alice@example.com")
        from_second = listed(self, second)
        self.assertEqual(len(from_second), 2)
        self.assertEqual(sum(s["current"] for s in from_second), 1)
        self.assertNotEqual(current_session(self, first["headers"])["session_id"],
                            current_session(self, second)["session_id"])
        entry = current_session(self, second)
        self.assertEqual(entry["method"], "Email & password")
        self.assertEqual(entry["status"], "online")
        self.assertEqual(entry["platform"], "unknown")
        self.assertFalse(any("token" in key for key in entry))  # no token or token hash is ever listed

    def test_a_registered_device_gives_the_sign_in_its_name_and_platform(self):
        owner = self.account("bob@example.com")
        laptop = register(self, owner["headers"], "Office laptop", platform="linux")
        entry = current_session(self, owner["headers"])
        self.assertEqual(entry["device_id"], laptop["device_id"])
        self.assertEqual(entry["name"], "Office laptop")
        self.assertEqual(entry["device_type"], "desktop")
        recent = self.client.get("/v1/activity", headers=owner["headers"]).json()["events"]
        self.assertEqual(recent[0]["platform"], "linux")
        self.assertEqual(recent[0]["device_name"], "Office laptop")

    def test_a_session_from_before_the_activity_log_gets_an_entry_when_seen(self):
        owner = self.account("ned@example.com")
        token = security.new_token()
        store = Store(self.settings.db_path, database_url=self.settings.database_url, schema=self.settings.database_schema)
        store.create_session(security.sha256_hex(token), owner["id"], time.time() + 3600, time.time())
        old_headers = {"Authorization": f"Bearer {token}"}
        entry = current_session(self, old_headers)
        self.assertEqual(entry["method"], "Earlier sign-in")
        self.assertEqual(entry["status"], "offline")  # it has not sent a heartbeat yet
        res = self.client.post("/v1/sessions/heartbeat", headers=old_headers, json={"status": "online"})
        self.assertTrue(res.json()["online"])
        self.assertEqual(current_session(self, old_headers)["session_id"], entry["session_id"])

    def test_removing_a_device_signs_out_its_sessions_and_logs_it(self):
        owner = self.account("oli@example.com")
        laptop = register(self, owner["headers"], "Laptop")
        phone_headers = self.sign_in("oli@example.com")
        phone = register(self, phone_headers, "Phone", platform="android")
        res = self.client.delete(f"/v1/devices/{phone['device_id']}", headers=owner["headers"])
        self.assertEqual(res.status_code, 204, res.text)
        self.assertEqual(self.client.get("/v1/me", headers=phone_headers).status_code, 401)
        descriptions = [e["description"] for e in activity(self, owner["headers"], type="logout")["events"]]
        self.assertEqual(descriptions, ["Device removed from the account"])
        self.assertEqual([s["device_id"] for s in listed(self, owner["headers"])], [laptop["device_id"]])

    def test_sessions_need_a_sign_in(self):
        self.assertEqual(self.client.get("/v1/sessions").status_code, 401)

    def test_signing_out_ends_the_session_and_logs_it(self):
        owner = self.account("carol@example.com")
        phone = self.sign_in("carol@example.com")
        self.assertEqual(self.client.post("/v1/auth/signout", headers=phone).status_code, 204)
        self.assertEqual(self.client.get("/v1/me", headers=phone).status_code, 401)
        self.assertEqual(len(listed(self, owner["headers"])), 1)
        types = [e["event_type"] for e in activity(self, owner["headers"], type="logout")["events"]]
        self.assertEqual(types, ["logout"])

    def test_sign_out_everywhere_logs_every_sign_out(self):
        owner = self.account("dan@example.com")
        self.sign_in("dan@example.com")
        self.assertEqual(self.client.post("/v1/auth/signout-all", headers=owner["headers"]).status_code, 204)
        self.assertEqual(self.client.get("/v1/me", headers=owner["headers"]).status_code, 401)
        self.assertEqual(activity(self, self.sign_in("dan@example.com"), type="logout")["total"], 2)


class RevokeSessionTests(ApiTestCase):
    def test_revoking_another_session_signs_that_device_out(self):
        laptop = self.account("erin@example.com")
        phone = self.sign_in("erin@example.com")
        phone_session = current_session(self, phone)["session_id"]
        res = self.client.post(f"/v1/sessions/{phone_session}/revoke", headers=laptop["headers"])
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json(), {"status": "revoked", "revoked_session_id": phone_session})
        self.assertEqual(self.client.get("/v1/me", headers=phone).status_code, 401)
        self.assertEqual(self.client.get("/v1/me", headers=laptop["headers"]).status_code, 200)
        self.assertEqual([s["session_id"] for s in listed(self, laptop["headers"]) if not s["current"]], [])
        reasons = [e["description"] for e in activity(self, laptop["headers"], type="logout")["events"]]
        self.assertEqual(reasons, ["Session remotely revoked"])

    def test_the_current_session_is_not_revoked_this_way(self):
        owner = self.account("frank@example.com")
        mine = current_session(self, owner["headers"])["session_id"]
        res = self.client.post(f"/v1/sessions/{mine}/revoke", headers=owner["headers"])
        self.assertEqual(res.status_code, 400, res.text)
        self.assertEqual(self.client.get("/v1/me", headers=owner["headers"]).status_code, 200)

    def test_an_unknown_or_foreign_session_is_not_found(self):
        owner = self.account("gina@example.com")
        self.assertEqual(self.client.post("/v1/sessions/nope/revoke", headers=owner["headers"]).status_code, 404)
        other = self.account("hal@example.com")
        other_session = current_session(self, other["headers"])["session_id"]
        res = self.client.post(f"/v1/sessions/{other_session}/revoke", headers=owner["headers"])
        self.assertEqual(res.status_code, 404)
        self.assertEqual(self.client.get("/v1/me", headers=other["headers"]).status_code, 200)

    def test_the_other_devices_are_told_a_session_was_removed(self):
        owner = self.account("ivy@example.com")
        laptop = register(self, owner["headers"], "Laptop")
        tablet_headers = self.sign_in("ivy@example.com")
        tablet = register(self, tablet_headers, "Tablet", platform="android", roles=("controller",))
        self.assertEqual(tablet["status"], "pending")
        tablet_session = current_session(self, tablet_headers)["session_id"]
        self.client.post(f"/v1/sessions/{tablet_session}/revoke", headers=owner["headers"])
        rows = self.client.get("/v1/security-notifications", headers=owner["headers"]).json()["notifications"]
        found = [n for n in rows if n["event_type"] == "device_removed"]
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0]["details"]["removed_device"], "Tablet")
        self.assertEqual([s["device_id"] for s in listed(self, owner["headers"])], [laptop["device_id"]])


class HeartbeatTests(ApiTestCase):
    def test_offline_and_reconnect_are_shown_and_logged(self):
        owner = self.account("jane@example.com")
        phone = self.sign_in("jane@example.com")
        res = self.client.post("/v1/sessions/heartbeat", headers=phone, json={"status": "offline"})
        self.assertEqual(res.status_code, 200, res.text)
        self.assertFalse(res.json()["online"])
        phone_entry = next(s for s in listed(self, owner["headers"]) if not s["current"])
        self.assertFalse(phone_entry["online"])
        self.assertEqual(phone_entry["status"], "offline")
        res = self.client.post("/v1/sessions/heartbeat", headers=phone, json={"status": "reconnect"})
        self.assertTrue(res.json()["online"])
        self.assertEqual(activity(self, owner["headers"], type="offline")["total"], 1)
        self.assertEqual(activity(self, owner["headers"], type="reconnect")["total"], 1)

    def test_a_heartbeat_can_add_the_device_details(self):
        owner = self.account("kim@example.com")
        phone = self.sign_in("kim@example.com")
        self.client.post("/v1/sessions/heartbeat", headers=phone, json={
            "status": "online", "device": {"platform": "android", "device_name": "Pixel", "model": "Pixel 8",
                                           "os_name": "Android", "os_version": "15", "app_version": "1.2.0"}})
        entry = next(s for s in listed(self, owner["headers"]) if not s["current"])
        self.assertEqual(entry["platform"], "android")
        self.assertEqual(entry["device_type"], "mobile")
        self.assertIn("Pixel", entry["name"])

    def test_heartbeat_rejects_unknown_fields_and_statuses(self):
        phone = self.account("lee@example.com")["headers"]
        self.assertEqual(self.client.post("/v1/sessions/heartbeat", headers=phone, json={"status": "sleep"}).status_code, 422)
        self.assertEqual(self.client.post("/v1/sessions/heartbeat", headers=phone, json={"extra": 1}).status_code, 422)

    def test_a_sign_in_that_goes_quiet_is_marked_offline_on_the_next_read(self):
        owner = self.account("mia@example.com")
        phone = self.sign_in("mia@example.com")
        self.client.post("/v1/sessions/heartbeat", headers=phone, json={"status": "online"})
        store = Store(self.settings.db_path, database_url=self.settings.database_url, schema=self.settings.database_schema)
        phone_event = current_session(self, phone)["session_id"]
        store.update_login_event(owner["id"], phone_event, last_seen_at=time.time() - 600)
        entry = next(s for s in listed(self, owner["headers"]) if s["session_id"] == phone_event)
        self.assertFalse(entry["online"])
        self.assertEqual(activity(self, owner["headers"], type="offline")["total"], 1)
        listed(self, owner["headers"])  # reading again does not log it a second time
        self.assertEqual(activity(self, owner["headers"], type="offline")["total"], 1)


class ActivityFeedTests(ApiTestCase):
    def test_the_login_feed_is_newest_first_and_shows_how_each_sign_in_happened(self):
        owner = self.account("nina@example.com")
        self.sign_in("nina@example.com")
        events = self.client.get("/v1/activity", headers=owner["headers"]).json()["events"]
        self.assertEqual([e["method"] for e in events], ["Email & password", "Sign-up"])
        self.assertEqual(set(events[0]), {"id", "method", "platform", "device_name", "model", "os_name", "os_version",
                                          "app_version", "ip", "is_online", "created_at", "ended_at"})

    def test_the_activity_log_filters_and_searches_as_plain_text(self):
        owner = self.account("omar@example.com")
        phone = self.sign_in("omar@example.com")
        self.client.post("/v1/sessions/heartbeat", headers=phone, json={"status": "offline"})
        self.client.post("/v1/sessions/heartbeat", headers=phone, json={"status": "reconnect"})
        everything = activity(self, owner["headers"], limit=100)
        kinds = {e["event_type"] for e in everything["events"]}
        self.assertTrue({"login", "offline", "reconnect"} <= kinds, kinds)
        self.assertEqual(activity(self, owner["headers"], type="offline,reconnect")["total"], 2)
        self.assertEqual(activity(self, owner["headers"], q="%")["total"], 0)
        self.assertEqual(activity(self, owner["headers"], q="_")["total"], 0)
        self.assertGreater(activity(self, owner["headers"], q="active")["total"], 0)
        self.assertEqual(activity(self, owner["headers"], device_id="nope")["total"], 0)
        session = next(s for s in listed(self, owner["headers"]) if not s["current"])["session_id"]
        self.assertEqual(activity(self, owner["headers"], device_id=session, type="login")["total"], 1)

    def test_paging_by_cursor_never_repeats_or_skips_rows(self):
        owner = self.account("pia@example.com")
        phone = self.sign_in("pia@example.com")
        for status in ["offline", "reconnect", "offline", "reconnect"]:
            self.client.post("/v1/sessions/heartbeat", headers=phone, json={"status": status})
        everything = activity(self, owner["headers"], limit=100)["events"]
        first = activity(self, owner["headers"], limit=2)["events"]
        self.client.post("/v1/sessions/heartbeat", headers=phone, json={"status": "last_seen"})
        rest = activity(self, owner["headers"], limit=100, before_id=first[-1]["id"])["events"]
        ids = [e["id"] for e in first + rest]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertEqual(ids, [e["id"] for e in everything])

    def test_bad_date_filters_are_refused(self):
        owner = self.account("quinn@example.com")
        res = self.client.get("/v1/devices/activity", headers=owner["headers"], params={"from": "not a date"})
        self.assertEqual(res.status_code, 422)

    def test_a_date_range_includes_the_whole_last_day(self):
        owner = self.account("rita@example.com")
        today = time.strftime("%Y-%m-%d", time.gmtime())
        self.assertEqual(activity(self, owner["headers"], **{"from": today, "to": today})["total"], 1)
        self.assertEqual(activity(self, owner["headers"], **{"from": "2999-01-01"})["total"], 0)

    def test_acknowledging_a_security_alert_is_logged(self):
        owner = self.account("sam@example.com")
        self.client.post("/v1/auth/password/change", headers=owner["headers"], json={
            "current_password": PASSWORD, "new_password": NEW_PASSWORD})
        alert = next(n for n in self.client.get("/v1/security-notifications", headers=owner["headers"]).json()["notifications"]
                     if n["event_type"] == "password_change")
        self.client.post(f"/v1/security-notifications/{alert['id']}/acknowledge", headers=owner["headers"])
        rows = activity(self, owner["headers"], type="security_ack")["events"]
        self.assertEqual([r["description"] for r in rows], ["Security alert acknowledged"])


class PasswordChangeTests(ApiTestCase):
    def change(self, headers, current, new, **extra):
        return self.client.post("/v1/auth/password/change", headers=headers,
                                json={"current_password": current, "new_password": new, **extra})

    def test_the_current_password_is_required(self):
        owner = self.account("tom@example.com")
        self.assertEqual(self.change(owner["headers"], "wrong password", NEW_PASSWORD).status_code, 400)
        self.assertEqual(self.change(owner["headers"], PASSWORD, NEW_PASSWORD).status_code, 200)
        self.assertEqual(self.client.post("/v1/auth/signin", json={"email": "tom@example.com", "password": PASSWORD}).status_code, 401)
        self.sign_in("tom@example.com", NEW_PASSWORD)

    def test_the_new_password_must_differ_and_be_long_enough(self):
        owner = self.account("uma@example.com")
        self.assertEqual(self.change(owner["headers"], PASSWORD, PASSWORD).status_code, 400)
        self.assertEqual(self.change(owner["headers"], PASSWORD, "short").status_code, 422)

    def test_other_sessions_can_be_ended_and_the_current_one_stays(self):
        owner = self.account("vic@example.com")
        other = self.sign_in("vic@example.com")
        res = self.change(owner["headers"], PASSWORD, NEW_PASSWORD, revoke_other_sessions=True)
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json()["revoked_sessions"], 1)
        self.assertEqual(self.client.get("/v1/me", headers=other).status_code, 401)
        self.assertEqual(self.client.get("/v1/me", headers=owner["headers"]).status_code, 200)

    def test_without_the_option_other_sessions_stay_signed_in(self):
        owner = self.account("wes@example.com")
        other = self.sign_in("wes@example.com")
        self.assertEqual(self.change(owner["headers"], PASSWORD, NEW_PASSWORD).json()["revoked_sessions"], 0)
        self.assertEqual(self.client.get("/v1/me", headers=other).status_code, 200)

    def test_the_change_is_announced_to_the_other_devices(self):
        owner = self.account("xia@example.com")
        self.change(owner["headers"], PASSWORD, NEW_PASSWORD)
        rows = self.client.get("/v1/security-notifications", headers=owner["headers"]).json()["notifications"]
        found = [n for n in rows if n["event_type"] == "password_change"]
        self.assertEqual(len(found), 1)
        self.assertEqual(found[0]["severity"], "critical")

    def test_an_account_without_a_password_can_add_one(self):
        owner = self.account("yan@example.com")
        store = Store(self.settings.db_path, database_url=self.settings.database_url, schema=self.settings.database_schema)
        store.update_account(owner["id"], password_hash="")  # a Google-only account
        self.assertEqual(self.change(owner["headers"], "", NEW_PASSWORD).status_code, 200)
        self.sign_in("yan@example.com", NEW_PASSWORD)


class PresenceLogicTests(unittest.TestCase):
    """The presence rules with explicit times, straight on the store."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.store = Store(Path(self.tmp.name) / "t.db")
        self.account_id = "acc1"
        self.store.create_account(account_id=self.account_id, email="a@example.com", password_hash="x", totp_secret="",
                                  recovery_hashes=[], allowed_domains=[], now=1000.0)
        self.event = presence.begin_sign_in(self.store, self.account_id, method="Email & password", ip="10.0.0.5",
                                            user_agent=None, now=1000.0)

    def tearDown(self):
        self.tmp.cleanup()

    def kinds(self):
        rows, _ = self.store.activity_logs(self.account_id, limit=100)
        return [r["event_type"] for r in reversed(rows)]

    def beat(self, status, now, info=None):
        event = self.store.login_event(self.account_id, self.event["id"])
        presence.heartbeat(self.store, self.account_id, event, status, info, None, now)
        return self.store.login_event(self.account_id, self.event["id"])

    def test_a_quiet_heartbeat_inside_the_login_delay_is_not_logged_as_online(self):
        self.beat("online", 1002.0)
        self.assertEqual(self.kinds(), ["login"])

    def test_the_first_heartbeat_after_the_delay_is_logged_as_online_once(self):
        self.beat("online", 1010.0)
        self.beat("online", 1011.0)
        self.assertEqual(self.kinds(), ["login", "online"])

    def test_a_check_in_is_logged_at_most_every_five_minutes(self):
        self.beat("online", 1010.0)
        for at in (1070.0, 1130.0, 1190.0, 1250.0):  # steady heartbeats, each inside the offline timeout
            self.beat("online", at)
        self.assertEqual(self.kinds(), ["login", "online"])
        self.beat("online", 1010.0 + presence.LAST_SEEN_LOG_INTERVAL)
        self.assertEqual(self.kinds(), ["login", "online", "last_seen"])

    def test_a_heartbeat_after_a_timeout_logs_offline_then_reconnect(self):
        self.beat("online", 1010.0)
        event = self.beat("online", 1010.0 + presence.DEVICE_OFFLINE_AFTER + 30)
        self.assertTrue(event["is_online"])
        self.assertEqual(self.kinds(), ["login", "online", "offline", "reconnect"])
        offline = self.store.activity_logs(self.account_id, types=["offline"], limit=5)[0][0]
        self.assertAlmostEqual(offline["created_at"], 1010.0 + presence.DEVICE_OFFLINE_AFTER)

    def test_sync_logs_each_timeout_once(self):
        self.beat("online", 1010.0)
        presence.sync_presence(self.store, self.account_id, 1010.0 + 200)
        presence.sync_presence(self.store, self.account_id, 1010.0 + 300)
        self.assertEqual(self.kinds().count("offline"), 1)
        self.assertFalse(self.store.login_event(self.account_id, self.event["id"])["is_online"])

    def test_device_details_are_kept_and_empty_ones_ignored(self):
        info = type("Info", (), {"platform": "android", "device_name": "Pixel", "model": "", "os_name": None,
                                 "os_version": "15", "app_version": None})()
        self.beat("online", 1010.0, info)
        row = self.store.login_event(self.account_id, self.event["id"])
        self.assertEqual((row["platform"], row["device_name"], row["os_version"]), ("android", "Pixel", "15"))
        self.assertIsNone(row["model"])
        self.assertEqual(presence.display_name(row), "Pixel")

    def test_device_type_and_names_for_each_platform(self):
        self.assertEqual(presence.device_type("windows"), "desktop")
        self.assertEqual(presence.device_type("ios"), "mobile")
        self.assertEqual(presence.device_type("web"), "web")
        self.assertEqual(presence.device_type("xbox"), "unknown")
        self.assertEqual(presence.display_name({"platform": "macos", "device_name": None, "model": None}), "Mac")
        self.assertEqual(presence.display_name(None), "Unknown device")

    def test_parse_bound_reads_dates_and_datetimes(self):
        start = presence.parse_bound("2026-01-02")
        end = presence.parse_bound("2026-01-02", end_of_day=True)
        self.assertAlmostEqual(end - start, 86400 - 0.000001, places=3)
        self.assertEqual(presence.parse_bound("2026-01-02T10:00:00Z"), presence.parse_bound("2026-01-02T10:00:00+00:00"))
        self.assertIsNone(presence.parse_bound("  "))
        with self.assertRaises(ValueError):
            presence.parse_bound("tomorrow")


if __name__ == "__main__":
    unittest.main()
