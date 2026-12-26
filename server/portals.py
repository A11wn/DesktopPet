"""Host-scoped pages and authenticated studio operations."""
import http.client
import json
import re
import secrets
import time
from bisect import bisect_right
from pathlib import Path

from flask import Blueprint, current_app, make_response, render_template, request, send_from_directory
from werkzeug.security import check_password_hash, generate_password_hash

from . import access, cms, pet
from .common import admin, atomic, body, db, device_id, problem, text_field

bp = Blueprint("portals", __name__)
SCHEMA = """
CREATE TABLE IF NOT EXISTS device_profiles (
    device_id TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE,
    name TEXT NOT NULL DEFAULT '', is_primary INTEGER NOT NULL DEFAULT 0
);
CREATE UNIQUE INDEX IF NOT EXISTS one_primary_device ON device_profiles(is_primary) WHERE is_primary=1;
CREATE TABLE IF NOT EXISTS device_appearance_reports (
    device_id TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE,
    display_stage TEXT NOT NULL, applied_version INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS memory_codes (role TEXT PRIMARY KEY, pass_hash TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS notification_channels (channel TEXT PRIMARY KEY, secret TEXT NOT NULL, enabled INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS letter_receipts (version INTEGER PRIMARY KEY, received_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP);
CREATE TABLE IF NOT EXISTS presence_grants (
    device_id TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE, expires INTEGER NOT NULL,
    seen_at INTEGER, mode TEXT, app_version TEXT
);
CREATE TABLE IF NOT EXISTS presence_links (
    token_hash TEXT PRIMARY KEY, device_id TEXT NOT NULL UNIQUE REFERENCES devices(id) ON DELETE CASCADE,
    expires INTEGER NOT NULL
);
"""
ASSETS = Path(__file__).with_name("web")
CHANNELS = ("bark", "wecom")


def page(name, *, frame=False, **context):
    response = make_response(render_template(name + ".html", **context))
    response.headers["Content-Security-Policy"] = (
        "default-src 'self'; object-src 'none'; base-uri 'none'; form-action 'self'; "
        "style-src 'self' 'unsafe-inline'; img-src 'self' data: blob:; media-src 'self' blob:; "
        "frame-ancestors " + ("'self'" if frame else "'none'"))
    response.headers["X-Frame-Options"] = "SAMEORIGIN" if frame else "DENY"
    response.headers["X-Robots-Tag"] = "noindex, nofollow, noarchive"
    return response


@bp.get("/")
@bp.get("/timeline", defaults={"journal_page": "timeline"})
@bp.get("/keepsakes", defaults={"journal_page": "keepsakes"})
def index(journal_page="home"):
    if request.host.lower() == current_app.config["MEMORY_HOST"]:
        role = access._session(access.MEMORY_COOKIE)
        return page("memory", authenticated=bool(role), preview=False, memory_role=role, journal_page=journal_page)
    if journal_page != "home":
        problem(404, "Not found")
    access._host("OPS_HOST")
    return page("ops", authenticated=bool(access._session(access.ADMIN_COOKIE)))


@bp.get("/preview")
@bp.get("/preview/timeline", defaults={"journal_page": "timeline"})
@bp.get("/preview/keepsakes", defaults={"journal_page": "keepsakes"})
def preview(journal_page="home"):
    admin()
    return page("memory", frame=True, authenticated=True, preview=True, journal_page=journal_page)


@bp.get("/assets/<site>/<path:filename>")
def assets(site, filename):
    host = request.host.lower()
    permitted = {"MEMORY_HOST": ("memory",), "OPS_HOST": ("memory", "ops"), "API_HOST": ("sharing",)}
    if not any(host == current_app.config[key] and site in sites for key, sites in permitted.items()):
        problem(404, "Not found")
    return send_from_directory(ASSETS / site, filename)


