"""Chat turns: decide what a typed message asks for. Nothing here generates text.

The thin NLU model names the intent. This module maps that intent to one of a few fixed outcomes:

  search    -> SerpAPI results (the existing web.search tool)
  weather   -> SerpAPI results for "weather in <city>"
  desktop   -> one tool call for the app to run through its own gate (open an allowlisted app, lock the screen)
  local_time-> the app shows the time from the device clock
  ask       -> a fixed question, when a required detail is missing
  refused   -> a fixed sentence: the action is not available from chat
  help      -> a fixed list of what the chat can do

Every sentence the user reads is a constant below, so no reply can be invented by a model.
"""

from __future__ import annotations

import re
from typing import Any

MAX_QUERY_CHARS = 200  # web.search refuses longer queries

# The model does not recognise "search for ...", so these plain prefixes are the search fallback.
_SEARCH_PREFIXES = ("search for ", "search ", "look up ", "google ", "find online ")

HELP_TEXT = (
    "I can search the web (try: search for tallest mountain), check the weather (try: weather in pune), "
    "open an app on this computer (try: open chrome) or lock it (try: lock my pc)."
)
MODEL_MISSING_TEXT = (
    "The language model is not installed on this server, so only web search works here. "
    "Try: search for tallest mountain."
)
NOT_YET_TEXT = "I understood that as \"{intent}\", but I cannot do that from chat yet."
REFUSED_TEXT = {
    "delete_file": "Deleting files is not available from chat. It needs an approval step first.",
    "shutdown_device": "Shutting down the computer is not available from chat. It needs an approval step first.",
    "restart_device": "Restarting the computer is not available from chat. It needs an approval step first.",
    "send_email": "Sending email is not available from chat yet.",
    "send_message": "Sending messages is not available from chat yet.",
    "call_contact": "Calling is not available from chat yet.",
}


PLAN_VERSION = "1"  # the same plan format the execution engine runs (see the design document)


def plan_for(decision: dict[str, Any]) -> dict[str, Any] | None:
    """The plan JSON for a decision that runs something. The app shows this exact object and runs it."""
    kind = decision["kind"]
    if kind == "search":
        query = decision["query"]
        return {"plan_version": PLAN_VERSION, "goal": f'Search the web for "{query}"'[:300],
                "steps": [{"id": "s1", "tool": "web.search", "args": {"query": query, "max_results": 5}}]}
    if kind == "desktop":
        action = decision["action"]
        return {"plan_version": PLAN_VERSION, "goal": action["title"][:300],
                "steps": [{"id": "s1", "tool": action["tool"], "args": action["args"]}]}
    return None


def _clean(text: str) -> str:
    return " ".join(text.split()).strip(" .?!")


def _search_query(text: str) -> str | None:
    """The query after a search prefix, or None when the text has no such prefix."""
    lower = text.lower()
    for prefix in _SEARCH_PREFIXES:
        if lower.startswith(prefix):
            query = _clean(text[len(prefix):])
            return query[:MAX_QUERY_CHARS] or None
    return None


def decide(text: str, parse: dict[str, Any] | None) -> dict[str, Any]:
    """Map a message and the model's reading (None when the model is not installed) to one outcome."""
    cleaned = _clean(text)
    if parse is None:
        query = _search_query(cleaned)
        if query:
            return {"kind": "search", "query": query}
        return {"kind": "help", "text": MODEL_MISSING_TEXT}

    intent = parse.get("intent") or "unknown"
    entities = parse.get("entities") or {}

    if intent == "web_search":
        query = _clean(str(entities.get("query") or ""))[:MAX_QUERY_CHARS] or _search_query(cleaned) or cleaned[:MAX_QUERY_CHARS]
        return {"kind": "search", "query": query}

    if intent == "get_weather":
        city = _clean(str(entities.get("city") or ""))[:80]
        if not city:
            return {"kind": "ask", "text": "Which city should I check the weather for?"}
        return {"kind": "search", "query": f"weather in {city}"}

    if intent == "open_app":
        app = _clean(str(entities.get("app") or ""))[:60]
        if not app:
            return {"kind": "ask", "text": "Which app should I open?"}
        return {"kind": "desktop", "text": f"Opening {app} on this computer.",
                "action": {"tool": "app.open", "args": {"name": app}, "title": f"Open {app}"}}

    if intent == "lock_screen":
        # system.lock requires confirm=true in the engine's tool definition.
        return {"kind": "desktop", "text": "Locking this computer.",
                "action": {"tool": "system.lock", "args": {"confirm": True}, "title": "Lock this computer"}}

    if intent == "get_time_date":
        return {"kind": "local_time"}

    if intent in REFUSED_TEXT:
        return {"kind": "refused", "text": REFUSED_TEXT[intent]}

    if intent == "unknown" or parse.get("out_of_scope"):
        query = _search_query(cleaned)
        if query:
            return {"kind": "search", "query": query}
        return {"kind": "help", "text": HELP_TEXT}

    return {"kind": "refused", "text": NOT_YET_TEXT.format(intent=re.sub(r"_", " ", intent))}
