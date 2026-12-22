"""Chat: the NLU reading becomes one fixed outcome. SerpAPI is replaced with a mock transport, and the NLU with a fake."""

import sys
import unittest
from unittest import mock

import httpx
from fastapi.testclient import TestClient

from app import chat
from app.engine import tools_builtin
from app.main import create_app
from app.nlu_model import ThinNluService
from tests import test_api as api  # the sign-in fixture; referenced by module so its tests are not run twice


def reading(intent, entities=None, out_of_scope=False, actions=None):
    return {"intent": intent, "actions": actions or [intent], "entities": entities or {},
            "out_of_scope": out_of_scope, "confidence": 0.9}


class FakeNlu:
    def __init__(self, parsed):
        self.parsed = parsed
        self.seen = []

    def parse(self, text):
        self.seen.append(text)
        return self.parsed


def organic_handler(seen):
    def handler(request: httpx.Request) -> httpx.Response:
        seen.append(dict(request.url.params))
        return httpx.Response(200, json={
            "organic_results": [
                {"position": 1, "title": "Result one", "link": "https://example.com/1", "snippet": "First."},
            ],
            "search_information": {"total_results": 1},
        })
    return handler


class DecideTests(unittest.TestCase):
    def test_web_search_intent_uses_the_model_query(self):
        out = chat.decide("google best laptops", reading("web_search", {"query": "best laptops"}))
        self.assertEqual(out, {"kind": "search", "query": "best laptops"})

    def test_search_prefix_works_when_the_model_says_unknown(self):
        out = chat.decide("search for tallest mountain in the world", reading("unknown", out_of_scope=True))
        self.assertEqual(out, {"kind": "search", "query": "tallest mountain in the world"})

    def test_search_prefix_works_without_the_model(self):
        self.assertEqual(chat.decide("search for tallest mountain", None),
                         {"kind": "search", "query": "tallest mountain"})

    def test_weather_needs_a_city_and_searches_with_it(self):
        self.assertEqual(chat.decide("weather", reading("get_weather", {})),
                         {"kind": "ask", "text": "Which city should I check the weather for?"})
        self.assertEqual(chat.decide("weather in pune", reading("get_weather", {"city": "pune"})),
                         {"kind": "search", "query": "weather in pune"})

    def test_open_app_becomes_one_app_open_action(self):
        out = chat.decide("open chrome", reading("open_app", {"app": "chrome"}))
        self.assertEqual(out["kind"], "desktop")
        self.assertEqual(out["action"], {"tool": "app.open", "args": {"name": "chrome"}, "title": "Open chrome"})

    def test_open_app_without_an_app_asks(self):
        self.assertEqual(chat.decide("open", reading("open_app", {}))["kind"], "ask")

    def test_lock_becomes_system_lock(self):
        out = chat.decide("lock my pc", reading("lock_screen"))
        self.assertEqual(out["action"], {"tool": "system.lock", "args": {"confirm": True}, "title": "Lock this computer"})

    def test_destructive_intents_are_refused_not_run(self):
        out = chat.decide("delete the file report.txt", reading("delete_file", {"filename": "report.txt"}))
        self.assertEqual(out["kind"], "refused")
        self.assertIn("not available from chat", out["text"])
        self.assertNotIn("action", out)

    def test_unrecognised_intents_are_refused_rather_than_guessed(self):
        out = chat.decide("make a folder called reports", reading("create_folder", {"folder": "reports"}))
        self.assertEqual(out, {"kind": "refused", "text": chat.NOT_YET_TEXT.format(intent="create folder")})

    def test_unknown_text_gets_the_fixed_help(self):
        out = chat.decide("tell me a joke", reading("unknown", out_of_scope=True))
        self.assertEqual(out, {"kind": "help", "text": chat.HELP_TEXT})

    def test_no_model_and_no_prefix_explains_the_missing_model(self):
        self.assertEqual(chat.decide("open chrome", None), {"kind": "help", "text": chat.MODEL_MISSING_TEXT})

    def test_time_is_answered_on_the_device(self):
        self.assertEqual(chat.decide("what time is it", reading("get_time_date")), {"kind": "local_time"})

    def test_long_queries_are_cut_to_the_search_limit(self):
        out = chat.decide("search for " + "x" * 300, None)
        self.assertEqual(len(out["query"]), chat.MAX_QUERY_CHARS)


class ThinNluServiceTests(unittest.TestCase):
    def test_missing_package_means_unavailable_not_a_crash(self):
        with mock.patch.dict(sys.modules, {"thin_nlu": None}):
            svc = ThinNluService()
            self.assertFalse(svc.available())
            self.assertIsNone(svc.parse("open chrome"))
            self.assertIn(svc.load_error, ("ImportError", "ModuleNotFoundError"))  # the exact class depends on Python


