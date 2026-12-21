"""Built-in tools. Every tool confines itself: files stay in the account workspace, network calls stay public."""

from __future__ import annotations

import asyncio
import ipaddress
import os
import socket
import uuid
from datetime import datetime, timezone
from pathlib import Path
from urllib.parse import urlparse

import httpx

from .errors import NotConfigured, PermanentError, TransientError
from .tools import Tool, ToolContext, ToolRegistry

MAX_WRITE_BYTES = 1024 * 1024
MAX_READ_BYTES = 64 * 1024
MAX_HTTP_BYTES = 256 * 1024
SERPAPI_URL = "https://serpapi.com/search.json"
# Tests replace this with an httpx.MockTransport so they never reach the network.
_TRANSPORT: httpx.BaseTransport | None = None


def _confine(root: Path, rel: object) -> Path:
    """Resolve a workspace-relative path. Refuses absolute paths, '..' and any path that leaves the workspace."""
    if not isinstance(rel, str) or not rel.strip():
        raise PermanentError("path must be a non-empty string")
    norm = rel.replace("\\", "/")
    if norm.startswith("/") or ":" in norm or "\x00" in norm:
        raise PermanentError("path must be relative to the workspace")
    if any(part in ("", ".", "..") for part in norm.split("/")):
        raise PermanentError("path contains an empty, '.' or '..' part")
    root.mkdir(parents=True, exist_ok=True)
    base = root.resolve()
    target = (base / norm).resolve()  # follows symlinks, so a link out of the workspace is caught here
    if target == base or base not in target.parents:
        raise PermanentError("path escapes the workspace")
    return target


async def fs_read(ctx: ToolContext, path: str, max_bytes: int = MAX_READ_BYTES) -> dict:
    target = _confine(ctx.workspace_root, path)
    if not target.is_file():
        raise PermanentError(f"no such file: {path}")
    limit = max(1, min(int(max_bytes), MAX_READ_BYTES))
    size = target.stat().st_size
    with target.open("rb") as handle:
        data = handle.read(limit)
    return {"path": path, "size": size, "text": data.decode("utf-8", errors="replace"), "truncated": size > len(data)}


async def fs_write(ctx: ToolContext, path: str, content: str) -> dict:
    data = content.encode("utf-8")
    if len(data) > MAX_WRITE_BYTES:
        raise PermanentError("content is larger than 1 MiB")
    target = _confine(ctx.workspace_root, path)
    target.parent.mkdir(parents=True, exist_ok=True)
    tmp = target.with_name(f".{target.name}.{uuid.uuid4().hex}.tmp")
    tmp.write_bytes(data)
    os.replace(tmp, target)  # never leaves a half-written file behind
    return {"path": path, "bytes": len(data)}


async def fs_delete(ctx: ToolContext, path: str) -> dict:
    target = _confine(ctx.workspace_root, path)
    if not target.is_file():
        raise PermanentError(f"no such file: {path}")
    target.unlink()
    return {"path": path, "deleted": True}


async def respond(ctx: ToolContext, answer: str, sources: list | None = None) -> dict:
    if len(answer) > 4000:
        raise PermanentError("answer is longer than 4000 characters")
    return {"answer": answer, "sources": list(sources or [])[:20]}


async def _assert_public(host: str, port: int) -> None:
    loop = asyncio.get_running_loop()
    try:
        infos = await loop.run_in_executor(None, socket.getaddrinfo, host, port, 0, socket.SOCK_STREAM)
    except socket.gaierror as exc:
        raise PermanentError("host name does not resolve") from exc
    for info in infos:
        ip = ipaddress.ip_address(info[4][0].split("%")[0])
        if ip.version == 6 and ip.ipv4_mapped is not None:
            ip = ip.ipv4_mapped
        if not ip.is_global:
            raise PermanentError("address is private, loopback, link-local or reserved")


