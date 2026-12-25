"""Accept the disposable emulator's directory picker and verify a process restart."""
import re
import subprocess
import sys
import time
import xml.etree.ElementTree as ET

package = "io.github.walkerkiller.coursive.syncfixture"
activity = package + "/io.github.walkerkiller.coursive.GrantFixture"


def adb(*args):
    return subprocess.check_output(["adb", *args], text=True).strip()


def wait_for(result):
    deadline = time.monotonic() + 65
    while time.monotonic() < deadline:
        log = adb("logcat", "-d", "-s", "SyncGrantFixture:I")
        if "FAIL" in log:
            raise RuntimeError(log)
        if result in log:
            return
        if result == "PASS first":
            # During a picker transition UiAutomator can report a null root
            # without creating a dump. Never tap a previous screen's bounds.
            path = "/data/local/tmp/grant-ui.xml"
            adb("shell", "rm", "-f", path)
            adb("shell", "uiautomator", "dump", path)
            xml = adb("shell", f"if [ -s {path} ]; then cat {path}; fi")
            try:
                root = ET.fromstring(xml)
            except ET.ParseError as error:
                print(f"Waiting for picker hierarchy: {error}", flush=True)
                time.sleep(1)
                continue
            for node in root.iter("node"):
                if node.get("text", "").lower() in {"use this folder", "allow"} and node.get("enabled") == "true":
                    x, y, right, bottom = map(int, re.findall(r"\d+", node.get("bounds")))
                    adb("shell", "input", "tap", str((x + right) // 2), str((y + bottom) // 2))
                    break
        time.sleep(1)
    raise RuntimeError(f"Missing {result}\n{log}")


adb("install", "-r", sys.argv[1])
adb("shell", "mkdir", "-p", "/sdcard/Documents/CoursiveFixture")
adb("shell", "wm", "size", "1600x2560")
adb("shell", "wm", "density", "240")
adb("shell", "am", "start", "-n", activity)
wait_for("PASS first")
adb("shell", "am", "force-stop", package)
adb("shell", "am", "start", "-n", activity)
wait_for("PASS restored")
print("Persisted read/write grant, interrupted replacement, list and read after restart passed")
