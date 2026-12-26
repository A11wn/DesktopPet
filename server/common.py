import hashlib
import sqlite3
from contextlib import contextmanager
from uuid import UUID

from flask import abort, current_app, g, request


def problem(status, message):
    abort(status, description=message)


def db():
    if "connection" not in g:
        conn = sqlite3.connect(current_app.config["DATABASE"], timeout=8, isolation_level=None)
        conn.row_factory = sqlite3.Row
        conn.execute("PRAGMA foreign_keys = ON")
        g.connection = conn
    return g.connection


@contextmanager
def atomic():
    conn = db()
    conn.execute("BEGIN IMMEDIATE")
    try:
        yield conn
        conn.commit()
    except BaseException:
        conn.rollback()
        raise


def body():
    data = request.get_json()
    if not isinstance(data, dict):
        problem(400, "JSON object required")
    return data


def text_field(value, name, maxlen):
    if not isinstance(value, str) or not value.strip() or len(value) > maxlen:
        problem(400, f"Invalid {name}")
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        problem(400, f"Invalid {name}")
    return value


def device_id(claimed=None):
    if request.host.lower() != current_app.config["API_HOST"]:
        problem(404, "Not found")
    token = request.headers.get("X-Pet-Token", "")
    if not token or len(token) > 512:
        problem(401, "Device credential required")
    digest = hashlib.sha256(token.encode("utf-8")).hexdigest()
    row = db().execute("SELECT id FROM devices WHERE token_hash=?", (digest,)).fetchone()
    if not row:
        problem(401, "Invalid device credential")
    owner = row["id"]
    candidates = request.args.getlist("deviceId")
    if request.is_json:
        data = body()
        if "deviceId" in data:
            candidates.append(data["deviceId"])
    if claimed is not None:
        candidates.append(claimed)
    for candidate in candidates:
        try:
            matches = isinstance(candidate, str) and str(UUID(candidate)) == owner
        except ValueError:
            matches = False
        if not matches:
            problem(403, "Device identity mismatch")
    return owner


def admin():
    from .access import admin_session
    return admin_session()
