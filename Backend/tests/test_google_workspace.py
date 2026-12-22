"""Google Workspace: connecting, token storage and refresh, and the Calendar, Gmail and Contacts routes.

Google's token, userinfo, revoke, Calendar, Gmail and People endpoints are answered by one fake behind an
httpx.MockTransport, so nothing reaches the network.
"""

import base64
import dataclasses
import json
import time
from unittest import mock
from urllib.parse import parse_qs, urlparse

import httpx
from fastapi.testclient import TestClient

from app import google_auth, google_workspace as gw
from app.main import create_app
from app.store import Store
from tests.test_api import ApiTestCase

GRANTED = " ".join(gw.BASE_SCOPES + gw.SERVICE_SCOPES["calendar"] + gw.SERVICE_SCOPES["gmail"] + gw.SERVICE_SCOPES["contacts"])
CONNECT_ID = "W" * 40
GOOGLE = {"google_client_id": "test-client.apps.googleusercontent.com", "google_client_secret": "secret",
          "encryption_key": "k" * 40}


def b64(text: str) -> str:
    return base64.urlsafe_b64encode(text.encode()).decode().rstrip("=")


class FakeGoogleApi:
    """Answers the Google endpoints the backend calls, and records every call."""

    def __init__(self) -> None:
        self.calls: list[str] = []
        self.access_issued = 0
        self.revoked: list[str] = []
        self.refresh_fails = False
        self.scope = GRANTED

    def __call__(self, request: httpx.Request) -> httpx.Response:
        url = request.url
        key = f"{request.method} {url.host}{url.path}"
        self.calls.append(key)
        if key == "POST oauth2.googleapis.com/token":
            form = parse_qs(request.content.decode())
            if form["grant_type"] == ["authorization_code"]:
                if form["code"] != ["good-code"]:
                    return httpx.Response(400, json={"error": "invalid_grant", "error_description": "Bad code."})
                self.access_issued += 1
                return httpx.Response(200, json={"access_token": f"access-{self.access_issued}",
                                                 "refresh_token": "refresh-1", "expires_in": 3600,
                                                 "scope": self.scope})
            if self.refresh_fails:
                return httpx.Response(400, json={"error": "invalid_grant"})
            self.access_issued += 1
            return httpx.Response(200, json={"access_token": f"access-{self.access_issued}", "expires_in": 3600})
        if key == "GET www.googleapis.com/oauth2/v2/userinfo":
            return httpx.Response(200, json={"email": "Jane.Doe@Gmail.com"})
        if key == "POST oauth2.googleapis.com/revoke":
            self.revoked.append(request.url.params.get("token", ""))
            return httpx.Response(200, json={})
        if key == "GET www.googleapis.com/calendar/v3/calendars/primary/events":
            return httpx.Response(200, json={"items": [{
                "id": "e1", "summary": "Standup", "start": {"dateTime": "2026-12-23T09:00:00+00:00"},
                "end": {"dateTime": "2026-12-23T09:15:00+00:00"},
                "attendees": [{"email": "ann@example.com", "displayName": "Ann", "responseStatus": "accepted"}],
            }]})
        if key == "POST www.googleapis.com/calendar/v3/calendars/primary/events":
            body = json.loads(request.content)
            return httpx.Response(200, json={"id": "e2", "summary": body["summary"], "start": body["start"],
                                             "end": body["end"]})
        if key == "GET gmail.googleapis.com/gmail/v1/users/me/messages":
            return httpx.Response(200, json={"messages": [{"id": "m1"}]})
        if key == "GET gmail.googleapis.com/gmail/v1/users/me/messages/m1":
            return httpx.Response(200, json={
                "id": "m1", "threadId": "t1", "snippet": "Hi &amp; bye", "labelIds": ["UNREAD"],
                "payload": {"mimeType": "text/plain", "headers": [
                    {"name": "From", "value": "ann@example.com"}, {"name": "Subject", "value": "Hello"},
                    {"name": "Date", "value": "Wed, 23 Dec 2026 09:00:00 +0000"}],
                    "body": {"data": b64("Body text")}},
            })
        if key == "POST gmail.googleapis.com/gmail/v1/users/me/messages/send":
            return httpx.Response(200, json={"id": "m2", "threadId": "t2"})
        if key == "GET people.googleapis.com/v1/people/me/connections":
            return httpx.Response(200, json={"connections": [{
                "resourceName": "people/c1", "names": [{"displayName": "Ann Lee"}],
                "emailAddresses": [{"value": "ann@example.com"}]}]})
        if key == "POST people.googleapis.com/v1/people:createContact":
            return httpx.Response(200, json={"resourceName": "people/c2", "names": [{"displayName": "Bo Chen"}]})
        return httpx.Response(404, json={"error": {"message": f"not faked: {key}"}})


