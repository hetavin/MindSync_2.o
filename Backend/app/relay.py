"""The live connection for each device: file requests down to computers, and pushed
device-list updates to every device on the account.

Each device keeps one WebSocket open while MindSync runs on it. A phone's HTTP file
request is forwarded down a computer's socket with an id, and the reply comes back with
the same id. Pushes go to every socket of the account. Everything runs on one event loop.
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
        # device_id -> (account_id, socket)
        self._sockets: dict[str, tuple[str, Any]] = {}
        self._waiting: dict[str, tuple[str, asyncio.Future]] = {}

    def online(self, device_id: str) -> bool:
        return device_id in self._sockets

    def attach(self, device_id: str, account_id: str, socket: Any) -> None:
        # A newer connection from the same device replaces the older one.
        self._sockets[device_id] = (account_id, socket)

    def detach(self, device_id: str, socket: Any) -> None:
        entry = self._sockets.get(device_id)
        if entry is not None and entry[1] is socket:
            del self._sockets[device_id]

    async def drop(self, device_id: str) -> None:
        """Closes the device's connection, if it has one. Used when the device is removed."""
        entry = self._sockets.pop(device_id, None)
        if entry is None:
            return
        try:
            await entry[1].close(code=4403)
        except Exception:
            pass  # the connection was already gone; the device is out of the list either way

    def deliver(self, device_id: str, message: dict) -> None:
        """Hands a reply to the request waiting for it. Replies from any other device are ignored."""
        entry = self._waiting.get(str(message.get("id", "")))
        if entry is None:
            return
        owner, future = entry
        if owner == device_id and not future.done():
            future.set_result(message)

    async def call(self, device_id: str, op: str, args: dict, timeout: float) -> dict:
        entry = self._sockets.get(device_id)
        if entry is None:
            raise NotOnline()
        socket = entry[1]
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

    async def send(self, device_id: str, message: dict) -> bool:
        """Sends [message] to one device's open connection. False when the device is offline."""
        entry = self._sockets.get(device_id)
        if entry is None:
            return False
        try:
            await entry[1].send_json(message)
            return True
        except (RuntimeError, OSError):
            self.detach(device_id, entry[1])
            return False

    async def push(self, account_id: str, message: dict) -> None:
        """Sends [message] to every open connection of the account. A connection that fails is dropped."""
        targets = [(dev, sock) for dev, (acc, sock) in list(self._sockets.items()) if acc == account_id]
        for device_id, socket in targets:
            try:
                await socket.send_json(message)
            except (RuntimeError, OSError):
                self.detach(device_id, socket)
