import hashlib
import hmac
import re
import time
from uuid import UUID

from flask import Blueprint, current_app, request
from werkzeug.exceptions import TooManyRequests

from .access import _allow_attempt
from .common import atomic, body, db, problem

bp = Blueprint("pairing", __name__)
SCHEMA = """
CREATE TABLE IF NOT EXISTS invitations (
    code_hash TEXT PRIMARY KEY,
    role TEXT NOT NULL CHECK(role IN ('visitor','preview')),
    expires INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS public_registrations (
    device_id TEXT PRIMARY KEY REFERENCES devices(id) ON DELETE CASCADE
);
"""
SECRET_FORMAT = re.compile(r"[A-Za-z0-9_-]{43}")
IP_ATTEMPTS = 12
TOTAL_ATTEMPTS = 120
WINDOW_SECONDS = 300


def digest(value):
    return hashlib.sha256(value.encode("ascii")).hexdigest()


@bp.post("/api/pet/pair")
def pair():
    auto_hash = current_app.config["AUTO_PAIR_HASH"]
    bucket_key = current_app.config["ADMIN_HASH"] or auto_hash or "pet-pair"
    if not _allow_attempt("pet-pair", request.remote_addr or "unknown", IP_ATTEMPTS,
                          TOTAL_ATTEMPTS, WINDOW_SECONDS, bucket_key):
        raise TooManyRequests("Too many pairing attempts",
                              retry_after=WINDOW_SECONDS - int(time.time()) % WINDOW_SECONDS)
    data = body()
    if data.get("enableCloudSave") is not True:
        problem(400, "Enable cloud saves on this device before pairing")
    try:
        owner = str(UUID(str(data.get("deviceId", ""))))
    except ValueError:
        problem(400, "Invalid deviceId")
    token = request.headers.get("X-Pet-Token", "")
    auto = "autoPairCode" in data
    if auto == ("inviteCode" in data):
        problem(400, "Provide one pairing credential")
    code = data.get("autoPairCode" if auto else "inviteCode")
    if not SECRET_FORMAT.fullmatch(token) or not isinstance(code, str) or not SECRET_FORMAT.fullmatch(code):
        problem(400, "Invalid pairing credentials")
    hashed = digest(token)
    code_hash = digest(code)
    with atomic():
        device = db().execute("SELECT token_hash FROM devices WHERE id=?", (owner,)).fetchone()
        if device and hmac.compare_digest(device["token_hash"], hashed):
            return {"deviceId": owner, "paired": True}
        if auto:
            if not auto_hash or not hmac.compare_digest(code_hash, auto_hash):
                problem(403, "Invalid pairing credential")
            role = "visitor"
        else:
            invitation = db().execute(
                "SELECT role FROM invitations WHERE code_hash=? AND expires>?", (code_hash, int(time.time()))
            ).fetchone()
            if invitation is None:
                problem(403, "Invalid or expired invitation")
            role = invitation["role"]
        if hmac.compare_digest(hashed, auto_hash) or hmac.compare_digest(hashed, code_hash):
            problem(400, "An independent device token is required")
        if device or db().execute("SELECT 1 FROM devices WHERE token_hash=?", (hashed,)).fetchone():
            problem(409, "Device or credential already bound")
        db().execute("INSERT INTO devices(id,token_hash,role) VALUES (?,?,?)", (owner, hashed, role))
        if auto:
            db().execute("INSERT INTO public_registrations(device_id) VALUES (?)", (owner,))
        else:
            db().execute("DELETE FROM invitations WHERE code_hash=?", (code_hash,))
    return {"deviceId": owner, "paired": True}, 201
