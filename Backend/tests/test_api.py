"""HTTP API end to end: accounts, sign-in, runs, approvals, isolation, teach-once, devices and budgets."""

import re
import tempfile
import time
import unittest
from pathlib import Path

from fastapi.testclient import TestClient

from app.config import BACKEND_DIR
from app.main import create_app
from app.mailer import EmailError
from app.store import Store
from tests.helpers import make_settings

PASSWORD = "correct horse battery staple"


class FakeMailer:
    """Records every email instead of sending it."""

    def __init__(self, fail: bool = False) -> None:
        self.fail = fail
        self.sent: list[tuple[str, str, str]] = []

    def send(self, to: str, subject: str, body: str) -> None:
        if self.fail:
            raise EmailError("The code could not be sent. Try again in a minute.")
        self.sent.append((to, subject, body))

    def code_for(self, email: str) -> str:
        """The code in the newest email to this address."""
        for to, _, body in reversed(self.sent):
            if to == email:
                return re.search(r"code is (\d{6})", body).group(1)
        raise AssertionError(f"no code was emailed to {email}")

    def count_for(self, email: str) -> int:
        return sum(1 for to, _, _ in self.sent if to == email)


def wrong_code(code: str) -> str:
    return "000000" if code != "000000" else "111111"


NEW_PASSWORD = "a brand new passphrase"


class ApiTestCase(unittest.TestCase):
    overrides: dict = {}

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.settings = make_settings(Path(self.tmp.name), **self.overrides)
        self.mailer = FakeMailer()
        self.client = TestClient(create_app(self.settings, mailer=self.mailer))

    def tearDown(self):
        self.client.close()
        self.tmp.cleanup()

    def sign_up(self, email, password=PASSWORD):
        """Step 1 of sign-up: a code is emailed. No account exists yet."""
        res = self.client.post("/v1/auth/signup", json={"email": email, "password": password})
        self.assertEqual(res.status_code, 201, res.text)
        return res.json()

    def complete_sign_up(self, email, password=PASSWORD):
        """Both sign-up steps with the emailed code. Returns the session token and recovery codes."""
        self.sign_up(email, password)
        res = self.client.post("/v1/auth/signup/verify", json={
            "email": email, "password": password, "code": self.mailer.code_for(email)})
        self.assertEqual(res.status_code, 201, res.text)
        return res.json()

    def sign_in(self, email, password=PASSWORD):
        """A verified account signs in with the password alone."""
        res = self.client.post("/v1/auth/signin", json={"email": email, "password": password})
        self.assertEqual(res.status_code, 200, res.text)
        return {"Authorization": f"Bearer {res.json()['token']}"}

    def unverified_account(self, email):
        """An account made before email verification existed: it has to verify its address to get in."""
        data = self.complete_sign_up(email)
        store = Store(self.settings.db_path, database_url=self.settings.database_url,
                      schema=self.settings.database_schema)
        store.mark_unverified(data["account_id"], time.time())
        self.mailer.sent.clear()
        return data

    def account(self, email="alice@example.com"):
        data = self.complete_sign_up(email)
        return {"id": data["account_id"], "headers": {"Authorization": f"Bearer {data['token']}"}, "data": data}


