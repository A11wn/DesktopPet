import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from uuid import uuid4

from server import create_app
from server.common import db


class ChatTests(unittest.TestCase):
    def setUp(self):
        directory = self.enterContext(tempfile.TemporaryDirectory())
        self.app = create_app({"DATABASE": str(Path(directory) / "chat.sqlite3"), "TESTING": True})
        self.client = self.app.test_client()
        self.owner, self.other = str(uuid4()), str(uuid4())
        self.token = "test-device-token"
        with self.app.app_context():
            for owner, token in [(self.owner, self.token), (self.other, "other-test-token")]:
                db().execute("INSERT INTO devices(id, token_hash) VALUES (?, ?)",
                             (owner, hashlib.sha256(token.encode()).hexdigest()))
            db().commit()

    def send(self, token=None, **fields):
        return self.client.post("/api/pet/chat", base_url="https://pet-api.example.invalid",
                                json={"deviceId": self.owner, "message": "晚上好", **fields},
                                headers={"X-Pet-Token": token} if token else {})

    def unlock(self):
        with self.app.app_context():
            db().execute("UPDATE devices SET save_json=? WHERE id=?",
                         (json.dumps({"maxUnlockedLevel": 7}), self.owner))
            db().commit()

    def test_requires_bound_device_token(self):
        self.unlock()
        for token in [None, "unbound-token"]:
            with self.subTest(token=token):
                self.assertEqual(self.send(token).status_code, 401)

    def test_cannot_use_another_devices_unlock(self):
        self.unlock()
        self.assertEqual(self.send("other-test-token").status_code, 403)

    def test_server_decides_unlock(self):
        response = self.send(self.token, maxUnlockedLevel=7, level=7)
        self.assertEqual(response.status_code, 403)
        self.assertEqual(response.get_json()["error"], "chat_locked")

    def test_lv7_valid_message_returns_not_enabled(self):
        self.unlock()
        response = self.send(self.token)
        self.assertEqual(response.status_code, 503)
        self.assertEqual(response.get_json()["error"], "chat_not_enabled")
        self.assertNotIn("晚上好", response.get_data(as_text=True))

    def test_validates_message_before_reporting_not_enabled(self):
        self.unlock()
        for value in [None, ["hello"], "", "a" * 2001]:
            with self.subTest(value_type=type(value).__name__):
                self.assertEqual(self.send(self.token, message=value).status_code, 400)


if __name__ == "__main__":
    unittest.main()
