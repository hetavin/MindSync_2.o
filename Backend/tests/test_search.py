"""web.search through SerpAPI. The network is replaced with a mock transport."""

import asyncio
import tempfile
import unittest
from pathlib import Path

import httpx

from app.engine import tools_builtin
from app.engine.errors import NotConfigured, PermanentError, TransientError
from app.engine.tools import ToolContext


def run_search(handler, key="test-key", query="mountains", max_results=5):
    tools_builtin._TRANSPORT = httpx.MockTransport(handler)
    try:
        ctx = ToolContext(account_id="a1", workspace_root=Path(tempfile.gettempdir()), search_key=key)
        return asyncio.run(tools_builtin.web_search(ctx, query, max_results))
    finally:
        tools_builtin._TRANSPORT = None


class WebSearchTests(unittest.TestCase):
    def test_success_maps_organic_results(self):
        seen = {}

        def handler(request: httpx.Request) -> httpx.Response:
            seen.update(request.url.params)
            return httpx.Response(200, json={
                "organic_results": [
                    {"position": 1, "title": "Everest", "link": "https://example.com/e", "snippet": "Highest."},
                    {"position": 2, "title": "K2", "link": "https://example.com/k", "snippet": "Second."},
                ],
                "search_information": {"total_results": 1234},
            })

        out = run_search(handler, max_results=2)
        self.assertEqual(seen["engine"], "google")
        self.assertEqual(seen["q"], "mountains")
        self.assertEqual(seen["api_key"], "test-key")
        self.assertEqual(seen["num"], "2")
        self.assertEqual(out["provider"], "serpapi")
        self.assertEqual(out["results"][0], {"title": "Everest", "url": "https://example.com/e", "snippet": "Highest."})
        self.assertEqual(len(out["results"]), 2)
        self.assertEqual(out["total_estimate"], 1234)

    def test_results_are_capped_at_the_requested_count(self):
        items = [{"title": str(i), "link": f"https://e.com/{i}", "snippet": ""} for i in range(8)]
        out = run_search(lambda r: httpx.Response(200, json={"organic_results": items}), max_results=3)
        self.assertEqual(len(out["results"]), 3)

    def test_not_configured_without_a_key(self):
        with self.assertRaises(NotConfigured):
            run_search(lambda r: httpx.Response(200, json={}), key=None)

    def test_invalid_key_or_quota_is_permanent(self):
        for status in (401, 403, 429):
            with self.subTest(status=status):
                with self.assertRaises(PermanentError):
                    run_search(lambda r, s=status: httpx.Response(s, json={"error": "nope"}))

    def test_server_error_is_transient(self):
        with self.assertRaises(TransientError):
            run_search(lambda r: httpx.Response(503, json={}))

    def test_error_in_a_200_body_is_permanent_and_hides_the_key(self):
        def handler(request):
            return httpx.Response(200, json={"error": "Invalid API key. Your API key is test-key."})

        with self.assertRaises(PermanentError) as caught:
            run_search(handler)
        self.assertNotIn("test-key", str(caught.exception))


if __name__ == "__main__":
    unittest.main()
