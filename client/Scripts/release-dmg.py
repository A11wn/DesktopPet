#!/usr/bin/env python3
"""Build a notarized DesktopPet installer or publish a fully verified release."""
import argparse
from contextlib import contextmanager
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import tempfile
from urllib.parse import quote

CLIENT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "invalid.example.DesktopPet"
IMAGE = "雪糕.dmg"
PUBLIC_ROOT = "https://pet-api.example.invalid/updates/"
XCODE = "/usr/bin/xcodebuild"
CODESIGN = "/usr/bin/codesign"
XCRUN = "/usr/bin/xcrun"
SPCTL = "/usr/sbin/spctl"


def checked(pattern, value, description):
    if not re.fullmatch(pattern, value):
        raise ValueError(f"Invalid {description}")
    return value


def signing_identity(team, requested):
    listing = subprocess.check_output(
        ["/usr/bin/security", "find-identity", "-v", "-p", "codesigning"], text=True)
    pattern = rf'^\s*\d+\) ([0-9A-F]{{40}}) "Developer ID Application: .+ \({team}\)"\s*$'
    matches = re.findall(pattern, listing, re.MULTILINE)
    if requested:
        matches = [digest for digest in matches if digest == requested.upper()]
    if len(matches) != 1:
        raise ValueError(f"Found {len(matches)} matching valid Developer ID Application identities. "
                         "Install the team's certificate with its private key, or select one using --identity SHA1.")
    return matches[0]


def verify_signature(path, team, identifier=None):
    requirement = (f'anchor apple generic and certificate leaf[subject.OU] = "{team}" '
                   'and certificate 1[field.1.2.840.113635.100.6.2.6] exists '
                   'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists')
    if identifier:
        requirement += f' and identifier "{identifier}"'
    subprocess.run([CODESIGN, "--verify", "--strict", "--all-architectures",
                    "-R", "=" + requirement, path], check=True)


def verify_app(app, team):
    verify_signature(app, team, BUNDLE_ID)
    subprocess.run([CODESIGN, "--verify", "--deep", "--strict", "--all-architectures", app], check=True)
    framework = app / "Contents/Frameworks/Sparkle.framework"
    verify_signature(framework, team)
    helpers = framework / "Versions/Current"
    components = [app, helpers / "Autoupdate", helpers / "Updater.app",
                  helpers / "XPCServices/Installer.xpc", helpers / "XPCServices/Downloader.xpc"]
    for component in components:
        if component != app:
            verify_signature(component, team)
        signature = subprocess.run([CODESIGN, "-dvvv", component], stderr=subprocess.PIPE,
                                   text=True, check=True).stderr
        if not re.search(r"(?m)^CodeDirectory .+flags=.+\([^)]*\bruntime\b", signature) or "Timestamp=" not in signature:
            raise ValueError(f"Missing hardened runtime or secure timestamp in {component.name}")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    architectures = subprocess.check_output(
        ["/usr/bin/lipo", "-archs", app / "Contents/MacOS/DesktopPet"], text=True).split()
    if set(architectures) != {"arm64", "x86_64"} or info["CFBundleIdentifier"] != BUNDLE_ID:
        raise ValueError("Expected the universal DesktopPet release")
    version = checked(r"[0-9]+(?:\.[0-9]+){1,2}", info["CFBundleShortVersionString"], "version")
    build = checked(r"[0-9]+", info["CFBundleVersion"], "build")
    return version, build


def notarize(archive, staple_target, profile):
    result = subprocess.run([XCRUN, "notarytool", "submit", archive, "--keychain-profile", profile,
                             "--wait", "--output-format", "json"], stdout=subprocess.PIPE)
    try:
        response = json.loads(result.stdout)
    except ValueError:
        raise ValueError(f"Notary submission failed for {archive.name} (exit {result.returncode}).") from None
    submission, status = response.get("id"), response.get("status")
    if result.returncode or status != "Accepted" or not submission:
        raise ValueError(f"Notary result for {archive.name}: {status}, submission {submission}. "
                         "Inspect the submission using xcrun notarytool log and the same keychain profile.")
    subprocess.run([XCRUN, "stapler", "staple", staple_target], check=True)
    subprocess.run([XCRUN, "stapler", "validate", staple_target], check=True)
    return submission


