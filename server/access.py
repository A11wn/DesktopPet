"""Host-scoped authentication for the operations and memory sites."""
import hashlib
import hmac
import secrets
import time

from flask import Blueprint, Response, current_app, jsonify, redirect, request
from werkzeug.security import check_password_hash

from .common import atomic, body, db, device_id, problem
from .pet import unlocked_level


bp = Blueprint("access", __name__)
ADMIN_COOKIE = "__Host-xuegao-admin"
MEMORY_COOKIE = "__Host-xuegao-memory"
ADMIN_TTL = 8 * 60 * 60
MEMORY_TTL = 7 * 24 * 60 * 60
TICKET_TTL = 120

SCHEMA = """
CREATE TABLE IF NOT EXISTS access_sessions (
    token_hash TEXT PRIMARY KEY,
    role TEXT NOT NULL CHECK(role IN ('admin','visitor','preview')),
    expires INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS access_session_expiry ON access_sessions(expires);
CREATE TABLE IF NOT EXISTS access_tickets (
    token_hash TEXT PRIMARY KEY,
    role TEXT NOT NULL CHECK(role IN ('visitor','preview')),
    expires INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS access_ticket_expiry ON access_tickets(expires);
CREATE TABLE IF NOT EXISTS access_limits (
    bucket TEXT PRIMARY KEY,
    attempts INTEGER NOT NULL,
    expires INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS access_limit_expiry ON access_limits(expires);
"""


def _host(setting):
    host = current_app.config[setting].lower()
    if request.host.lower() != host:
        problem(404, "Not found")
    return host


def _browser_request(setting):
    host = _host(setting)
    if request.method in {"GET", "HEAD", "OPTIONS"}:
        return
    origin = request.headers.get("Origin")
    if origin is not None and origin != "https://" + host:
        problem(403, "Origin rejected")
    if request.headers.get("Sec-Fetch-Site") not in (None, "same-origin", "none"):
        problem(403, "Origin rejected")
    if origin is None and request.headers.get("X-CSRF-Protection") != "1":
        problem(403, "Origin required")


@bp.after_request
def _private_response(response):
    response.headers["Cache-Control"] = "no-store"
    response.headers.setdefault("Referrer-Policy", "no-referrer")
    response.headers["X-Content-Type-Options"] = "nosniff"
    return response


def _digest(value):
    return hashlib.sha256(value.encode()).hexdigest()


def _session(cookie):
    token = request.cookies.get(cookie, "")
    if len(token) != 43:
        return None
    row = db().execute(
        "SELECT role FROM access_sessions WHERE token_hash=? AND expires>?",
        (_digest(token), int(time.time())),
    ).fetchone()
    if row is None:
        return None
    role = row[0]
    if (role == "admin") != (cookie == ADMIN_COOKIE):
        return None
    return role


def admin_session():
    """Authenticate every admin API request, including origin checks on writes."""
    _browser_request("OPS_HOST")
    role = _session(ADMIN_COOKIE)
    if role is None:
        problem(401, "Admin login required")
    return role


def memory_session():
    _browser_request("MEMORY_HOST")
    role = _session(MEMORY_COOKIE)
    if role is None:
        problem(401, "Memory login required")
    return role


def _replace_session(role, response):
    # The caller's transaction includes consuming the ticket, when applicable.
    cookie, ttl = (ADMIN_COOKIE, ADMIN_TTL) if role == "admin" else (MEMORY_COOKIE, MEMORY_TTL)
    previous = request.cookies.get(cookie, "")
    if len(previous) == 43:
        db().execute("DELETE FROM access_sessions WHERE token_hash=? AND (role='admin')=?",
                     (_digest(previous), int(role == "admin")))
    token = secrets.token_urlsafe(32)
    now = int(time.time())
    db().execute("DELETE FROM access_sessions WHERE expires<=?", (now,))
    db().execute("INSERT INTO access_sessions (token_hash,role,expires) VALUES (?,?,?)",
                 (_digest(token), role, now + ttl))
    response.set_cookie(cookie, token, max_age=ttl, secure=True, httponly=True, samesite="Strict", path="/")
    return response


