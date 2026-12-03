"""Versioned memory-site content and authenticated media delivery."""
import json
import os
import re
import shutil
import tempfile
import time
import warnings
import wave
from datetime import date
from pathlib import Path
from uuid import uuid4

from flask import Blueprint, current_app, jsonify, request, send_file
from PIL import Image, ImageOps, UnidentifiedImageError

from .access import memory_session
from .common import admin, atomic, body, db, problem


bp = Blueprint("cms", __name__)
SCHEMA = """
CREATE TABLE IF NOT EXISTS cms_publications (
    page_key TEXT NOT NULL,
    version INTEGER NOT NULL,
    published_at TEXT NOT NULL DEFAULT (strftime('%Y-%m-%dT%H:%M:%SZ','now')),
    PRIMARY KEY (page_key, version),
    FOREIGN KEY (page_key, version) REFERENCES cms_content(page_key, version)
);
"""
PAGE = "memory"
UPLOAD_LIMIT = 64 * 1024 * 1024
MAX_PIXELS = 24_000_000
BLOCKS = ("timeline", "album", "letter", "sections")
BIRTH_DATE = "2025-08-16"
ARRIVAL_DATE = "2025-10-24"


@bp.record_once
def allow_multipart_upload(state):
    # The per-request setter was added in Flask 3.1. This works on older distro builds too.
    class MediaRequest(state.app.request_class):
        @property
        def max_content_length(self):
            if self.method == "POST" and self.path == "/api/admin/media":
                return UPLOAD_LIMIT + 1024 * 1024  # Includes multipart headers.
            return super().max_content_length
    state.app.request_class = MediaRequest


def mapping(value, name):
    if not isinstance(value, dict):
        problem(400, f"Invalid {name}")
    return value


def string(obj, name, limit):
    value = obj.get(name, "")
    if not isinstance(value, str) or len(value) > limit or "\x00" in value:
        problem(400, f"Invalid {name}")
    try:
        value.encode("utf-8")
    except UnicodeEncodeError:
        problem(400, f"Invalid {name}")
    return value


def flag(obj, name):
    value = obj.get(name, False)
    if not isinstance(value, bool):
        problem(400, f"Invalid {name}")
    return value


def items(obj, name, limit):
    values = obj.get(name, [])
    if not isinstance(values, list) or len(values) > limit:
        problem(400, f"Invalid {name}")
    return [mapping(item, name) for item in values]


def letter_fields(obj):
    return {k: string(obj, k, length) for k, length in (("title", 160), ("body", 20000), ("signature", 160))}


def calendar_date(obj, name, default=""):
    value = string(obj, name, 10) or default
    if value:
        try:
            if date.fromisoformat(value).isoformat() != value:
                raise ValueError
        except ValueError:
            problem(400, f"Invalid {name}")
    return value


def legacy_month(label):
    # Accept explicit numeric or Chinese dates. Undated chapter labels stay in the old album.
    if not isinstance(label, str):
        return None
    label = label.strip()
    match = (re.fullmatch(r"([0-9]{4})-(\d{1,2})(?:-(\d{1,2}))?", label)
             or re.fullmatch(r"([0-9]{4})年(\d{1,2})月(?:(\d{1,2})日)?", label))
    if match:
        year, month, day = match.groups()
        try:
            return date(int(year), int(month), int(day or "1")).isoformat()[:7]
        except ValueError:
            return None
    return None


def months_from_timeline(entries):
    months = {}
    for entry in entries:
        month = legacy_month(entry.get("date"))
        gallery = entry.get("mediaIds") or []
        image = entry.get("mediaId") or (gallery[0] if gallery else "")
        if month and image and month not in months:
            months[month] = {"month": month, "mediaId": image, "caption": entry.get("title", "")}
    return list(months.values())


def saved_content(raw):
    content = json.loads(raw)
    content.setdefault("birthDate", BIRTH_DATE)
    content.setdefault("arrivalDate", ARRIVAL_DATE)
    content.setdefault("heroVideoId", "")
    if "monthPhotos" not in content:
        content["monthPhotos"] = months_from_timeline(content.get("timeline", []))
    return content


