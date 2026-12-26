"""Run the shipping single-instance gate in competing native processes."""
import argparse
from pathlib import Path
import subprocess
import tempfile
import time

HERE = Path(__file__).resolve().parent


def wait_for(condition, label):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        value = condition()
        if value:
            return value
        time.sleep(0.025)
    raise AssertionError(f"Timed out waiting for {label}")


def read(path):
    return path.read_text() if path.is_file() else ""


def verify(executable, root):
    processes = {}

    def spawn(label):
        folder = root / label
        folder.mkdir()
        process = subprocess.Popen([executable, root / "pet.lock", folder])
        processes[label] = process
        return process

    try:
        wave = [str(i) for i in range(8)]
        for label in wave:
            spawn(label)
        wait_for(lambda: all((root / name / "ready").exists() for name in wave), "eight ready launchers")
        (root / "start").touch()
        wait_for(lambda: all(read(root / name / "role") for name in wave), "all launch decisions")
        owners = [name for name in wave if read(root / name / "role") == "owner"]
        assert len(owners) == 1, f"Unexpected owners: {owners}"
        owner = owners[0]
        for name in wave:
            if name != owner:
                assert read(root / name / "role") == "forwarded" and processes[name].wait(timeout=5) == 0
        wait_for(lambda: read(root / owner / "requests"), "reopen during simultaneous launches")

        for i in range(3):
            previous = int(read(root / owner / "requests"))
            label = f"again-{i}"
            assert spawn(label).wait(timeout=5) == 0 and read(root / label / "role") == "forwarded"
            wait_for(lambda: int(read(root / owner / "requests")) > previous, "reopen on surviving owner")
        processes[owner].kill()
        processes[owner].wait(timeout=5)
        replacement = spawn("replacement")
        wait_for(lambda: read(root / "replacement" / "role") == "owner", "recovery after owner exit")
        assert replacement.poll() is None
        assert spawn("last").wait(timeout=5) == 0 and read(root / "last" / "role") == "forwarded"
        wait_for(lambda: read(root / "replacement" / "requests"), "reopen on replacement owner")
        print("PASS: eight simultaneous starts elected one owner; repeated opens reached it; "
              "the lock recovered after owner termination.")
    finally:
        for process in processes.values():
            if process.poll() is None:
                process.kill()
            process.wait(timeout=5)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--executable", type=Path, help="Use an already compiled test runner")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="xuegao-single-instance-") as tmp:
        root = Path(tmp)
        exe = args.executable or root / "gate-test"
        if args.executable is None:
            subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-module-cache-path", root / "modules",
                            HERE.parents[1] / "Sources/PetInstanceGate.swift", HERE / "main.swift",
                            "-o", exe], check=True)
        verify(exe.resolve(), root)
