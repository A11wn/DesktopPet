#!/usr/bin/env python3
"""Build local Sparkle rehearsal archives, then sign their feed in the release account."""
import argparse
import base64
import datetime
from email.utils import format_datetime
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
from urllib.parse import urljoin
import xml.etree.ElementTree as ET
import zipfile


CLIENT = Path(__file__).resolve().parents[1]
BUNDLE = "DesktopPet.app"
ACCOUNT = "invalid.example.DesktopPet"
FEED = "https://pet-api.example.invalid/updates/appcast.xml"
SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
ET.register_namespace("sparkle", SPARKLE_NS)


def run(*args, capture=False):
    return subprocess.run(args, check=True, text=True,
                          stdout=subprocess.PIPE if capture else None).stdout


def metadata(plist):
    if plist["CFBundleIdentifier"] != ACCOUNT or plist["SUFeedURL"] != FEED:
        raise ValueError("Unexpected bundle identity or update feed")
    if len(base64.b64decode(plist["SUPublicEDKey"], validate=True)) != 32:
        raise ValueError("Invalid embedded Ed25519 public key")
    version, build = plist["CFBundleShortVersionString"], plist["CFBundleVersion"]
    if not re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", version) or not re.fullmatch(r"[0-9]+", build):
        raise ValueError("Expected a numeric version and integer build number")
    return version, int(build), plist["SUPublicEDKey"]


def build_app(path, version, build):
    # Ad-hoc apps have no team ID for hardened runtime library validation.
    # Distribution bundles arrive through --apps with their original signatures.
    run("/usr/bin/xcodebuild", "-project", CLIENT / "DesktopPet.xcodeproj",
        "-scheme", "DesktopPet", "-configuration", "Release", "-derivedDataPath", path,
        "MARKETING_VERSION=" + version, "CURRENT_PROJECT_VERSION=" + build,
        "ONLY_ACTIVE_ARCH=NO", "CODE_SIGN_IDENTITY=-", "ENABLE_HARDENED_RUNTIME=NO", "build")
    return path / "Build/Products/Release" / BUNDLE


def check_app(app):
    if app.name != BUNDLE:
        raise ValueError(f"Expected an app named {BUNDLE}")
    run("/usr/bin/codesign", "--verify", "--deep", "--strict", app)
    slices = run("/usr/bin/lipo", "-archs", app / "Contents/MacOS/DesktopPet", capture=True).split()
    if not {"arm64", "x86_64"}.issubset(slices):
        raise ValueError(f"Expected a universal executable in {app}")
    return metadata(plistlib.loads((app / "Contents/Info.plist").read_bytes()))


def archive(app, folder, version):
    dest = folder / f"DesktopPet-{version}.zip"
    run("/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, dest)


def build(args):
    out = args.output.resolve()
    if out.exists():
        raise ValueError(f"Staging directory already exists: {out}. Use sign to finish, or --output for a fresh build.")
    out.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=out.parent, prefix=".sparkle-build-") as tmp:
        tmp = Path(tmp)
        stage = tmp / "stage"
        baseline, updates = stage / "baseline", stage / "updates"
        baseline.mkdir(parents=True)
        updates.mkdir()
        derived = tmp / "DerivedData"
        base = Path(args.apps[0]) if args.apps else build_app(derived, "1.0.0", "1")
        old = check_app(base)
        run("/usr/bin/ditto", base, baseline / BUNDLE)
        archive(base, baseline, old[0])
        update = Path(args.apps[1]) if args.apps else build_app(derived, "1.0.1", "2")
        new = check_app(update)
        if new[1] <= old[1] or old[2] != new[2]:
            raise ValueError("The update needs a newer build number and the same embedded public key")
        archive(update, updates, new[0])
        stage.rename(out)
    print(f"Staged {old[0]} ({old[1]}) and {new[0]} ({new[1]}) in {out}")


