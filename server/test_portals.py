import hashlib
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
from urllib.parse import urlsplit
from uuid import uuid4

from werkzeug.security import generate_password_hash

from . import create_app, portals
from .common import db
from . import test_pet


class Studio(unittest.TestCase):
    ops = "https://ops.example.test"
    mem = "https://memory.example.test"
    api = "https://pet.example.test"

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        config = {k.upper() + "_HASH": generate_password_hash(k + "-test-secret", method="pbkdf2:sha256:1000")
                  for k in ("admin", "visitor", "preview")}
        self.app = create_app(dict(config, TESTING=True, DATABASE=str(Path(tmp.name) / "db"),
                                   OPS_HOST=urlsplit(self.ops).netloc, MEMORY_HOST=urlsplit(self.mem).netloc,
                                   API_HOST=urlsplit(self.api).netloc))
        self.owner, self.preview = str(uuid4()), str(uuid4())
        self.token = uuid4().hex
        with self.app.app_context():
            db().executemany("INSERT INTO devices(id,role,token_hash) VALUES(?,?,?)", [
                (self.owner, "visitor", hashlib.sha256(self.token.encode()).hexdigest()),
                (self.preview, "preview", uuid4().hex)])
        self.staff = self.app.test_client()
        self.guest = self.app.test_client()
        self.viz = self.app.test_client()
        self.assertEqual(self.admin("/login", {"password": "admin-test-secret"}).status_code, 200)
        for client, role in ((self.guest, "visitor"), (self.viz, "preview")):
            self.assertEqual(self.memory(client, "/login", {"passphrase": role + "-test-secret"}).status_code, 200)

    def admin(self, path, payload=None, method=None):
        return self.staff.open("/api/admin" + path, base_url=self.ops, method=method or ("POST" if payload is not None else "GET"),
                               headers={"Origin": self.ops}, json=payload)

    def memory(self, client, path, payload=None):
        return client.open("/api/memory" + path, base_url=self.mem, method="POST" if payload is not None else "GET",
                           headers={"Origin": self.mem}, json=payload)

    def test_pages_and_preview_have_different_access(self):
        anon = self.app.test_client()
        for host in (self.ops, self.mem):
            self.assertEqual(anon.get("/", base_url=host).status_code, 200)
        self.assertEqual(anon.get("/", base_url=self.api).status_code, 404)
        self.assertEqual(anon.get("/preview", base_url=self.ops).status_code, 401)
        self.assertEqual(self.staff.get("/preview", base_url=self.ops).headers["X-Frame-Options"], "SAMEORIGIN")
        self.assertEqual(self.guest.get("/assets/ops/ops.css", base_url=self.mem).status_code, 404)
        self.assertNotIn(b"/api/admin", self.guest.get("/", base_url=self.mem).data)
        self.assertNotIn(b"ops.example.test", self.guest.get("/", base_url=self.mem).data)
        for subpage in ("timeline", "keepsakes"):
            path = "/" + subpage
            self.assertIn(b'id="gate-form"', anon.get(path, base_url=self.mem).data)
            self.assertNotIn(b'id="gate-form"', self.guest.get(path, base_url=self.mem).data)
            self.assertEqual(self.staff.get(path, base_url=self.ops).status_code, 404)
            self.assertEqual(anon.get("/preview" + path, base_url=self.ops).status_code, 401)
            self.assertEqual(self.staff.get("/preview" + path, base_url=self.ops).headers["X-Frame-Options"], "SAMEORIGIN")

    def test_channel_and_receipt_are_explicit_and_deduplicated(self):
        draft = self.admin("/cms/draft", {"version": 0, "content": {"letter": {"title": "hello", "body": "hi"}}}, "PUT").json
        version = self.admin("/cms/publish", {"version": draft["version"]}).json["publishedVersion"]
        settings = self.admin("/notifications", dict(channel="bark", key="example-device-key", enabled=True), "PUT")
        self.assertEqual(settings.json["channels"]["bark"], {"enabled": True, "configured": True})
        self.assertNotIn(b"example-device-key", settings.data)
        with patch.object(portals, "deliver", return_value=True) as dispatch:
            self.assertEqual(self.memory(self.guest, "/content").status_code, 200)
            self.assertEqual(self.memory(self.viz, "/letter-receipt", {"version": version}).status_code, 403)
            self.assertEqual(self.memory(self.guest, "/letter-receipt", {"version": 0}).status_code, 409)
            dispatch.assert_not_called()
            for duplicate in (False, True):
                self.assertEqual(self.memory(self.guest, "/letter-receipt", {"version": version}).json["alreadyReceived"], duplicate)
            dispatch.assert_called_once()
        self.assertEqual(self.admin("/letter-receipts").json["receipts"][0]["count"], 1)

    def test_rotate_revokes_only_matching_role(self):
        self.assertEqual(self.admin("/memory-codes", {"role": "visitor", "passphrase": "preview-test-secret"}).status_code, 409)
        self.assertEqual(self.admin("/memory-codes", {"role": "visitor", "passphrase": "updated-test-secret"}).status_code, 200)
        self.assertEqual(self.memory(self.guest, "/session").status_code, 401)
        self.assertEqual(self.memory(self.viz, "/session").status_code, 200)
        self.assertEqual(self.memory(self.guest, "/login", {"passphrase": "visitor-test-secret"}).status_code, 401)
        self.assertEqual(self.memory(self.guest, "/login", {"passphrase": "updated-test-secret"}).status_code, 200)

    def test_device_maintenance_is_isolated_acknowledged_and_idempotent(self):
        path = "/devices/" + self.preview
        for target in (self.preview, self.owner):
            self.assertEqual(self.admin("/devices/" + target, {"primary": True, "name": "Mac"}, "PATCH").status_code, 200)
        rows = self.admin("/devices").json["devices"]
        self.assertEqual([d["id"] for d in rows if d["primary"]], [self.owner])
        action = dict(requestId=str(uuid4()), confirmed=True, action="previewLevel", level=5)
        self.assertEqual(self.admin("/devices/" + self.owner + "/adjust", action).status_code, 403)
        for status in (201, 200):
            self.assertEqual(self.admin(path + "/adjust", action).status_code, status)
        self.assertEqual(self.admin(path + "/adjust", dict(action, level=3)).status_code, 409)
        self.assertEqual(len(self.admin("/audit?deviceId=" + self.preview + "&action=adjust").json["events"]), 1)
        self.assertEqual(self.admin(path + "/gifts").json, {"gifts": []})
        with self.app.app_context():
            import json
            from . import pet
            data = json.loads(db().execute("SELECT pending_restore_json FROM devices WHERE id=?", (self.preview,)).fetchone()[0])
            incoming = dict(test_pet.PetRoutes.state(), **data)
            incoming["displayStage"] = data["actualStage"]
            self.assertEqual(pet.game_save(incoming), data)
            self.assertEqual(data["drawQuota"]["remaining"], 3)

    def test_presence_requires_device_owner_and_expires(self):
        headers = {"X-Pet-Token": self.token}
        def heartbeat():
            response = self.guest.post("/api/pet/heartbeat", base_url=self.api, headers=headers, json=test_pet.PetRoutes.state(110))
            self.assertEqual(response.status_code, 200)
        def profile():
            return next(d for d in self.admin("/devices").json["devices"] if d["id"] == self.owner)
        heartbeat()
        self.assertIsNone(profile()["online"])
        url = self.guest.get("/api/pet/status-sharing-url", base_url=self.api, headers=headers).json["url"]
        token = urlsplit(url).fragment.removeprefix("ticket=")
        choice = dict(ticket=token, enabled=True)
        self.assertEqual(self.guest.post("/api/pet/status-sharing", base_url=self.api, headers={"Origin": self.mem}, json=choice).status_code, 403)
        self.assertEqual(self.guest.post("/api/pet/status-sharing", base_url=self.api, headers={"Origin": self.api}, json=choice).status_code, 200)
        self.assertEqual(self.guest.post("/api/pet/status-sharing", base_url=self.api, headers={"Origin": self.api}, json=choice).status_code, 401)
        heartbeat()
        self.assertIs(profile()["online"], True)
        self.assertEqual(profile()["appVersion"], "1.0")
        with self.app.app_context():
            db().execute("UPDATE presence_grants SET expires=0")
        self.assertIsNone(profile()["online"])
        self.assertIsNone(profile()["lastSeen"])

    def test_only_shared_primary_level_changes_notify(self):
        headers = {"X-Pet-Token": self.token}
        def report(state):
            self.assertEqual(self.guest.post("/api/pet/heartbeat", base_url=self.api, headers=headers, json=state).status_code, 200)
        with patch.object(portals, "notify_enabled") as notify:
            self.admin("/devices/" + self.owner, {"primary": True}, "PATCH")
            report(test_pet.PetRoutes.state())
            report(dict(test_pet.PetRoutes.state(110), intimacy=100))
            notify.assert_not_called()
            with self.app.app_context():
                db().execute("INSERT INTO presence_grants(device_id,expires) VALUES(?,?)", (self.owner, 4_000_000_000))
            next_level = dict(test_pet.PetRoutes.state(110), level=4, intimacy=220, maxUnlockedLevel=4)
            report(next_level)
            report(next_level)
            notify.assert_called_once()
