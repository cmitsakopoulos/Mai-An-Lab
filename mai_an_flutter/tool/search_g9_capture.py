"""Run only G9 with legible tab labels on a prepared macOS Flutter SDK."""

import os
from pathlib import Path
import shutil
import subprocess
import tempfile


def capture(sdk, root):
    # Mirror just the path to flutter_tester in a disposable SDK view.
    # The standard tester's Ahem fallback renders unstyled labels as blocks.
    tester = Path("bin/cache/artifacts/engine/darwin-x64/flutter_tester")
    if not (sdk / tester).is_file():
        raise SystemExit("Run flutter precache --macos with Flutter 3.44.8 first.")
    for directory in tester.parents:
        (root / directory).mkdir(parents=True, exist_ok=True)
        for source in (sdk / directory).iterdir():
            relative = source.relative_to(sdk)
            if relative == tester or relative in tester.parents:
                continue
            if source.suffix == ".stamp":
                shutil.copyfile(source, root / relative)
            else:
                (root / relative).symlink_to(source)
    wrapper = root / tester
    wrapper.write_text(
        "#!/usr/bin/env python3\n"
        "import os, sys\n"
        f"tester = {str(sdk / tester)!r}\n"
        "os.execv(tester, [tester] + [a for a in sys.argv[1:] if a != '--use-test-fonts'])\n"
    )
    wrapper.chmod(0o700)
    subprocess.run(
        [
            sdk / "bin/cache/dart-sdk/bin/dart",
            sdk / "bin/cache/flutter_tools.snapshot",
            "test", "--no-pub", "-r", "expanded", "--plain-name", "G9",
            "tool/search_s0_capture.dart",
        ],
        cwd=Path(__file__).resolve().parents[1],
        env=dict(os.environ, FLUTTER_ROOT=str(root), G9_CAPTURE_DIR=".dart_tool/search-g9"),
        check=True,
    )


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="search-g9-") as temporary:
        capture(Path(shutil.which("flutter")).resolve().parents[1], Path(temporary))
