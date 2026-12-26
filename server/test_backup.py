import os
import sqlite3
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path
from unittest.mock import patch

from . import backup


class BackupTests(unittest.TestCase):
    def setUp(self):
        root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.database = root / "live.sqlite3"
        self.media = root / "media"
        self.output = root / "backups"
        self.now = datetime(2026, 12, 3, tzinfo=timezone.utc)
        self.conn = sqlite3.connect(self.database)
        self.addCleanup(self.conn.close)
        self.conn.execute("PRAGMA journal_mode=WAL")
        self.conn.execute("CREATE TABLE media(storage_key TEXT, mime_type TEXT, byte_length INT)")
        self.add_media("first")

    def add_media(self, directory):
        folder = self.media / directory
        folder.mkdir(parents=True)
        (folder / "original.webp").write_bytes(b"original")
        (folder / "thumb.webp").write_bytes(b"thumbnail")
        self.conn.execute("INSERT INTO media VALUES(?,?,?)", (directory + "/original.webp", "image/webp", 8))
        self.conn.commit()

    def capture(self, days=0):
        return backup.capture(self.database, self.media, self.output, now=self.now + timedelta(days=days))

    def test_wal_snapshot_uses_its_own_media_index(self):
        original = backup.assets
        def publish_after_snapshot(path):
            if not (self.media / "later").exists():
                self.add_media("later")
            return original(path)
        with patch.object(backup, "assets", side_effect=publish_after_snapshot):
            day = self.capture()
        result = backup.verify(day)
        self.assertEqual(set(result["files"]), {"pet.sqlite3", "media/first/original.webp", "media/first/thumb.webp"})
        self.assertFalse((day / "media/later").exists())
        with backup.readonly(day / "pet.sqlite3", immutable=True) as restored:
            self.assertEqual(restored.execute("SELECT count(*) FROM media").fetchone()[0], 1)
        restored.close()

    def test_retains_seven_days_and_deduplicates_immutable_media(self):
        days = [self.capture(i) for i in range(8)]
        self.assertFalse(days[0].exists())
        self.assertEqual(len(backup.backups(self.output)), 7)
        self.assertTrue(os.path.samefile(days[-1] / "media/first/original.webp", days[-2] / "media/first/original.webp"))
        replacement = self.capture(7)
        self.assertEqual(len(backup.backups(self.output)), 7)
        self.assertFalse(days[-1].exists())
        self.assertTrue(replacement.is_dir())
        backup.verify(replacement)

    def test_missing_file_preserves_previous_verified_backup(self):
        day = self.capture()
        (self.media / "first/thumb.webp").unlink()
        with self.assertRaisesRegex(ValueError, "Missing"):
            self.capture(7)
        self.assertEqual(backup.backups(self.output), [day])
        backup.verify(day)
        self.assertEqual(list(self.output.glob(".capture-*")), [])

    def test_verification_detects_corrupt_backup_and_repairs_next_copy(self):
        day = self.capture()
        (day / "media/first/original.webp").write_bytes(b"damaged")
        with self.assertRaisesRegex(ValueError, "verification failed"):
            backup.verify(day)
        second = self.capture(1)
        self.assertEqual((second / "media/first/original.webp").read_bytes(), b"original")
        backup.verify(second)

    def test_unsafe_database_storage_key_cannot_read_outside_media(self):
        self.conn.execute("UPDATE media SET storage_key='../external/secret'")
        self.conn.commit()
        with self.assertRaisesRegex(ValueError, "Unsafe"):
            self.capture()
        self.assertEqual(backup.backups(self.output), [])

    def test_audio_and_video_are_backed_up_without_thumbnails(self):
        for extension, mime in [("wav", "audio/wav"), ("mp4", "video/mp4")]:
            directory = self.media / extension
            directory.mkdir()
            (directory / ("original." + extension)).write_bytes(b"sample")
            self.conn.execute("INSERT INTO media VALUES(?,?,?)",
                              (f"{extension}/original.{extension}", mime, 6))
        self.conn.commit()
        snapshot = self.capture()
        inventory = backup.verify(snapshot)["files"]
        self.assertIn("media/wav/original.wav", inventory)
        self.assertIn("media/mp4/original.mp4", inventory)
        self.assertNotIn("media/wav/thumb.webp", inventory)


if __name__ == "__main__":
    unittest.main()