def content_fields(value):
    obj = mapping(value, "content")
    ids = {}

    def media_id(entry, name, kind, required=False):
        key = string(entry, name, 36)
        if key:
            if not re.fullmatch(r"[0-9a-f]{32}", key) or ids.setdefault(key, kind) != kind:
                problem(400, f"Invalid {name}")
        elif required:
            problem(400, f"Missing {name}")
        return key

    result = {k: string(obj, k, length) for k, length in (("title", 160), ("intro", 8000))}
    result["startDate"] = calendar_date(obj, "startDate")
    result["birthDate"] = calendar_date(obj, "birthDate", BIRTH_DATE)
    result["arrivalDate"] = calendar_date(obj, "arrivalDate", ARRIVAL_DATE)
    result["heroVideoId"] = media_id(obj, "heroVideoId", "video")
    result["coverMediaId"] = media_id(obj, "coverMediaId", "image")
    result["musicMediaId"] = media_id(obj, "musicMediaId", "audio")
    hidden = obj.get("hiddenBlocks", [])
    if not isinstance(hidden, list) or len(hidden) > len(BLOCKS) or any(k not in BLOCKS for k in hidden):
        problem(400, "Invalid hiddenBlocks")
    result["hiddenBlocks"] = list(dict.fromkeys(hidden))
    result["timeline"] = []
    for item in items(obj, "timeline", 150):
        main = media_id(item, "mediaId", "image")
        gallery = item.get("mediaIds", [])
        if not isinstance(gallery, list) or len(gallery) > 12:
            problem(400, "Invalid timeline mediaIds")
        ordered = [main] if main else []
        for value in gallery:
            key = media_id({"mediaId": value}, "mediaId", "image", required=True)
            if key not in ordered:
                ordered.append(key)
        if len(ordered) > 12:
            problem(400, "At most twelve images per timeline entry")
        result["timeline"].append({"date": string(item, "date", 64), "title": string(item, "title", 160),
                                   "body": string(item, "body", 8000), "mediaId": ordered[0] if ordered else "",
                                   "mediaIds": ordered})
    if "monthPhotos" not in obj:
        result["monthPhotos"] = months_from_timeline(result["timeline"])
    else:
        monthly = {}
        for item in items(obj, "monthPhotos", 600):
            month = string(item, "month", 7)
            if not re.fullmatch(r"[0-9]{4}-[0-9]{2}", month) or legacy_month(month) != month:
                problem(400, "Expected a valid YYYY-MM")
            if month in monthly:
                problem(400, "Only one photograph per month")
            monthly[month] = {"month": month, "mediaId": media_id(item, "mediaId", "image", required=True),
                              "caption": string(item, "caption", 1000)}
        result["monthPhotos"] = list(monthly.values())
    result["album"] = []
    for item in items(obj, "album", 400):
        kind = item.get("kind")
        if kind not in ("image", "video"):
            problem(400, "Invalid album kind")
        result["album"].append({"mediaId": media_id(item, "mediaId", kind, required=True), "kind": kind,
                                "caption": string(item, "caption", 1000), "category": string(item, "category", 128),
                                "hidden": flag(item, "hidden"), "featured": flag(item, "featured")})
    letter = mapping(obj.get("letter", {}), "letter")
    result["letter"] = letter_fields(letter)
    result["letter"]["archive"] = [
        {**letter_fields(item), "date": string(item, "date", 64)} for item in items(letter, "archive", 60)
    ]
    result["sections"] = [{"title": string(item, "title", 160), "body": string(item, "body", 16000),
                           "hidden": flag(item, "hidden")} for item in items(obj, "sections", 50)]
    if ids:
        keys = list(ids)
        stored = {}
        for start in range(0, len(keys), 400):
            batch = keys[start:start + 400]
            params = ",".join("?" for _ in batch)
            stored.update({r["id"]: r["mime_type"].split("/")[0] for r in db().execute(
                f"SELECT id,mime_type FROM media WHERE id IN ({params})", batch)})
        if ids != stored:
            problem(400, "Unknown media or incorrect media kind")
    return result


def visible(content):
    result = dict(content)
    hidden = result.get("hiddenBlocks", [])
    for key in ("timeline", "album", "sections"):
        result[key] = [] if key in hidden else [item for item in result.get(key, []) if not item.get("hidden")]
    if "timeline" in hidden:
        result["monthPhotos"] = []
    if "letter" in hidden:
        result["letter"] = {**letter_fields({}), "archive": []}
    return result


