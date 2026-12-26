import hashlib
import json
import sqlite3
import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from pathlib import Path
from uuid import uuid4

from werkzeug.security import generate_password_hash

from . import create_app


class PetRoutes(unittest.TestCase):
    api = "https://pet-api.example.test"
    ops = "https://ops.example.test"

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.path = Path(tmp.name, "pets.db")
        self.app = create_app({
            "TESTING": True, "DATABASE": str(self.path), "API_HOST": "pet-api.example.test",
            "OPS_HOST": "ops.example.test", "MEMORY_HOST": "memory.example.test",
            "ADMIN_HASH": generate_password_hash("test-admin", method="pbkdf2:sha256:1000"),
        })
        self.a, self.b = str(uuid4()), str(uuid4())
        self.tokens = {self.a: uuid4().hex, self.b: uuid4().hex}
        with self.connection() as conn:
            conn.executemany("INSERT INTO devices(id, token_hash) VALUES (?, ?)", [
                (owner, hashlib.sha256(token.encode()).hexdigest()) for owner, token in self.tokens.items()
            ])
        self.client = self.app.test_client()
        self.staff = self.app.test_client()
        login = self.staff.post("/api/admin/login", base_url=self.ops, headers=self.browser_headers(),
                                json={"password": "test-admin"})
        self.assertIn(login.status_code, (200, 204), login.data)

    def connection(self):
        return closing(sqlite3.connect(self.path, isolation_level=None))

    def browser_headers(self):
        return {"Origin": self.ops, "X-CSRF-Protection": "1"}

    def pet(self, owner, path, data=None, *, client=None):
        client = client or self.client
        headers = {"X-Pet-Token": self.tokens[owner]}
        if data is None:
            return client.get("/api/pet/" + path, base_url=self.api, headers=headers,
                              query_string={"deviceId": owner})
        return client.post("/api/pet/" + path, base_url=self.api, headers=headers,
                           json={"deviceId": owner, **data})

    def manage(self, owner, path, data, method="POST"):
        return self.staff.open(f"/api/admin/devices/{owner}/{path}", base_url=self.ops,
                               method=method, headers=self.browser_headers(), json=data)

    @staticmethod
    def state(score=0):
        highest = 3 if score >= 100 else 0
        return {"deviceModel": "Mac", "appVersion": "1.0", "adopted": True, "level": highest,
                "maxUnlockedLevel": highest, "intimacy": score, "actualStage": "youth" if highest else "kitten",
                "displayStage": "youth" if highest else "kitten", "appliedAppearanceVersion": -1,
                "todayCounts": dict(petHead=0, feed=0, play=0, water=0), "mode": "desktop",
                "drawQuota": {"awardedThresholds": [], "remaining": 0}, "currentOutfit": None}

    def test_heartbeat_matches_swift_and_keeps_device_and_admin_fields_separate(self):
        state = self.state(110)
        self.assertEqual(self.manage(self.a, "appearance", {"mode": "adult"}, "PUT").status_code, 200)
        data = {**state, "stats": {"energy": 100}, "appearanceControl": {"mode": "kitten", "version": 9}}
        r = self.pet(self.a, "heartbeat", data)
        self.assertEqual(r.json, {"deviceId": self.a, "appearanceControl": {"mode": "adult", "version": 1},
                                  "pendingGifts": []})
        self.assertEqual(self.pet(self.b, "heartbeat", {**state, "deviceId": self.a}).status_code, 403)
        self.assertEqual(self.pet(self.b, "heartbeat", {**state, "level": 7}).status_code, 400)
        self.assertEqual(self.pet(self.a, "heartbeat", self.state()).status_code, 409)
        with self.connection() as conn:
            save = json.loads(conn.execute("SELECT save_json FROM devices WHERE id=?", (self.a,)).fetchone()[0])
        self.assertNotIn("stats", save)
        self.assertNotIn("mode", save)
        self.assertEqual(save["actualStage"], "youth")

    def test_reported_appearance_waits_for_device_heartbeat_and_stays_on_target_mac(self):
        def profiles():
            return {d["id"]: d for d in self.staff.get("/api/admin/devices", base_url=self.ops).json["devices"]}

        state = self.state(110)
        legacy_save = {key: value for key, value in state.items() if key in (
            "adopted", "actualStage", "maxUnlockedLevel", "level", "intimacy", "todayCounts", "drawQuota", "currentOutfit")}
        with self.connection() as conn:
            conn.execute("UPDATE devices SET save_json=? WHERE id=?", (json.dumps(legacy_save), self.a))
        self.assertIsNone(profiles()[self.a]["reportedAppearance"])
        self.pet(self.a, "heartbeat", {**state, "appliedAppearanceVersion": 0})
        self.manage(self.a, "appearance", {"mode": "kitten"}, "PUT")
        info = profiles()[self.a]
        self.assertEqual(info["appearanceControl"], {"mode": "kitten", "version": 1})
        self.assertEqual(info["reportedAppearance"], {"displayStage": "youth", "appliedAppearanceVersion": 0})
        # An offline Mac leaves the previous observation intact until its own next heartbeat.
        applied = {**state, "displayStage": "kitten", "appliedAppearanceVersion": 1}
        self.assertEqual(self.pet(self.a, "heartbeat", applied).status_code, 200)
        info = profiles()[self.a]
        self.assertEqual(info["reportedAppearance"], {"displayStage": "kitten", "appliedAppearanceVersion": 1})
        self.assertEqual(info["save"], legacy_save)
        self.assertIsNone(info["lastSeen"])
        self.assertIsNone(info["online"])

        request_id = str(uuid4())
        self.assertEqual(self.manage(self.b, "inherit", {"sourceDeviceId": self.a, "requestId": request_id}).status_code, 201)
        self.assertIsNone(profiles()[self.b]["reportedAppearance"])
        waiting = self.pet(self.b, "heartbeat", self.state()).json
        self.assertEqual(waiting["inheritanceSnapshot"]["state"], legacy_save)
        self.assertEqual(profiles()[self.b]["reportedAppearance"], {"displayStage": "kitten", "appliedAppearanceVersion": -1})
        self.assertEqual(self.pet(self.b, "heartbeat", {**state, "appliedAppearanceVersion": 0,
                                                       "appliedInheritanceId": request_id}).status_code, 200)
        # The confirmed adoption/score comes from a frozen receipt, not a display observation.
        self.assertEqual(profiles()[self.b]["reportedAppearance"], {"displayStage": "kitten", "appliedAppearanceVersion": -1})
        self.pet(self.b, "heartbeat", {**state, "appliedAppearanceVersion": 0})
        devices = profiles()
        self.assertEqual(devices[self.b]["reportedAppearance"], {"displayStage": "youth", "appliedAppearanceVersion": 0})
        self.assertEqual(devices[self.a]["reportedAppearance"], info["reportedAppearance"])

    def test_retried_inheritance_receipt_does_not_report_a_frozen_stage(self):
        def report():
            return next(d["reportedAppearance"] for d in self.staff.get("/api/admin/devices", base_url=self.ops).json["devices"]
                        if d["id"] == self.b)

        before = {**self.state(), "intimacy": 99, "level": 2, "maxUnlockedLevel": 2, "appliedAppearanceVersion": 0}
        self.assertEqual(self.pet(self.a, "heartbeat", before).status_code, 200)
        op = str(uuid4())
        self.assertEqual(self.manage(self.b, "inherit", {"sourceDeviceId": self.a, "requestId": op}).status_code, 201)
        # An ACK can be the first packet after upgrading a server with no display observations yet.
        receipt = dict(before, appliedInheritanceId=op)
        self.assertEqual(self.pet(self.b, "heartbeat", receipt).status_code, 200)
        self.assertIsNone(report())
        self.manage(self.b, "appearance", {"mode": "adult"}, "PUT")
        actual = {**before, "displayStage": "adult", "appliedAppearanceVersion": 1}
        self.assertEqual(self.pet(self.b, "heartbeat", actual).status_code, 200)
        self.assertEqual(report(), {"displayStage": "adult", "appliedAppearanceVersion": 1})
        # A delayed duplicate still carries the source's 99 points and original stage/version.
        self.assertEqual(self.pet(self.b, "heartbeat", receipt).status_code, 200)
        self.assertEqual(report(), {"displayStage": "adult", "appliedAppearanceVersion": 1})
        self.manage(self.b, "appearance", {"mode": "auto"}, "PUT")
        self.assertEqual(self.pet(self.b, "heartbeat", {**self.state(100), "appliedAppearanceVersion": 2}).status_code, 200)
        self.assertEqual(report(), {"displayStage": "youth", "appliedAppearanceVersion": 2})

    def test_events_retry_concurrently_without_keeping_action_history(self):
        event = dict(eventId=str(uuid4()).upper(), eventType="play_cursor", deltaScore=3,
                     detail={}, clientTimestamp="2026-12-03T08:19:23.456Z")
        broken = self.pet(self.a, "events", {"events": [event, {**event, "eventId": "invalid"}]})
        self.assertEqual(broken.status_code, 400)
        with self.connection() as conn:
            self.assertEqual(conn.execute("SELECT count(*) FROM event_receipts").fetchone()[0], 0)
        def submit(owner):
            return self.pet(owner, "events", {"events": [event, event]}, client=self.app.test_client())
        with ThreadPoolExecutor(max_workers=4) as pool:
            replies = list(pool.map(submit, (self.a, self.b, self.a, self.a)))
        for r in replies:
            self.assertEqual(r.json, {"acceptedEventIds": [event["eventId"].lower()]})
        with self.connection() as conn:
            self.assertEqual(conn.execute("SELECT count(*) FROM event_receipts").fetchone()[0], 2)
            fields = [r[1] for r in conn.execute("PRAGMA table_info(event_receipts)")]
            self.assertEqual(fields, ["device_id", "event_id"])

    def test_swift_carrier_adult_and_max_level_heartbeat_snapshots(self):
        # Mirrors testHeartbeatSnapshot in client/Tests/Care/main.swift.
        carrier = {**self.state(), "adopted": False, "actualStage": "carrier",
                   "displayStage": "carrier", "mode": "pinned"}
        self.assertEqual(self.pet(self.a, "heartbeat", carrier).status_code, 200)
        adult = {**carrier, "adopted": True, "level": 5, "maxUnlockedLevel": 5, "intimacy": 406,
                 "actualStage": "adult", "displayStage": "kitten", "appliedAppearanceVersion": 12,
                 "mode": "sleeping", "todayCounts": dict(petHead=1, water=1, feed=1, play=1),
                 "drawQuota": {"awardedThresholds": [400], "remaining": 3}}
        self.assertEqual(self.pet(self.a, "heartbeat", adult).status_code, 200)
        # At 416 the previously awarded 420 draw remains in the ledger.
        after_decay = {**adult, "intimacy": 416, "drawQuota": {"awardedThresholds": [400, 420], "remaining": 4}}
        self.assertEqual(self.pet(self.a, "heartbeat", after_decay).status_code, 200)
        full = {**adult, "level": 7, "maxUnlockedLevel": 7, "intimacy": 816,
                "appliedAppearanceVersion": 2**63 - 1,
                "drawQuota": {"awardedThresholds": list(range(400, 801, 20)), "remaining": 23}}
        self.assertEqual(self.pet(self.a, "heartbeat", full).status_code, 200)

    def test_swift_event_detail_and_timestamps(self):
        entries = [("open_carrier", 0, {}), ("level_up", 0, {"from": "4", "to": "5"}),
                   ("stage_evolve", 0, {"from": "youth", "to": "adult"}),
                   ("daily_decay", -1, {"day": "2026-12-04"}), ("feed", 2, {})]
        batch = [{"eventId": str(uuid4()).upper(), "eventType": kind, "deltaScore": delta,
                  "detail": detail, "clientTimestamp": "2026-12-03T16:00:00.000Z"}
                 for kind, delta, detail in entries]
        response = self.pet(self.a, "events", {"events": batch})
        self.assertEqual(response.json["acceptedEventIds"], [event["eventId"].lower() for event in batch])

    def test_gift_isolation_scheduling_and_idempotent_delivery_and_claim(self):
        gift = {"giftId": "winter", "title": "礼物", "message": "你好",
                "rewards": [{"itemId": "snack", "quantity": 1}]}
        self.assertEqual(self.manage(self.a, "gifts", gift).status_code, 201)
        self.assertEqual(self.manage(self.a, "gifts", gift).status_code, 200)
        self.assertEqual(self.manage(self.a, "gifts", {**gift, "message": "改"}).status_code, 409)
        self.assertEqual(self.manage(self.a, "gifts", {**gift, "giftId": "future",
                                                      "deliverAt": "2099-01-01T00:00:00Z"}).status_code, 201)
        self.assertEqual(self.pet(self.a, "gifts/pending").json["pendingGifts"], [gift])
        self.assertEqual(self.pet(self.b, "gifts/pending").json["pendingGifts"], [])
        self.assertEqual(self.pet(self.b, "gifts/claim", {"giftId": "winter"}).status_code, 404)
        self.assertEqual(self.pet(self.a, "gifts/claim", {"giftId": "future"}).status_code, 404)
        for _ in range(2):
            self.assertEqual(self.pet(self.a, "gifts/claim", {"giftId": "winter"}).json["claimed"], True)
        self.assertEqual(self.pet(self.a, "heartbeat", self.state()).json["pendingGifts"], [])

    def test_inheritance_is_confirmed_persistent_and_copies_only_game_data(self):
        source, original = self.state(110), self.state()
        self.pet(self.a, "heartbeat", source)
        self.pet(self.b, "heartbeat", original)
        self.manage(self.a, "appearance", {"mode": "adult"}, "PUT")
        self.manage(self.a, "gifts", {"giftId": "private", "title": "gift"})
        op = str(uuid4())
        data = {"sourceDeviceId": self.a, "requestId": op}
        self.assertEqual(self.manage(self.b, "inherit", data).status_code, 409)
        self.assertEqual(self.manage(self.b, "inherit", {**data, "confirmOverwrite": True}).status_code, 201)
        reply = self.pet(self.b, "heartbeat", original).json
        self.assertEqual(reply["inheritanceSnapshot"]["version"], 0)
        self.assertEqual(reply["inheritanceSnapshot"]["state"]["intimacy"], 110)
        self.assertEqual(reply["inheritanceSnapshot"]["id"], op)
        self.assertEqual(reply["appearanceControl"]["mode"], "auto")
        self.assertEqual(reply["pendingGifts"], [])
        self.assertEqual(self.pet(self.b, "heartbeat", {**original, "appliedInheritanceId": op}).status_code, 409)
        for _ in range(2):
            ack = self.pet(self.b, "heartbeat", {**source, "appliedInheritanceId": op})
            self.assertEqual(ack.status_code, 200)
            self.assertNotIn("inheritanceSnapshot", ack.json)
        self.assertEqual(self.manage(self.b, "inherit", data).status_code, 200)
        with self.connection() as conn:
            self.assertEqual(conn.execute("SELECT count(*) FROM admin_audit WHERE action='inherit'").fetchone()[0], 1)
            saves = [row[0] for row in conn.execute("SELECT save_json FROM devices")]
            self.assertEqual(saves[0], saves[1])

    def test_raw_care_snapshot_survives_cross_day_restore_and_acknowledgment(self):
        raw = {"petHead": 1, "feed": 2, "water": 0, "play": 1}
        source = {**self.state(110), "todayCounts": raw}
        snapshot = {"version": 1, "asOfDay": "2026-12-03", "adoption": "adopted",
                    "intimacy": 110, "highestUnlockedLevel": 3, "actualStage": "youth",
                    "headPatDay": "2026-12-03", "headPatCount": 1, "todayCounts": raw,
                    "lastSettledDay": "2026-12-03", "drawQuota": source["drawQuota"]}
        self.assertEqual(self.pet(self.a, "heartbeat", {**source, "growthSnapshot": snapshot}).status_code, 200)
        op = str(uuid4())
        result = self.manage(self.b, "inherit", {"sourceDeviceId": self.a, "requestId": op})
        self.assertEqual(result.json["version"], 1)
        cmd = self.pet(self.b, "heartbeat", self.state()).json["inheritanceSnapshot"]
        self.assertEqual((cmd["id"], cmd["version"], cmd["state"]["growthSnapshot"]), (op, 1, snapshot))
        self.assertEqual(self.pet(self.b, "heartbeat", {**source, "appliedInheritanceId": op}).status_code, 409)
        # The target perceives the next day already. Swift projects the new day's
        # zeroes while the persisted source counters/settlement anchor are intact.
        ack = {**source, "todayCounts": dict.fromkeys(raw, 0), "appliedInheritanceId": op,
               "growthSnapshot": {**snapshot, "asOfDay": "2026-12-04"}}
        for _ in range(2):
            self.assertEqual(self.pet(self.b, "heartbeat", ack).status_code, 200)
        with self.connection() as conn:
            saved = json.loads(conn.execute("SELECT save_json FROM devices WHERE id=?", (self.b,)).fetchone()[0])
        self.assertEqual(saved["growthSnapshot"]["todayCounts"], raw)
        self.assertEqual(saved["todayCounts"], dict.fromkeys(raw, 0))
        self.assertEqual(saved["growthSnapshot"]["lastSettledDay"], "2026-12-03")

    def test_snapshot_validates_local_adoption_phase_dates_and_exact_fields(self):
        carrier = {**self.state(), "adopted": False, "actualStage": "carrier", "displayStage": "carrier"}
        snapshot = {"version": 1, "asOfDay": "2026-12-03", "adoption": "opening", "intimacy": 0,
                    "highestUnlockedLevel": 0, "actualStage": "kitten", "todayCounts": carrier["todayCounts"],
                    "headPatDay": None, "headPatCount": 0, "lastSettledDay": None, "drawQuota": carrier["drawQuota"]}
        self.assertEqual(self.pet(self.a, "heartbeat", {**carrier, "growthSnapshot": snapshot}).status_code, 200)
        for change in ({"version": True}, {"version": 2}, {"deviceId": self.a}, {"pendingEvents": []},
                       {"appearanceMode": "automatic"}, {"token": "forbidden"}, {"actualStage": "carrier"},
                       {"adoption": "adopted"}, {"intimacy": 1}, {"headPatDay": "2026-12-03"},
                       {"lastSettledDay": "2026-12-03"}, {"asOfDay": "2026-02-30"},
                       {"todayCounts": {**snapshot["todayCounts"], "extra": 1}},
                       {"drawQuota": {**snapshot["drawQuota"], "other": 1}}):
            with self.subTest(change=change):
                r = self.pet(self.a, "heartbeat", {**carrier, "growthSnapshot": {**snapshot, **change}})
                self.assertEqual(r.status_code, 400)
