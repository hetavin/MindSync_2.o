"""Removing a device ends the logins that were registered with it and closes its live connection."""

import asyncio
import unittest

from app.relay import Relay
from tests.test_api import ApiTestCase


class ClosableSocket:
    def __init__(self) -> None:
        self.closed_with = None

    async def send_json(self, message: dict) -> None:
        pass

    async def close(self, code: int | None = None) -> None:
        self.closed_with = code


class DeviceRemovalTests(ApiTestCase):
    def register(self, headers, name, roles):
        res = self.client.post("/v1/devices", headers=headers, json={
            "name": name, "platform": "windows", "roles": roles,
        })
        self.assertEqual(res.status_code, 201, res.text)
        return res.json()

    def test_removing_a_device_ends_the_login_that_registered_it(self):
        owner = self.account("dana@example.com")
        self.register(owner["headers"], "Computer", ["controller", "target"])
        phone_headers = self.sign_in("dana@example.com")
        phone = self.register(phone_headers, "Phone", ["controller"])

        res = self.client.delete(f"/v1/devices/{phone['device_id']}", headers=owner["headers"])
        self.assertEqual(res.status_code, 204, res.text)
        self.assertEqual(self.client.get("/v1/me", headers=phone_headers).status_code, 401)
        self.assertEqual(self.client.get("/v1/me", headers=owner["headers"]).status_code, 200)

    def test_a_device_that_removes_itself_loses_its_own_login(self):
        owner = self.account("erin@example.com")
        laptop = self.register(owner["headers"], "Laptop", ["controller", "target"])

        res = self.client.delete(f"/v1/devices/{laptop['device_id']}", headers=owner["headers"])
        self.assertEqual(res.status_code, 204, res.text)
        self.assertEqual(self.client.get("/v1/me", headers=owner["headers"]).status_code, 401)

    def test_a_login_that_registered_no_device_is_not_ended_by_another_removal(self):
        owner = self.account("frank@example.com")
        computer = self.register(owner["headers"], "Computer", ["controller", "target"])
        spare_headers = self.sign_in("frank@example.com")

        res = self.client.delete(f"/v1/devices/{computer['device_id']}", headers=owner["headers"])
        self.assertEqual(res.status_code, 204, res.text)
        self.assertEqual(self.client.get("/v1/me", headers=spare_headers).status_code, 200)


class DropTests(unittest.TestCase):
    def test_dropping_a_device_closes_its_live_connection(self):
        relay = Relay()
        socket = ClosableSocket()
        relay.attach("device-1", "account-1", socket)

        asyncio.run(relay.drop("device-1"))

        self.assertEqual(socket.closed_with, 4403)
        self.assertFalse(relay.online("device-1"))

    def test_dropping_a_device_that_is_not_connected_does_nothing(self):
        asyncio.run(Relay().drop("nobody"))