class ChatHttpTests(api.ApiTestCase):
    overrides = {"serpapi_key": "test-key", "daily_search_limit": 2}

    def setUp(self):
        super().setUp()
        self.client.close()
        self.nlu = FakeNlu(None)
        self.client = TestClient(create_app(self.settings, mailer=self.mailer, nlu=self.nlu))
        self.searches = []
        tools_builtin._TRANSPORT = httpx.MockTransport(organic_handler(self.searches))
        self.addCleanup(setattr, tools_builtin, "_TRANSPORT", None)
        self.headers = self.account()["headers"]

    def say(self, text, parsed):
        self.nlu.parsed = parsed
        res = self.client.post("/v1/chat", json={"text": text}, headers=self.headers)
        self.assertEqual(res.status_code, 200, res.text)
        return res.json()

    def test_search_returns_serpapi_results(self):
        out = self.say("google best laptops", reading("web_search", {"query": "best laptops"}))
        self.assertEqual(out["reply"]["kind"], "results")
        self.assertEqual(out["reply"]["query"], "best laptops")
        self.assertEqual(out["reply"]["results"][0]["url"], "https://example.com/1")
        self.assertEqual(out["plan"]["plan_version"], "1")
        self.assertEqual(out["plan"]["steps"], [{"id": "s1", "tool": "web.search",
                                                 "args": {"query": "best laptops", "max_results": 5}}])
        self.assertEqual(self.searches[0]["q"], "best laptops")
        self.assertEqual(self.searches[0]["engine"], "google")
        self.assertEqual(out["nlu"], {"available": True, "intent": "web_search", "actions": ["web_search"],
                                      "confidence": 0.9})

    def test_weather_searches_for_the_city(self):
        out = self.say("weather in pune", reading("get_weather", {"city": "pune"}))
        self.assertEqual(out["reply"]["kind"], "results")
        self.assertEqual(self.searches[0]["q"], "weather in pune")

    def test_open_app_returns_one_action_and_runs_no_search(self):
        out = self.say("open chrome", reading("open_app", {"app": "chrome"}))
        self.assertEqual(out["reply"]["kind"], "desktop")
        self.assertEqual(out["plan"]["plan_version"], "1")
        self.assertEqual(out["plan"]["steps"], [{"id": "s1", "tool": "app.open", "args": {"name": "chrome"}}])
        self.assertEqual(self.searches, [])

    def test_lock_returns_the_system_lock_action(self):
        out = self.say("lock my pc", reading("lock_screen"))
        self.assertEqual(out["plan"]["steps"], [{"id": "s1", "tool": "system.lock", "args": {"confirm": True}}])

    def test_without_the_model_search_still_works(self):
        out = self.client.post("/v1/chat", json={"text": "search for mountains"}, headers=self.headers).json()
        self.assertEqual(out["reply"]["kind"], "results")
        self.assertFalse(out["nlu"]["available"])
        self.assertEqual(out["plan"]["steps"][0]["tool"], "web.search")

    def test_without_the_model_desktop_commands_are_not_guessed(self):
        out = self.client.post("/v1/chat", json={"text": "open chrome"}, headers=self.headers).json()
        self.assertEqual(out["reply"]["kind"], "help")
        self.assertIsNone(out["plan"])

    def test_the_daily_search_limit_is_enforced_in_chat(self):
        for _ in range(2):
            self.say("search for mountains", None)
        out = self.say("search for rivers", None)
        self.assertEqual(out["reply"]["kind"], "text")
        self.assertIn("daily web search limit", out["reply"]["text"])
        self.assertEqual(len(self.searches), 2)

    def test_chat_needs_a_session(self):
        res = self.client.post("/v1/chat", json={"text": "open chrome"})
        self.assertEqual(res.status_code, 401)

    def test_empty_message_is_rejected(self):
        res = self.client.post("/v1/chat", json={"text": ""}, headers=self.headers)
        self.assertEqual(res.status_code, 422)


class ChatWithoutSerpApiKeyTests(api.ApiTestCase):
    overrides = {"serpapi_key": None}  # never let this test reach the real SerpAPI, even if the environment has a key

    def setUp(self):
        super().setUp()
        self.client.close()
        self.client = TestClient(create_app(self.settings, mailer=self.mailer, nlu=FakeNlu(None)))
        self.headers = self.account()["headers"]

    def test_search_says_it_is_not_set_up(self):
        out = self.client.post("/v1/chat", json={"text": "search for mountains"}, headers=self.headers).json()
        self.assertEqual(out["reply"], {"kind": "text", "text": "Web search is not set up on this server yet."})


if __name__ == "__main__":
    unittest.main()
