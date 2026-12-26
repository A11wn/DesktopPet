#!/usr/bin/env python3
"""Verify the T26 rehearsal with the embedded public key. Never installs an update."""
import argparse
import base64
from functools import partial
import hashlib
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile
import threading
import time
from urllib.parse import urljoin
import uuid
import xml.etree.ElementTree as ET

CLIENT = Path(__file__).resolve().parents[2]
FEED = "https://pet-api.example.invalid/updates/appcast.xml"
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def output(*args):
    return subprocess.run(args, check=True, text=True, stdout=subprocess.PIPE,
                          timeout=75).stdout.strip()


def sha256(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


class FeedHandler(SimpleHTTPRequestHandler):
    def log_message(self, *args):
        pass


def signing_info(bundle):
    details = subprocess.run(["codesign", "-dvv", bundle], check=True, text=True,
                             stderr=subprocess.PIPE).stderr
    flags = re.search(r"flags=0x[0-9a-f]+\(([^)]*)\)", details)
    team = re.search(r"^TeamIdentifier=(.*)$", details, re.M)
    if not flags or not team:
        raise RuntimeError(f"Unrecognized code signing details for {bundle}")
    return set(flags[1].split(",")), team[1]


def verify_embedded_load(app):
    framework = app / "Contents/Frameworks/Sparkle.framework"
    flags, host_team = signing_info(app)
    _, framework_team = signing_info(framework)
    if "adhoc" in flags:
        if "runtime" in flags:
            raise RuntimeError("Ad-hoc rehearsal blocks framework loading under hardened library validation")
    elif host_team == "not set" or host_team != framework_team:
        raise RuntimeError("App and embedded Sparkle framework have different signing teams")

    # Use the shipped entry point and original signatures. --smoke-report starts
    # the invisible diagnostics instead of opening the owner's pet or its save.
    smoke = app.parent / "load-smoke.json"
    trace = app.parent / "dyld.log"
    expected = (framework / "Sparkle").resolve()
    image_line = re.compile(r"^dyld\[\d+\]: <[0-9a-fA-F-]+> (.+/Sparkle\.framework/.+/Sparkle)$", re.M)
    with trace.open("w") as log:
        child = subprocess.Popen([app / "Contents/MacOS/DesktopPet", "--smoke-report", smoke],
                                 env=dict(os.environ, DYLD_PRINT_LIBRARIES="1"), stdout=log, stderr=log)
        try:
            deadline = time.monotonic() + 40
            while time.monotonic() < deadline:
                log_text = trace.read_text(errors="replace")
                if any(Path(name).resolve() == expected for name in image_line.findall(log_text)):
                    return "dyld loaded " + str(expected.relative_to(app.resolve()))
                # Hardened distribution apps can suppress dyld environment diagnostics.
                if child.poll() is not None:
                    if smoke.is_file() and json.loads(smoke.read_bytes()).get("passed") is True:
                        return "shipped binary completed its isolated native smoke check"
                    break
                time.sleep(0.1)
            raise RuntimeError(f"Could not verify actual embedded library load. {log_text[-1800:]}")
        finally:
            if child.poll() is None:
                child.terminate()
                child.wait(timeout=5)


def run(stage, work, public):
    framework = CLIENT / ".build/Sparkle-2.10.1"
    swift = work / "update-probe"
    output("xcrun", "swiftc", "-swift-version", "5", "-F", framework, "-framework", "Sparkle",
           "-Xlinker", "-rpath", "-Xlinker", framework, "-module-cache-path", CLIENT / ".build/ModuleCache",
           Path(__file__).with_name("main.swift"), "-o", swift)

    # Read exactly what a recipient extracts; no copied app is launched.
    props = []
    archive_hashes = {}
    loads = {}
    for version, build, folder in [("1.0.0", "1", "baseline"), ("1.0.1", "2", "updates")]:
        archive = stage / folder / f"DesktopPet-{version}.zip"
        app = work / version / "DesktopPet.app"
        output("ditto", "-x", "-k", archive, app.parent)
        output("codesign", "--verify", "--deep", "--strict", app)
        binary = app / "Contents/MacOS/DesktopPet"
        assert {"arm64", "x86_64"} <= set(output("lipo", "-archs", binary).split())
        assert "@rpath/Sparkle.framework/" in output("otool", "-L", binary)
        p = plistlib.loads((app / "Contents/Info.plist").read_bytes())
        assert (p["CFBundleShortVersionString"], p["CFBundleVersion"]) == (version, build)
        assert p["CFBundleIdentifier"] == "invalid.example.DesktopPet" and p["SUFeedURL"] == FEED
        assert p["SUVerifyUpdateBeforeExtraction"] and p["SURequireSignedFeed"]
        props.append(p)
        loads[version] = verify_embedded_load(app)
        archive_hashes[version] = sha256(archive)
    assert props[0]["SUPublicEDKey"] == props[1]["SUPublicEDKey"]

    xml = stage / "updates/appcast.xml"
    entries = ET.parse(xml).findall("channel/item")
    assert len(entries) == 1
    enclosure = entries[0].find("enclosure")
    candidate = stage / "updates/DesktopPet-1.0.1.zip"
    assert enclosure is not None and enclosure.get("url") == urljoin(FEED, candidate.name)
    assert int(enclosure.get("length")) == candidate.stat().st_size
    archive_result = output(swift, "archive", candidate, props[0]["SUPublicEDKey"], enclosure.attrib[SPARKLE+"edSignature"])
    assert archive_result == "archive-verified tampered-archive-rejected"

    # Verify the shipped signatures above before isolating the extracted apps'
    # preference domains from the running pet. Only temporary copies change.
    hosts = []
    for p in props:
        host = work / p["CFBundleShortVersionString"] / "DesktopPet.app"
        test_info = dict(p, CFBundleIdentifier="invalid.example.DesktopPet.UpdateProbe." + uuid.uuid4().hex,
                         SUEnableAutomaticChecks=False)
        (host / "Contents/Info.plist").write_bytes(plistlib.dumps(test_info))
        output("codesign", "--force", "--sign", "-", host)
        hosts.append(host)
    feeds = work / "feeds"
    feeds.mkdir()
    shutil.copyfile(xml, feeds / "preview.xml")
    altered = xml.read_bytes().replace(b"<title>", b"<title>X", 1)
    assert altered != xml.read_bytes()
    (feeds / "altered.xml").write_bytes(altered)
    stable = stage / "stable/appcast.xml"
    assert ET.parse(stable).find("channel") is not None and not ET.parse(stable).findall("channel/item")
    shutil.copyfile(stable, feeds / "stable.xml")
    results = {}
    with ThreadingHTTPServer(("127.0.0.1", 0), partial(FeedHandler, directory=feeds)) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        root = f"http://127.0.0.1:{server.server_port}/"
        try:
            for name, host, uri, expected in [
                ("previewFromBase", hosts[0], root+"preview.xml", "feed-status 1 offered 2 1.0.1"),
                ("previewFromCandidate", hosts[1], root+"preview.xml", "feed-status 1 no-update"),
                ("stableFromBase", hosts[0], root+"stable.xml", "feed-status 1 no-update"),
                ("alteredSignedFeed", hosts[0], root+"altered.xml", "feed-status -1 error SUSparkleErrorDomain 1000"),
            ]:
                result = output(swift, "probe", host, uri)
                if result != expected:
                    raise RuntimeError(f"{name}: {result}")
                results[name] = result
        finally:
            server.shutdown()
    if public:
        downloaded = work / "public.xml"
        status = output("/usr/bin/curl", "--proto", "=https", "--fail", "--silent", "--show-error",
                        "--max-time", "30", "--write-out", "%{http_code}", "--output", downloaded, FEED)
        assert status == "200" and downloaded.read_bytes() == stable.read_bytes()
        results["publicStableFromBase"] = output(swift, "probe", hosts[0], FEED)
        assert results["publicStableFromBase"] == "feed-status 1 no-update"
    return dict(sparkle="2.10.1", method="SPUUpdater.checkForUpdateInformation; isolated host preferences; no install",
                probes=results, archivesSHA256=archive_hashes, archiveResult=archive_result, shippedBinaryLoads=loads,
                appArchitectures=["arm64", "x86_64"], codeSignatures="both extracted apps passed codesign --verify --deep --strict",
                embeddedPublicKeySHA256=hashlib.sha256(base64.b64decode(props[0]["SUPublicEDKey"], validate=True)).hexdigest(),
                enclosureBytes=candidate.stat().st_size, previewFeedSHA256=sha256(xml), stableFeedSHA256=sha256(stable))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--stage", type=Path, default=CLIENT / ".build/T26")
    parser.add_argument("--public", action="store_true", help="also probe the deployed stable HTTPS URL")
    parser.add_argument("--report", type=Path)
    options = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="DesktopPet-T26-") as directory:
        report = run(options.stage.resolve(), Path(directory), options.public)
    text = json.dumps(report, ensure_ascii=False, indent=2) + "\n"
    if options.report:
        options.report.parent.mkdir(parents=True, exist_ok=True)
        options.report.write_text(text)
    print(text, end="")
