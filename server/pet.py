import json
import time
from bisect import bisect_right
from datetime import date, datetime
from uuid import UUID

from flask import Blueprint

from .common import admin, atomic, body, db, device_id, problem, text_field


bp = Blueprint("pet", __name__)
LEVELS = (0, 1, 20, 100, 220, 400, 600, 816)
AWARDS = list(range(400, 801, 20))
STAGES = ("kitten", "youth", "adult")
DAILY_LIMITS = {"petHead": 3, "feed": 2, "water": 1, "play": 1}
SNAPSHOT_KEYS = {"version", "asOfDay", "adoption", "intimacy", "highestUnlockedLevel",
                 "actualStage", "todayCounts", "headPatDay", "headPatCount", "lastSettledDay", "drawQuota"}


def encode(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def integer(value, name, low, high):
    if type(value) is not int or not low <= value <= high:
        problem(400, f"Invalid {name}")
    return value


def uuid_field(value, name):
    if isinstance(value, str) and len(value) == 36:
        try:
            return str(UUID(value))
        except ValueError:
            pass
    problem(400, f"Invalid {name}")


def device(owner):
    row = db().execute("SELECT * FROM devices WHERE id = ?", (owner,)).fetchone()
    if row is None:
        problem(404, "Device not found")
    return row


def unlocked_level(owner):
    save = device(owner)["save_json"]
    return json.loads(save)["maxUnlockedLevel"] if save else 0


def audit(action, target, detail, *, source=None, operation=None):
    db().execute(
        "INSERT INTO admin_audit(action, target_id, source_id, operation_id, detail) "
        "VALUES (?, ?, ?, ?, ?)", (action, target, source, operation, detail),
    )


def day_key(value, name):
    if isinstance(value, str) and len(value) == 10:
        try:
            if date.fromisoformat(value).isoformat() == value:
                return value
        except ValueError:
            pass
    problem(400, f"Invalid {name}: expected Gregorian YYYY-MM-DD")


def daily_counts(counts, score, highest):
    if not isinstance(counts, dict):
        problem(400, "Missing daily counts")
    result = {k: integer(counts.get(k), k, 0, limit) for k, limit in DAILY_LIMITS.items()}
    if (not score and any(result.values())) or (highest < 2 and result["play"]):
        problem(400, "Daily counts inconsistent with unlocks")
    return result


def validate_snapshot(snapshot, save):
    """Swift's persisted care counters may differ from its heartbeat after midnight."""
    if not isinstance(snapshot, dict) or snapshot.keys() != SNAPSHOT_KEYS:
        problem(400, "Unexpected growth snapshot fields")
    integer(snapshot["version"], "growthSnapshot.version", 1, 1)
    score = integer(snapshot["intimacy"], "growthSnapshot.intimacy", 0, 816)
    highest = integer(snapshot["highestUnlockedLevel"], "growthSnapshot.highestUnlockedLevel", 0, 7)
    phases = ("adopted",) if save["adopted"] else ("waiting", "opening")
    if (score != save["intimacy"] or highest != save["maxUnlockedLevel"] or snapshot["adoption"] not in phases
            or snapshot["actualStage"] != (save["actualStage"] if save["adopted"] else "kitten")):
        problem(400, "Snapshot growth disagrees with heartbeat")
    quota = snapshot["drawQuota"]
    if (not isinstance(quota, dict) or quota.keys() != {"awardedThresholds", "remaining"}
            or type(quota["remaining"]) is not int or not isinstance(quota["awardedThresholds"], list)
            or len(quota["awardedThresholds"]) > len(AWARDS)
            or any(type(n) is not int for n in quota["awardedThresholds"]) or quota != save["drawQuota"]):
        problem(400, "Snapshot award ledger disagrees with heartbeat")
    raw = daily_counts(snapshot["todayCounts"], score, highest)
    if snapshot["todayCounts"].keys() != DAILY_LIMITS.keys():
        problem(400, "Unexpected snapshot counters")
    pats = integer(snapshot["headPatCount"], "headPatCount", 0, DAILY_LIMITS["petHead"])
    pats_day = snapshot["headPatDay"]
    settled = snapshot["lastSettledDay"]
    as_of = day_key(snapshot["asOfDay"], "asOfDay")
    for key in ("headPatDay", "lastSettledDay"):
        if snapshot[key] is not None:
            day_key(snapshot[key], key)
    if (pats != raw["petHead"] or (pats_day is None) != (pats == 0)
            or (settled and pats_day and pats_day != settled) or (not score and settled)):
        problem(400, "Inconsistent persisted care dates")
    anchor = settled or pats_day
    projected = dict.fromkeys(DAILY_LIMITS, 0) if anchor and as_of > anchor else raw
    if projected != save["todayCounts"]:
        problem(400, "Snapshot daily counters disagree with heartbeat")


def game_save(data):
    """Read the Swift heartbeat, persisting only the transferable game data."""
    score = integer(data.get("intimacy"), "intimacy", 0, 816)
    level = integer(data.get("level"), "level", 0, 7)
    highest = integer(data.get("maxUnlockedLevel"), "maxUnlockedLevel", level, 7)
    adopted = data.get("adopted")
    stage = "adult" if highest >= 5 else "youth" if highest >= 3 else "kitten"
    if (type(adopted) is not bool or (not adopted and highest != 0)
            or level != bisect_right(LEVELS, score) - 1
            or (score == 0) != (highest == 0) or (highest == 7 and score != 816)
            or data.get("actualStage") != (stage if adopted else "carrier")
            or data.get("displayStage") not in (STAGES if adopted else ("carrier",))):
        problem(400, "Inconsistent growth state")
    if data.get("mode") not in ("desktop", "pinned", "sleeping"):
        problem(400, "Invalid mode")
    integer(data.get("appliedAppearanceVersion"), "appliedAppearanceVersion", -1, 2**63 - 1)
    text_field(data.get("deviceModel"), "deviceModel", 128)
    text_field(data.get("appVersion"), "appVersion", 64)

    counts = daily_counts(data.get("todayCounts"), score, highest)
    quota = data.get("drawQuota")
    if not isinstance(quota, dict):
        problem(400, "Missing draw quota")
    ledger = quota.get("awardedThresholds")
    if not isinstance(ledger, list) or any(type(n) is not int for n in ledger):
        problem(400, "Invalid award ledger")
    peak = max(score, LEVELS[highest])
    required = bisect_right(AWARDS, peak)
    if (ledger != AWARDS[:len(ledger)] or len(ledger) < required
            or (ledger and highest < 7 and ledger[-1] >= LEVELS[highest + 1])):
        problem(400, "Award ledger inconsistent with growth")
    remaining = integer(quota.get("remaining"), "remaining", 0, len(ledger) + 2 if ledger else 0)
    outfit = data.get("currentOutfit")
    if outfit is not None:
        outfit = text_field(outfit, "currentOutfit", 128)
        if highest < 5:
            problem(400, "Outfit requires adult unlock")
    save = {
        "adopted": adopted, "actualStage": data["actualStage"], "maxUnlockedLevel": highest,
        "level": level, "intimacy": score, "todayCounts": counts,
        "drawQuota": {"awardedThresholds": ledger, "remaining": remaining}, "currentOutfit": outfit,
    }
    if "growthSnapshot" in data:
        validate_snapshot(data["growthSnapshot"], save)
        save["growthSnapshot"] = data["growthSnapshot"]
    return save


def matches_restore(incoming, expected):
    if "growthSnapshot" not in expected:
        return {k: v for k, v in incoming.items() if k != "growthSnapshot"} == expected
    if "growthSnapshot" not in incoming or incoming["currentOutfit"] != expected["currentOutfit"]:
        return False
    # The target's local day may already differ. Both envelopes are independently
    # validated, so compare their raw saves before the target settles the new day.
    return all(incoming["growthSnapshot"][k] == expected["growthSnapshot"][k]
               for k in SNAPSHOT_KEYS if k != "asOfDay")


def mailbox(owner, summaries=False):
    rows = db().execute(
        "SELECT gift_id, title, message, rewards_json FROM gifts "
        "WHERE device_id = ? AND claimed = 0 AND deliver_at <= ? ORDER BY deliver_at, gift_id",
        (owner, int(time.time())),
    )
    gifts = []
    for row in rows:
        gift = {"giftId": row["gift_id"], "title": row["title"]}
        if not summaries:
            gift.update(message=row["message"], rewards=json.loads(row["rewards_json"]))
        gifts.append(gift)
    return gifts


@bp.post("/api/pet/heartbeat")
def heartbeat():
    owner = device_id()
    data = body()
    save = game_save(data)
    ack = data.get("appliedInheritanceId")
    if ack is not None:
        ack = uuid_field(ack, "appliedInheritanceId")
    announce_level = None
    with atomic():
        row = device(owner)
        pending = row["pending_restore_id"]
        if ack and ack not in (pending, row["last_restore_id"]):
            problem(409, "Unknown inheritance acknowledgment")
        # A client without inheritance support keeps receiving the same command.
        # It cannot overwrite the server copy while that command is outstanding.
        if pending and ack == pending:
            if not matches_restore(save, json.loads(row["pending_restore_json"])):
                problem(409, "Acknowledge the inherited snapshot before making changes")
            db().execute(
                "UPDATE devices SET save_json = ?, last_restore_id = ?, "
                "pending_restore_json = NULL, pending_restore_id = NULL WHERE id = ?", (encode(save), pending, owner),
            )
            pending = None
        elif not pending:
            if row["save_json"]:
                previous = json.loads(row["save_json"])
                if (previous["adopted"] and not save["adopted"]
                        or save["maxUnlockedLevel"] < previous["maxUnlockedLevel"]
                        or len(save["drawQuota"]["awardedThresholds"])
                        < len(previous["drawQuota"]["awardedThresholds"])):
                    problem(409, "Previously earned progress cannot be removed")
                if save["maxUnlockedLevel"] > previous["maxUnlockedLevel"] and row["role"] == "visitor":
                    shared_primary = db().execute("SELECT 1 FROM presence_grants g JOIN device_profiles p "
                        "ON p.device_id=g.device_id WHERE g.device_id=? AND g.expires>? AND p.is_primary=1",
                        (owner, int(time.time()))).fetchone()
                    if shared_primary:
                        announce_level = save["maxUnlockedLevel"]
            serialized = encode(save)
            if serialized != row["save_json"]:
                db().execute("UPDATE devices SET save_json = ? WHERE id = ?", (serialized, owner))
        # A retried inheritance ACK describes a frozen save even if this Mac has since grown.
        # Only a normal heartbeat observes the currently displayed pet.
        if ack is None:
            db().execute(
                "INSERT INTO device_appearance_reports(device_id, display_stage, applied_version) VALUES(?,?,?) "
                "ON CONFLICT(device_id) DO UPDATE SET display_stage=excluded.display_stage, applied_version=excluded.applied_version "
                "WHERE display_stage != excluded.display_stage OR applied_version != excluded.applied_version",
                (owner, data["displayStage"], data["appliedAppearanceVersion"]),
            )
        now = int(time.time())
        db().execute("DELETE FROM presence_grants WHERE expires<=?", (now,))
        db().execute("UPDATE presence_grants SET seen_at=?,mode=?,app_version=? WHERE device_id=?",
                     (now, data["mode"], data["appVersion"], owner))
        reply = {
            "deviceId": owner,
            "appearanceControl": {"mode": row["appearance_mode"], "version": row["appearance_version"]},
            "pendingGifts": mailbox(owner, summaries=True),
        }
        if pending:
            state = json.loads(row["pending_restore_json"])
            reply["inheritanceSnapshot"] = {"id": pending, "version": int("growthSnapshot" in state), "state": state}
    if announce_level is not None:
        from .portals import notify_enabled
        notify_enabled(f"共享中的主设备：雪糕升到了 Lv.{announce_level}。")
    return reply


@bp.post("/api/pet/events")
def events():
    owner = device_id()
    items = body().get("events")
    if not isinstance(items, list) or len(items) > 100:
        problem(400, "Expected a batch of at most 100 events")
    ids = {}
    for item in items:
        if not isinstance(item, dict):
            problem(400, "Invalid event")
        key = uuid_field(item.get("eventId"), "eventId")
        text_field(item.get("eventType"), "eventType", 64)
        integer(item.get("deltaScore"), "deltaScore", -816, 816)
        detail = item.get("detail")
        if (not isinstance(detail, dict) or len(detail) > 32
                or any(len(k) > 128 or not isinstance(v, str) or len(v) > 1024 for k, v in detail.items())):
            problem(400, "Invalid event detail")
        timestamp(item.get("clientTimestamp"), "clientTimestamp")
        ids[key] = None
    with atomic():
        db().executemany(
            "INSERT INTO event_receipts(device_id, event_id) VALUES (?, ?) "
            "ON CONFLICT(device_id, event_id) DO NOTHING", ((owner, key) for key in ids),
        )
    return {"acceptedEventIds": list(ids)}


@bp.get("/api/pet/gifts/pending")
def pending_gifts():
    owner = device_id()
    return {"deviceId": owner, "pendingGifts": mailbox(owner)}


@bp.post("/api/pet/gifts/claim")
def claim_gift():
    owner = device_id()
    key = text_field(body().get("giftId"), "giftId", 128)
    with atomic():
        row = db().execute(
            "SELECT claimed FROM gifts WHERE device_id = ? AND gift_id = ? AND deliver_at <= ?",
            (owner, key, int(time.time())),
        ).fetchone()
        if row is None:
            problem(404, "Gift not found")
        if not row["claimed"]:
            db().execute("UPDATE gifts SET claimed = 1 WHERE device_id = ? AND gift_id = ?", (owner, key))
    return {"deviceId": owner, "giftId": key, "claimed": True}


def timestamp(value, name):
    text = text_field(value, name, 64)
    try:
        date = datetime.fromisoformat(text.replace("Z", "+00:00"))
        if date.tzinfo is not None:
            return int(date.timestamp())
    except (ValueError, OverflowError, OSError):
        pass
    problem(400, f"Invalid {name}: expected an ISO 8601 date with timezone")


@bp.post("/api/admin/devices/<target>/gifts")
def deliver_gift(target):
    admin()
    owner = uuid_field(target, "deviceId")
    data = body()
    key = text_field(data.get("giftId"), "giftId", 128)
    title = text_field(data.get("title"), "title", 128)
    message = data.get("message", "")
    if message != "":
        message = text_field(message, "message", 4000)
    rewards = data.get("rewards", [])
    if not isinstance(rewards, list) or len(rewards) > 32:
        problem(400, "Invalid reward list")
    contents = []
    for item in rewards:
        if not isinstance(item, dict):
            problem(400, "Invalid reward")
        contents.append({"itemId": text_field(item.get("itemId"), "itemId", 128),
                         "quantity": integer(item.get("quantity"), "quantity", 1, 9999)})
    due = timestamp(data["deliverAt"], "deliverAt") if data.get("deliverAt") is not None else 0
    params = (title, message, encode(contents), due)
    with atomic():
        device(owner)
        row = db().execute(
            "SELECT title, message, rewards_json, deliver_at FROM gifts WHERE device_id=? AND gift_id=?",
            (owner, key),
        ).fetchone()
        if row and tuple(row) != params:
            problem(409, "Gift ID already used for a different delivery")
        if not row:
            db().execute(
                "INSERT INTO gifts(device_id, gift_id, title, message, rewards_json, deliver_at) "
                "VALUES (?, ?, ?, ?, ?, ?)", (owner, key, *params),
            )
            audit("deliver_gift", owner, key)
    return {"deviceId": owner, "giftId": key}, 200 if row else 201


@bp.put("/api/admin/devices/<target>/appearance")
def appearance(target):
    admin()
    owner = uuid_field(target, "deviceId")
    mode = body().get("mode")
    if mode not in ("auto", *STAGES):
        problem(400, "Invalid appearance mode")
    with atomic():
        row = device(owner)
        version = row["appearance_version"]
        if mode != row["appearance_mode"]:
            version += 1
            db().execute("UPDATE devices SET appearance_mode=?, appearance_version=? WHERE id=?",
                         (mode, version, owner))
            audit("appearance", owner, encode({"mode": mode, "version": version}))
    return {"deviceId": owner, "appearanceControl": {"mode": mode, "version": version}}


@bp.post("/api/admin/devices/<target>/inherit")
def inherit(target):
    admin()
    target = uuid_field(target, "deviceId")
    data = body()
    source = uuid_field(data.get("sourceDeviceId"), "sourceDeviceId")
    operation = uuid_field(data.get("requestId"), "requestId")
    if source == target:
        problem(400, "Select separate source and target devices")
    with atomic():
        origin, dest = device(source), device(target)
        prior = db().execute(
            "SELECT source_id, detail FROM admin_audit WHERE action='inherit' AND target_id=? AND operation_id=?",
            (target, operation),
        ).fetchone()
        if prior:
            if prior["source_id"] != source:
                problem(409, "Request ID already used for another source")
            version = int(prior["detail"] == "Growth snapshot v1")
        else:
            if dest["pending_restore_id"] or origin["pending_restore_id"]:
                problem(409, "A device already has a pending inheritance")
            if not origin["save_json"]:
                problem(409, "Source device has no synchronized save")
            if dest["save_json"] and data.get("confirmOverwrite") is not True:
                problem(409, "Target already has a save. Confirm overwrite explicitly")
            version = int("growthSnapshot" in json.loads(origin["save_json"]))
            db().execute("UPDATE devices SET pending_restore_id=?, pending_restore_json=? WHERE id=?",
                         (operation, origin["save_json"], target))
            audit("inherit", target, f"Growth snapshot v{version}", source=source, operation=operation)
    return {"deviceId": target, "inheritanceId": operation, "version": version}, 200 if prior else 201