def _allow_attempt(scope, identity, per_identity, total, window, key):
    # Opaque, window-specific buckets can be shared by production workers.
    now = int(time.time())
    end = (now // window + 1) * window

    def bucket(label):
        return hmac.new(key.encode(), f"{scope}|{end}|{label}".encode(), hashlib.sha256).hexdigest()

    with atomic():
        db().execute("DELETE FROM access_limits WHERE expires<=?", (now,))
        global_bucket = bucket("all")
        # Once full, a flood from fresh identities cannot create further rows.
        if db().execute("SELECT 1 FROM access_limits WHERE bucket=? AND attempts>=?", (global_bucket, total)).fetchone():
            return False
        for bucket_id, limit in ((bucket("one:" + identity), per_identity), (global_bucket, total)):
            updated = db().execute("""
                INSERT INTO access_limits (bucket,attempts,expires) VALUES (?,1,?)
                ON CONFLICT(bucket) DO UPDATE SET attempts=attempts+1 WHERE attempts<?
            """, (bucket_id, end, limit))
            if updated.rowcount == 0:
                return False
    return True


def _login(is_admin):
    setting = "OPS_HOST" if is_admin else "MEMORY_HOST"
    _browser_request(setting)
    field = "password" if is_admin else "passphrase"
    password = body().get(field)
    try:
        size = len(password.encode("utf-8")) if isinstance(password, str) else 0
    except UnicodeEncodeError:
        size = 0
    if not 1 <= size <= 512:
        problem(400, "Invalid credentials format")
    role_settings = (("admin", "ADMIN_HASH"),) if is_admin else (
        ("visitor", "VISITOR_HASH"), ("preview", "PREVIEW_HASH"))
    hashes = [(role, password_hash(role, name)) for role, name in role_settings]
    if any(not stored for _, stored in hashes):
        problem(503, "Login unavailable")
    if not _allow_attempt(setting, request.remote_addr or "unknown", 10, 60, 900, hashes[0][1]):
        problem(429, "Too many login attempts")
    # Evaluate both memory passphrases even when the first one matches.
    roles = [role for role, stored in hashes if check_password_hash(stored, password)]
    if len(roles) != 1:
        problem(401, "Invalid credentials")
    role = roles[0]
    with atomic():
        if hashes != [(r, password_hash(r, n)) for r, n in role_settings]:
            problem(409, "Credentials changed; try again")
        return _replace_session(role, jsonify(role=role))


def password_hash(role, config_key):
    if role != "admin":
        row = db().execute("SELECT pass_hash FROM memory_codes WHERE role=?", (role,)).fetchone()
        if row:
            return row[0]
    return current_app.config.get(config_key)


def _logout(cookie, setting):
    _browser_request(setting)
    token = request.cookies.get(cookie, "")
    if len(token) == 43:
        with atomic():
            db().execute("DELETE FROM access_sessions WHERE token_hash=? AND (role='admin')=?",
                         (_digest(token), int(cookie == ADMIN_COOKIE)))
    response = Response(status=204)
    response.delete_cookie(cookie, path="/", secure=True, httponly=True, samesite="Strict")
    return response


@bp.post("/api/admin/login")
def admin_login():
    return _login(True)


@bp.post("/api/admin/logout")
def admin_logout():
    return _logout(ADMIN_COOKIE, "OPS_HOST")


@bp.get("/api/admin/session")
def admin_status():
    return jsonify(role=admin_session())


@bp.post("/api/memory/login")
def memory_login():
    return _login(False)


@bp.post("/api/memory/logout")
def memory_logout():
    return _logout(MEMORY_COOKIE, "MEMORY_HOST")


@bp.get("/api/memory/session")
def memory_status():
    return jsonify(role=memory_session())


@bp.get("/api/pet/memory-url")
def memory_url():
    _host("API_HOST")
    device = device_id()
    bucket_key = current_app.config.get("VISITOR_HASH") or "memory-ticket"
    if not _allow_attempt("memory-ticket", device, 12, 120, 60, bucket_key):
        problem(429, "Too many tickets")
    token = secrets.token_urlsafe(32)
    now = int(time.time())
    with atomic():
        if unlocked_level(device) < 3:
            problem(403, "Memory unlocks at level 3")
        row = db().execute("""
            SELECT d.role, r.device_id AS public_registration, coalesce(p.is_primary, 0) AS is_primary
            FROM devices d LEFT JOIN public_registrations r ON r.device_id = d.id
            LEFT JOIN device_profiles p ON p.device_id = d.id WHERE d.id = ?
        """, (device,)).fetchone()
        if row is None or row["role"] not in ("visitor", "preview"):
            problem(403, "Unknown memory role")
        if row["public_registration"] and not row["is_primary"] and row["role"] != "preview":
            problem(403, "This device has not been approved for the private memory site")
        db().execute("DELETE FROM access_tickets WHERE expires<=?", (now,))
        db().execute("INSERT INTO access_tickets (token_hash,role,expires) VALUES (?,?,?)",
                     (_digest(token), row["role"], now + TICKET_TTL))
    url = f"https://{current_app.config['MEMORY_HOST']}/enter#ticket={token}"
    return jsonify(url=url, expiresIn=TICKET_TTL)


@bp.get("/enter")
def ticket_landing():
    _host("MEMORY_HOST")
    nonce = secrets.token_urlsafe(18)
    page = f"""<!doctype html><html lang="zh-CN"><meta charset="utf-8">
<meta name="referrer" content="same-origin"><title>进入雪糕回忆网站</title>
<form method="post" action="/api/memory/redeem"><input type="hidden" name="ticket"></form>
<p>正在打开雪糕回忆网站…</p><noscript>请启用 JavaScript 以使用桌宠通行证。</noscript>
<script nonce="{nonce}">
const ticket = new URLSearchParams(location.hash.slice(1)).get('ticket');
history.replaceState(null, '', location.pathname);
if (ticket) {{
  document.forms[0].elements.ticket.value = ticket;
  document.forms[0].submit();
}} else {{
  location.replace('/');
}}
</script></html>"""
    response = Response(page, mimetype="text/html")
    # Preserve the Origin on the same-site form POST. The fragment is never
    # sent in a Referer, and cross-origin destinations receive no Referer.
    response.headers["Referrer-Policy"] = "same-origin"
    response.headers["Content-Security-Policy"] = (
        f"default-src 'none'; script-src 'nonce-{nonce}'; form-action 'self'; "
        "base-uri 'none'; frame-ancestors 'none'")
    return response


@bp.post("/api/memory/redeem")
def redeem():
    _browser_request("MEMORY_HOST")
    token = request.form.get("ticket", "")
    if len(token) != 43:
        problem(401, "Invalid or expired ticket")
    digest = _digest(token)
    with atomic():
        row = db().execute(
            "DELETE FROM access_tickets WHERE token_hash=? AND expires>? RETURNING role",
            (digest, int(time.time())),
        ).fetchone()
        if row is None:
            problem(401, "Invalid or expired ticket")
        return _replace_session(row[0], redirect("/", code=303))
