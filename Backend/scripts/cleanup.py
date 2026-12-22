"""Delete old log rows now. The rules are in app/cleanup.py.

Run from the Backend folder:
    python -m scripts.cleanup
"""

from app.cleanup import run_cleanup
from app.config import load_settings
from app.store import Store


def main() -> int:
    settings = load_settings()
    store = Store(settings.db_path, database_url=settings.database_url, schema=settings.database_schema)
    removed = run_cleanup(store)
    print("Removed:", removed or "nothing")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
