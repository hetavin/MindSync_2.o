"""Remote file requests: the relay between phone and computer, and the endpoints that use it."""

import asyncio
import unittest

from starlette.websockets import WebSocketDisconnect

from app.relay import NotOnline, Relay, RelayTimeout
from tests.test_api import PASSWORD, ApiTestCase


class FakeSocket:
    def __init__(self) -> None:
        self.sent: list[dict] = []

    async def send_json(self, message: dict) -> None:
        self.sent.append(message)


class RelayTests(unittest.TestCase):
    def test_a_reply_goes_back_to_the_request_that_asked(self):
        relay = Relay()

        async def scenario():
            socket = FakeSocket()
            relay.attach("pc", socket)

            async def computer():
                while not socket.sent:
                    await asyncio.sleep(0)
                request = socket.sent[0]
                relay.deliver("pc", {"id": request["id"], "ok": True, "result": {"entries": []}})

            task = asyncio.create_task(computer())
            reply = await relay.call("pc", "list", {"path": "C:\\"}, timeout=2)
            await task
            return reply, socket.sent[0]

        reply, request = asyncio.run(scenario())
        self.assertEqual(request["op"], "list")
        self.assertEqual(request["args"], {"path": "C:\\"})
        self.assertTrue(reply["ok"])

    def test_no_connection_means_not_online(self):
        relay = Relay()
        self.assertFalse(relay.online("pc"))
        with self.assertRaises(NotOnline):
            asyncio.run(relay.call("pc", "drives", {}, timeout=1))

    def test_a_silent_computer_times_out(self):
        relay = Relay()

        async def scenario():
            relay.attach("pc", FakeSocket())
            await relay.call("pc", "drives", {}, timeout=0.05)

        with self.assertRaises(RelayTimeout):
            asyncio.run(scenario())

    def test_a_reply_from_another_computer_is_ignored(self):
        relay = Relay()

        async def scenario():
            socket = FakeSocket()
            relay.attach("pc", socket)

            async def impostor():
                while not socket.sent:
                    await asyncio.sleep(0)
                relay.deliver("other-pc", {"id": socket.sent[0]["id"], "ok": True, "result": {}})

            task = asyncio.create_task(impostor())
            await relay.call("pc", "drives", {}, timeout=0.2)
            await task

        with self.assertRaises(RelayTimeout):
            asyncio.run(scenario())

    def test_detach_only_removes_the_connection_that_is_leaving(self):
        relay = Relay()
        old, new = FakeSocket(), FakeSocket()
        relay.attach("pc", old)
        relay.attach("pc", new)  # a reconnect replaces the old connection
        relay.detach("pc", old)  # the old one closing late must not remove the new one
        self.assertTrue(relay.online("pc"))
        relay.detach("pc", new)
        self.assertFalse(relay.online("pc"))


class FileEndpointTests(ApiTestCase):
    def register(self, headers, name, roles):
        res = self.client.post("/v1/devices", headers=headers, json={
            "name": name, "platform": "windows", "roles": roles,
        })
        self.assertEqual(res.status_code, 201, res.text)
        return res.json()

    def test_a_computer_that_is_not_a_share_target_refuses_file_requests(self):
        acc = self.account()
        phone = self.register(acc["headers"], "Phone", ["controller"])
        res = self.client.post(f"/v1/devices/{phone['device_id']}/files",
                               headers=acc["headers"], json={"op": "drives"})
        self.assertEqual(res.status_code, 409)

    def test_an_offline_computer_says_so(self):
        acc = self.account()
        pc = self.register(acc["headers"], "Work PC", ["controller", "target"])
        res = self.client.post(f"/v1/devices/{pc['device_id']}/files",
                               headers=acc["headers"], json={"op": "drives"})
        self.assertEqual(res.status_code, 409)
        self.assertIn("offline", res.json()["detail"])

    def test_listing_shows_the_online_state(self):
        acc = self.account()
        pc = self.register(acc["headers"], "Work PC", ["controller", "target"])
        devices = self.client.get("/v1/devices", headers=acc["headers"]).json()
        self.assertEqual([d["online"] for d in devices if d["device_id"] == pc["device_id"]], [False])

    def test_another_accounts_computer_is_not_found(self):
        owner = self.account("owner@example.com")
        pc = self.register(owner["headers"], "Owner PC", ["controller", "target"])
        other = self.account("other@example.com")
        res = self.client.post(f"/v1/devices/{pc['device_id']}/files",
                               headers=other["headers"], json={"op": "drives"})
        self.assertEqual(res.status_code, 404)

    def test_file_requests_need_a_session(self):
        res = self.client.post("/v1/devices/abc/files", json={"op": "drives"})
        self.assertEqual(res.status_code, 401)

    def test_the_op_must_be_drives_or_list(self):
        acc = self.account()
        pc = self.register(acc["headers"], "Work PC", ["controller", "target"])
        res = self.client.post(f"/v1/devices/{pc['device_id']}/files",
                               headers=acc["headers"], json={"op": "delete"})
        self.assertEqual(res.status_code, 422)

    def test_the_computer_socket_refuses_a_bad_token(self):
        acc = self.account()
        pc = self.register(acc["headers"], "Work PC", ["controller", "target"])
        with self.assertRaises(WebSocketDisconnect):
            with self.client.websocket_connect(f"/v1/relay?device_id={pc['device_id']}",
                                               headers={"Authorization": "Bearer nope"}):
                pass

    def test_a_phone_cannot_open_a_computer_socket(self):
        acc = self.account()
        phone = self.register(acc["headers"], "Phone", ["controller"])
        with self.assertRaises(WebSocketDisconnect):
            with self.client.websocket_connect(f"/v1/relay?device_id={phone['device_id']}",
                                               headers=acc["headers"]):
                pass


if __name__ == "__main__":
    unittest.main()
