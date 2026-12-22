"""Security notifications: sign-in and settings alerts reach the account's other active devices, a device that is
offline collects what it missed, and read, acknowledge and push-token rules hold per device and per account."""

import unittest

from app import security_notifications as sn
from app.store import Store
from tests.test_api import PASSWORD, ApiTestCase


class SecurityNotificationTests(ApiTestCase):
    def setUp(self):
        super().setUp()
        self.store = Store(self.settings.db_path, database_url=self.settings.database_url,
                           schema=self.settings.database_schema)
        self.owner = self.account("dana@example.com")
        self.laptop = self.register(self.owner["headers"], "Laptop", "windows", ["controller", "target"])
        self.laptop_headers = self.owner["headers"]  # the first session is bound to the laptop by registration
        self.phone = self.register_second_device("Phone", "android")

    # ---- helpers -------------------------------------------------------------------

    def register(self, headers, name, platform, roles):
        res = self.client.post("/v1/devices", headers=headers, json={"name": name, "platform": platform, "roles": roles})
        self.assertEqual(res.status_code, 201, res.text)
        return res.json()

    def sign_in_from(self, ip):
        """A password sign-in that looks like it came from [ip], so repeats are not treated as one sign-in."""
        res = self.client.post("/v1/auth/signin", headers={"X-Forwarded-For": ip},
                               json={"email": "dana@example.com", "password": PASSWORD})
        self.assertEqual(res.status_code, 200, res.text)
        return {"Authorization": f"Bearer {res.json()['token']}"}

    def register_second_device(self, name, platform):
        """A second device that signs in, registers, and is approved by the laptop."""
        headers = self.sign_in_from("198.51.100.20")
        phone = self.register(headers, name, platform, ["controller"])
        self.assertEqual(phone["status"], "pending")
        res = self.client.post(f"/v1/devices/{phone['device_id']}/approve", headers=self.laptop_headers,
                               json={"approver_device_id": self.laptop["device_id"]})
        self.assertEqual(res.status_code, 200, res.text)
        return {**phone, "headers": headers}

    def pending(self, headers, mark=False):
        res = self.client.get("/v1/security-notifications/pending", headers=headers,
                              params={"mark_delivered": "true" if mark else "false"})
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()["notifications"]

    def events(self, notifications):
        return [n["event_type"] for n in notifications]

    # ---- alerts -----------------------------------------------------------------------

    def test_a_new_sign_in_is_announced_to_the_other_active_devices(self):
        self.sign_in_from("203.0.113.9")
        laptop = self.pending(self.laptop_headers)
        phone = self.pending(self.phone["headers"])
        self.assertIn("new_sign_in", self.events(laptop))
        self.assertIn("new_sign_in", self.events(phone))
        newest = [n for n in laptop if n["event_type"] == "new_sign_in" and n["ip"] == "203.0.113.9"][0]
        self.assertEqual(newest["severity"], "critical")
        self.assertEqual(newest["ip"], "203.0.113.9")
        self.assertEqual(newest["delivery_status"], "pending")
        self.assertEqual(newest["details"], {"via": "Email & password"})

    def test_a_device_is_not_told_about_its_own_settings_change(self):
        res = self.client.patch("/v1/security-settings", headers=self.laptop_headers,
                                json={"login_alerts_enabled": False})
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json()["settings"]["login_alerts_enabled"], False)
        self.assertNotIn("security_settings_change", self.events(self.pending(self.laptop_headers)))
        self.assertIn("security_settings_change", self.events(self.pending(self.phone["headers"])))

    def test_turning_sign_in_alerts_off_stops_them(self):
        self.client.patch("/v1/security-settings", headers=self.laptop_headers, json={"login_alerts_enabled": False})
        self.pending(self.phone["headers"], mark=True)  # clear the settings change the phone was told
        self.sign_in_from("203.0.113.44")
        self.assertNotIn("new_sign_in", self.events(self.pending(self.phone["headers"])))

    def test_a_repeat_sign_in_from_the_same_address_within_seconds_is_one_alert(self):
        self.sign_in_from("203.0.113.70")
        self.sign_in_from("203.0.113.70")
        alerts = [n for n in self.pending(self.laptop_headers) if n["ip"] == "203.0.113.70"]
        self.assertEqual(len(alerts), 1)

    def test_an_account_with_no_other_device_gets_no_alert(self):
        alone = self.account("solo@example.com")
        res = self.client.post("/v1/auth/signin", headers={"X-Forwarded-For": "203.0.113.5"},
                               json={"email": "solo@example.com", "password": PASSWORD})
        self.assertEqual(res.status_code, 200)
        self.assertEqual(self.client.get("/v1/security-notifications", headers=alone["headers"]).json()["total"], 0)

    def test_collecting_pending_marks_them_delivered_once(self):
        self.sign_in_from("203.0.113.80")
        self.assertTrue(self.pending(self.phone["headers"]))
        self.assertTrue(self.pending(self.phone["headers"], mark=True))
        self.assertEqual(self.pending(self.phone["headers"]), [])

    def test_a_device_that_connects_gets_what_it_missed(self):
        self.sign_in_from("203.0.113.81")
        with self.client.websocket_connect(f"/v1/relay?device_id={self.phone['device_id']}",
                                           headers=self.phone["headers"]) as ws:
            frames = [ws.receive_json() for _ in range(3)]  # device list, device list again, then what it missed
        self.assertEqual([f["type"] for f in frames], ["devices", "devices", "security_notification"])
        self.assertEqual(frames[2]["notification"]["delivery_status"], "pending")

    # ---- reading and acknowledging -----------------------------------------------------

    def test_read_all_and_unread_count(self):
        self.sign_in_from("203.0.113.90")
        before = self.client.get("/v1/security-notifications", headers=self.phone["headers"]).json()
        self.assertGreater(before["unread_count"], 0)
        self.assertEqual(self.client.post("/v1/security-notifications/read-all", headers=self.phone["headers"]).status_code, 200)
        after = self.client.get("/v1/security-notifications", headers=self.phone["headers"]).json()
        self.assertEqual(after["unread_count"], 0)
        self.assertEqual(self.client.get("/v1/security-notifications?unread_only=true", headers=self.phone["headers"]).json()["total"], 0)

    def test_that_was_me_is_recorded_once_and_marks_the_alert_read(self):
        self.sign_in_from("203.0.113.91")
        target = [n for n in self.pending(self.laptop_headers) if n["event_type"] == "new_sign_in" and n["ip"] == "203.0.113.91"][0]
        first = self.client.post(f"/v1/security-notifications/{target['id']}/acknowledge", headers=self.laptop_headers)
        self.assertEqual(first.status_code, 200, first.text)
        self.assertEqual(first.json()["notification"]["acknowledged"], True)
        self.assertEqual(first.json()["notification"]["read"], True)
        stamp = first.json()["notification"]["acknowledged_at"]
        second = self.client.post(f"/v1/security-notifications/{target['id']}/acknowledge", headers=self.laptop_headers)
        self.assertEqual(second.json()["notification"]["acknowledged_at"], stamp)

    def test_a_read_settles_only_this_devices_delivery(self):
        self.sign_in_from("203.0.113.92")
        target = [n for n in self.pending(self.phone["headers"]) if n["ip"] == "203.0.113.92"][0]
        self.client.post(f"/v1/security-notifications/{target['id']}/read", headers=self.laptop_headers)
        self.assertIn(target["id"], [n["id"] for n in self.pending(self.phone["headers"])])
        self.client.post(f"/v1/security-notifications/{target['id']}/read", headers=self.phone["headers"])
        self.assertNotIn(target["id"], [n["id"] for n in self.pending(self.phone["headers"])])

    def test_another_account_cannot_see_a_notification(self):
        self.sign_in_from("203.0.113.93")
        target = self.pending(self.laptop_headers)[0]
        other = self.account("bob@example.com")
        self.assertEqual(self.client.get(f"/v1/security-notifications/{target['id']}", headers=other["headers"]).status_code, 404)
        self.assertEqual(self.client.post(f"/v1/security-notifications/{target['id']}/read", headers=other["headers"]).status_code, 404)

    def test_history_filters_by_event_type(self):
        self.client.patch("/v1/security-settings", headers=self.laptop_headers, json={"security_alerts_enabled": True})
        self.sign_in_from("203.0.113.94")
        only = self.client.get("/v1/security-notifications?event_type=new_sign_in", headers=self.laptop_headers).json()
        self.assertTrue(only["notifications"])
        self.assertTrue(all(n["event_type"] == "new_sign_in" for n in only["notifications"]))
        self.assertEqual(only["total"], len(only["notifications"]))

    # ---- settings -----------------------------------------------------------------------

    def test_security_settings_default_to_on_and_reject_unknown_fields(self):
        acc = self.account("carol@example.com")
        got = self.client.get("/v1/security-settings", headers=acc["headers"]).json()["settings"]
        self.assertEqual(got, {"login_alerts_enabled": True, "security_alerts_enabled": True})
        self.assertEqual(self.client.patch("/v1/security-settings", headers=acc["headers"],
                                           json={"two_factor_enabled": True}).status_code, 422)

    # ---- push tokens --------------------------------------------------------------------

    def test_a_push_token_needs_a_registered_device(self):
        session_only = self.account("erin@example.com")
        res = self.client.post("/v1/push-tokens", headers=session_only["headers"],
                               json={"token": "t" * 40, "platform": "android"})
        self.assertEqual(res.status_code, 409)

    def test_a_push_token_is_stored_for_the_device_and_removed_on_sign_out(self):
        res = self.client.post("/v1/push-tokens", headers=self.phone["headers"],
                               json={"token": "p" * 40, "platform": "android"})
        self.assertEqual(res.status_code, 200, res.text)
        account_id = self.owner["id"]
        tokens = self.store.push_tokens(account_id)
        self.assertEqual([t["device_id"] for t in tokens], [self.phone["device_id"]])
        self.assertEqual(self.client.request("DELETE", "/v1/push-tokens", headers=self.phone["headers"],
                                             json={"token": "p" * 40}).status_code, 204)
        self.assertEqual(self.store.push_tokens(account_id), [])

    def test_a_push_token_must_be_android_and_fcm(self):
        res = self.client.post("/v1/push-tokens", headers=self.phone["headers"],
                               json={"token": "p" * 40, "platform": "ios"})
        self.assertEqual(res.status_code, 422)