def snapshot(status):
    row = db().execute("SELECT version,content_json FROM cms_content WHERE page_key=? AND status=?",
                       (PAGE, status)).fetchone()
    if row:
        return {"version": row["version"], "content": saved_content(row["content_json"])}
    if status == "draft":
        return snapshot("published")
    return {"version": 0, "content": content_fields({})}


def version_int(obj, name):
    value = obj.get(name)
    if type(value) != int or not 0 <= value <= 2**63 - 1:
        problem(400, f"Invalid {name}")
    return value


def check_draft(data):
    current = snapshot("draft")
    if version_int(data, "version") != current["version"]:
        problem(409, "Draft changed; reload before saving")
    return current


def next_draft(content):
    conn = db()
    version = conn.execute("SELECT coalesce(max(version),0)+1 FROM cms_content WHERE page_key=?", (PAGE,)).fetchone()[0]
    conn.execute("DELETE FROM cms_content WHERE page_key=? AND status='draft'", (PAGE,))
    conn.execute("INSERT INTO cms_content(page_key,version,status,content_json) VALUES(?,?,'draft',?)",
                 (PAGE, version, json.dumps(content, ensure_ascii=False, separators=(",", ":"))))
    return {"version": version, "content": content}


@bp.route("/api/admin/cms/draft", methods=["GET", "PUT"])
def draft():
    admin()
    if request.method in ("GET", "HEAD"):
        return jsonify(snapshot("draft"))
    data = body()
    with atomic():
        check_draft(data)
        new = next_draft(content_fields(data.get("content")))
    return jsonify(new)


@bp.post("/api/admin/cms/publish")
def publish():
    admin()
    data = body()
    with atomic() as conn:
        draft = check_draft(data)
        conn.execute("UPDATE cms_content SET status='archived' WHERE page_key=? AND status='published'", (PAGE,))
        promoted = conn.execute("UPDATE cms_content SET status='published' WHERE page_key=? AND status='draft'", (PAGE,))
        if not promoted.rowcount:
            problem(409, "Save a draft before publishing")
        conn.execute("INSERT INTO cms_publications(page_key,version) VALUES(?,?)", (PAGE, draft["version"]))
        result = next_draft(draft["content"])
        result["publishedVersion"] = draft["version"]
    return jsonify(result)


@bp.get("/api/admin/cms/history")
def history():
    admin()
    rows = db().execute("""SELECT c.version,c.content_json,c.status,p.published_at FROM cms_content c
        LEFT JOIN cms_publications p USING(page_key,version)
        WHERE page_key=? AND status IN ('published','archived') ORDER BY c.version DESC""", (PAGE,))
    return jsonify(versions=[{"version": r["version"], "publishedAt": r["published_at"],
                              "title": json.loads(r["content_json"]).get("title", ""),
                              "current": r["status"] == "published"} for r in rows])


@bp.post("/api/admin/cms/restore")
def restore():
    admin()
    data = body()
    with atomic() as conn:
        check_draft(data)
        source = conn.execute("""SELECT content_json FROM cms_content WHERE page_key=? AND version=?
            AND status IN ('published','archived')""", (PAGE, version_int(data, "sourceVersion"))).fetchone()
        if not source:
            problem(404, "Published version not found")
        result = next_draft(saved_content(source[0]))
    return jsonify(result)


@bp.get("/api/memory/content")
def memory_content():
    memory_session()
    page = snapshot("published")
    page["content"] = visible(page["content"])
    return jsonify(page)


@bp.get("/api/memory/version")
def published_version():
    memory_session()
    row = db().execute("SELECT version FROM cms_content WHERE page_key=? AND status='published'", (PAGE,)).fetchone()
    return {"version": row[0] if row else 0}


def image_files(source, bundle):
    try:
        with warnings.catch_warnings(), Image.open(source, formats=["JPEG", "PNG", "WEBP"]) as image:
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            if image.width * image.height > MAX_PIXELS:
                problem(413, "Image exceeds 24 megapixels")
            if getattr(image, "is_animated", False):
                problem(400, "Upload a still image or an MP4 video")
            image.load()
            upright = ImageOps.exif_transpose(image)
            alpha = "A" in upright.getbands() or "transparency" in upright.info
            clean = upright.convert("RGBA" if alpha else "RGB")
            clean.info.clear()
            clean.save(bundle / "original.webp", "WEBP", quality=88, method=3, exif=b"", icc_profile=b"", xmp=b"")
            clean.thumbnail((512, 512), Image.Resampling.LANCZOS)
            clean.save(bundle / "thumb.webp", "WEBP", quality=78, method=3)
    except (Image.DecompressionBombWarning, Image.DecompressionBombError):
        problem(413, "Image too large")
    except (UnidentifiedImageError, OSError, SyntaxError, ValueError):
        problem(400, "Unreadable image; upload JPEG, PNG, WebP or MP4")


