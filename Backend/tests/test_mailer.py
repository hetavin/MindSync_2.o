"""Mail sending: Brevo over HTTPS (mocked transport), SMTP configuration checks, and the message text."""

import json
import tempfile
import unittest
from pathlib import Path

import httpx

from app.config import Settings
from app.mailer import BrevoMailer, EmailError, SmtpMailer, build_mailer, code_email
from tests.helpers import make_settings


class BrevoMailerTests(unittest.TestCase):
    def test_posts_the_message_with_the_key_in_a_header(self):
        seen = {}

        def handler(request: httpx.Request) -> httpx.Response:
            seen["url"] = str(request.url)
            seen["key"] = request.headers.get("api-key")
            seen["body"] = json.loads(request.content)
            return httpx.Response(201, json={"messageId": "<x>"})

        mailer = BrevoMailer("test-key", "sender@example.com", transport=httpx.MockTransport(handler))
        mailer.send("user@example.com", "Your code", "Your MindSync code is 123456.")
        self.assertEqual(seen["url"], "https://api.brevo.com/v3/smtp/email")
        self.assertEqual(seen["key"], "test-key")
        self.assertEqual(seen["body"]["sender"]["email"], "sender@example.com")
        self.assertEqual(seen["body"]["to"], [{"email": "user@example.com"}])
        self.assertEqual(seen["body"]["subject"], "Your code")
        self.assertIn("123456", seen["body"]["textContent"])

    def test_a_rejected_send_raises_without_leaking_the_provider_text(self):
        def handler(request: httpx.Request) -> httpx.Response:
            return httpx.Response(401, json={"message": "Key not found: test-key"})

        mailer = BrevoMailer("test-key", "sender@example.com", transport=httpx.MockTransport(handler))
        with self.assertRaises(EmailError) as ctx:
            mailer.send("user@example.com", "s", "b")
        self.assertNotIn("test-key", str(ctx.exception))
        self.assertIn("could not be sent", str(ctx.exception))

    def test_a_network_error_raises_email_error(self):
        def handler(request: httpx.Request) -> httpx.Response:
            raise httpx.ConnectError("no route")

        mailer = BrevoMailer("k", "s@example.com", transport=httpx.MockTransport(handler))
        with self.assertRaises(EmailError):
            mailer.send("u@example.com", "s", "b")


class SelectionTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()

    def tearDown(self):
        self.tmp.cleanup()

    def settings(self, **overrides) -> Settings:
        return make_settings(Path(self.tmp.name), **overrides)

    def test_brevo_is_preferred_when_its_key_and_sender_are_set(self):
        mailer = build_mailer(self.settings(brevo_api_key="k", email_from="s@example.com"))
        self.assertIsInstance(mailer, BrevoMailer)

    def test_smtp_is_used_otherwise(self):
        mailer = build_mailer(self.settings(smtp_host="smtp.example.com", smtp_from="s@example.com"))
        self.assertIsInstance(mailer, SmtpMailer)

    def test_unconfigured_mail_says_so_plainly(self):
        mailer = build_mailer(self.settings())
        with self.assertRaises(EmailError) as ctx:
            mailer.send("u@example.com", "s", "b")
        self.assertIn("not set up", str(ctx.exception))


class MessageTests(unittest.TestCase):
    def test_a_sign_up_code_says_no_account_is_made_until_it_is_entered(self):
        _, body = code_email("sign-up", "048213", 10)
        self.assertIn("No account is created unless this code is entered.", body)
        self.assertNotIn("Your account is not changed.", body)

    def test_other_codes_keep_the_account_is_not_changed_line(self):
        _, body = code_email("password reset", "048213", 10)
        self.assertIn("Your account is not changed.", body)

    def test_code_email_states_the_code_and_the_expiry(self):
        subject, body = code_email("email verification", "048213", 10)
        self.assertEqual(subject, "Confirm your MindSync email")
        self.assertIn("code is 048213.", body)
        self.assertIn("expires in 10 minutes", body)


if __name__ == "__main__":
    unittest.main()
