"""Run the Swift cloud client against the actual Flask API in a fresh temporary database."""
import json
import os
from pathlib import Path
import secrets
import subprocess
import sys
import tempfile
import time
from unittest.mock import Mock, patch

from werkzeug.security import generate_password_hash

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT))
from server import create_app
from server.common import db
from server.pairing import digest

API = "https://api.w09.test"
OPS = "https://ops.w09.test"


class Fixture:
    def __init__(self, root):
        admin = secrets.token_urlsafe(32)
        self.auto_pair_code = secrets.token_urlsafe(32)
        self.app = create_app({
            "TESTING": True, "DATABASE": str(root / "service.db"), "MEDIA_ROOT": str(root / "media"),
            "API_HOST": "api.w09.test", "OPS_HOST": "ops.w09.test", "MEMORY_HOST": "memory.w09.test",
            "ADMIN_HASH": generate_password_hash(admin),
            "AUTO_PAIR_HASH": digest(self.auto_pair_code),
        })
        self.devices = self.app.test_client()
        self.staff = self.app.test_client()
        response = self.staff.post("/api/admin/login", base_url=OPS, headers={"Origin": OPS}, json={"password": admin})
        assert response.status_code == 200
        self.fault = None
        self.pet_clock = Mock(wraps=time)

    def handle(self, command):
        op = command["op"]
        if op == "fault":
            self.fault = command["kind"]
            return {}
        if op == "clock":
            self.pet_clock.time.return_value = command["now"]
            return {}
        if op == "invite":
            role = command.get("role", "preview")
            if role not in ("preview", "visitor"):
                raise ValueError("Unknown test invitation role")
            code = secrets.token_urlsafe(32)
            with self.app.app_context():
                db().execute("INSERT INTO invitations VALUES (?, ?, ?)", (digest(code), role, int(time.time()) + 300))
            return {"invite": code}
        if op == "releaseConfig":
            return {"autoPairCode": self.auto_pair_code}
        if op == "inspect":
            with self.app.app_context():
                device = db().execute("SELECT role, save_json, pending_restore_id, last_restore_id FROM devices WHERE id=?",
                                      (command["id"],)).fetchone()
                if device is None:
                    return {}
                receipts = db().execute("SELECT event_id FROM event_receipts WHERE device_id=?", (command["id"],))
                return {"save": json.loads(device["save_json"]) if device["save_json"] else None,
                        "role": device["role"], "pending": device["pending_restore_id"], "applied": device["last_restore_id"],
                        "receipts": [r["event_id"] for r in receipts]}
        if op == "admin":
            result = self.staff.open(command["path"], method=command["method"], base_url=OPS,
                                     headers={"Origin": OPS}, json=command["body"])
            assert result.status_code < 300, (result.status_code, result.json)
            return result.json
        assert op == "device"
        path, body = command["path"], command["body"]
        if self.fault == "offline":
            return {"interrupted": True}
        if self.fault == "beforeGiftClaim" and path == "/api/pet/gifts/claim":
            self.fault = None
            return {"interrupted": True}
        if self.fault == "legacy" and path == "/api/pet/heartbeat":
            body.pop("growthSnapshot", None)  # v0 source: only its summary survived.
            self.fault = None
        with patch("server.pet.time", self.pet_clock):
            result = self.devices.open(path, method=command["method"], base_url=API, headers=command["headers"], json=body)
        reply = result.json
        if path == "/api/pet/heartbeat" and reply.get("inheritanceSnapshot"):
            if self.fault == "wrongDevice":
                reply["deviceId"] = "00000000-0000-4000-a000-000000000000"
                self.fault = None
            elif self.fault == "truncatedSnapshot":
                # The remaining headPatDay projects the same counters, so only a
                # proper v1 decoder can distinguish this from an intentional null.
                del reply["inheritanceSnapshot"]["state"]["growthSnapshot"]["lastSettledDay"]
                self.fault = None
        if result.status_code < 300 and ((self.fault == "events" and path == "/api/pet/events") or
                                         (self.fault == "pair" and path == "/api/pet/pair") or
                                         (self.fault == "giftClaimAck" and path == "/api/pet/gifts/claim") or
                                         (self.fault == "restoreAck" and body and body.get("appliedInheritanceId"))):
            self.fault = None
            return {"interrupted": True}
        return {"status": result.status_code, "body": reply}


def run():
    with tempfile.TemporaryDirectory(prefix="xuegao-w09-") as folder:
        root = Path(folder)
        sources = ROOT / "client/Sources"
        source_names = ["PetLifecycle", "PetLifecycleStore", "PetSync", "PetCloudPairing"]
        subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-module-cache-path", str(root / "modules"),
                        *(sources / (name + ".swift") for name in source_names),
                        Path(__file__).with_name("Fixture.swift"), Path(__file__).with_name("main.swift"),
                        "-o", root / "test-client"], check=True)
        api = Fixture(root)
        # Only pipes connect these fixtures. No hostname is resolved and neither machine's real account is used.
        with subprocess.Popen([root / "test-client", root], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                              text=True, env={**os.environ, "SWIFT_BACKTRACE": "disable"}) as client:
            try:
                for command in client.stdout:
                    reply = api.handle(json.loads(command))
                    client.stdin.write(json.dumps(reply) + "\n")
                    client.stdin.flush()
                if client.wait():
                    raise SystemExit("Swift integration assertions failed")
            finally:
                if client.poll() is None:
                    client.kill()


if __name__ == "__main__":
    run()
