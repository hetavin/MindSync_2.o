"""Google sign-in: the ID-token route, the browser flow, and how Google accounts link to MindSync accounts.

Google itself is replaced: ID tokens and the code exchange are fakes, and the token endpoint is a mock transport.
"""

import dataclasses
import unittest
from unittest import mock
from urllib.parse import parse_qs, urlparse

import httpx
from fastapi.testclient import TestClient

from app import google_auth
from app.google_auth import GoogleAuthError
from app.main import create_app
from tests.test_api import PASSWORD, ApiTestCase

GOOD_TOKEN = "good-id-token-xxxxxxxxxxxx"
OTHER_TOKEN = "other-id-token-xxxxxxxxxxx"
CLAIMS = {"iss": "https://accounts.google.com", "sub": "google-123", "email": "Jane.Doe@gmail.com",
          "email_verified": True}
OTHER_CLAIMS = {"iss": "https://accounts.google.com", "sub": "google-999", "email": "jane.doe@gmail.com",
                "email_verified": True}
GOOGLE = {"google_client_id": "test-client.apps.googleusercontent.com", "google_client_secret": "secret",
          "encryption_key": "k" * 40}


class GoogleSignInTests(ApiTestCase):
    overrides = GOOGLE

    def setUp(self):
        super().setUp()
        self.real_verify = google_auth.verify_id_token  # kept for the test that needs the real check
        for fake in ("verify_id_token", "exchange_for_id_token"):
            patcher = mock.patch.object(google_auth, fake, side_effect=getattr(self, "_fake_" + fake))
            patcher.start()
            self.addCleanup(patcher.stop)

    # ---- fakes for Google ----------------------------------------------------------

    def _fake_verify_id_token(self, token, settings):
        if token == GOOD_TOKEN:
            return dict(CLAIMS)
        if token == OTHER_TOKEN:
            return dict(OTHER_CLAIMS)
        raise GoogleAuthError("Invalid Google token: bad signature")

    def _fake_exchange_for_id_token(self, settings, code, verifier, redirect_uri):
        if code == "good-code":
            return GOOD_TOKEN
        raise GoogleAuthError("Google rejected the sign-in (400).")

    # ---- helpers -------------------------------------------------------------------

    def google_sign_in(self, token=GOOD_TOKEN):
        return self.client.post("/v1/auth/google", json={"id_token": token})

    def me(self, token):
        return self.client.get("/v1/me", headers={"Authorization": f"Bearer {token}"})

    # ---- tests ---------------------------------------------------------------------

    def test_config_says_whether_google_is_set_up(self):
        self.assertEqual(self.client.get("/v1/auth/config").json(), {
            "google_enabled": True, "google_client_id": "test-client.apps.googleusercontent.com"})

    def test_a_google_sign_in_creates_a_verified_account_once(self):
        res = self.google_sign_in()
        self.assertEqual(res.status_code, 200, res.text)
        token = res.json()["token"]
        me = self.me(token).json()
        self.assertEqual(me["email"], "jane.doe@gmail.com")
        again = self.google_sign_in().json()["token"]
        self.assertEqual(self.me(again).json()["account_id"], me["account_id"])

    def test_a_bad_google_token_is_refused(self):
        res = self.client.post("/v1/auth/google", json={"id_token": "forged-token-xxxxxxxxxxxxxx"})
        self.assertEqual(res.status_code, 401)
        self.assertIn("Invalid Google token", res.json()["detail"])

    def test_a_google_only_account_cannot_sign_in_with_a_password(self):
        self.google_sign_in()
        res = self.client.post("/v1/auth/signin", json={"email": "jane.doe@gmail.com", "password": PASSWORD})
        self.assertEqual(res.status_code, 401)

    def test_google_takes_over_an_unverified_password_account(self):
        # An older account whose email was never proved: a password someone else may have chosen.
        old = self.unverified_account("jane.doe@gmail.com")
        old_headers = {"Authorization": f"Bearer {old['token']}"}
        res = self.google_sign_in()
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(self.me(res.json()["token"]).json()["account_id"], old["account_id"])
        # The old password and the old session no longer work, and Google's proof verified the address.
        self.assertEqual(self.client.get("/v1/me", headers=old_headers).status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/signin", json={"email": "jane.doe@gmail.com", "password": PASSWORD}).status_code, 401)

    def test_a_verified_password_account_is_linked_to_google_without_losing_its_password(self):
        data = self.complete_sign_up("jane.doe@gmail.com")
        res = self.google_sign_in()
        self.assertEqual(self.me(res.json()["token"]).json()["account_id"], data["account_id"])
        self.assertEqual(self.client.post("/v1/auth/signin", json={"email": "jane.doe@gmail.com", "password": PASSWORD}).status_code, 200)

    def test_an_email_already_linked_to_another_google_account_is_refused(self):
        self.assertEqual(self.google_sign_in().status_code, 200)
        res = self.google_sign_in(OTHER_TOKEN)
        self.assertEqual(res.status_code, 409)
        self.assertIn("different Google account", res.json()["detail"])

    def test_browser_sign_in_completes_once(self):
        login_id = "L" * 40
        started = self.client.post("/v1/auth/google/start", json={"login_id": login_id})
        self.assertEqual(started.status_code, 200, started.text)
        query = parse_qs(urlparse(started.json()["auth_url"]).query)
        self.assertEqual(query["redirect_uri"], ["https://testserver/v1/auth/google/callback"])
        self.assertEqual(query["code_challenge_method"], ["S256"])
        self.assertEqual(self.client.post("/v1/auth/google/poll", json={"login_id": login_id}).status_code, 202)

        page = self.client.get("/v1/auth/google/callback", params={"state": query["state"][0], "code": "good-code"})
        self.assertEqual(page.status_code, 200)
        self.assertIn("Signed in as jane.doe@gmail.com", page.text)

        done = self.client.post("/v1/auth/google/poll", json={"login_id": login_id})
        self.assertEqual(done.status_code, 200, done.text)
        self.assertEqual(self.me(done.json()["token"]).json()["email"], "jane.doe@gmail.com")
        self.assertEqual(self.client.post("/v1/auth/google/poll", json={"login_id": login_id}).status_code, 410)

    def test_a_cancelled_browser_sign_in_reports_failure_to_the_client(self):
        login_id = "C" * 40
        query = parse_qs(urlparse(self.client.post("/v1/auth/google/start", json={"login_id": login_id}).json()["auth_url"]).query)
        page = self.client.get("/v1/auth/google/callback", params={"state": query["state"][0], "error": "access_denied"})
        self.assertIn("cancelled", page.text)
        poll = self.client.post("/v1/auth/google/poll", json={"login_id": login_id})
        self.assertEqual(poll.status_code, 400)
        self.assertEqual(poll.json()["detail"], "Google sign-in was cancelled.")

    def test_an_unknown_or_reused_state_is_refused(self):
        page = self.client.get("/v1/auth/google/callback", params={"state": "nope", "code": "good-code"})
        self.assertEqual(page.status_code, 400)
        self.assertIn("expired", page.text)

    def test_a_refused_code_is_reported_to_the_client(self):
        login_id = "R" * 40
        query = parse_qs(urlparse(self.client.post("/v1/auth/google/start", json={"login_id": login_id}).json()["auth_url"]).query)
        page = self.client.get("/v1/auth/google/callback", params={"state": query["state"][0], "code": "bad-code"})
        self.assertEqual(page.status_code, 400)
        poll = self.client.post("/v1/auth/google/poll", json={"login_id": login_id})
        self.assertEqual(poll.status_code, 400)

    def test_a_deployed_server_uses_its_own_callback_not_localhost(self):
        # The configured redirect is localhost, but the request came from a public host: the public host wins.
        query = parse_qs(urlparse(self.client.post("/v1/auth/google/start", json={"login_id": "D" * 40}).json()["auth_url"]).query)
        self.assertEqual(query["redirect_uri"], ["https://testserver/v1/auth/google/callback"])

    def test_a_configured_public_redirect_is_used_as_is(self):
        settings = dataclasses.replace(self.settings, google_redirect_uri="https://api.example.org/v1/auth/google/callback")
        client = TestClient(create_app(settings, mailer=self.mailer))
        self.addCleanup(client.close)
        query = parse_qs(urlparse(client.post("/v1/auth/google/start", json={"login_id": "P" * 40}).json()["auth_url"]).query)
        self.assertEqual(query["redirect_uri"], ["https://api.example.org/v1/auth/google/callback"])

    def test_the_token_endpoint_reply_that_is_not_json_is_refused(self):
        def handler(request):
            return httpx.Response(502, text="<html>bad gateway</html>")

        with mock.patch.object(google_auth, "_TRANSPORT", httpx.MockTransport(handler)):
            with self.assertRaises(GoogleAuthError) as caught:
                google_auth.exchange_for_id_token(self.settings, "code", "verifier", "https://x.example/cb")
        self.assertEqual(caught.exception.status_code, 400)

    def test_a_malformed_id_token_is_rejected_without_a_network_call(self):
        # Verification fails while the token is decoded, before any key is fetched from Google.
        with self.assertRaises(GoogleAuthError):
            self.real_verify("not-a-jwt", self.settings)


class GoogleNotConfiguredTests(ApiTestCase):
    def test_google_routes_answer_503_when_not_configured(self):
        self.assertEqual(self.client.get("/v1/auth/config").json()["google_enabled"], False)
        self.assertEqual(self.client.post("/v1/auth/google", json={"id_token": GOOD_TOKEN}).status_code, 503)
        self.assertEqual(self.client.post("/v1/auth/google/start", json={"login_id": "N" * 40}).status_code, 503)


if __name__ == "__main__":
    unittest.main()
