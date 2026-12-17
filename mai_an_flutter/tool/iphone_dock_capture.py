#!/usr/bin/env python3
"""Capture the iPhone dock over a busy synthetic Search on a simulator.

    tool/iphone_dock_capture.py <simulator-udid> <output-dir>

Runs integration_test/iphone_dock_capture_test.dart (the app's own startApp
with an invented library and generated tones) on a freshly installed app.
Each `DOCKCAP:<step>` line it prints becomes a screenshot, or a simulator
setting for `host-*` steps; then the step's `.done` file lets it carry on.
Run it from any checkout (before or after a change) with the test copied in.
"""

import os
from pathlib import Path
import shutil
import subprocess
import sys

BUNDLE = "com.mitsakopoulos.maianlab.soulseekpreview"
HANDSHAKE = Path("/tmp/mai-an-dock-capture")


def simctl(*args):
    subprocess.run(["xcrun", "simctl", *args], check=False)


def main(udid, out):
    app = Path(__file__).resolve().parents[1]
    out.mkdir(parents=True, exist_ok=True)
    HANDSHAKE.mkdir(exist_ok=True)
    for f in HANDSHAKE.glob("*.done"):
        f.unlink()
    simctl("uninstall", udid, BUNDLE)
    simctl("ui", udid, "appearance", "dark")
    simctl("ui", udid, "increase_contrast", "disabled")
    simctl("status_bar", udid, "override", "--time", "9:41",
           "--batteryState", "charged", "--batteryLevel", "100",
           "--cellularBars", "4", "--wifiBars", "3")
    host = {
        "host-contrast-on": ("ui", udid, "increase_contrast", "enabled"),
        "host-contrast-off": ("ui", udid, "increase_contrast", "disabled"),
        "host-light": ("ui", udid, "appearance", "light"),
        "host-dark": ("ui", udid, "appearance", "dark"),
    }
    flutter = os.environ.get("FLUTTER", shutil.which("flutter") or "flutter")
    run = subprocess.Popen(
        [flutter, "test", "integration_test/iphone_dock_capture_test.dart",
         "-d", udid, f"--dart-define=DOCK_CAPTURE_DIR={HANDSHAKE}"],
        cwd=app, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
    )
    assert run.stdout is not None
    for line in run.stdout:
        sys.stdout.write(line)
        sys.stdout.flush()
        if "DOCKCAP:" not in line:
            continue
        step = line.split("DOCKCAP:", 1)[1].strip()
        if step in host:
            simctl(*host[step])
        else:
            simctl("io", udid, "screenshot", str(out / f"{step}.png"))
        (HANDSHAKE / f"{step}.done").touch()
    return run.wait()


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    sys.exit(main(sys.argv[1], Path(sys.argv[2]).resolve()))
