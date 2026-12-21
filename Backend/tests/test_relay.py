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
            relay.attach("pc", "acc", socket)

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
            relay.attach("pc", "acc", FakeSocket())
            await relay.call("pc", "drives", {}, timeout=0.05)

        with self.assertRaises(RelayTimeout):
            asyncio.run(scenario())

    def test_a_reply_from_another_computer_is_ignored(self):
        relay = Relay()

        async def scenario():
            socket = FakeSocket()
            relay.attach("pc", "acc", socket)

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
        relay.attach("pc", "acc", old)
        relay.attach("pc", "acc", new)  # a reconnect replaces the old connection
        relay.detach("pc", old)  # the old one closing late must not remove the new one
        self.assertTrue(relay.online("pc"))
        relay.detach("pc", new)
        self.assertFalse(relay.online("pc"))


class PushTests(unittest.TestCase):
    def test_a_push_reaches_only_devices_of_the_same_account(self):
        relay = Relay()
        mine_a, mine_b, theirs = FakeSocket(), FakeSocket(), FakeSocket()
        relay.attach("a", "acc-1", mine_a)
        relay.attach("b", "acc-1", mine_b)
        relay.attach("c", "acc-2", theirs)

        asyncio.run(relay.push("acc-1", {"type": "devices", "devices": []}))

        self.assertEqual(mine_a.sent, [{"type": "devices", "devices": []}])
        self.assertEqual(mine_b.sent, [{"type": "devices", "devices": []}])
        self.assertEqual(theirs.sent, [])

    def test_a_connection_that_fails_is_dropped_and_others_still_get_the_push(self):
        class BrokenSocket(FakeSocket):
            async def send_json(self, message):
                raise OSError("gone")

        relay = Relay()
        broken, good = BrokenSocket(), FakeSocket()
        relay.attach("a", "acc", broken)
        relay.attach("b", "acc", good)

        asyncio.run(relay.push("acc", {"type": "devices", "devices": []}))

        self.assertFalse(relay.online("a"))
        self.assertEqual(len(good.sent), 1)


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

    def test_a_phone_can_open_its_connection_so_it_shows_online(self):
        acc = self.account()
        phone = self.register(acc["headers"], "Phone", ["controller"])
        with self.client.websocket_connect(f"/v1/relay?device_id={phone['device_id']}",
                                           headers=acc["headers"]):
            pass

    def test_a_phone_is_still_refused_file_requests(self):
        acc = self.account()
        phone = self.register(acc["headers"], "Phone", ["controller"])
        res = self.client.post(f"/v1/devices/{phone['device_id']}/files",
                               headers=acc["headers"], json={"op": "drives"})
        self.assertEqual(res.status_code, 409)

    def test_a_pending_device_can_connect_to_learn_when_it_is_approved(self):
        acc = self.account()
        self.register(acc["headers"], "Owner PC", ["controller", "target"])
        pending = self.register(acc["headers"], "Second PC", ["controller", "target"])
        self.assertEqual(pending["status"], "pending")
        with self.client.websocket_connect(f"/v1/relay?device_id={pending['device_id']}",
                                           headers=acc["headers"]) as ws:
            first = ws.receive_json()
        self.assertEqual(first["type"], "devices")
        self.assertEqual({d["status"] for d in first["devices"]}, {"active", "pending"})

    def test_a_connection_is_sent_the_device_list_straight_away(self):
        acc = self.account()
        phone = self.register(acc["headers"], "Phone", ["controller"])
        with self.client.websocket_connect(f"/v1/relay?device_id={phone['device_id']}",
                                           headers=acc["headers"]) as ws:
            message = ws.receive_json()
        self.assertEqual(message["type"], "devices")
        names = [d["name"] for d in message["devices"]]
        self.assertIn("Phone", names)
        self.assertTrue(all("online" in d for d in message["devices"]))


if __name__ == "__main__":
    unittest.main()
