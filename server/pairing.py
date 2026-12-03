import hashlib
import re
import time
from uuid import UUID

from flask import Blueprint, request

from .common import atomic, body, db, problem

bp = Blueprint("pairing", __name__)
SCHEMA = """
CREATE TABLE IF NOT EXISTS invitations (
    code_hash TEXT PRIMARY KEY,
    role TEXT NOT NULL CHECK(role IN ('visitor','preview')),
    expires INTEGER NOT NULL
);
"""
SECRET_FORMAT = re.compile(r"[A-Za-z0-9_-]{43}")


def digest(value):
    return hashlib.sha256(value.encode("ascii")).hexdigest()


@bp.post("/api/pet/pair")
def pair():
    data = body()
    if data.get("enableCloudSave") is not True:
        problem(400, "Enable cloud saves on this device before pairing")
    try:
        owner = str(UUID(str(data.get("deviceId", ""))))
    except ValueError:
        problem(400, "Invalid deviceId")
    token = request.headers.get("X-Pet-Token", "")
    code = data.get("inviteCode")
    if not SECRET_FORMAT.fullmatch(token) or not isinstance(code, str) or not SECRET_FORMAT.fullmatch(code):
        problem(400, "Invalid pairing credentials")
    hashed = digest(token)
    with atomic():
        device = db().execute("SELECT token_hash FROM devices WHERE id=?", (owner,)).fetchone()
        if device and device["token_hash"] == hashed:
            return {"deviceId": owner, "paired": True}
        invitation = db().execute(
            "SELECT role FROM invitations WHERE code_hash=? AND expires>?", (digest(code), int(time.time()))
        ).fetchone()
        if invitation is None:
            problem(403, "Invalid or expired invitation")
        if device or db().execute("SELECT 1 FROM devices WHERE token_hash=?", (hashed,)).fetchone():
            problem(409, "Device or credential already bound")
        db().execute("INSERT INTO devices(id,token_hash,role) VALUES (?,?,?)", (owner, hashed, invitation["role"]))
        db().execute("DELETE FROM invitations WHERE code_hash=?", (digest(code),))
    return {"deviceId": owner, "paired": True}, 201
