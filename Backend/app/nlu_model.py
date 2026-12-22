"""Optional thin NLU model: the `mindsync-thin-nlu` package, run offline on CPU.

It is a small trained classifier (MiniLM encoder plus heads), not a language model: it reads a typed command and
returns an intent, actions and entities. It does not generate text and it makes no network calls.

The package is installed separately (see README). When it is missing, or its weights fail to load, `parse`
returns None and callers fall back to their non-model path. Loading takes some seconds, so it happens once, on
first use, and the loaded model is shared by every request.
"""

from __future__ import annotations

import logging
import threading
from typing import Any

log = logging.getLogger("mindsync.nlu")


class ThinNluService:
    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._model: Any = None
        self._tried = False
        self.load_error: str | None = None

    def _load(self) -> Any:
        with self._lock:
            if not self._tried:
                self._tried = True
                try:
                    from thin_nlu import ThinNLU  # imported here so a missing package is not a startup error

                    self._model = ThinNLU()
                except Exception as exc:  # missing wheel, missing torch or transformers, or bad weights
                    self.load_error = type(exc).__name__
                    log.warning("thin NLU model not available: %s", self.load_error)
            return self._model

    def available(self) -> bool:
        return self._load() is not None

    def parse(self, text: str) -> dict[str, Any] | None:
        """The model's reading of `text`, or None when the model is not installed."""
        model = self._load()
        if model is None:
            return None
        raw = model.predict(text, full=True)
        return {
            "intent": raw.get("intent"),
            "actions": list(raw.get("actions") or []),
            "entities": dict(raw.get("entities") or {}),
            "out_of_scope": bool(raw.get("out_of_scope")),
            "confidence": round(float(raw.get("confidence") or 0.0), 3),
        }