@bp.get("/api/admin/devices")
def devices():
    admin()
    rows = db().execute("""SELECT d.*,p.name,p.is_primary,a.display_stage,a.applied_version,
        g.seen_at,g.mode,g.app_version,g.expires,
        (SELECT count(*) FROM gifts WHERE device_id=d.id AND claimed=0) AS gift_count
        FROM devices d LEFT JOIN device_profiles p ON p.device_id=d.id
        LEFT JOIN device_appearance_reports a ON a.device_id=d.id
        LEFT JOIN presence_grants g ON g.device_id=d.id AND g.expires>?
        ORDER BY coalesce(p.is_primary,0) DESC,d.id""", (int(time.time()),))
    result = []
    for r in rows:
        shared = r["expires"] is not None
        save = json.loads(r["save_json"]) if r["save_json"] else None
        reported = None if r["display_stage"] is None else {
            "displayStage": r["display_stage"], "appliedAppearanceVersion": r["applied_version"]}
        result.append(dict(id=r["id"], name=r["name"] or "", primary=bool(r["is_primary"]), role=r["role"],
                           paired=True, save=save, pendingGifts=r["gift_count"], pendingRestore=bool(r["pending_restore_id"]),
                           appearanceControl={"mode": r["appearance_mode"], "version": r["appearance_version"]},
                           reportedAppearance=reported,
                           online=bool(r["seen_at"] and r["seen_at"] >= time.time()-120) if shared else None,
                           lastSeen=r["seen_at"], mode=r["mode"], appVersion=r["app_version"]))
    return {"devices": result}


@bp.patch("/api/admin/devices/<target>")
def profile(target):
    admin()
    target = pet.uuid_field(target, "deviceId")
    data = body()
    if not data or data.keys() - {"name", "primary", "role"}:
        problem(400, "Invalid profile")
    with atomic() as conn:
        row = pet.device(target)
        old = conn.execute("SELECT name,is_primary FROM device_profiles WHERE device_id=?", (target,)).fetchone()
        name = data.get("name", old["name"] if old else "")
        primary = data.get("primary", bool(old and old["is_primary"]))
        role = data.get("role", row["role"])
        if name != "":
            name = text_field(name, "name", 80).strip()
        if role not in ("preview", "visitor") or type(primary) is not bool:
            problem(400, "Invalid profile")
        if row["pending_restore_id"] and role != row["role"]:
            problem(409, "Wait for the device to apply its pending change")
        if primary:
            conn.execute("UPDATE device_profiles SET is_primary=0 WHERE is_primary=1")
        conn.execute("INSERT INTO device_profiles VALUES(?,?,?) ON CONFLICT(device_id) DO UPDATE SET "
                     "name=excluded.name,is_primary=excluded.is_primary", (target, name, primary))
        conn.execute("UPDATE devices SET role=? WHERE id=?", (role, target))
        pet.audit("profile", target, pet.encode({"name": name, "primary": primary, "role": role}))
    return {"id": target, "name": name, "role": role, "primary": primary}


@bp.get("/api/admin/audit")
def audit_log():
    admin()
    terms, params = [], []
    for arg, column in (("deviceId", "target_id"), ("action", "action")):
        value = request.args.get(arg)
        if value:
            terms.append(column + "=?")
            params.append(value)
    limit = request.args.get("limit", default=100, type=int)
    limit = max(1, min(300, limit))
    where = " WHERE " + " AND ".join(terms) if terms else ""
    rows = db().execute("SELECT action,target_id AS targetId,source_id AS sourceId,detail,"
                        "strftime('%Y-%m-%dT%H:%M:%SZ',created_at) AS createdAt FROM admin_audit" +
                        where + " ORDER BY id DESC LIMIT ?", (*params, limit))
    return {"events": [dict(row) for row in rows]}


@bp.get("/api/admin/devices/<target>/gifts")
def gifts(target):
    admin()
    pet.device(target)
    rows = db().execute("SELECT * FROM gifts WHERE device_id=? ORDER BY deliver_at DESC,gift_id DESC", (target,))
    return {"gifts": [dict(giftId=r["gift_id"], title=r["title"], message=r["message"],
                           rewards=json.loads(r["rewards_json"]), deliverAt=r["deliver_at"], claimed=bool(r["claimed"]))
                      for r in rows]}


