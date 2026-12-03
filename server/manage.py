"""Local service administration. Secrets go to new owner-only files, never stdout."""
import argparse
import os
import secrets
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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="operation", required=True)
    init = commands.add_parser("init-access", help="initialize passwords on the server on first deployment")
    init.add_argument("directory", type=Path)
    add = commands.add_parser("invite", help="issue a single-use 30-minute device invitation")
    add.add_argument("--role", choices=["preview", "visitor"], required=True)
    add.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.operation == "init-access":
        init_access(args.directory)
    else:
        invite(args.role, args.out)


if __name__ == "__main__":
    main()