def validate_mp4(source):
    # Inspect ISO BMFF box boundaries and the track handler without decoding video.
    visited = 0
    with source.open("rb") as stream:
        def boxes(start, end):
            nonlocal visited
            while start < end:
                visited += 1
                if visited > 12000 or end - start < 8:
                    problem(400, "Invalid MP4 structure")
                stream.seek(start)
                header = stream.read(8)
                size, kind = int.from_bytes(header[:4], "big"), header[4:]
                header_size = 8
                if size == 1:
                    size = int.from_bytes(stream.read(8), "big")
                    header_size = 16
                elif size == 0:
                    size = end - start
                if size < header_size or size > end - start:
                    problem(400, "Invalid MP4 box size")
                yield kind, start + header_size, start + size
                start += size

        top = list(boxes(0, source.stat().st_size))
        if not top or top[0][0] != b"ftyp" or not any(tag == b"mdat" and b > a for tag, a, b in top):
            problem(400, "MP4 requires a file type and media payload")
        _, start, end = top[0]
        if not 8 <= end - start <= 4096 or (end - start) % 4:
            problem(400, "Invalid MP4 file type")
        stream.seek(start)
        ftyp = stream.read(end - start)
        brands = [ftyp[:4]] + [ftyp[i:i+4] for i in range(8, len(ftyp), 4)]
        if not any(b.startswith(b"iso") or b in {b"mp41", b"mp42", b"avc1", b"M4V ", b"MSNV"}
                   for b in brands):
            problem(400, "Unsupported MP4 brand")
        for moov, start, end in top:
            if moov != b"moov":
                continue
            for trak, a, b in boxes(start, end):
                if trak != b"trak":
                    continue
                for mdia, c, d in boxes(a, b):
                    if mdia != b"mdia":
                        continue
                    for handler, e, f in boxes(c, d):
                        if handler == b"hdlr" and f-e >= 12:
                            stream.seek(e + 8)
                            if stream.read(4) == b"vide":
                                return
        problem(400, "MP4 contains no video track")


def media_info(row):
    mime = row["mime_type"]
    return {"id": row["id"], "kind": mime.split("/")[0], "caption": row["caption"],
            "mimeType": mime, "byteLength": row["byte_length"], "hasThumbnail": mime.startswith("image/")}


def write_music(source, destination):
    try:
        with wave.open(str(source), "rb") as track:
            channels, width, rate, frames = track.getparams()[:4]
            if channels not in (1, 2) or width not in (1, 2, 3, 4) or not 8000 <= rate <= 96000:
                problem(400, "Use mono or stereo PCM WAV at 8–96 kHz")
            if not 0 < frames <= rate * 600 or frames * channels * width > UPLOAD_LIMIT:
                problem(400, "Music must be under ten minutes and 64 MiB")
            with wave.open(str(destination), "wb") as output:
                output.setparams((channels, width, rate, frames, "NONE", "not compressed"))
                while frames:
                    count = min(32768, frames)
                    chunk = track.readframes(count)
                    if len(chunk) != count * channels * width:
                        problem(400, "Incomplete WAV")
                    output.writeframesraw(chunk)
                    frames -= count
    except (wave.Error, EOFError, ValueError, OverflowError):
        problem(400, "Unreadable PCM WAV")


def sync_directory(path):
    if os.name == "posix":
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)


def recover_uploads(conn, root):
    # A terminated worker can leave a renamed bundle just before SQLite commits.
    # Writers hold BEGIN IMMEDIATE while moving bundles or settling their markers.
    for marker in root.glob(".pending-*"):
        key = marker.name.removeprefix(".pending-")
        if not re.fullmatch(r"[0-9a-f]{32}", key):
            continue
        if not conn.execute("SELECT 1 FROM media WHERE id=?", (key,)).fetchone() and (root / key).is_dir():
            shutil.rmtree(root / key)
        marker.unlink(missing_ok=True)
    cutoff = time.time() - 86400
    for abandoned in root.glob(".upload-*"):
        try:
            if abandoned.is_dir() and abandoned.stat().st_mtime < cutoff:
                shutil.rmtree(abandoned, ignore_errors=True)
        except FileNotFoundError:
            pass  # Another active upload finished while this worker scanned.