def adjusted_save(current, action, amount):
    grant = action == "grant"
    if grant and (not current or not current["adopted"] or not current["intimacy"]):
        problem(409, "Wait for adoption and the first head pat before granting points")
    if grant and current["intimacy"] == 816:
        problem(409, "Intimacy is already at its maximum")
    score = min(816, current["intimacy"] + amount) if grant else pet.LEVELS[amount]
    level = bisect_right(pet.LEVELS, score) - 1
    highest = max(current["maxUnlockedLevel"], level) if grant else level
    stage = "adult" if highest >= 5 else "youth" if highest >= 3 else "kitten"
    old_quota = current["drawQuota"] if grant else {"awardedThresholds": [], "remaining": 0}
    old_count = len(old_quota["awardedThresholds"])
    count = max(old_count, bisect_right(pet.AWARDS, score))
    quota = {"awardedThresholds": pet.AWARDS[:count],
             "remaining": old_quota["remaining"] + count - old_count + (2 if count and not old_count else 0)}
    state = dict(adopted=score > 0, intimacy=score, level=level, maxUnlockedLevel=highest,
                 actualStage=stage if score else "carrier", todayCounts=current["todayCounts"] if grant else dict.fromkeys(pet.DAILY_LIMITS, 0),
                 drawQuota=quota, currentOutfit=current.get("currentOutfit") if grant else None)
    if grant and "growthSnapshot" in current:
        snap = dict(current["growthSnapshot"], intimacy=score, highestUnlockedLevel=highest, actualStage=stage, drawQuota=quota)
        pet.validate_snapshot(snap, state)
        state["growthSnapshot"] = snap
    return state


@bp.post("/api/admin/devices/<target>/adjust")
def adjust(target):
    admin()
    data = body()
    operation = pet.uuid_field(data.get("requestId"), "requestId")
    action = data.get("action")
    if data.get("confirmed") is not True or action not in ("previewLevel", "previewReset", "grant"):
        problem(400, "Confirm a supported maintenance action")
    amount = 0
    if action == "grant":
        amount = pet.integer(data.get("points"), "points", 1, 816)
    if action == "previewLevel":
        amount = pet.integer(data.get("level"), "level", 0, 7)
        if amount not in (0, 3, 5, 7):
            problem(400, "Invalid preview level")
    detail = pet.encode({"action": action, "amount": amount})
    with atomic() as conn:
        device = pet.device(target)
        prior = conn.execute("SELECT detail FROM admin_audit WHERE target_id=? AND action='adjust' AND operation_id=?",
                             (target, operation)).fetchone()
        if prior:
            if prior[0] != detail:
                problem(409, "Request ID already used")
        else:
            if action != "grant" and device["role"] != "preview":
                problem(403, "Level presets and reset require a preview device")
            if device["pending_restore_id"]:
                problem(409, "Device already has a pending change")
            state = adjusted_save(json.loads(device["save_json"]) if device["save_json"] else None, action, amount)
            conn.execute("UPDATE devices SET pending_restore_id=?,pending_restore_json=? WHERE id=?",
                         (operation, pet.encode(state), target))
            pet.audit("adjust", target, detail, operation=operation)
    return {"deviceId": target, "inheritanceId": operation}, (200 if prior else 201)


@bp.post("/api/admin/memory-codes")
def rotate_memory_code():
    admin()
    data = body()
    role = data.get("role")
    value = text_field(data.get("passphrase"), "passphrase", 128)
    if role not in ("visitor", "preview") or len(value) < 8:
        problem(400, "Use a valid role and at least 8 characters")
    stored = generate_password_hash(value)
    other = "visitor" if role == "preview" else "preview"
    with atomic() as conn:
        other_hash = access.password_hash(other, other.upper() + "_HASH")
        if other_hash and check_password_hash(other_hash, value):
            problem(409, "Choose a different passphrase for each role")
        conn.execute("INSERT OR REPLACE INTO memory_codes VALUES(?,?)", (role, stored))
        for table in ("access_sessions", "access_tickets"):
            conn.execute("DELETE FROM " + table + " WHERE role=?", (role,))
    return {"role": role, "updated": True}


def channel_settings():
    rows = {r["channel"]: r for r in db().execute("SELECT channel,enabled FROM notification_channels")}
    return {"channels": {k: {"configured": k in rows, "enabled": bool(k in rows and rows[k]["enabled"])} for k in CHANNELS}}


@bp.route("/api/admin/notifications", methods=["GET", "PUT"])
def notifications():
    admin()
    if request.method == "PUT":
        data = body()
        channel, enabled, key = data.get("channel"), data.get("enabled"), data.get("key", "")
        if channel not in CHANNELS or type(enabled) is not bool or not isinstance(key, str):
            problem(400, "Invalid channel settings")
        if key and not re.fullmatch(r"[a-zA-Z0-9_-]{8,128}", key):
            problem(400, "Enter the channel key only")
        with atomic() as conn:
            old = conn.execute("SELECT secret FROM notification_channels WHERE channel=?", (channel,)).fetchone()
            secret = key or (old[0] if old else "")
            if not secret and enabled:
                problem(400, "A key is required")
            if secret:
                conn.execute("INSERT OR REPLACE INTO notification_channels VALUES(?,?,?)", (channel, secret, enabled))
    return channel_settings()


