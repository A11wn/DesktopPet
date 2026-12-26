import os
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

from .manage import set_auto_pair_hash


@unittest.skipUnless(os.name == "posix", "Production systemd configuration uses POSIX permissions")
class AutoPairConfigTests(unittest.TestCase):
    def setUp(self):
        self.directory = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.env = self.directory / "access.env"
        self.original = b"# staging\r\nOTHER_SETTING=keep this value\r\n"
        self.env.write_bytes(self.original)
        self.env.chmod(0o600)
        self.digest = b"a" * 64

    def command(self, data):
        return subprocess.run(
            [sys.executable, "-B", "-m", "server.manage", "set-auto-pair-hash", str(self.directory)],
            cwd=Path(__file__).resolve().parent.parent, input=data, capture_output=True,
        )

    def test_install_repeat_and_rotate(self):
        result = self.command(self.digest + b"\n")
        self.assertEqual((result.returncode, result.stdout, result.stderr), (0, b"", b""))
        expected = self.original + b"AUTO_PAIR_HASH=" + self.digest + b"\r\n"
        self.assertEqual(self.env.read_bytes(), expected)
        inode = self.env.stat().st_ino
        set_auto_pair_hash(self.directory, self.digest)
        self.assertEqual(self.env.stat().st_ino, inode)
        other = b"b" * 64
        self.env.write_bytes(expected + b"AFTER=value")
        set_auto_pair_hash(self.directory, other)
        self.assertEqual(self.env.read_bytes(), expected.replace(self.digest, other) + b"AFTER=value")
        self.assertEqual(stat.S_IMODE(self.env.stat().st_mode), 0o600)
        self.assertEqual(list(self.directory.iterdir()), [self.env])

    def test_reject_invalid_input_and_duplicate_assignments(self):
        invalid = b"not-a-sha256-digest"
        result = self.command(invalid)
        self.assertNotEqual(result.returncode, 0)
        self.assertNotIn(invalid, result.stderr)
        for value in (self.digest.upper(), self.digest + b"\nextra"):
            with self.assertRaises(ValueError):
                set_auto_pair_hash(self.directory, value)
        self.assertEqual(self.env.read_bytes(), self.original)
        contents = self.original + b"AUTO_PAIR_HASH=old\n  AUTO_PAIR_HASH=duplicate\n"
        self.env.write_bytes(contents)
        with self.assertRaisesRegex(ValueError, "Duplicate"):
            set_auto_pair_hash(self.directory, self.digest)
        self.assertEqual(self.env.read_bytes(), contents)

    def test_reject_symlinks_and_insecure_permissions(self):
        self.env.chmod(0o644)
        with self.assertRaises(ValueError):
            set_auto_pair_hash(self.directory, self.digest)
        self.env.chmod(0o600)
        target = self.directory / "other.env"
        self.env.rename(target)
        self.env.symlink_to(target)
        with self.assertRaises(OSError):
            set_auto_pair_hash(self.directory, self.digest)
        link = self.directory / "alias"
        link.symlink_to(self.directory, target_is_directory=True)
        with self.assertRaises(OSError):
            set_auto_pair_hash(link, self.digest)
        self.assertEqual(target.read_bytes(), self.original)
