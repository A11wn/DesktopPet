import hashlib
import secrets
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from unittest.mock import patch
from uuid import uuid4

from werkzeug.security import generate_password_hash

from . import create_app, pairing
from .common import db
from .manage import init_access
from .pairing import digest


class PairingTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.auto_code = secrets.token_urlsafe(32)
        self.config = {"TESTING": True, "DATABASE": str(self.directory / "test.db"),
                       "AUTO_PAIR_HASH": digest(self.auto_code)}
        self.app = create_app(self.config)
        self.url = "https://pet-api.example.invalid"
        self.code = secrets.token_urlsafe(32)
        self.token = secrets.token_urlsafe(32)
        self.owner = str(uuid4())
        with self.app.app_context():
            db().execute("INSERT INTO invitations VALUES (?, 'preview', 4102444800)", (digest(self.code),))

    def pair(self, code, token, owner, consent=True, *, auto=False, **fields):
        field = "autoPairCode" if auto else "inviteCode"
        return self.app.test_client().post("/api/pet/pair", base_url=self.url, headers={"X-Pet-Token": token},
            json={"enableCloudSave": consent, field: code, "deviceId": owner, **fields})

    def test_consent_binding_and_retry(self):
        self.assertEqual(self.pair(self.code, self.token, self.owner, False).status_code, 400)
        self.assertEqual(self.pair(self.code, self.token, self.owner).status_code, 201)
        self.assertEqual(self.pair(self.code, self.token, self.owner).status_code, 200)
        self.assertEqual(self.pair(self.code, secrets.token_urlsafe(32), self.owner).status_code, 403)
        self.assertEqual(self.pair(self.code, secrets.token_urlsafe(32), str(uuid4())).status_code, 403)
        with self.app.app_context():
            row = db().execute("SELECT token_hash,role FROM devices").fetchone()
            self.assertEqual(tuple(row), (hashlib.sha256(self.token.encode()).hexdigest(), "preview"))

    def test_concurrent_invitation_consumption(self):
        def register(_):
            return self.pair(self.code, secrets.token_urlsafe(32), str(uuid4())).status_code
        with ThreadPoolExecutor(2) as executor:
            self.assertEqual(sorted(executor.map(register, [0, 1])), [201, 403])

    def test_reusable_code_registers_independent_visitors_after_restart_and_one_year(self):
        # Registration does not accept the client's choice of privilege.
        with patch("server.pairing.time.time", return_value=2000000000):
            first = self.pair(self.auto_code, self.token, self.owner, auto=True, role="admin")
        self.assertEqual((first.status_code, first.json), (201, {"deviceId": self.owner, "paired": True}))
        self.app = create_app(self.config)
        second_id, second_token = str(uuid4()), secrets.token_urlsafe(32)
        with patch("server.pairing.time.time", return_value=2000000000 + 365 * 86400):
            self.assertEqual(self.pair(self.auto_code, second_token, second_id, auto=True).status_code, 201)
        with self.app.app_context():
            devices = db().execute("SELECT id,role,token_hash FROM devices").fetchall()
            self.assertEqual({tuple(row) for row in devices},
                             {(self.owner, "visitor", digest(self.token)), (second_id, "visitor", digest(second_token))})
            self.assertEqual(db().execute("SELECT code_hash FROM invitations").fetchall()[0][0], digest(self.code))
        wrong_device = self.app.test_client().get("/api/pet/memory-url", base_url=self.url,
                                                  headers={"X-Pet-Token": self.auto_code})
        self.assertEqual(wrong_device.status_code, 401)
        no_admin = self.app.test_client().get("/api/admin/session", base_url="https://studio.example.invalid",
                                              headers={"X-Pet-Token": self.token})
        self.assertEqual(no_admin.status_code, 401)

    def test_public_registration_needs_admin_recognition_for_private_memories(self):
        self.assertEqual(self.pair(self.auto_code, self.token, self.owner, auto=True).status_code, 201)
        client = self.app.test_client()
        ops = "https://studio.example.invalid"
        self.app.config["ADMIN_HASH"] = generate_password_hash("test-password", method="pbkdf2:sha256:1000")

        def ticket():
            return client.get("/api/pet/memory-url", base_url=self.url, headers={"X-Pet-Token": self.token})

        def edit(fields):
            return client.patch("/api/admin/devices/" + self.owner, base_url=ops, headers={"Origin": ops}, json=fields)

        with self.app.app_context():
            db().execute("UPDATE devices SET save_json=? WHERE id=?", ('{"maxUnlockedLevel":7}', self.owner))
        self.assertEqual(ticket().status_code, 403)
        with self.app.app_context():
            self.assertEqual(db().execute("SELECT count(*) FROM access_tickets").fetchone()[0], 0)
        self.assertEqual(edit({"primary": True}).status_code, 401)
        login = client.post("/api/admin/login", base_url=ops, headers={"Origin": ops}, json={"password": "test-password"})
        self.assertEqual(login.status_code, 200)
        self.assertEqual(edit({"primary": True}).status_code, 200)
        self.assertEqual(ticket().status_code, 200)
        self.assertEqual(edit({"primary": False}).status_code, 200)
        self.assertEqual(ticket().status_code, 403)
        self.assertEqual(edit({"role": "preview"}).status_code, 200)
        self.assertEqual(ticket().status_code, 200)

    def test_private_visitor_invitation_keeps_existing_memory_access(self):
        with self.app.app_context():
            db().execute("UPDATE invitations SET role='visitor' WHERE code_hash=?", (digest(self.code),))
        self.assertEqual(self.pair(self.code, self.token, self.owner).status_code, 201)
        with self.app.app_context():
            db().execute("UPDATE devices SET save_json=? WHERE id=?", ('{"maxUnlockedLevel":3}', self.owner))
            self.assertEqual(db().execute("SELECT count(*) FROM public_registrations").fetchone()[0], 0)
        result = self.app.test_client().get("/api/pet/memory-url", base_url=self.url, headers={"X-Pet-Token": self.token})
        self.assertEqual(result.status_code, 200)

    def test_auto_retry_preserves_token_and_operator_role(self):
        def register(_):
            return self.pair(self.auto_code, self.token, self.owner, auto=True).status_code
        with ThreadPoolExecutor(2) as executor:
            self.assertEqual(sorted(executor.map(register, range(2))), [200, 201])
        self.assertEqual(self.pair(self.auto_code, secrets.token_urlsafe(32), self.owner, auto=True).status_code, 409)
        self.assertEqual(self.pair(self.auto_code, self.token, str(uuid4()), auto=True).status_code, 409)
        with self.app.app_context():
            db().execute("UPDATE devices SET role='preview' WHERE id=?", (self.owner,))
        # A lost response can be retried even after the bootstrap credential is disabled.
        self.app.config["AUTO_PAIR_HASH"] = ""
        self.assertEqual(self.pair(self.auto_code, self.token, self.owner, auto=True).status_code, 200)
        with self.app.app_context():
            self.assertEqual(tuple(db().execute("SELECT token_hash,role FROM devices").fetchone()),
                             (digest(self.token), "preview"))

    def test_automatic_and_invitation_credentials_are_separate(self):
        self.assertEqual(self.pair(self.auto_code, self.token, self.owner).status_code, 403)
        self.assertEqual(self.pair(self.code, self.token, self.owner, auto=True).status_code, 403)
        self.assertEqual(self.pair(self.code, self.token, self.owner, autoPairCode=self.auto_code).status_code, 400)
        self.assertEqual(self.pair(self.auto_code, self.auto_code, self.owner, auto=True).status_code, 400)
        self.assertEqual(self.pair(self.auto_code, self.token, self.owner, False, auto=True).status_code, 400)
        self.app.config["AUTO_PAIR_HASH"] = ""
        self.assertEqual(self.pair(self.auto_code, self.token, self.owner, auto=True).status_code, 403)
        self.assertEqual(self.pair(self.code, self.token, self.owner).status_code, 201)
        with self.assertRaisesRegex(ValueError, "AUTO_PAIR_HASH"):
            create_app(dict(self.config, AUTO_PAIR_HASH=self.auto_code))

    def malformed(self, peer, forwarded_for):
        return self.app.test_client().post("/api/pet/pair", base_url=self.url, json={},
                                           environ_overrides={"REMOTE_ADDR": peer},
                                           headers={"X-Forwarded-For": forwarded_for})

    def test_ip_limit_uses_caddy_source_and_ignores_untrusted_forwarding(self):
        with patch("server.pairing.IP_ATTEMPTS", 2), patch("server.pairing.time.time", return_value=2000000000):
            self.assertEqual(self.malformed("192.0.2.8", "198.51.100.1").status_code, 400)
            # A fresh worker still sees the first request via the shared database.
            self.app = create_app(self.config)
            self.assertEqual(self.malformed("192.0.2.8", "198.51.100.2").status_code, 400)
            limited = self.malformed("192.0.2.8", "198.51.100.3")
            self.assertEqual(limited.status_code, 429)
            self.assertGreater(int(limited.headers["Retry-After"]), 0)
            self.assertEqual(self.malformed("127.0.0.1", "192.0.2.8").status_code, 429)
            self.assertEqual(self.malformed("127.0.0.1", "192.0.2.9").status_code, 400)
        with patch("server.pairing.time.time", return_value=2000000000 + pairing.WINDOW_SECONDS):
            self.assertEqual(self.malformed("127.0.0.1", "192.0.2.8").status_code, 400)

    def test_distributed_limit_bounds_ip_bucket_storage(self):
        with patch("server.pairing.TOTAL_ATTEMPTS", 2), patch("server.pairing.time.time", return_value=2000000000):
            self.assertEqual(self.malformed("127.0.0.1", "192.0.2.1").status_code, 400)
            self.assertEqual(self.malformed("127.0.0.1", "192.0.2.2").status_code, 400)
            for index in range(3, 15):
                self.assertEqual(self.malformed("127.0.0.1", f"192.0.2.{index}").status_code, 429)
            with self.app.app_context():
                self.assertEqual(db().execute("SELECT count(*) FROM access_limits").fetchone()[0], 3)

    def test_private_credentials_initialized_once(self):
        init_access(self.directory)
        path = self.directory / "access.env"
        private = self.directory / "first-login.txt"
        first = private.read_text(encoding="utf-8")
        hashes = path.read_text(encoding="utf-8")
        init_access(self.directory)
        self.assertEqual(hashes, path.read_text(encoding="utf-8"))
        self.assertEqual(first, private.read_text(encoding="utf-8"))
        for line in first.splitlines():
            self.assertNotIn(line.partition("=")[2], hashes)