class WorkspaceTests(ApiTestCase):
    overrides = GOOGLE

    def setUp(self):
        super().setUp()
        self.google = FakeGoogleApi()
        patcher = mock.patch.object(google_auth, "_TRANSPORT", httpx.MockTransport(self.google))
        patcher.start()
        self.addCleanup(patcher.stop)
        # The ID token check is not part of this flow: the userinfo call supplies the email.
        patcher = mock.patch.object(google_auth, "verify_id_token", side_effect=google_auth.GoogleAuthError("no id token"))
        patcher.start()
        self.addCleanup(patcher.stop)
        self.owner = self.account("jane@example.com")
        self.headers = self.owner["headers"]
        self.store = Store(self.settings.db_path, database_url=self.settings.database_url,
                           schema=self.settings.database_schema)

    # ---- helpers -------------------------------------------------------------------

    def connect(self, services=None, connect_id=CONNECT_ID):
        body = {"connect_id": connect_id}
        if services is not None:
            body["services"] = services
        started = self.client.post("/v1/integrations/google/connect/start", headers=self.headers, json=body)
        self.assertEqual(started.status_code, 200, started.text)
        query = parse_qs(urlparse(started.json()["auth_url"]).query)
        page = self.client.get("/v1/integrations/google/callback", params={"state": query["state"][0], "code": "good-code"})
        self.assertEqual(page.status_code, 200, page.text)
        done = self.client.post("/v1/integrations/google/connect/poll", headers=self.headers, json={"connect_id": connect_id})
        self.assertEqual(done.status_code, 200, done.text)
        return query, done.json()

    def expire_access_token(self):
        row = self.store.google_integration(self.owner["id"])
        self.store.save_google_integration(self.owner["id"], {**row, "token_expires_at": time.time() - 10})

    # ---- connecting ----------------------------------------------------------------

    def test_status_before_connecting_reports_no_connection(self):
        status = self.client.get("/v1/integrations/google/status", headers=self.headers).json()
        self.assertEqual(status["configured"], True)
        self.assertEqual(status["connected"], False)
        self.assertEqual(status["services"], {"calendar": False, "gmail": False, "contacts": False})

    def test_connect_stores_the_account_tokens_encrypted_and_reports_the_services(self):
        query, status = self.connect()
        self.assertIn("calendar.events", query["scope"][0])
        self.assertEqual(status["connected"], True)
        self.assertEqual(status["google_email"], "jane.doe@gmail.com")
        self.assertEqual(status["services"], {"calendar": True, "gmail": True, "contacts": True})
        row = self.store.google_integration(self.owner["id"])
        self.assertNotIn("access-1", row["access_token_enc"])
        self.assertEqual(gw.decrypt_token(self.settings.encryption_key, row["access_token_enc"]), "access-1")
        self.assertEqual(gw.decrypt_token(self.settings.encryption_key, row["refresh_token_enc"]), "refresh-1")
        self.assertNotIn("access-1", self.client.get("/v1/integrations/google/status", headers=self.headers).text)

    def test_the_authorization_url_asks_for_offline_access_and_the_chosen_services(self):
        started = self.client.post("/v1/integrations/google/connect/start", headers=self.headers,
                                   json={"connect_id": CONNECT_ID, "services": ["gmail"]})
        query = parse_qs(urlparse(started.json()["auth_url"]).query)
        self.assertEqual(query["access_type"], ["offline"])
        self.assertIn("gmail.send", query["scope"][0])
        self.assertNotIn("calendar.events", query["scope"][0])
        self.assertEqual(query["redirect_uri"], ["https://testserver/v1/integrations/google/callback"])

    def test_a_connection_with_only_gmail_refuses_calendar_calls(self):
        # Google grants only what was asked for, so the fake grants only the Gmail scopes here.
        self.google.scope = " ".join(gw.BASE_SCOPES + gw.SERVICE_SCOPES["gmail"])
        self.connect(services=["gmail"])
        self.assertEqual(self.client.get("/v1/integrations/google/calendar/events", headers=self.headers).status_code, 403)
        self.assertEqual(self.client.get("/v1/integrations/google/gmail/messages", headers=self.headers).status_code, 200)

    def test_a_connect_id_cannot_be_reused(self):
        self.connect()
        again = self.client.post("/v1/integrations/google/connect/start", headers=self.headers, json={"connect_id": CONNECT_ID})
        self.assertEqual(again.status_code, 409)

    def test_a_refused_authorization_code_is_reported_by_poll(self):
        started = self.client.post("/v1/integrations/google/connect/start", headers=self.headers,
                                   json={"connect_id": CONNECT_ID})
        query = parse_qs(urlparse(started.json()["auth_url"]).query)
        page = self.client.get("/v1/integrations/google/callback", params={"state": query["state"][0], "code": "bad"})
        self.assertEqual(page.status_code, 400)
        poll = self.client.post("/v1/integrations/google/connect/poll", headers=self.headers, json={"connect_id": CONNECT_ID})
        self.assertEqual(poll.status_code, 400)
        self.assertIn("Google rejected the authorization", poll.json()["detail"])

    def test_poll_is_pending_until_the_browser_finishes(self):
        self.client.post("/v1/integrations/google/connect/start", headers=self.headers, json={"connect_id": CONNECT_ID})
        pending = self.client.post("/v1/integrations/google/connect/poll", headers=self.headers, json={"connect_id": CONNECT_ID})
        self.assertEqual(pending.status_code, 202)

    def test_another_account_cannot_poll_or_see_the_connection(self):
        self.client.post("/v1/integrations/google/connect/start", headers=self.headers, json={"connect_id": CONNECT_ID})
        other = self.account("bob@example.com")
        poll = self.client.post("/v1/integrations/google/connect/poll", headers=other["headers"], json={"connect_id": CONNECT_ID})
        self.assertEqual(poll.status_code, 410)

    def test_connect_is_refused_without_an_encryption_key(self):
        settings = dataclasses.replace(self.settings, encryption_key=None)
        client = TestClient(create_app(settings, mailer=self.mailer))
        self.addCleanup(client.close)
        res = client.post("/v1/integrations/google/connect/start", headers=self.headers, json={"connect_id": CONNECT_ID})
        self.assertEqual(res.status_code, 503)
        status = client.get("/v1/integrations/google/status", headers=self.headers).json()
        self.assertEqual(status["configured"], False)

    # ---- tokens ---------------------------------------------------------------------

    def test_an_expired_access_token_is_refreshed_and_saved(self):
        self.connect()
        before = self.google.access_issued
        self.expire_access_token()
        res = self.client.get("/v1/integrations/google/calendar/events", headers=self.headers)
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(self.google.access_issued, before + 1)
        row = self.store.google_integration(self.owner["id"])
        self.assertEqual(gw.decrypt_token(self.settings.encryption_key, row["access_token_enc"]), f"access-{self.google.access_issued}")
        self.assertGreater(row["token_expires_at"], time.time())

    def test_a_revoked_grant_asks_the_user_to_reconnect(self):
        self.connect()
        self.google.refresh_fails = True
        self.expire_access_token()
        res = self.client.get("/v1/integrations/google/calendar/events", headers=self.headers)
        self.assertEqual(res.status_code, 401)
        self.assertIn("Reconnect Google", res.json()["detail"])

    def test_calls_need_a_connection_first(self):
        res = self.client.get("/v1/integrations/google/calendar/events", headers=self.headers)
        self.assertEqual(res.status_code, 400)
        self.assertIn("not connected", res.json()["detail"])

    # ---- Calendar, Gmail, Contacts ------------------------------------------------------

    def test_calendar_lists_and_creates_events(self):
        self.connect()
        listed = self.client.get("/v1/integrations/google/calendar/events", headers=self.headers, params={"max_results": 5})
        self.assertEqual(listed.status_code, 200, listed.text)
        event = listed.json()["events"][0]
        self.assertEqual(event["summary"], "Standup")
        self.assertEqual(event["attendees"], [{"email": "ann@example.com", "name": "Ann", "status": "accepted"}])
        created = self.client.post("/v1/integrations/google/calendar/events", headers=self.headers, json={
            "summary": "Planning", "start": "2026-12-24", "attendees": ["ann@example.com"]})
        self.assertEqual(created.status_code, 201, created.text)
        self.assertEqual(created.json()["event"]["summary"], "Planning")
        self.assertEqual(created.json()["event"]["all_day"], True)

    def test_calendar_rejects_a_bad_attendee_address(self):
        self.connect()
        res = self.client.post("/v1/integrations/google/calendar/events", headers=self.headers, json={
            "summary": "x", "start": "2026-12-24", "attendees": ["not-an-email"]})
        self.assertEqual(res.status_code, 422)

    def test_gmail_lists_reads_and_sends(self):
        self.connect()
        listed = self.client.get("/v1/integrations/google/gmail/messages", headers=self.headers)
        self.assertEqual(listed.status_code, 200, listed.text)
        message = listed.json()["messages"][0]
        self.assertEqual(message["subject"], "Hello")
        self.assertEqual(message["unread"], True)
        self.assertEqual(message["snippet"], "Hi & bye")
        detail = self.client.get("/v1/integrations/google/gmail/messages/m1", headers=self.headers).json()["message"]
        self.assertEqual(detail["body"], "Body text")
        sent = self.client.post("/v1/integrations/google/gmail/send", headers=self.headers, json={
            "to": "ann@example.com", "subject": "Hi", "body": "Hello there", "cc": ["bo@example.com"]})
        self.assertEqual(sent.status_code, 200, sent.text)
        self.assertEqual(sent.json(), {"ok": True, "id": "m2", "thread_id": "t2"})

    def test_gmail_send_rejects_a_bad_address(self):
        self.connect()
        res = self.client.post("/v1/integrations/google/gmail/send", headers=self.headers, json={
            "to": "nope", "subject": "Hi", "body": "x"})
        self.assertEqual(res.status_code, 422)

    def test_contacts_lists_and_creates(self):
        self.connect()
        listed = self.client.get("/v1/integrations/google/contacts", headers=self.headers)
        self.assertEqual(listed.status_code, 200, listed.text)
        self.assertEqual(listed.json()["contacts"][0]["name"], "Ann Lee")
        created = self.client.post("/v1/integrations/google/contacts", headers=self.headers, json={
            "name": "Bo Chen", "email": "bo@example.com", "organization": " "})
        self.assertEqual(created.status_code, 201, created.text)
        self.assertEqual(created.json()["contact"]["name"], "Bo Chen")

    def test_disconnect_revokes_the_token_and_removes_the_connection(self):
        self.connect()
        res = self.client.post("/v1/integrations/google/disconnect", headers=self.headers)
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(res.json()["connected"], False)
        self.assertIn("refresh-1", self.google.revoked)
        self.assertEqual(self.client.get("/v1/integrations/google/calendar/events", headers=self.headers).status_code, 400)

    def test_another_account_never_sees_these_tokens(self):
        self.connect()
        other = self.account("bob@example.com")
        self.assertEqual(self.client.get("/v1/integrations/google/status", headers=other["headers"]).json()["connected"], False)
        self.assertEqual(self.client.get("/v1/integrations/google/calendar/events", headers=other["headers"]).status_code, 400)

    def test_the_routes_need_a_session(self):
        self.assertEqual(self.client.get("/v1/integrations/google/status").status_code, 401)
        self.assertEqual(self.client.post("/v1/integrations/google/gmail/send", json={}).status_code, 401)