@bp.route("/api/admin/media", methods=["GET", "POST"])
def media_library():
    admin()
    if request.method in ("GET", "HEAD"):
        return jsonify(items=[media_info(row) for row in db().execute("SELECT * FROM media ORDER BY rowid DESC")])
    uploads = request.files.getlist("file")
    if len(uploads) != 1:
        problem(400, "Upload one file per request")
    caption = string(request.form, "caption", 1000)
    root = Path(current_app.config["MEDIA_ROOT"])
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    key = uuid4().hex
    destination = root / key
    with tempfile.TemporaryDirectory(dir=root, prefix=".upload-") as staging:
        source = Path(staging) / "upload"
        bundle = Path(staging) / "bundle"
        bundle.mkdir(mode=0o700)
        total = 0
        with source.open("wb") as output:
            while chunk := uploads[0].stream.read(256 * 1024):
                total += len(chunk)
                if total > UPLOAD_LIMIT:
                    problem(413, "Upload exceeds 64 MiB")
                output.write(chunk)
        with source.open("rb") as input_file:
            header = input_file.read(12)
        if header[:4] == b"RIFF" and header[8:] == b"WAVE":
            filename, mime = "original.wav", "audio/wav"
            write_music(source, bundle / filename)
        elif header[4:8] == b"ftyp":
            validate_mp4(source)
            filename, mime = "original.mp4", "video/mp4"
            source.rename(bundle / filename)
        else:
            image_files(source, bundle)
            filename, mime = "original.webp", "image/webp"

        length = (bundle / filename).stat().st_size
        for stored in bundle.iterdir():
            with stored.open("rb+") as stream:
                os.fsync(stream.fileno())
        sync_directory(bundle)
        marker = root / (".pending-" + key)
        try:
            with atomic() as conn:
                recover_uploads(conn, root)
                conn.execute("INSERT INTO media(id,storage_key,mime_type,byte_length,caption) VALUES(?,?,?,?,?)",
                             (key, f"{key}/{filename}", mime, length, caption))
                marker.touch(exist_ok=False)
                sync_directory(root)
                bundle.rename(destination)
                sync_directory(root)
        except BaseException:
            if marker.exists():
                with atomic() as conn:
                    recover_uploads(conn, root)
            raise
        marker.unlink(missing_ok=True)
    return jsonify(media_info(db().execute("SELECT * FROM media WHERE id=?", (key,)).fetchone())), 201


def send_media(key):
    row = db().execute("SELECT * FROM media WHERE id=?", (key,)).fetchone()
    if not row:
        problem(404, "Media not found")
    root = Path(current_app.config["MEDIA_ROOT"]).resolve()
    path = (root / row["storage_key"]).resolve()
    if not path.is_relative_to(root) or path.parent == root:
        problem(404, "Media not found")
    mime = row["mime_type"]
    if request.args.get("thumb") == "1":
        if not mime.startswith("image/"):
            problem(404, "Thumbnail not available")
        path, mime = path.with_name("thumb.webp"), "image/webp"
    if not path.is_file():
        problem(404, "Media not found")
    response = send_file(path, mimetype=mime, conditional=True)
    response.headers["Cache-Control"] = "private, no-store"
    response.headers["X-Content-Type-Options"] = "nosniff"
    return response


@bp.get("/api/admin/media/<key>")
def admin_media(key):
    admin()
    return send_media(key)


@bp.get("/api/memory/media/<key>")
def memory_media(key):
    memory_session()
    content = visible(snapshot("published")["content"])
    ids = {content.get("coverMediaId"), content.get("musicMediaId"), content.get("heroVideoId")}
    ids.update(item.get("mediaId") for kind in ("timeline", "album", "monthPhotos") for item in content[kind])
    for item in content["timeline"]:
        ids.update(item.get("mediaIds", []))
    if key not in ids:
        problem(404, "Media not found")
    return send_media(key)
