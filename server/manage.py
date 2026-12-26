"""Local service administration. Secrets go to new owner-only files, never stdout."""
import argparse
import os
import re
import secrets
import stat
import sys
import tempfile
import time
from pathlib import Path

from werkzeug.security import generate_password_hash

from . import create_app
from .common import atomic, db
from .pairing import digest


def write_private(path, contents):
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix=".xuegao-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as out:
            out.write(contents)
            out.flush()
            os.fsync(out.fileno())
        os.link(temp, path)  # Never replace an operator's existing secret.
    finally:
        os.unlink(temp)


def init_access(directory):
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    if directory.is_symlink():
        raise ValueError("Expected a private configuration directory")
    env = directory / "access.env"
    first = directory / "first-login.txt"
    if env.exists():
        if env.is_symlink() or not env.is_file():
            raise ValueError("Invalid access configuration")
        names = {line.partition("=")[0] for line in env.read_text(encoding="utf-8").splitlines()}
        if not {"ADMIN_HASH", "VISITOR_HASH", "PREVIEW_HASH"} <= names:
            raise ValueError("Incomplete existing access configuration")
        return
    keys = ("admin", "visitor", "preview")
    if not first.exists():
        write_private(first, "".join(f"{name}={secrets.token_urlsafe(24)}\n" for name in keys))
    if first.is_symlink():
        raise ValueError("Invalid initial credential file")
    credentials = dict(line.split("=", 1) for line in first.read_text(encoding="utf-8").splitlines())
    if set(credentials) != set(keys) or any(len(v) < 20 for v in credentials.values()):
        raise ValueError("Invalid initial credential file")
    hashes = {key: generate_password_hash(credentials[key], method="scrypt:32768:8:1") for key in keys}
    write_private(env, "".join(f"{key.upper()}_HASH={hashes[key]}\n" for key in keys))


def invite(role, path):
    app = create_app()
    now = int(time.time())
    code = secrets.token_urlsafe(32)
    with app.app_context(), atomic():
        db().execute("DELETE FROM invitations WHERE expires<=?", (now,))
        db().execute("INSERT INTO invitations VALUES (?,?,?)", (digest(code), role, now + 30 * 60))
        write_private(path, code + "\n")


def set_auto_pair_hash(directory, value):
    """Atomically install a release digest in the existing systemd environment file."""
    import fcntl  # This command targets the production POSIX host.

    if not re.fullmatch(rb"[0-9a-f]{64}(?:\r?\n)?", value):
        raise ValueError("Expected one lowercase SHA-256 hex digest on stdin")
    entry = b"AUTO_PAIR_HASH=" + value.rstrip(b"\r\n")
    directory_fd = os.open(directory, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(directory_fd)
        if info.st_uid != os.geteuid() or info.st_mode & 0o022:
            raise ValueError("Expected an owner-controlled configuration directory")
        fcntl.flock(directory_fd, fcntl.LOCK_EX)
        flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        with os.fdopen(os.open("access.env", flags, dir_fd=directory_fd), "rb") as source:
            info = os.fstat(source.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o600:
                raise ValueError("Expected an owner-only 0600 access.env")
            previous = source.read()
        updated, count = re.subn(rb"(?m)^[ \t]*AUTO_PAIR_HASH[ \t]*=[^\r\n]*", entry, previous)
        if count > 1:
            raise ValueError("Duplicate AUTO_PAIR_HASH entries")
        if count == 0:
            newline = b"\r\n" if previous.endswith(b"\r\n") else b"\n"
            separator = newline if previous and not previous.endswith(b"\n") else b""
            updated += separator + entry + newline
        if updated == previous:
            return
        temporary = ".xuegao-" + secrets.token_hex(16)
        fd = os.open(temporary, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory_fd)
        try:
            with os.fdopen(fd, "wb") as out:
                os.fchmod(out.fileno(), 0o600)
                out.write(updated)
                out.flush()
                os.fsync(out.fileno())
            os.replace(temporary, "access.env", src_dir_fd=directory_fd, dst_dir_fd=directory_fd)
            os.fsync(directory_fd)
        finally:
            try:
                os.unlink(temporary, dir_fd=directory_fd)
            except FileNotFoundError:
                pass
    finally:
        os.close(directory_fd)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    init = commands.add_parser("init-access", help="initialize passwords on the server on first deployment")
    init.add_argument("directory", type=Path)
    auto = commands.add_parser("set-auto-pair-hash", help="read a release credential's SHA-256 digest from stdin")
    auto.add_argument("directory", type=Path)
    add = commands.add_parser("invite", help="issue a single-use 30-minute device invitation")
    add.add_argument("--role", choices=["preview", "visitor"], required=True)
    add.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.operation == "init-access":
        init_access(args.directory)
    elif args.operation == "set-auto-pair-hash":
        try:
            set_auto_pair_hash(args.directory, sys.stdin.buffer.read(67))
        except (ValueError, OSError) as error:
            parser.exit(1, f"{error}\n")
    else:
        invite(args.role, args.out)


if __name__ == "__main__":
    main()