@contextmanager
def mounted(image):
    with tempfile.TemporaryDirectory(prefix="xuegao-image-") as directory:
        mount = Path(directory)
        subprocess.run(["/usr/bin/hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, image], check=True)
        try:
            yield mount
        finally:
            subprocess.run(["/usr/bin/hdiutil", "detach", mount], check=True)


def assess(image, team):
    verify_signature(image, team, BUNDLE_ID + ".installer")
    subprocess.run([XCRUN, "stapler", "validate", image], check=True)
    if subprocess.check_output([SPCTL, "--status"], text=True).strip() != "assessments enabled":
        raise ValueError("Enable Gatekeeper assessments on the verification Mac before publishing.")
    subprocess.run([SPCTL, "--assess", "--type", "open", "--context", "context:primary-signature", image], check=True)
    with mounted(image) as volume:
        app = volume / "雪糕.app"
        if set(volume.glob("*.app")) != {app} or app.is_symlink() or os.readlink(volume / "Applications") != "/Applications":
            raise ValueError("Invalid drag-to-install volume layout")
        versions = verify_app(app, team)
        subprocess.run([XCRUN, "stapler", "validate", app], check=True)
        subprocess.run([SPCTL, "--assess", "--type", "execute", app], check=True)
        return versions


def sha256(path):
    checksum = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            checksum.update(block)
    return checksum.hexdigest()


def build(args):
    destination = args.output.resolve()
    if destination.exists():
        raise ValueError(f"Output already exists: {destination}")
    identity = signing_identity(args.team_id, args.identity)
    destination.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=destination.parent, prefix=".notarize-") as directory:
        work = Path(directory)
        archive = work / "DesktopPet.xcarchive"
        export = work / "export"
        output = work / "release"
        output.mkdir()
        subprocess.run([XCODE, "-quiet", "-project", CLIENT / "DesktopPet.xcodeproj", "-scheme", "DesktopPet",
                        "-configuration", "Release", "-destination", "generic/platform=macOS",
                        "-derivedDataPath", work / "DerivedData", "-archivePath", archive,
                        "ONLY_ACTIVE_ARCH=NO", "ARCHS=arm64 x86_64", "ENABLE_HARDENED_RUNTIME=YES",
                        f"DEVELOPMENT_TEAM={args.team_id}", f"CODE_SIGN_IDENTITY={identity}", "archive"], check=True)
        options = work / "ExportOptions.plist"
        options.write_bytes(plistlib.dumps({"method": "developer-id", "destination": "export",
                                            "teamID": args.team_id, "signingStyle": "manual",
                                            "signingCertificate": identity, "manageAppVersionAndBuildNumber": False}))
        subprocess.run([XCODE, "-quiet", "-exportArchive", "-archivePath", archive,
                        "-exportPath", export, "-exportOptionsPlist", options], check=True)
        app = output / "DesktopPet.app"
        (export / app.name).rename(app)
        version, build_number = verify_app(app, args.team_id)
        app_zip = work / "DesktopPet.zip"
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, app_zip], check=True)
        app_submission = notarize(app_zip, app, args.notary_profile)
        image = output / IMAGE
        subprocess.run([CLIENT / "Scripts/package-dmg.sh", app, image], check=True)
        subprocess.run([CODESIGN, "--force", "--sign", identity, "--timestamp",
                        "--identifier", BUNDLE_ID + ".installer", image], check=True)
        image_submission = notarize(image, image, args.notary_profile)
        if assess(image, args.team_id) != (version, build_number):
            raise ValueError("Mounted app differs from the exported version")
        record = {"version": version, "build": build_number, "teamId": args.team_id, "sha256": sha256(image),
                  "appNotarization": app_submission, "dmgNotarization": image_submission}
        (output / "release.json").write_text(json.dumps(record, indent=2) + "\n")
        output.rename(destination)
    print(f"Notarized and verified: {destination / IMAGE}")


# The temporary file remains outside the /updates/ route. A hard link makes
# the complete, verified file visible atomically without replacing a release.
INSTALL_ON_SERVER = """
set -eu
base=/srv/desktop-pet-demo-downloads
release="$base/updates/$1"
[ -d "$base/updates" ]
work=$(mktemp -d "$base/.installer.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
umask 077
cat > "$work/installer"
printf '%s  %s\\n' "$2" "$work/installer" | sha256sum --check --status
chmod 0644 "$work/installer"
mkdir -p -m 0755 "$release"
target="$release/雪糕.dmg"
if ! ln -T "$work/installer" "$target" 2>/dev/null; then
    [ -f "$target" ] && [ ! -L "$target" ] || exit 1
    printf '%s  %s\\n' "$2" "$target" | sha256sum --check --status
fi
"""


def publish(args):
    host = checked(r"[A-Za-z0-9_][A-Za-z0-9_.@-]*", args.ssh_host, "SSH host alias")
    image = args.output.resolve() / IMAGE
    version, build_number = assess(image, args.team_id)
    digest = sha256(image)
    folder = f"{version}-{build_number}"
    url = PUBLIC_ROOT + folder + "/" + quote(IMAGE)
    command = shlex.join(["bash", "-c", INSTALL_ON_SERVER, "publish-dmg", folder, digest])
    with image.open("rb") as stream:
        subprocess.run(["/usr/bin/ssh", "-T", "-o", "BatchMode=yes", host, command], stdin=stream, check=True)
    with tempfile.TemporaryDirectory(prefix="xuegao-download-") as directory:
        retrieved = Path(directory) / IMAGE
        subprocess.run(["/usr/bin/curl", "-q", "--proto", "=https", "--fail", "--silent", "--show-error",
                        "--connect-timeout", "10", "--max-time", "300", "--output", retrieved, url], check=True)
        if sha256(retrieved) != digest:
            raise ValueError("Public download SHA-256 does not match the verified installer")
    print(f"Verified public download: {url}\nSHA-256: {digest}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    for name in ("build", "publish"):
        cmd = commands.add_parser(name)
        cmd.add_argument("--team-id", required=True, help="Apple Developer Team ID")
        cmd.add_argument("--output", type=Path, default=CLIENT / ".build/T27/release",
                         help="release directory (default: client/.build/T27/release)")
        if name == "build":
            cmd.add_argument("--notary-profile", required=True, help="notarytool Keychain profile")
            cmd.add_argument("--identity", help="Developer ID Application certificate SHA-1 (if multiple)")
        else:
            cmd.add_argument("--ssh-host", required=True, help="SSH host alias with download-directory write access")
    args = parser.parse_args()
    try:
        checked(r"[A-Z0-9]{10}", args.team_id, "Apple Developer Team ID")
        (build if args.command == "build" else publish)(args)
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