class SanitizeAndLocationTests(unittest.TestCase):
    def test_secret_looking_keys_are_never_kept(self):
        clean = sn.sanitize_details({
            "via": "Email & password", "password": "x", "access_token": "y", "Authorization": "z",
            "nested": {"client_secret": "s", "ok": 1}, "list": [{"refresh_token": "r", "name": "n"}],
        })
        self.assertEqual(clean, {"via": "Email & password", "nested": {"ok": 1}, "list": [{"name": "n"}]})

    def test_long_values_are_cut(self):
        self.assertEqual(len(sn.sanitize_details({"note": "a" * 500})["note"]), 300)

    def test_location_comes_from_proxy_headers_or_is_local_for_private_addresses(self):
        self.assertEqual(sn.approx_location({"x-vercel-ip-city": "Oslo", "x-vercel-ip-country": "NO"}, "8.8.8.8"), "Oslo, NO")
        self.assertEqual(sn.approx_location({}, "192.168.1.5"), "Local network")
        self.assertIsNone(sn.approx_location({}, "8.8.8.8"))
        self.assertIsNone(sn.approx_location({}, "not-an-ip"))

    def test_device_labels(self):
        self.assertEqual(sn.device_label({"name": "Laptop", "platform": "windows"}), "Laptop · Windows")
        self.assertEqual(sn.device_label(None), "Unknown device")


if __name__ == "__main__":
    unittest.main()
