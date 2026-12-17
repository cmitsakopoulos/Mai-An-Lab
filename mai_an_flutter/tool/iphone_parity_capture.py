"""Run the offline iPhone parity fixture on a booted, disposable simulator.

From mai_an_flutter with the desired iOS pods installed:
  python3 tool/iphone_parity_capture.py SIMULATOR_UDID CAPTURE_DIRECTORY
The app install and launch are handled by Flutter. No simulator data is erased.
"""
from pathlib import Path
import re
import subprocess
import sys
import tempfile


def main(udid, output):
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="parity-", dir="/tmp") as directory:
        cmd = [
            "flutter", "test", "--no-pub", "-r", "expanded", "-d", udid,
            "integration_test/iphone_parity_test.dart",
            f"--dart-define=PARITY_CAPTURES={directory}",
        ]
        with subprocess.Popen(
            cmd, cwd=Path(__file__).resolve().parents[1],
            stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
        ) as run:
            for line in run.stdout:
                print(line, end="", flush=True)
                match = re.search(r"PARITY_CAPTURE ([0-9]{2}-[a-z-]+)\s*$", line)
                if match:
                    name = match[1]
                    subprocess.run([
                        "xcrun", "simctl", "io", udid, "screenshot",
                        str(output / f"{name}.png")
                    ], check=True)
                    (Path(directory) / f"{name}.done").touch()
            return run.wait()


if __name__ == "__main__":
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    sys.exit(main(sys.argv[1], Path(sys.argv[2]).resolve()))