async def http_get(ctx: ToolContext, url: str, max_bytes: int = MAX_HTTP_BYTES) -> dict:
    parsed = urlparse(url)
    if parsed.scheme not in ("http", "https") or not parsed.hostname:
        raise PermanentError("only http and https URLs with a host are allowed")
    port = parsed.port or (443 if parsed.scheme == "https" else 80)
    await _assert_public(parsed.hostname, port)
    try:
        async with httpx.AsyncClient(
            timeout=10.0, follow_redirects=False, headers={"User-Agent": "MindSync-engine/1"}
        ) as client:
            resp = await client.get(url)
    except httpx.TimeoutException as exc:
        raise TransientError("request timed out") from exc
    except httpx.HTTPError as exc:
        raise TransientError(f"network error: {type(exc).__name__}") from exc
    if resp.status_code >= 500:
        raise TransientError(f"server error {resp.status_code}")
    if 400 <= resp.status_code < 500:
        raise PermanentError(f"client error {resp.status_code}")
    content_type = resp.headers.get("content-type", "").split(";")[0].strip().lower()
    if resp.status_code < 300 and not (content_type.startswith("text/") or content_type == "application/json"):
        raise PermanentError(f"content type not allowed: {content_type or 'unknown'}")
    limit = max(1, min(int(max_bytes), MAX_HTTP_BYTES))
    body = resp.content
    return {
        "status": resp.status_code,
        "content_type": content_type,
        "location": resp.headers.get("location"),  # redirects are reported, never followed
        "text": body[:limit].decode("utf-8", errors="replace"),
        "truncated": len(body) > limit,
    }


async def web_search(ctx: ToolContext, query: str, max_results: int = 5) -> dict:
    if not ctx.search_key:
        raise NotConfigured("web search is not configured on this server")
    text = query.strip()
    if not text or len(text) > 200:
        raise PermanentError("query must be 1 to 200 characters")
    ctx.search_budget()  # raises PermanentError when the daily limit is used up
    count = max(1, min(10, int(max_results)))
    # The key is sent as a query parameter; error text below never echoes it.
    params = {"engine": "google", "q": text, "num": count, "api_key": ctx.search_key}
    try:
        async with httpx.AsyncClient(timeout=10.0, transport=_TRANSPORT) as client:
            resp = await client.get(SERPAPI_URL, params=params)
    except httpx.TimeoutException as exc:
        raise TransientError("search timed out") from exc
    except httpx.HTTPError as exc:
        raise TransientError(f"search network error: {type(exc).__name__}") from exc
    if resp.status_code in (401, 403, 429):
        raise PermanentError(f"search access or quota error {resp.status_code} (not retried)")
    if resp.status_code >= 500:
        raise TransientError(f"search server error {resp.status_code}")
    if resp.status_code != 200:
        raise PermanentError(f"search error {resp.status_code}")
    payload = resp.json()
    if payload.get("error"):
        raise PermanentError("search provider returned an error (not retried)")
    results = [
        {"title": item.get("title", ""), "url": item.get("link", ""), "snippet": item.get("snippet", "")}
        for item in (payload.get("organic_results") or [])[:count]
    ]
    total = int((payload.get("search_information") or {}).get("total_results", 0) or 0)
    return {
        "provider": "serpapi",
        "engine": "google",
        "results": results,
        "total_estimate": total,
        "retrieved_at": datetime.now(timezone.utc).isoformat(),
    }


def builtin_tools() -> list[Tool]:
    return [
        Tool("http.get", http_get, effect="read", required=("url",), optional=("max_bytes",), timeout_s=15,
             description="Fetch one public http(s) page as text. Only hosts on the account allowlist."),
        Tool("web.search", web_search, effect="read", required=("query",), optional=("max_results",), timeout_s=12,
             description="Search the web through the configured Google Custom Search engine."),
        Tool("fs.read", fs_read, effect="read", required=("path",), optional=("max_bytes",), timeout_s=5,
             description="Read a text file from the account workspace."),
        Tool("fs.write", fs_write, effect="write", required=("path", "content"), timeout_s=5,
             description="Write a text file inside the account workspace."),
        Tool("fs.delete", fs_delete, effect="destructive", required=("path",), timeout_s=5,
             description="Delete a file from the account workspace. Always needs approval."),
        Tool("respond", respond, effect="read", required=("answer",), optional=("sources",), timeout_s=2,
             description="Show an answer and its sources."),
    ]


def default_registry() -> ToolRegistry:
    return ToolRegistry(builtin_tools())
