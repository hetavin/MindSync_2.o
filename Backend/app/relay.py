"""Carries requests from the phone to a computer over the computer's open WebSocket.

The computer keeps one WebSocket open while MindSync runs on it. The phone's HTTP
request is forwarded down that socket with an id, and the reply comes back with the
same id. Everything runs on one event loop, so a plain future per request is enough.
"""

from __future__ import annotations

import asyncio
import uuid
from typing import Any


class NotOnline(Exception):
    """The computer has no open connection."""


class RelayTimeout(Exception):
    """The computer did not answer in time."""


class Relay:
    def __init__(self) -> None:
        self._sockets: dict[str, Any] = {}
        self._waiting: dict[str, tuple[str, asyncio.Future]] = {}

    def online(self, device_id: str) -> bool:
        return device_id in self._sockets

    def attach(self, device_id: str, socket: Any) -> None:
        # A newer connection from the same computer replaces the older one.
        self._sockets[device_id] = socket

    def detach(self, device_id: str, socket: Any) -> None:
        if self._sockets.get(device_id) is socket:
            del self._sockets[device_id]

    def deliver(self, device_id: str, message: dict) -> None:
        """Hands a reply to the request waiting for it. Replies from any other computer are ignored."""
        entry = self._waiting.get(str(message.get("id", "")))
        if entry is None:
            return
        owner, future = entry
        if owner == device_id and not future.done():
            future.set_result(message)

    async def call(self, device_id: str, op: str, args: dict, timeout: float) -> dict:
        socket = self._sockets.get(device_id)
        if socket is None:
            raise NotOnline()
        request_id = uuid.uuid4().hex
        future = asyncio.get_running_loop().create_future()
        self._waiting[request_id] = (device_id, future)
        try:
            await socket.send_json({"id": request_id, "op": op, "args": args})
            return await asyncio.wait_for(future, timeout)
        except asyncio.TimeoutError as exc:
            raise RelayTimeout() from exc
        except (RuntimeError, OSError) as exc:
            # The socket closed while the request was being sent.
            raise NotOnline() from exc
        finally:
            self._waiting.pop(request_id, None)
