"""Application factory for the DesktopPet v1 cloud service."""
import os
import re
from pathlib import Path

from flask import Flask, g, jsonify, request
from werkzeug.exceptions import HTTPException
from werkzeug.middleware.proxy_fix import ProxyFix

from . import access, chat, cms, pairing, pet, portals
from .common import db, problem


def create_app(config=None):
    app = Flask(__name__, static_folder=None)
    app.config.from_mapping(
        DATABASE=os.environ.get("XUEGAO_DATABASE", "/var/lib/desktop-pet-demo-api/pet.sqlite3"),
        API_HOST="pet-api.example.invalid",
        OPS_HOST="studio.example.invalid",
        MEMORY_HOST="memory.example.invalid",
        ADMIN_HASH=os.environ.get("ADMIN_HASH", ""),
        VISITOR_HASH=os.environ.get("VISITOR_HASH", ""),
        PREVIEW_HASH=os.environ.get("PREVIEW_HASH", ""),
        AUTO_PAIR_HASH=os.environ.get("AUTO_PAIR_HASH", ""),
        MAX_CONTENT_LENGTH=256 * 1024,
    )
    if config:
        app.config.update(config)
    if app.config["AUTO_PAIR_HASH"] and not re.fullmatch(r"[0-9a-f]{64}", app.config["AUTO_PAIR_HASH"]):
        raise ValueError("AUTO_PAIR_HASH must be a lowercase SHA-256 digest")
    app.config.setdefault("MEDIA_ROOT", os.environ.get("XUEGAO_MEDIA_ROOT") or str(Path(app.config["DATABASE"]).parent / "media"))
    direct = app.wsgi_app
    caddy = ProxyFix(direct, x_for=1, x_proto=1, x_host=0, x_port=0, x_prefix=0)

    def dispatch(environ, start_response):
        # The deployment's loopback Caddy hop overwrites X-Forwarded-For.
        if environ.get("REMOTE_ADDR") in ("127.0.0.1", "::1"):
            return caddy(environ, start_response)
        return direct(environ, start_response)

    app.wsgi_app = dispatch
    app.json.ensure_ascii = False

    @app.teardown_appcontext
    def disconnect(_exc):
        conn = g.pop("connection", None)
        if conn is not None:
            conn.close()

    @app.errorhandler(HTTPException)
    def api_error(exc):
        response = exc.get_response()
        response.data = app.json.dumps({"error": exc.description})
        response.content_type = "application/json"
        return response

    @app.before_request
    def check_host():
        host = request.host.lower()
        if host not in {app.config[key] for key in ("API_HOST", "OPS_HOST", "MEMORY_HOST")}:
            problem(404, "Not found")
        expected = (("/api/pet/", "API_HOST"), ("/api/admin/", "OPS_HOST"), ("/api/memory/", "MEMORY_HOST"))
        for prefix, setting in expected:
            if request.path.startswith(prefix) and host != app.config[setting]:
                problem(404, "Not found")

    @app.after_request
    def private_responses(response):
        response.headers.setdefault("Cache-Control", "no-store")
        response.headers.setdefault("X-Content-Type-Options", "nosniff")
        response.headers.setdefault("Referrer-Policy", "no-referrer")
        return response

    @app.get("/healthz")
    def health():
        if request.host.lower() != app.config["API_HOST"]:
            problem(404, "Not found")
        db().execute("SELECT 1 FROM devices LIMIT 1").fetchone()
        return jsonify(service="pet-api", status="ok")

    for bp in (access.bp, pet.bp, chat.bp, pairing.bp, cms.bp, portals.bp):
        app.register_blueprint(bp)
    with app.app_context():
        conn = db()
        conn.execute("PRAGMA journal_mode=WAL")
        schema = Path(__file__).with_name("schema.sql").read_text(encoding="utf-8")
        conn.executescript("BEGIN IMMEDIATE;\n" + schema + access.SCHEMA + pairing.SCHEMA + cms.SCHEMA + portals.SCHEMA + "\nCOMMIT;")
    return app
