"""Server settings. Read from environment variables, with safe defaults."""

from __future__ import annotations

import os
from dataclasses import dataclass
from pathlib import Path

BACKEND_DIR = Path(__file__).resolve().parent.parent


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
    signin_max_failures: int = 5       # failed sign-ins allowed inside the window
    signin_window_s: float = 900.0
    google_cse_key: str | None = None
    google_cse_cx: str | None = None
    policy_path: Path = BACKEND_DIR / "app" / "policy_rules.json"

    @property
    def workspaces_dir(self) -> Path:
        return self.data_dir / "workspaces"


def load_settings(data_dir: str | os.PathLike | None = None) -> Settings:
    root = Path(data_dir or os.environ.get("MINDSYNC_DATA_DIR") or BACKEND_DIR / "data").resolve()
    root.mkdir(parents=True, exist_ok=True)
    return Settings(
        data_dir=root,
        db_path=root / "mindsync.db",
        google_cse_key=os.environ.get("MINDSYNC_GOOGLE_CSE_KEY") or None,
        google_cse_cx=os.environ.get("MINDSYNC_GOOGLE_CSE_CX") or None,
    )
