"""On a logged-in Mac, exercise Finder reopen and a second app copy in an isolated test profile."""
import argparse
import json
import os
from pathlib import Path
import plistlib
import subprocess
import tempfile
import time
import uuid

from test_gate import wait_for

HERE = Path(__file__).resolve().parent
CLIENT = HERE.parents[1]


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def snapshot(path):
    return json.loads(path.read_text()) if path.is_file() else {}


def prepare_binary(work):
    # Seed only the starting window state. Reopen, locking, timers, and placement
    # come directly from the application sources. Let the test bundle quit cleanly.
    source_dir = CLIENT / "Sources"
    delegate = (source_dir / "AppDelegate.swift").read_text()
    entry = '                recordInteraction("launch")'
    if delegate.count(entry) != 1:
        raise RuntimeError("Cannot find the interaction-test startup hook")
    setup = '''
                pet?.setPinned(Bundle.main.object(forInfoDictionaryKey: "TestStartsPinned") as? Bool == true)
                pet?.setPaused(true)
                pet?.setHidden(true)
                if let path = Bundle.main.object(forInfoDictionaryKey: "TestControlDir") as? String {
                    let directory = URL(fileURLWithPath: path)
                    try String(getpid()).write(to: directory.appendingPathComponent("pid"), atomically: true, encoding: .utf8)
                    _ = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
                        if FileManager.default.fileExists(atPath: directory.appendingPathComponent("quit").path) {
                            NSApp.terminate(nil)
                        }
                    }
                }
'''
    instrumented = work / "AppDelegate.swift"
    instrumented.write_text(delegate.replace(entry, setup + entry))
    sources = [instrumented if p.name == instrumented.name else p for p in sorted(source_dir.glob("*.swift"))]
    binary = work / "DesktopPet"
    run("xcrun", "swiftc", "-swift-version", "5", "-module-cache-path", work / "modules",
        "-F", CLIENT / ".build/Sparkle-2.10.1", "-framework", "Sparkle", "-Xlinker", "-rpath",
        "-Xlinker", "@executable_path/../Frameworks", *sources, "-o", binary)
    return binary


def verify_mode(base, binary, folder, pinned):
    folder.mkdir()
    bundle_id = "test.desktop-pet.reopen." + uuid.uuid4().hex
    paths = []
    for tag in ("first", "copy"):
        app = folder / (tag + ".app")
        run("ditto", base, app)
        info_file = app / "Contents/Info.plist"
        info = plistlib.loads(info_file.read_bytes())
        assert info["CFBundleIdentifier"] == "invalid.example.DesktopPet"
        info.update(CFBundleIdentifier=bundle_id, DesktopPetInteractionReportPath=str(folder / (tag + ".json")),
                    TestControlDir=str(folder), TestStartsPinned=pinned)
        info_file.write_bytes(plistlib.dumps(info))
        run("ditto", binary, app / "Contents/MacOS/DesktopPet")
        run("codesign", "--force", "--sign", "-", app, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE)
        paths.append(app)
    primary, duplicate = paths
    # Keep the test's owner lock out of the daily app namespace.
    report = folder / "first.json"

    def check_reopen(previous, before):
        def observation():
            obs = snapshot(report)
            count = sum(e["action"] == "reopen" for e in obs.get("events", []))
            return obs if count > previous else {}
        obs = wait_for(observation, "the owner receiving reopen")
        assert not obs["hidden"] and obs["visible"] and obs["paused"] and obs["pinned"] == pinned
        assert obs["window_number"] == before["window_number"] and obs["frame"] == before["frame"]
        if pinned:
            assert obs["level"] == before["level"]
        else:
            assert obs["level"] > before["level"]
        return obs

    try:
        run("open", primary)
        before = wait_for(lambda: snapshot(report), "diagnostic startup")
        assert before["hidden"] and before["paused"] and before["pinned"] == pinned
        owner = (folder / "pid").read_text()
        run("open", primary)
        check_reopen(0, before)
        if not pinned:
            wait_for(lambda: snapshot(report)["level"] == before["level"], "desktop level restored")
        prior = sum(e["action"] == "reopen" for e in snapshot(report)["events"])
        run("open", "-n", "-W", duplicate, timeout=12)
        check_reopen(prior, before)
        assert owner == (folder / "pid").read_text() and not (folder / "copy.json").exists()
        time.sleep(4)
        final = snapshot(report)
        assert final["level"] == before["level"] and final["pinned"] == pinned and final["visible"]
    finally:
        (folder / "quit").touch()
        if (folder / "pid").exists():
            # open -W would reopen the pet. Wait for the already-running executable to end.
            pid = int((folder / "pid").read_text())
            def stopped():
                try:
                    os.kill(pid, 0)
                except ProcessLookupError:
                    return True
                return False
            wait_for(stopped, "test bundle to exit")
            namespace = Path.home() / "Library/Application Support" / bundle_id
            lock = namespace / "visible-session.lock"
            if lock.is_file():
                lock.unlink()
                namespace.rmdir()
    print("PASS: Finder reopen and forced copy revealed the same window; previous "
          + ("pinned" if pinned else "desktop") + " level, pause and position preserved.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path, help="Path to a built DesktopPet.app")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="xuegao-reopen-gui-") as tmp:
        work = Path(tmp)
        binary = prepare_binary(work)
        for name, pinned in (("desktop", False), ("pinned", True)):
            verify_mode(args.app.resolve(), binary, work / name, pinned)