def sign(args):
    out = args.output.resolve()
    old = check_app(out / "baseline" / BUNDLE)
    updates = out / "updates"
    archives = list(updates.glob("*.zip"))
    if len(archives) != 1:
        raise ValueError("Expected exactly one candidate archive in updates/")
    package = archives[0]
    with zipfile.ZipFile(package) as contents:
        info = plistlib.loads(contents.read(BUNDLE + "/Contents/Info.plist"))
    version, build_num, key = metadata(info)
    if old[1] >= build_num or old[2] != key or package.name != f"DesktopPet-{version}.zip":
        raise ValueError("The staged bundle pair and archive name do not match")
    # The fetch script prints the verified SDK directory as its last stdout line.
    sdk = Path(run(CLIENT / "Scripts/fetch-sparkle.sh", capture=True).strip().splitlines()[-1])
    tools = sdk / "bin"
    if run(tools / "generate_keys", "--account", ACCOUNT, "-p", capture=True).strip() != key:
        raise ValueError("The release account's public key does not match the embedded one")
    signer = tools / "sign_update"
    signature = run(signer, "--account", ACCOUNT, "-p", package, capture=True).strip()
    if len(base64.b64decode(signature, validate=True)) != 64:
        raise ValueError("Sparkle did not return an Ed25519 signature")
    run(signer, "--account", ACCOUNT, "--verify", package, signature)
    rss = ET.Element("rss", version="2.0")
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "雪糕"
    ET.SubElement(channel, "link").text = FEED
    ET.SubElement(channel, "description").text = "雪糕 macOS 更新"
    item = ET.SubElement(channel, "item")
    ET.SubElement(item, "title").text = "雪糕 " + version
    ET.SubElement(item, "pubDate").text = format_datetime(datetime.datetime.now(datetime.timezone.utc))
    for name, value in (("version", str(build_num)), ("shortVersionString", version),
                        ("minimumSystemVersion", info["LSMinimumSystemVersion"])):
        ET.SubElement(item, f"{{{SPARKLE_NS}}}{name}").text = value
    ET.SubElement(item, "enclosure", {
        "url": urljoin(FEED, package.name), "type": "application/octet-stream",
        "length": str(package.stat().st_size), f"{{{SPARKLE_NS}}}edSignature": signature})
    with tempfile.TemporaryDirectory(dir=out, prefix=".sign-") as tmp:
        feed = Path(tmp) / "appcast.xml"
        stable = Path(tmp) / "stable.xml"
        template = CLIENT.parent / "server/updates/appcast.xml"
        original = template.read_bytes()
        channel = ET.fromstring(original).find("channel")
        if channel is None or channel.findall("item"):
            raise ValueError("The stable rehearsal feed must contain a channel with no updates")
        stable.write_bytes(original)
        ET.ElementTree(rss).write(feed, encoding="utf-8", xml_declaration=True)
        for xml in (feed, stable):
            run(signer, "--account", ACCOUNT, xml)
            run(signer, "--account", ACCOUNT, "--verify", xml)
        (out / "stable").mkdir(exist_ok=True)
        os.replace(stable, out / "stable/appcast.xml")
        os.replace(feed, updates / "appcast.xml")
    print(f"Verified signed feed and enclosure in {updates}")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("action", choices=("build", "sign"))
    p.add_argument("--output", type=Path, default=CLIENT / ".build/T26",
                   help="local staging directory (default: client/.build/T26)")
    p.add_argument("--apps", nargs=2, metavar=("BASE_APP", "UPDATE_APP"),
                   help="package two prebuilt release apps, preserving their signatures and runtime settings")
    args = p.parse_args()
    if args.action == "sign" and args.apps:
        p.error("--apps is only used when building archives")
    try:
        (build if args.action == "build" else sign)(args)
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, subprocess.CalledProcessError) as error:
        p.exit(1, f"{error}\n")


if __name__ == "__main__":
    main()