def deliver(channel, key, message):
    if channel == "bark":
        host, path = "api.day.app", "/push"
        data = {"device_key": key, "title": "雪糕手记", "body": message}
    else:
        host, path = "qyapi.weixin.qq.com", "/cgi-bin/webhook/send?key=" + key
        data = {"msgtype": "text", "text": {"content": message}}
    connection = http.client.HTTPSConnection(host, timeout=3)
    try:
        connection.request("POST", path, json.dumps(data).encode(), {"Content-Type": "application/json"})
        response = connection.getresponse()
        parsed = json.loads(response.read(8192))
        return (200 <= response.status < 300 and isinstance(parsed, dict) and
                (parsed.get("code") == 200 if channel == "bark" else parsed.get("errcode") == 0))
    except (OSError, ValueError, http.client.HTTPException):
        return False
    finally:
        connection.close()


@bp.post("/api/admin/notifications/test")
def notification_test():
    admin()
    channel = body().get("channel")
    if channel not in CHANNELS:
        problem(400, "Invalid channel")
    row = db().execute("SELECT secret FROM notification_channels WHERE channel=?", (channel,)).fetchone()
    if not row:
        problem(409, "Configure a channel first")
    if not access._allow_attempt("notification-test", channel, 4, 8, 60, current_app.config["ADMIN_HASH"]):
        problem(429, "Too many notification tests")
    if not deliver(channel, row[0], "这是一条来自雪糕工作室的测试通知。"):
        problem(502, "The notification provider did not confirm delivery")
    return {"sent": True}


def notify_enabled(message):
    for row in db().execute("SELECT channel,secret FROM notification_channels WHERE enabled=1").fetchall():
        deliver(row["channel"], row["secret"], message)


@bp.post("/api/memory/letter-receipt")
def letter_receipt():
    if access.memory_session() != "visitor":
        problem(403, "Visitor only")
    version = cms.version_int(body(), "version")
    with atomic() as conn:
        page_data = cms.snapshot("published")
        letter = cms.visible(page_data["content"]).get("letter", {})
        if version != page_data["version"] or not letter.get("body", "").strip():
            problem(409, "Open the current published letter")
        fresh = conn.execute("INSERT OR IGNORE INTO letter_receipts(version) VALUES(?)", (version,)).rowcount
    if fresh:
        notify_enabled("你的来信收到了一份读者主动送出的回执。")
    return {"received": True, "alreadyReceived": not bool(fresh)}


@bp.get("/api/admin/letter-receipts")
def receipts():
    admin()
    rows = db().execute("SELECT version,1 AS count,strftime('%Y-%m-%dT%H:%M:%SZ',received_at) AS latestAt "
                        "FROM letter_receipts ORDER BY version DESC")
    return {"receipts": [dict(r) for r in rows]}


@bp.get("/api/pet/status-sharing-url")
def sharing_url():
    owner = device_id()
    token = secrets.token_urlsafe(32)
    expiry = int(time.time()) + 120
    with atomic() as conn:
        conn.execute("DELETE FROM presence_links WHERE expires<=?", (int(time.time()),))
        conn.execute("INSERT OR REPLACE INTO presence_links VALUES(?,?,?)", (access._digest(token), owner, expiry))
    return {"url": "https://" + current_app.config["API_HOST"] + "/share#ticket=" + token, "expiresIn": 120}


@bp.get("/share")
def sharing():
    access._host("API_HOST")
    return page("sharing")


@bp.post("/api/pet/status-sharing")
def grant_presence():
    access._browser_request("API_HOST")
    data = body()
    token, enabled = data.get("ticket"), data.get("enabled")
    if not isinstance(token, str) or len(token) != 43 or type(enabled) is not bool:
        problem(400, "Invalid sharing choice")
    now = int(time.time())
    with atomic() as conn:
        row = conn.execute("DELETE FROM presence_links WHERE token_hash=? AND expires>? RETURNING device_id",
                           (access._digest(token), now)).fetchone()
        if not row:
            problem(401, "Request a fresh link from the paired pet")
        conn.execute("DELETE FROM presence_grants WHERE device_id=? OR expires<=?", (row[0], now))
        if enabled:
            conn.execute("INSERT INTO presence_grants(device_id,expires) VALUES(?,?)", (row[0], now + 3600))
    return {"enabled": enabled, "expiresIn": 3600 if enabled else 0}