class AuthTests(ApiTestCase):
    def test_signup_sends_a_code_and_creates_no_account_until_it_is_entered(self):
        data = self.sign_up("bob@example.com")
        self.assertTrue(data["code_sent"])
        self.assertNotIn("account_id", data)
        self.assertNotIn("recovery_codes", data)
        self.assertNotIn("totp_secret", data)
        self.assertEqual(self.mailer.count_for("bob@example.com"), 1)
        self.assertRegex(self.mailer.code_for("bob@example.com"), r"^\d{6}$")
        # No account exists yet, so the password cannot sign in.
        res = self.client.post("/v1/auth/signin", json={"email": "bob@example.com", "password": PASSWORD})
        self.assertEqual(res.status_code, 401)
        self.assertEqual(self.mailer.count_for("bob@example.com"), 1)

    def test_entering_the_code_creates_the_account_and_signs_in_once(self):
        self.sign_up("bob@example.com")
        code = self.mailer.code_for("bob@example.com")
        body = {"email": "bob@example.com", "password": PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/signup/verify", json={**body, "code": wrong_code(code)}).status_code, 401)
        res = self.client.post("/v1/auth/signup/verify", json={**body, "code": code})
        self.assertEqual(res.status_code, 201, res.text)
        self.assertEqual(len(res.json()["recovery_codes"]), 8)
        headers = {"Authorization": f"Bearer {res.json()['token']}"}
        self.assertEqual(self.client.get("/v1/me", headers=headers).status_code, 200)
        # The code works once. A repeat after success is told the account already exists.
        again = self.client.post("/v1/auth/signup/verify", json={**body, "code": code})
        self.assertEqual(again.status_code, 409)

    def test_verifying_needs_the_password_the_sign_up_started_with(self):
        self.sign_up("wp@example.com")
        code = self.mailer.code_for("wp@example.com")
        res = self.client.post("/v1/auth/signup/verify", json={
            "email": "wp@example.com", "password": "not the password", "code": code})
        self.assertEqual(res.status_code, 401)
        res = self.client.post("/v1/auth/signup/verify", json={
            "email": "wp@example.com", "password": PASSWORD, "code": code})
        self.assertEqual(res.status_code, 201, res.text)

    def test_someone_else_cannot_turn_a_victims_code_into_an_account(self):
        # An attacker starts a sign-up with the victim's address and their own password.
        self.sign_up("victim@example.com", password="attacker password 1")
        code = self.mailer.code_for("victim@example.com")
        # The code alone does not create the account: the password must match the sign-up.
        res = self.client.post("/v1/auth/signup/verify", json={
            "email": "victim@example.com", "password": PASSWORD, "code": code})
        self.assertEqual(res.status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/signin", json={
            "email": "victim@example.com", "password": "attacker password 1"}).status_code, 401)

    def test_a_second_signup_inside_the_cooldown_sends_no_new_code_and_takes_the_newest_password(self):
        self.sign_up("cool@example.com")
        code = self.mailer.code_for("cool@example.com")
        # The same answer as for a new address, so the answer does not reveal which addresses have accounts.
        again = self.client.post("/v1/auth/signup", json={"email": "cool@example.com", "password": NEW_PASSWORD})
        self.assertEqual(again.status_code, 201, again.text)
        self.assertEqual(self.mailer.count_for("cool@example.com"), 1)  # no second code inside the minute
        # The code already sent works with the password typed last.
        res = self.client.post("/v1/auth/signup/verify", json={
            "email": "cool@example.com", "password": NEW_PASSWORD, "code": code})
        self.assertEqual(res.status_code, 201, res.text)

    def test_signup_answers_the_same_for_an_address_that_already_has_an_account(self):
        self.complete_sign_up("dup@example.com")
        self.mailer.sent.clear()
        existing = self.sign_up("dup@example.com")
        fresh = self.sign_up("new@example.com")
        self.assertEqual(set(existing), set(fresh))
        self.assertEqual(self.mailer.count_for("dup@example.com"), 0)  # nothing is emailed to the owner

    def test_resending_a_signup_code_needs_the_password_and_the_cooldown(self):
        self.sign_up("tom@example.com")
        resend = {"email": "tom@example.com"}
        self.assertEqual(self.client.post("/v1/auth/signup/resend", json={**resend, "password": "not the password"}).status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/signup/resend", json={**resend, "password": PASSWORD}).status_code, 429)
        self.assertEqual(self.mailer.count_for("tom@example.com"), 1)

    def test_a_verified_account_signs_in_with_the_password_alone(self):
        self.complete_sign_up("carol@example.com")
        self.mailer.sent.clear()
        self.sign_in("carol@example.com")
        res = self.client.post("/v1/auth/signin", json={"email": "carol@example.com", "password": PASSWORD, "code": "000000"})
        self.assertEqual(res.status_code, 200)  # a code sent with a verified account is simply not needed
        self.assertEqual(self.mailer.sent, [])  # no code is emailed at sign-in

    def test_a_wrong_password_gets_no_code(self):
        self.complete_sign_up("dan@example.com")
        before = self.mailer.count_for("dan@example.com")
        res = self.client.post("/v1/auth/signin", json={"email": "dan@example.com", "password": "wrong password 1"})
        self.assertEqual(res.status_code, 401)
        self.assertEqual(self.mailer.count_for("dan@example.com"), before)

    def test_an_unverified_account_is_sent_a_code_and_gets_no_session_before_it(self):
        self.unverified_account("frank@example.com")
        base = {"email": "frank@example.com", "password": PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/signin", json=base).status_code, 403)
        first = self.mailer.code_for("frank@example.com")
        self.assertEqual(self.mailer.count_for("frank@example.com"), 1)
        # A resend inside the cooldown is refused, and the first code still works.
        self.assertEqual(self.client.post("/v1/auth/code/send", json=base).status_code, 429)
        self.assertEqual(self.mailer.count_for("frank@example.com"), 1)
        res = self.client.post("/v1/auth/signin", json={**base, "code": first})
        self.assertEqual(res.status_code, 200, res.text)
        # Once verified, the password alone is enough, and no further code is emailed.
        self.assertEqual(self.client.post("/v1/auth/signin", json=base).status_code, 200)
        self.assertEqual(self.mailer.count_for("frank@example.com"), 1)

    def test_code_send_is_for_unverified_accounts_only(self):
        self.complete_sign_up("gina@example.com")
        self.mailer.sent.clear()
        res = self.client.post("/v1/auth/code/send", json={"email": "gina@example.com", "password": "not the password"})
        self.assertEqual(res.status_code, 401)
        res = self.client.post("/v1/auth/code/send", json={"email": "gina@example.com", "password": PASSWORD})
        self.assertEqual(res.status_code, 409)
        self.assertEqual(self.mailer.sent, [])

    def test_an_unverified_account_cannot_use_a_recovery_code_to_get_in(self):
        codes = self.unverified_account("hank@example.com")["recovery_codes"]
        base = {"email": "hank@example.com", "password": PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/signin", json=base).status_code, 403)
        res = self.client.post("/v1/auth/signin", json={**base, "code": codes[0]})
        self.assertEqual(res.status_code, 401)

    def test_a_wrong_email_code_is_refused_for_an_unverified_account(self):
        self.unverified_account("wc@example.com")
        base = {"email": "wc@example.com", "password": PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/signin", json=base).status_code, 403)
        code = self.mailer.code_for("wc@example.com")
        self.assertEqual(self.client.post("/v1/auth/signin", json={**base, "code": wrong_code(code)}).status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/signin", json={**base, "code": code}).status_code, 200)

    def test_an_unverified_account_has_no_access_even_with_an_older_session(self):
        data = self.unverified_account("old@example.com")
        headers = {"Authorization": f"Bearer {data['token']}"}
        self.assertEqual(self.client.get("/v1/me", headers=headers).status_code, 401)

    def test_failed_sign_ins_are_throttled(self):
        self.complete_sign_up("erin@example.com")
        body = {"email": "erin@example.com", "password": "not the password"}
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

    def test_sign_out_everywhere_ends_every_session(self):
        self.complete_sign_up("sam@example.com")
        first = self.sign_in("sam@example.com")
        second = self.sign_in("sam@example.com")
        self.assertEqual(self.client.post("/v1/auth/signout-all", headers=first).status_code, 204)
        self.assertEqual(self.client.get("/v1/me", headers=first).status_code, 401)
        self.assertEqual(self.client.get("/v1/me", headers=second).status_code, 401)

    def test_signup_rejects_short_passwords(self):
        self.assertEqual(self.client.post("/v1/auth/signup",
                                          json={"email": "x@example.com", "password": "short"}).status_code, 422)

    def test_password_reset_with_the_emailed_code(self):
        self.complete_sign_up("pat@example.com")
        old_session = self.sign_in("pat@example.com")
        self.assertEqual(self.client.post("/v1/auth/password/forgot", json={"email": "pat@example.com"}).status_code, 200)
        code = self.mailer.code_for("pat@example.com")
        res = self.client.post("/v1/auth/password/reset", json={
            "email": "pat@example.com", "code": code, "new_password": NEW_PASSWORD})
        self.assertEqual(res.status_code, 200, res.text)
        self.assertEqual(self.client.get("/v1/me", headers=old_session).status_code, 401)  # every session ended
        self.assertEqual(self.client.post("/v1/auth/signin", json={
            "email": "pat@example.com", "password": PASSWORD}).status_code, 401)
        self.sign_in("pat@example.com", password=NEW_PASSWORD)

    def test_password_reset_with_a_recovery_code_works_once(self):
        codes = self.complete_sign_up("quinn@example.com")["recovery_codes"]
        body = {"email": "quinn@example.com", "code": codes[1], "new_password": NEW_PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/password/reset", json=body).status_code, 200)
        self.assertEqual(self.client.post("/v1/auth/password/reset", json=body).status_code, 401)

    def test_password_reset_refuses_a_wrong_code_and_keeps_the_old_password(self):
        self.complete_sign_up("rita@example.com")
        self.client.post("/v1/auth/password/forgot", json={"email": "rita@example.com"})
        code = self.mailer.code_for("rita@example.com")
        res = self.client.post("/v1/auth/password/reset", json={
            "email": "rita@example.com", "code": wrong_code(code), "new_password": NEW_PASSWORD})
        self.assertEqual(res.status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/signin", json={
            "email": "rita@example.com", "password": PASSWORD}).status_code, 200)

    def test_a_password_reset_by_email_code_verifies_an_older_account(self):
        self.unverified_account("old2@example.com")
        self.client.post("/v1/auth/password/forgot", json={"email": "old2@example.com"})
        code = self.mailer.code_for("old2@example.com")
        res = self.client.post("/v1/auth/password/reset", json={
            "email": "old2@example.com", "code": code, "new_password": NEW_PASSWORD})
        self.assertEqual(res.status_code, 200, res.text)
        self.mailer.sent.clear()
        self.sign_in("old2@example.com", password=NEW_PASSWORD)  # verified now: no code step
        self.assertEqual(self.mailer.sent, [])

    def test_password_forgot_answers_the_same_for_an_unknown_address(self):
        res = self.client.post("/v1/auth/password/forgot", json={"email": "nobody@example.com"})
        self.assertEqual(res.status_code, 200)
        self.assertEqual(set(res.json()), {"sent", "expires_in"})
        self.assertEqual(self.mailer.sent, [])


class CodeLimitTests(ApiTestCase):
    overrides = {"signin_max_failures": 50}  # let the per-code attempt limit trigger first

    def test_a_signup_code_is_dropped_after_too_many_wrong_tries(self):
        self.sign_up("ivy@example.com")
        code = self.mailer.code_for("ivy@example.com")
        body = {"email": "ivy@example.com", "password": PASSWORD}
        for _ in range(self.settings.code_max_attempts):
            self.assertEqual(self.client.post("/v1/auth/signup/verify", json={**body, "code": wrong_code(code)}).status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/signup/verify", json={**body, "code": code}).status_code, 401)

    def test_a_sign_in_code_is_dropped_after_too_many_wrong_tries(self):
        self.unverified_account("ivy2@example.com")
        body = {"email": "ivy2@example.com", "password": PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 403)
        code = self.mailer.code_for("ivy2@example.com")
        for _ in range(self.settings.code_max_attempts):
            self.assertEqual(self.client.post("/v1/auth/signin", json={**body, "code": wrong_code(code)}).status_code, 401)
        burned = self.client.post("/v1/auth/signin", json={**body, "code": code})
        self.assertEqual(burned.status_code, 401)
        self.assertIn("new code", burned.json()["detail"])


    def test_an_expired_sign_in_code_says_so(self):
        data = self.unverified_account("ivy3@example.com")
        body = {"email": "ivy3@example.com", "password": PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 403)
        # The emailed code has run out: store it as already expired.
        Store(self.settings.db_path, database_url=self.settings.database_url,
              schema=self.settings.database_schema).put_email_code(data["account_id"], "unused", 0.0, time.time())
        res = self.client.post("/v1/auth/signin", json={**body, "code": "000000"})
        self.assertEqual(res.status_code, 401)
        self.assertIn("expired", res.json()["detail"])

    def test_a_burned_sign_in_code_still_holds_back_a_new_one_for_a_minute(self):
        self.unverified_account("burn@example.com")
        body = {"email": "burn@example.com", "password": PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/signin", json=body).status_code, 403)
        code = self.mailer.code_for("burn@example.com")
        for _ in range(self.settings.code_max_attempts):
            self.client.post("/v1/auth/signin", json={**body, "code": wrong_code(code)})
        self.assertEqual(self.client.post("/v1/auth/code/send", json=body).status_code, 429)
        self.assertEqual(self.mailer.count_for("burn@example.com"), 1)

    def test_a_used_reset_code_still_holds_back_the_next_one(self):
        self.complete_sign_up("held@example.com")
        self.client.post("/v1/auth/password/forgot", json={"email": "held@example.com"})
        code = self.mailer.code_for("held@example.com")
        reset = {"email": "held@example.com", "new_password": NEW_PASSWORD, "code": code}
        self.assertEqual(self.client.post("/v1/auth/password/reset", json=reset).status_code, 200)
        sent = self.mailer.count_for("held@example.com")
        self.assertEqual(self.client.post("/v1/auth/password/forgot", json={"email": "held@example.com"}).status_code, 200)
        self.assertEqual(self.mailer.count_for("held@example.com"), sent)  # no new code inside the minute

    def test_a_reset_code_burned_by_wrong_tries_still_holds_back_the_next_one(self):
        self.complete_sign_up("spent@example.com")
        self.client.post("/v1/auth/password/forgot", json={"email": "spent@example.com"})
        code = self.mailer.code_for("spent@example.com")
        body = {"email": "spent@example.com", "new_password": NEW_PASSWORD}
        for _ in range(self.settings.code_max_attempts):
            self.assertEqual(self.client.post("/v1/auth/password/reset", json={**body, "code": wrong_code(code)}).status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/password/reset", json={**body, "code": code}).status_code, 401)
        sent = self.mailer.count_for("spent@example.com")
        self.client.post("/v1/auth/password/forgot", json={"email": "spent@example.com"})
        self.assertEqual(self.mailer.count_for("spent@example.com"), sent)


class ExpiredCodeTests(ApiTestCase):
    overrides = {"code_ttl_s": -1.0}  # every code is already expired when it is sent

    def test_an_expired_signup_code_is_refused(self):
        self.sign_up("jack@example.com")
        res = self.client.post("/v1/auth/signup/verify", json={
            "email": "jack@example.com", "password": PASSWORD, "code": self.mailer.code_for("jack@example.com")})
        self.assertEqual(res.status_code, 401)
        self.assertIn("expired", res.json()["detail"])


class MailFailureTests(ApiTestCase):
    def use_failing_mail(self):
        self.client.close()
        self.client = TestClient(create_app(self.settings, mailer=FakeMailer(fail=True)))

    def test_a_failed_signup_mail_can_be_resent_at_once(self):
        self.use_failing_mail()
        data = self.sign_up("kim@example.com")  # the answer does not depend on mail, so it is still 201
        self.assertTrue(data["code_sent"])
        res = self.client.post("/v1/auth/signup/resend", json={"email": "kim@example.com", "password": PASSWORD})
        self.assertEqual(res.status_code, 503)
        self.assertIn("could not be sent", res.json()["detail"])

    def test_asking_for_a_verification_code_reports_the_mail_failure(self):
        self.unverified_account("kim2@example.com")
        self.use_failing_mail()
        body = {"email": "kim2@example.com", "password": PASSWORD}
        for res in (self.client.post("/v1/auth/code/send", json=body), self.client.post("/v1/auth/signin", json=body)):
            self.assertEqual(res.status_code, 503)
            self.assertIn("could not be sent", res.json()["detail"])


class SignUpRecoveryTests(ApiTestCase):
    overrides = {"signin_max_failures": 50, "code_resend_s": 0.0}  # no resend cooldown in these tests

    def test_a_burned_code_can_be_replaced_by_a_resend(self):
        self.sign_up("lee@example.com")
        body = {"email": "lee@example.com", "password": PASSWORD}
        code = self.mailer.code_for("lee@example.com")
        for _ in range(self.settings.code_max_attempts):
            self.assertEqual(self.client.post("/v1/auth/signup/verify", json={**body, "code": wrong_code(code)}).status_code, 401)
        burned = self.client.post("/v1/auth/signup/verify", json={**body, "code": code})
        self.assertEqual(burned.status_code, 401)
        self.assertIn("new code", burned.json()["detail"])
        # The sign-up is still waiting, so a resend works and the new code completes it.
        self.assertEqual(self.client.post("/v1/auth/signup/resend", json=body).status_code, 200)
        new_code = self.mailer.code_for("lee@example.com")
        self.assertNotEqual(new_code, code)
        self.assertEqual(self.client.post("/v1/auth/signup/verify", json={**body, "code": new_code}).status_code, 201)

    def test_a_resend_with_no_sign_up_gets_the_wrong_password_answer(self):
        res = self.client.post("/v1/auth/signup/resend", json={"email": "none@example.com", "password": PASSWORD})
        self.assertEqual(res.status_code, 401)
        self.assertEqual(res.json()["detail"], "invalid email or password")

    def test_verify_with_no_sign_up_gets_the_wrong_password_answer(self):
        res = self.client.post("/v1/auth/signup/verify", json={
            "email": "none@example.com", "password": PASSWORD, "code": "123456"})
        self.assertEqual(res.status_code, 401)
        self.assertEqual(res.json()["detail"], "invalid email, password or code")

    def test_a_retry_after_the_account_was_created_is_told_so(self):
        # The first verify created the account, but its answer was lost. The app retries with the same details.
        self.complete_sign_up("ruth@example.com")
        retry = self.client.post("/v1/auth/signup/verify", json={
            "email": "ruth@example.com", "password": PASSWORD, "code": "123456"})
        self.assertEqual(retry.status_code, 409)
        self.assertIn("already created", retry.json()["detail"])
        # Without the right password the answer is the same as for an address that never signed up.
        wrong = self.client.post("/v1/auth/signup/verify", json={
            "email": "ruth@example.com", "password": "not the password", "code": "123456"})
        self.assertEqual(wrong.status_code, 401)
        self.assertEqual(wrong.json()["detail"], "invalid email, password or code")

    def test_resend_after_the_account_was_created_is_told_so(self):
        self.complete_sign_up("sol@example.com")
        res = self.client.post("/v1/auth/signup/resend", json={"email": "sol@example.com", "password": PASSWORD})
        self.assertEqual(res.status_code, 409)
        self.assertIn("already created", res.json()["detail"])
        wrong = self.client.post("/v1/auth/signup/resend", json={"email": "sol@example.com", "password": "not the password"})
        self.assertEqual(wrong.status_code, 401)

    def test_a_reset_refusal_is_the_same_for_an_unknown_address_and_a_wrong_code(self):
        self.complete_sign_up("gen@example.com")
        unknown = self.client.post("/v1/auth/password/reset", json={
            "email": "nobody@example.com", "new_password": NEW_PASSWORD, "code": "123456"})
        wrong = self.client.post("/v1/auth/password/reset", json={
            "email": "gen@example.com", "new_password": NEW_PASSWORD, "code": "123456"})
        self.assertEqual(unknown.status_code, 401)
        self.assertEqual(wrong.status_code, 401)
        self.assertEqual(unknown.json()["detail"], wrong.json()["detail"])

    def test_a_recovery_code_reset_also_verifies_an_older_account(self):
        codes = self.unverified_account("old@example.com")["recovery_codes"]
        res = self.client.post("/v1/auth/password/reset", json={
            "email": "old@example.com", "new_password": NEW_PASSWORD, "code": codes[0]})
        self.assertEqual(res.status_code, 200, res.text)
        # The address is verified now, so the new password signs in alone.
        self.sign_in("old@example.com", NEW_PASSWORD)

    def test_recovery_codes_can_be_regenerated_with_the_password(self):
        codes = self.complete_sign_up("uma@example.com")["recovery_codes"]
        headers = self.sign_in("uma@example.com")
        self.assertEqual(self.client.post("/v1/auth/recovery-codes", json={"password": "not the password"},
                                          headers=headers).status_code, 401)
        res = self.client.post("/v1/auth/recovery-codes", json={"password": PASSWORD}, headers=headers)
        self.assertEqual(res.status_code, 200, res.text)
        new_codes = res.json()["recovery_codes"]
        self.assertEqual(len(new_codes), 8)
        self.assertNotEqual(set(new_codes), set(codes))
        reset = {"email": "uma@example.com", "new_password": NEW_PASSWORD}
        self.assertEqual(self.client.post("/v1/auth/password/reset", json={**reset, "code": codes[0]}).status_code, 401)
        self.assertEqual(self.client.post("/v1/auth/password/reset", json={**reset, "code": new_codes[0]}).status_code, 200)

    def test_recovery_codes_need_a_session(self):
        res = self.client.post("/v1/auth/recovery-codes", json={"password": PASSWORD})
        self.assertEqual(res.status_code, 401)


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
