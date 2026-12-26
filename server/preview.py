"""Run the two T24 sites on loopback with persistent, user-local preview data."""
import hashlib
import os
import sys
import threading
from pathlib import Path
from uuid import uuid4

from werkzeug.security import generate_password_hash
from werkzeug.serving import make_server

from . import cms, create_app, pet
from .common import db
from .portals import adjusted_save

MEMORY = "127.0.0.1:18641"
OPS = "localhost:18642"


def seed(app):
    studio = app.test_client()
    headers = {"Origin": "https://" + OPS}
    url = "https://" + OPS
    studio.post("/api/admin/login", base_url=url, headers=headers, json={"password": "studio-demo-24"})
    draft = dict(title="雪糕的回忆相册", birthDate=cms.BIRTH_DATE, arrivalDate=cms.ARRIVAL_DATE,
                 monthPhotos=[], album=[])
    first = studio.put("/api/admin/cms/draft", base_url=url, headers=headers, json={"version": 0, "content": draft})
    assert first.status_code == 200, first.status
    published = studio.post("/api/admin/cms/publish", base_url=url, headers=headers, json={"version": first.json["version"]})
    assert published.status_code == 200, published.status
    with app.app_context():
        for name, role, level in (("主设备 · 示例", "visitor", 3), ("预演设备 · 示例", "preview", 5)):
            key = str(uuid4())
            db().execute("INSERT INTO devices(id,role,token_hash,save_json) VALUES(?,?,?,?)",
                         (key, role, hashlib.sha256(uuid4().bytes).hexdigest(), pet.encode(adjusted_save(None, "previewLevel", level))))
            db().execute("INSERT INTO device_profiles VALUES(?,?,?)", (key, name, role == "visitor"))


def preview_directory():
    if os.name == "nt":
        base = Path(os.environ.get("LOCALAPPDATA") or Path.home() / "AppData" / "Local")
    elif sys.platform == "darwin":
        base = Path.home() / "Library" / "Application Support"
    else:
        base = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local" / "share")
    return base / "Xuegao" / "PublicMemoryPreview"


def preview_app(directory):
    directory = Path(directory)
    directory.mkdir(parents=True, exist_ok=True, mode=0o700)
    dbfile = directory / "demo.sqlite3"
    new_demo = not dbfile.exists()
    config = {k.upper() + "_HASH": generate_password_hash(password)
              for k, password in (("admin", "studio-demo-24"), ("preview", "memory-check-24"), ("visitor", "memory-demo-24"))}
    app = create_app(dict(config, DATABASE=str(dbfile), MEDIA_ROOT=str(directory / "media"), TEMPLATES_AUTO_RELOAD=True,
                          MEMORY_HOST=MEMORY, OPS_HOST=OPS, API_HOST="api.localhost:18643"))
    if new_demo:
        seed(app)
    return app


def serve_demo(directory):
    app = preview_app(directory)
    def local_demo(environ, start_response):
        host = environ.get("HTTP_HOST", "")
        if host in (MEMORY, OPS) and environ.get("HTTP_ORIGIN") == "http://" + host:
            environ["HTTP_ORIGIN"] = "https://" + host
        return app(environ, start_response)
    servers = [make_server("127.0.0.1", port, local_demo, threaded=True) for port in (18641, 18642)]
    threading.Thread(target=servers[0].serve_forever, daemon=True).start()
    print(f"Memory http://{MEMORY}/  memory-demo-24\nStudio http://{OPS}/  studio-demo-24", flush=True)
    try:
        servers[1].serve_forever()
    finally:
        servers[0].shutdown()
        for server in servers:
            server.server_close()


if __name__ == "__main__":
    serve_demo(preview_directory())
