"""Sends the 6-digit code emails: through Brevo's HTTPS API when it is set up, otherwise over SMTP."""

from __future__ import annotations

import smtplib
import ssl
from email.message import EmailMessage
from typing import Protocol

import httpx

from .config import Settings


class EmailError(Exception):
    """The message could not be sent. The text is safe to show to the user."""


class Mailer(Protocol):
    def send(self, to: str, subject: str, body: str) -> None: ...


class SmtpMailer:
    def __init__(self, settings: Settings) -> None:
        self.host = settings.smtp_host
        self.port = settings.smtp_port
        self.user = settings.smtp_user
        self.password = settings.smtp_password
        self.sender = settings.smtp_from or settings.smtp_user
        self.starttls = settings.smtp_starttls

    @property
    def configured(self) -> bool:
        return bool(self.host and self.sender)

    def send(self, to: str, subject: str, body: str) -> None:
        if not self.configured:
            raise EmailError("Email is not set up on the server, so the code cannot be sent.")
        message = EmailMessage()
        message["From"] = self.sender
        message["To"] = to
        message["Subject"] = subject
        message.set_content(body)
        context = ssl.create_default_context()
        try:
            if self.port == 465:
                server: smtplib.SMTP = smtplib.SMTP_SSL(self.host, self.port, timeout=20, context=context)
            else:
                server = smtplib.SMTP(self.host, self.port, timeout=20)
            with server:
                if self.port != 465 and self.starttls:
                    server.starttls(context=context)
                if self.user and self.password:
                    server.login(self.user, self.password)
                server.send_message(message)
        except (smtplib.SMTPException, OSError) as exc:
            # Keep the detail server-side; the message must not reveal credentials.
            raise EmailError("The code could not be sent. Try again in a minute.") from exc


class BrevoMailer:
    """Sends through Brevo's HTTPS API. Needs an API key and a sender verified in Brevo."""

    URL = "https://api.brevo.com/v3/smtp/email"

    def __init__(self, api_key: str, sender: str, transport: httpx.BaseTransport | None = None) -> None:
        self.api_key = api_key
        self.sender = sender
        self._transport = transport

    def send(self, to: str, subject: str, body: str) -> None:
        payload = {
            "sender": {"email": self.sender, "name": "MindSync"},
            "to": [{"email": to}],
            "subject": subject,
            "textContent": body,
        }
        try:
            with httpx.Client(timeout=20, transport=self._transport) as client:
                response = client.post(
                    self.URL,
                    json=payload,
                    headers={"api-key": self.api_key, "accept": "application/json"},
                )
        except httpx.HTTPError as exc:
            raise EmailError("The code could not be sent. Try again in a minute.") from exc
        if response.status_code not in (200, 201):
            # Brevo's error text can name the sender or key; keep it in the server log only.
            raise EmailError("The code could not be sent. Try again in a minute.")


def build_mailer(settings: Settings) -> Mailer:
    if settings.brevo_api_key and settings.email_from:
        return BrevoMailer(settings.brevo_api_key, settings.email_from)
    return SmtpMailer(settings)


CODE_PURPOSES = {
    "sign-up": ("Confirm your MindSync email", "sign-up"),
    "email verification": ("Confirm your MindSync email", "email verification"),
    "password reset": ("Your MindSync password reset code", "password reset"),
}


def code_email(purpose: str, code: str, ttl_minutes: int) -> tuple[str, str]:
    """The email that carries a 6-digit code. purpose is one of CODE_PURPOSES."""
    subject, label = CODE_PURPOSES[purpose]
    body = (
        f"Your MindSync {label} code is {code}.\n\n"
        f"It expires in {ttl_minutes} minutes and works once.\n\n"
        + (
            "If you did not ask to create a MindSync account, you can ignore this email. "
            "No account is created unless this code is entered."
            if purpose == "sign-up"
            else "If you did not ask for this, you can ignore this email. Your account is not changed."
        )
    )
    return subject, body
