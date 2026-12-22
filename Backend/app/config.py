"""Server settings. Read from environment variables, with safe defaults."""

from __future__ import annotations

import os
from dataclasses import dataclass, field
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parent.parent
APP_PLATFORMS = ("windows", "macos", "linux", "android", "ios")


@dataclass(frozen=True)
class Settings:
    data_dir: Path
    db_path: Path
    session_ttl_s: float = 30 * 24 * 3600
    max_wall_s: float = 300.0          # wall-time budget per run (waiting for approval does not count)
    max_steps: int = 50                # budget: steps per plan
    parallel_steps: int = 4            # budget: steps running at the same time
    daily_run_limit: int = 200         # runs per account per UTC day
    daily_search_limit: int = 100      # web searches per account per UTC day
    approval_ttl_s: float = 300.0      # an approval nobody answers expires (denial)
    signin_max_failures: int = 10      # failed attempts (password or code) allowed per email inside the window
    signin_window_s: float = 900.0
    serpapi_key: str | None = None      # SerpAPI key, used by the web.search tool
    code_ttl_s: float = 600.0           # emailed code lifetime
    code_resend_s: float = 60.0         # minimum wait between codes for one account
    code_max_attempts: int = 5          # wrong tries before a new code is needed
    smtp_host: str | None = None        # e.g. smtp.gmail.com
    smtp_port: int = 587
    smtp_user: str | None = None
    smtp_password: str | None = None
    smtp_from: str | None = None
    smtp_starttls: bool = True          # False only for a local test server
    brevo_api_key: str | None = None    # Brevo HTTPS API key; preferred over SMTP when set
    email_from: str | None = None       # sender address verified in Brevo
    database_url: str | None = None    # PostgreSQL URL; None means SQLite at db_path
    database_schema: str | None = None  # tests only: isolates each test's PostgreSQL tables
    policy_path: Path = BACKEND_DIR / "app" / "policy_rules.json"
    app_latest: dict[str, str] = field(default_factory=dict)    # newest released version per platform
    app_download: dict[str, str] = field(default_factory=dict)  # where to download it, per platform
    # Google (Cloud Console > APIs & Services > Credentials). One Web application OAuth client serves
    # both sign-in and the Workspace connection. Unset means the Google routes answer 503.
    google_client_id: str | None = None
    google_client_secret: str | None = None
    google_redirect_uri: str = "http://localhost:8000/v1/auth/google/callback"  # sign-in callback Google redirects to
    google_integrations_redirect_uri: str | None = None  # Workspace connect callback; derived from the above when empty
    # Key material for encrypting stored Google tokens (any string of 32+ characters). Unset means the Workspace
    # connect is refused, because a token must never be stored in clear text.
    encryption_key: str | None = None
    # Firebase Cloud Messaging (HTTP v1) for push notifications. Unset means pushes are skipped, not failed.
    fcm_project_id: str | None = None
    fcm_service_account_json: str | None = None   # the service account JSON itself
    fcm_service_account_file: str | None = None   # or a path to that JSON file

    @property
    def google_enabled(self) -> bool:
        return bool(self.google_client_id)

    @property
    def google_workspace_enabled(self) -> bool:
        return bool(self.google_client_id and self.google_client_secret and self.encryption_key)

    @property
    def fcm_enabled(self) -> bool:
        return bool(self.fcm_project_id and (self.fcm_service_account_json or self.fcm_service_account_file))

    @property
    def workspaces_dir(self) -> Path:
        return self.data_dir / "workspaces"


ENV_FILE = BACKEND_DIR / ".env"


def load_env_file(path: Path = ENV_FILE) -> None:
    """Read KEY=VALUE lines from a .env file into os.environ.

    Values already set in the real environment win, so Render's dashboard
    settings override the file. A missing file is not an error.
    """
    if not path.is_file():
        return
    for raw in path.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if line.startswith("export "):
            line = line[len("export "):].strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, _, value = line.partition("=")
        value = value.strip()
        if len(value) >= 2 and value[0] == value[-1] and value[0] in "\"'":
            value = value[1:-1]
        os.environ.setdefault(key.strip(), value)


def load_settings(data_dir: str | os.PathLike | None = None) -> Settings:
    load_env_file()
    root = Path(data_dir or os.environ.get("MINDSYNC_DATA_DIR") or BACKEND_DIR / "data").resolve()
    root.mkdir(parents=True, exist_ok=True)
    return Settings(
        data_dir=root,
        db_path=root / "mindsync.db",
        serpapi_key=os.environ.get("MINDSYNC_SERPAPI_KEY") or None,
        smtp_host=os.environ.get("MINDSYNC_SMTP_HOST") or None,
        smtp_port=int(os.environ.get("MINDSYNC_SMTP_PORT") or 587),
        smtp_user=os.environ.get("MINDSYNC_SMTP_USER") or None,
        smtp_password=os.environ.get("MINDSYNC_SMTP_PASSWORD") or None,
        smtp_from=os.environ.get("MINDSYNC_SMTP_FROM") or None,
        smtp_starttls=(os.environ.get("MINDSYNC_SMTP_STARTTLS", "true").lower() != "false"),
        brevo_api_key=os.environ.get("BREVO_API_KEY") or None,
        email_from=os.environ.get("EMAIL_FROM") or None,
        database_url=os.environ.get("DATABASE_URL") or None,
        google_client_id=os.environ.get("GOOGLE_CLIENT_ID") or None,
        google_client_secret=os.environ.get("GOOGLE_CLIENT_SECRET") or None,
        google_redirect_uri=os.environ.get("GOOGLE_REDIRECT_URI") or "http://localhost:8000/v1/auth/google/callback",
        google_integrations_redirect_uri=os.environ.get("GOOGLE_INTEGRATIONS_REDIRECT_URI") or None,
        encryption_key=os.environ.get("MINDSYNC_ENCRYPTION_KEY") or None,
        fcm_project_id=os.environ.get("FCM_PROJECT_ID") or None,
        fcm_service_account_json=os.environ.get("FCM_SERVICE_ACCOUNT_JSON") or None,
        fcm_service_account_file=os.environ.get("FCM_SERVICE_ACCOUNT_FILE") or None,
        app_latest={p: v for p in APP_PLATFORMS if (v := os.environ.get(f"MINDSYNC_APP_LATEST_{p.upper()}"))},
        app_download={p: v for p in APP_PLATFORMS if (v := os.environ.get(f"MINDSYNC_APP_URL_{p.upper()}"))},
    )
