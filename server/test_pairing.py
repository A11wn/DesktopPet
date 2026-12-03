import hashlib
import secrets
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from uuid import uuid4

from . import create_app
from .common import db
from .manage import init_access
from .pairing import digest


class PairingTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.directory = Path(tmp.name)
        self.app = create_app({"TESTING": True, "DATABASE": str(self.directory / "test.db")})
        self.url = "https://pet-api.xuegaohome.cn"
        self.code = secrets.token_urlsafe(32)
        self.token = secrets.token_urlsafe(32)
        self.owner = str(uuid4())
        with self.app.app_context():
            db().execute("INSERT INTO invitations VALUES (?, 'preview', 4102444800)", (digest(self.code),))

    def pair(self, code, token, owner, consent=True):
        return self.app.test_client().post("/api/pet/pair", base_url=self.url, headers={"X-Pet-Token": token},
            json={"enableCloudSave": consent, "inviteCode": code, "deviceId": owner})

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
