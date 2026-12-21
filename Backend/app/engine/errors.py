"""Error types used by the engine and the API."""

from __future__ import annotations


class PlanError(Exception):
    """A plan failed static validation. `errors` lists every problem found."""

    def __init__(self, errors: list[str]) -> None:
        self.errors = list(errors)
        super().__init__("; ".join(self.errors))


class PermanentError(Exception):
    """Retrying cannot help: bad input, a 4xx response, a blocked address."""


class TransientError(Exception):
    """Worth retrying with backoff: network errors and 5xx responses."""


class NotConfigured(PermanentError):
    """The service a tool needs is not set up on this server."""


class NotFound(Exception):
    """The object does not exist for this account (other accounts get the same answer)."""


class Conflict(Exception):
    """The request conflicts with the current state (for example an already-decided approval)."""


class RateLimited(Exception):
    """A budget or rate limit was reached."""
