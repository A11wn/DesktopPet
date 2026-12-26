"""Create and verify private daily SQLite and media snapshots."""
import argparse
import hashlib
import json
import os
import re
import shutil
import sqlite3
import tempfile
from contextlib import closing, contextmanager
from datetime import datetime, timedelta, timezone
from pathlib import Path, PurePosixPath
from uuid import uuid4


NAME = re.compile(r"pet-(\d{8})T\d{12}Z-[0-9a-f]{8}")
MANIFEST = "manifest.json"


def readonly(path, *, immutable=False):
    query = "?mode=ro&immutable=1" if immutable else "?mode=ro"
    return sqlite3.connect(path.resolve(strict=True).as_uri() + query, uri=True, timeout=20)


def checksum(path):
    size = 0
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
            size += len(chunk)
    return {"size": size, "sha256": digest.hexdigest()}


def assets(database):
    with closing(readonly(database, immutable=True)) as conn:
        if conn.execute("PRAGMA integrity_check").fetchall() != [("ok",)]:
            raise ValueError("SQLite integrity check failed")
        if conn.execute("PRAGMA foreign_key_check").fetchone() is not None:
            raise ValueError("SQLite foreign key check failed")
        files = {}
        for key, mime, length in conn.execute("SELECT storage_key,mime_type,byte_length FROM media"):
            rel = PurePosixPath(key)
            if (rel.is_absolute() or len(rel.parts) < 2 or ".." in rel.parts or
                    any("\\" in part or ":" in part for part in rel.parts)):
                raise ValueError("Unsafe media storage path")
            files[rel.as_posix()] = length
            if mime.startswith("image/"):
                files[rel.with_name("thumb.webp").as_posix()] = None
        return files


def regular_file(root, rel):
    path = root / rel
    if not path.is_file() or path.resolve() != root.resolve() / rel:
        raise ValueError(f"Missing or redirected snapshot file: {rel}")
    return path


def verify(directory):
    info = json.loads((directory / MANIFEST).read_text(encoding="utf-8"))
    if info.get("format") != 1 or not isinstance(info.get("files"), dict):
        raise ValueError("Unknown backup format")
    dbfile = regular_file(directory, "pet.sqlite3")
    expected = {"pet.sqlite3": None, **{"media/" + k: size for k, size in assets(dbfile).items()}}
    if expected.keys() != info["files"].keys():
        raise ValueError("Backup manifest does not match the database")
    members = {path.relative_to(directory).as_posix() for path in directory.rglob("*")
               if path.is_symlink() or path.is_file()}
    if members != set(expected) | {MANIFEST}:
        raise ValueError("Unexpected or missing files in snapshot")
    for rel, size in expected.items():
        actual = checksum(regular_file(directory, rel))
        if actual != info["files"][rel] or (size is not None and actual["size"] != size):
            raise ValueError(f"Backup verification failed for {rel}")
    return info


@contextmanager
def writer_lock(root):
    # Production runs on Linux; use an equivalent lock during Windows tests.
    with (root / ".lock").open("a+b") as stream:
        if os.name == "nt":
            import msvcrt
            if not stream.tell():
                stream.write(b"0")
                stream.flush()
            stream.seek(0)
            msvcrt.locking(stream.fileno(), msvcrt.LK_LOCK, 1)
        else:
            import fcntl
            fcntl.flock(stream.fileno(), fcntl.LOCK_EX)
        yield


def sync_directory(path):
    if os.name == "posix":
        fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(fd)
        finally:
            os.close(fd)


def backups(root):
    return sorted((p for p in root.iterdir() if NAME.fullmatch(p.name) and not p.is_symlink()
                   and p.is_dir() and (p / MANIFEST).is_file()), reverse=True)


def capture(database, media, root, *, now=None):
    now = now or datetime.now(timezone.utc)
    root = root.resolve()
    if root.is_relative_to(media.resolve()) or database.resolve().is_relative_to(root):
        raise ValueError("Backup directory must be separate from live data")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    os.chmod(root, 0o700)
    with writer_lock(root):
        previous = backups(root)
        for abandoned in root.glob(".capture-*"):
            if abandoned.is_dir() and not abandoned.is_symlink():
                shutil.rmtree(abandoned)
        with tempfile.TemporaryDirectory(prefix=".capture-", dir=root) as temporary:
            # Rename a child so TemporaryDirectory can still clean its staging area.
            stage = Path(temporary) / "snapshot"
            stage.mkdir(mode=0o700)
            destination = stage / "pet.sqlite3"
            with closing(readonly(database)) as source, closing(sqlite3.connect(destination)) as target:
                source.backup(target, pages=256, sleep=0.01)
                target.execute("PRAGMA journal_mode=DELETE")
            os.chmod(destination, 0o600)
            files = {"pet.sqlite3": checksum(destination)}
            for rel, expected_size in assets(destination).items():
                source = regular_file(media, rel)
                key = "media/" + rel
                target = stage / key
                target.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
                digest = checksum(source)
                if expected_size is not None and expected_size != digest["size"]:
                    raise ValueError(f"Live media size mismatch: {rel}")
                older = previous[0] / key if previous else None
                if older and older.is_file() and not older.is_symlink() and checksum(older) == digest:
                    # Reuse immutable files only from another backup on this filesystem.
                    os.link(older, target)
                else:
                    shutil.copyfile(source, target)
                    os.chmod(target, 0o600)
                files[key] = digest
            manifest = {"format": 1, "createdAt": now.isoformat(), "files": files}
            (stage / MANIFEST).write_text(json.dumps(manifest, sort_keys=True), encoding="utf-8")
            os.chmod(stage / MANIFEST, 0o600)
            verify(stage)
            if os.name == "posix":
                for directory, _, names in os.walk(stage, topdown=False):
                    for name in names:
                        with (Path(directory) / name).open("rb") as stored:
                            os.fsync(stored.fileno())
                    sync_directory(directory)
            name = "pet-" + now.strftime("%Y%m%dT%H%M%S%fZ-") + uuid4().hex[:8]
            complete = root / name
            stage.rename(complete)
            sync_directory(root)
        cutoff = (now.date() - timedelta(days=6)).strftime("%Y%m%d")
        seen = {now.strftime("%Y%m%d")}
        for old in backups(root):
            if old == complete:
                continue
            day = NAME.fullmatch(old.name)[1]
            if day < cutoff or day in seen:
                shutil.rmtree(old)
            seen.add(day)
        sync_directory(root)
    return complete


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="action", required=True)
    create = commands.add_parser("create")
    create.add_argument("--database", type=Path,
                        default=Path(os.environ.get("XUEGAO_DATABASE", "/var/lib/desktop-pet-demo-api/pet.sqlite3")))
    create.add_argument("--media", type=Path, default=None)
    create.add_argument("--output", type=Path, default=Path("/var/backups/desktop-pet-demo-api"))
    check = commands.add_parser("verify")
    check.add_argument("snapshot", type=Path)
    args = parser.parse_args()
    if args.action == "create":
        media = args.media or Path(os.environ.get("XUEGAO_MEDIA_ROOT") or args.database.parent / "media")
        print(capture(args.database, media, args.output))
    else:
        info = verify(args.snapshot)
        print(f"Verified SQLite and {len(info['files']) - 1} media files.")


if __name__ == "__main__":
    main()
