import io
import json
import sqlite3
import tempfile
import unittest
import wave
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from PIL import Image
from werkzeug.security import generate_password_hash

from . import access, create_app
from .common import db


class CmsTests(unittest.TestCase):
    ops = "https://ops.example.test"
    memory = "https://memory.example.test"

    def setUp(self):
        temp = self.enterContext(tempfile.TemporaryDirectory())
        self.media_root = Path(temp, "private")
        self.app = create_app({
            "TESTING": True, "DATABASE": str(Path(temp, "test.sqlite")), "MEDIA_ROOT": str(self.media_root),
            "OPS_HOST": "ops.example.test", "MEMORY_HOST": "memory.example.test",
            "ADMIN_HASH": generate_password_hash("admin", method="pbkdf2:sha256:1000"),
            "VISITOR_HASH": generate_password_hash("visitor", method="pbkdf2:sha256:1000"),
            "PREVIEW_HASH": generate_password_hash("preview", method="pbkdf2:sha256:1000"),
        })
        self.client = self.app.test_client()
        for site, section, field, credential in [
            (self.ops, "admin", "password", "admin"), (self.memory, "memory", "passphrase", "visitor")
        ]:
            response = self.client.post(f"/api/{section}/login", base_url=site,
                                        json={field: credential}, headers={"Origin": site})
            self.assertEqual(response.status_code, 200)

    def get(self, path, *, memory=False):
        response = self.client.get(f"/api/{'memory' if memory else 'admin'}/{path}",
                                   base_url=self.memory if memory else self.ops)
        self.addCleanup(response.close)
        return response

    def save(self, version, content, client=None):
        return (client or self.client).put("/api/admin/cms/draft", base_url=self.ops,
                                           json={"version": version, "content": content}, headers={"Origin": self.ops})

    def post_cms(self, action, version, **fields):
        return self.client.post(f"/api/admin/cms/{action}", base_url=self.ops, headers={"Origin": self.ops},
                                json={"version": version, **fields})

    def upload(self, payload, filename="image.jpg"):
        return self.client.post("/api/admin/media", base_url=self.ops, headers={"Origin": self.ops},
                                data={"file": (io.BytesIO(payload), filename), "caption": "雪糕"})

    def jpeg(self):
        output = io.BytesIO()
        img = Image.new("RGB", (3, 5), "#bb7788")
        exif = Image.Exif()
        exif[274], exif[270] = 6, "private-description"
        img.save(output, "JPEG", exif=exif)
        return output.getvalue()

    def test_music_must_be_valid_and_explicitly_published(self):
        demo = io.BytesIO()
        with wave.open(demo, "wb") as track:
            track.setparams((1, 2, 8000, 0, "NONE", "not compressed"))
            track.writeframes(bytes(8000))
        upload = self.upload(demo.getvalue(), "background.wav")
        self.assertEqual(upload.status_code, 201)
        self.assertEqual(upload.json["kind"], "audio")
        key = upload.json["id"]
        self.assertEqual(self.get("media/" + key, memory=True).status_code, 404)
        draft = self.save(0, {"musicMediaId": key}).json
        self.post_cms("publish", draft["version"])
        self.assertEqual(self.get("media/" + key, memory=True).mimetype, "audio/wav")
        self.assertEqual(self.upload(demo.getvalue()[:-50]).status_code, 400)

    def test_draft_publish_history_and_restore_are_separate(self):
        draft = self.get("cms/draft").json
        self.assertEqual(draft["version"], 0)
        first = self.save(0, {"title": "第一版"}).json["version"]
        self.assertEqual(self.get("content", memory=True).json["version"], 0)
        second = self.post_cms("publish", first).json["version"]
        self.assertEqual(self.get("content", memory=True).json["content"]["title"], "第一版")
        third = self.save(second, {"title": "第二版"}).json["version"]
        fourth = self.post_cms("publish", third).json["version"]
        history = self.get("cms/history").json["versions"]
        self.assertEqual([(v["version"], v["current"]) for v in history], [(third, True), (first, False)])
        self.assertTrue(all(v["publishedAt"] for v in history))
        self.assertEqual(self.post_cms("restore", second, sourceVersion=first).status_code, 409)
        restored = self.post_cms("restore", fourth, sourceVersion=first).json
        self.assertEqual(restored["content"]["title"], "第一版")
        self.assertEqual(self.get("content", memory=True).json["content"]["title"], "第二版")
        self.assertEqual(self.post_cms("publish", fourth).status_code, 409)
        self.assertEqual(self.post_cms("restore", restored["version"], sourceVersion=123).status_code, 404)

    def test_stale_writers_cannot_clobber_each_other(self):
        cookie = self.client.get_cookie(access.ADMIN_COOKIE, domain="ops.example.test")
        workers = [self.app.test_client(), self.app.test_client()]
        for client in workers:
            client.set_cookie(access.ADMIN_COOKIE, cookie.value, domain="ops.example.test")
        with ThreadPoolExecutor(2) as executor:
            results = list(executor.map(lambda c: self.save(0, {"title": "draft"}, c).status_code, workers))
        self.assertEqual(sorted(results), [200, 409])

    def test_private_and_hidden_media_require_current_visible_reference(self):
        response = self.upload(self.jpeg())
        self.assertEqual(response.status_code, 201, response.data)
        key = response.json["id"]
        self.assertEqual(response.json["kind"], "image")
        self.assertEqual(self.get("media").json["items"][0]["id"], key)
        self.assertEqual(self.get("media/" + key, memory=True).status_code, 404)
        with Image.open(io.BytesIO(self.get("media/" + key).data)) as sanitized:
            self.assertEqual((sanitized.format, sanitized.size), ("WEBP", (5, 3)))
            self.assertFalse(sanitized.getexif())
        self.assertEqual(self.get("media/" + key + "?thumb=1").mimetype, "image/webp")
        page = {"album": [{"kind": "image", "mediaId": key, "caption": "only in draft", "featured": True}],
                "hiddenBlocks": ["letter"], "letter": {"body": "secret", "signature": "private"},
                "sections": [{"title": "secret section", "hidden": True}]}
        draft = self.save(0, page).json["version"]
        live = self.post_cms("publish", draft).json
        public = self.get("content", memory=True).json["content"]
        self.assertTrue(public["album"][0]["featured"])
        self.assertNotIn("secret", json.dumps(public))
        self.assertEqual(self.get("media/" + key, memory=True).status_code, 200)
        page["album"][0]["hidden"] = True
        new_draft = self.save(live["version"], page).json["version"]
        self.assertEqual(self.get("media/" + key, memory=True).status_code, 200)
        self.post_cms("publish", new_draft)
        self.assertEqual(self.get("content", memory=True).json["content"]["album"], [])
        self.assertEqual(self.get("media/" + key + "?thumb=1", memory=True).status_code, 404)
        self.assertEqual(self.get("media/" + key).status_code, 200)

    def test_rejects_unknown_assets_invalid_content_and_forged_files(self):
        for value in [{"coverMediaId": "f" * 32}, {"startDate": "2026-02-31"}, {"album": [{}]},
                      {"sections": [None]}, {"hiddenBlocks": ["unknown"]}]:
            self.assertEqual(self.save(0, value).status_code, 400)
        for binary in [b"<svg><script>unsafe</script></svg>", b"\0\0\0\x14ftypmp42"]:
            self.assertEqual(self.upload(binary).status_code, 400)
        self.assertEqual(self.get("media").json["items"], [])
        self.assertEqual(list(self.media_root.iterdir()), [])

    def test_database_failure_leaves_no_published_upload(self):
        with self.app.app_context():
            db().execute("CREATE TRIGGER force_failure BEFORE INSERT ON media BEGIN SELECT RAISE(ABORT,'failed'); END;")
        with self.assertRaises(sqlite3.IntegrityError):
            self.upload(self.jpeg())
        self.assertEqual(list(self.media_root.iterdir()), [])

    def test_recovers_interrupted_upload_and_serves_multi_photo_timeline(self):
        key = "c" * 32
        self.media_root.mkdir()
        (self.media_root / key).mkdir()
        (self.media_root / key / "original.webp").write_bytes(b"orphan")
        (self.media_root / (".pending-" + key)).touch()
        one = self.upload(self.jpeg() + bytes(300 * 1024)).json["id"]
        self.assertFalse((self.media_root / key).exists())
        two = self.upload(self.jpeg()).json["id"]
        first = self.save(0, {"timeline": [{"mediaIds": [one, two]}]})
        self.assertEqual(first.json["content"]["timeline"][0]["mediaId"], one)
        published = self.post_cms("publish", first.json["version"]).json["version"]
        self.assertEqual(self.get("media/" + two, memory=True).status_code, 200)
        hidden = self.save(published, {"timeline": [{"mediaIds": [one, two]}], "hiddenBlocks": ["timeline"]})
        self.post_cms("publish", hidden.json["version"])
        self.assertEqual(self.get("media/" + two, memory=True).status_code, 404)

    def test_mp4_track_check_private_range_and_image_only_cover(self):
        def box(kind, payload):
            return (len(payload) + 8).to_bytes(4, "big") + kind + payload
        def clip(handler):
            return (box(b"ftyp", b"mp42\0\0\0\0isom") + box(b"mdat", b"\0" * 16) +
                    box(b"moov", box(b"trak", box(b"mdia", box(b"hdlr", b"\0" * 8 + handler)))))
        self.assertEqual(self.upload(clip(b"soun"), "music.mp4").status_code, 400)
        movie = clip(b"vide")
        key = self.upload(movie, "cat.mp4").json["id"]
        self.assertEqual(self.get("media/" + key).data, movie)
        self.assertEqual(self.get("media/" + key + "?thumb=1").status_code, 404)
        self.assertEqual(self.save(0, {"coverMediaId": key}).status_code, 400)
        self.assertEqual(self.save(0, {"monthPhotos": [{"month": "2025-12", "mediaId": key}]}).status_code, 400)
        self.assertEqual(self.get("media/" + key, memory=True).status_code, 404)
        draft = self.save(0, {"heroVideoId": key}).json
        self.assertEqual(self.get("media/" + key, memory=True).status_code, 404)
        self.post_cms("publish", draft["version"])
        self.assertEqual(self.get("media/" + key, memory=True).data, movie)
        response = self.client.get("/api/admin/media/" + key, base_url=self.ops, headers={"Range": "bytes=0-7"})
        self.addCleanup(response.close)
        self.assertEqual((response.status_code, response.data), (206, movie[:8]))

    def test_old_published_content_and_history_map_only_dated_photos(self):
        first, second = [self.upload(self.jpeg()).json["id"] for _ in range(2)]
        timeline = [
            {"date": "2025-10-05", "mediaId": "", "title": "没有照片"},
            {"date": "2025年10月24日", "mediaIds": [first, second], "title": "到家"},
            {"date": "2025-10-28", "mediaId": second, "title": "同月的第二张"},
            {"date": "2025-11", "mediaId": second, "title": "十一月"},
            {"date": "2026-02-30", "mediaId": second, "title": "无效日期"},
            {"date": "初次相遇", "mediaId": first, "title": "旧章节"},
        ]
        old = {"startDate": "2026-02-01", "timeline": timeline,
               "album": [{"mediaId": second, "kind": "image", "category": "自定义旧类别"}]}
        with self.app.app_context():
            db().execute("INSERT INTO cms_content VALUES('memory',9,'published',?)", (json.dumps(old),))
        expected = [{"month": "2025-10", "mediaId": first, "caption": "到家"},
                    {"month": "2025-11", "mediaId": second, "caption": "十一月"}]
        for payload in [self.get("cms/draft").json, self.get("content", memory=True).json]:
            content = payload["content"]
            self.assertEqual((content["birthDate"], content["arrivalDate"], content["startDate"]),
                             ("2025-08-16", "2025-10-24", "2026-02-01"))
            self.assertEqual((content["heroVideoId"], content["monthPhotos"]), ("", expected))
            self.assertEqual(content["timeline"], timeline)
            self.assertEqual(content["album"], old["album"])
        saved = self.save(9, {**old, "monthPhotos": [], "arrivalDate": "2026-01-08", "birthDate": "2025-09-02"}).json
        self.assertEqual(saved["content"]["monthPhotos"], [])
        published = self.post_cms("publish", saved["version"]).json
        snapshot = self.get("content", memory=True).json["content"]
        self.assertEqual((snapshot["arrivalDate"], snapshot["birthDate"], snapshot["monthPhotos"]),
                         ("2026-01-08", "2025-09-02", []))
        restored = self.post_cms("restore", published["version"], sourceVersion=9).json
        self.assertEqual(restored["content"]["monthPhotos"], expected)
        self.assertEqual(self.get("cms/draft").json["content"]["timeline"], timeline)

    def test_month_photo_validation_and_hidden_media_access(self):
        photo, old_album = [self.upload(self.jpeg()).json["id"] for _ in range(2)]
        row = {"month": "2025-10", "mediaId": photo, "caption": "照片"}
        for wrong in [{"monthPhotos": [row, row]}, {"monthPhotos": [{**row, "month": "2025-1"}]},
                      {"monthPhotos": [{**row, "month": "2025-13"}]}, {"monthPhotos": [{"month": "2025-10"}]},
                      {"monthPhotos": [{**row, "mediaId": "e"*32}]}, {"heroVideoId": photo},
                      {"arrivalDate": "2025-15-23"}, {"birthDate": "2025-02-29"}]:
            self.assertEqual(self.save(0, wrong).status_code, 400)
        page = {"monthPhotos": [row], "album": [{"mediaId": old_album, "kind": "image", "category": "从前"}]}
        draft = self.save(0, page).json
        self.assertEqual(self.get("media/" + photo, memory=True).status_code, 404)
        version = self.post_cms("publish", draft["version"]).json["version"]
        self.assertEqual(self.get("media/" + photo + "?thumb=1", memory=True).status_code, 200)
        self.assertEqual(self.get("media/" + old_album, memory=True).status_code, 200)
        for hidden, photo_status, old_status in [(["timeline"], 404, 200), (["album"], 200, 404)]:
            draft = self.save(version, {**page, "hiddenBlocks": hidden}).json
            version = self.post_cms("publish", draft["version"]).json["version"]
            content = self.get("content", memory=True).json["content"]
            self.assertEqual(len(content["monthPhotos"]), int(photo_status == 200))
            self.assertEqual(self.get("media/"+photo, memory=True).status_code, photo_status)
            self.assertEqual(self.get("media/"+old_album, memory=True).status_code, old_status)

    def test_write_and_reads_require_matching_site_and_session(self):
        guest = self.app.test_client()
        for host, path in [(self.ops, "/api/admin/cms/draft"), (self.ops, "/api/admin/media"),
                           (self.memory, "/api/memory/content"), (self.memory, "/api/memory/media/missing")]:
            self.assertEqual(guest.get(path, base_url=host).status_code, 401)
        self.assertEqual(self.client.get("/api/admin/media", base_url=self.memory).status_code, 404)
        self.assertEqual(self.client.get("/api/memory/content", base_url=self.ops).status_code, 404)
        self.assertEqual(self.client.put("/api/admin/cms/draft", base_url=self.ops,
                                         json={"version": 0, "content": {}}).status_code, 403)


if __name__ == "__main__":
    unittest.main()
