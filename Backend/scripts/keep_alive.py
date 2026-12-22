"""Ping the MindSync backend health endpoint so the Render free web service stays awake.

Run by the Render cron job defined in render.yaml. Exits with status 1 when the
service does not answer with HTTP 200 after all attempts, so a failed run shows up
in the Render dashboard.

Environment:
    MINDSYNC_BACKEND_HOST  Host or URL of the web service, for example
                           mindsync-backend.onrender.com or https://mindsync-backend.onrender.com.
                           Filled in by render.yaml from the web service.
"""

import os
import sys
import time
import urllib.error
import urllib.request

HEALTH_PATH = "/v1/health"
ATTEMPTS = 3
# A free instance that was asleep can take close to a minute to wake up.
TIMEOUT_SECONDS = 60
RETRY_DELAY_SECONDS = 20


def health_url() -> str:
    host = os.environ.get("MINDSYNC_BACKEND_HOST", "").strip().rstrip("/")
    if not host:
        raise SystemExit("MINDSYNC_BACKEND_HOST is not set.")
    if not host.startswith(("http://", "https://")):
        host = "https://" + host
    return host + HEALTH_PATH


def ping(url: str) -> bool:
    for attempt in range(1, ATTEMPTS + 1):
        try:
            with urllib.request.urlopen(url, timeout=TIMEOUT_SECONDS) as response:
                if response.status == 200:
                    print(f"OK {url} (attempt {attempt})")
                    return True
                print(f"Attempt {attempt}: HTTP {response.status}")
        except (urllib.error.URLError, OSError) as error:
            print(f"Attempt {attempt}: {error}")
        if attempt < ATTEMPTS:
            time.sleep(RETRY_DELAY_SECONDS)
    return False


def main() -> int:
    url = health_url()
    return 0 if ping(url) else 1


if __name__ == "__main__":
    sys.exit(main())
