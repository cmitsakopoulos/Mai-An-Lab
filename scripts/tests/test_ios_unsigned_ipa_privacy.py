#!/usr/bin/env python3
"""Synthetic tests for the unsigned iOS IPA privacy safeguard.

Covers scripts/ios_ipa_privacy_check.py directly and end to end through
scripts/build_ios_unsigned_ipa.sh, with stub `flutter` and `pod` commands and
small real arm64 iOS Mach-O fixtures (no Flutter build, no device, no signing).

Run only through scripts/tests/run_ios_unsigned_ipa_privacy_tests.sh, which
creates a throwaway sandbox and points HOME, CFFIXED_USER_HOME and TMPDIR at
it. This file refuses to run unless that isolation is in place. Every planted
path is synthetic (`/Users/fixture-builder/...`); no personal data is used.
"""

from __future__ import annotations

import hashlib
import os
import pwd
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
import zlib

REPO = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
SCANNER = os.path.join(REPO, "scripts", "ios_ipa_privacy_check.py")
BUILD_SH = os.path.join(REPO, "scripts", "build_ios_unsigned_ipa.sh")

# Synthetic identity. The unique marker must never appear in any output.
MARKER = "fixture-builder"
FAKE_HOME = f"/Users/{MARKER}"
FAKE_SDK = f"{FAKE_HOME}/flutter/3.44.8"
REGISTRANT_URL = f"file://{FAKE_HOME}/src/mai_an_flutter/.dart_tool/flutter_build/dart_plugin_registrant.dart"

BUILD_NAME, BUILD_NUMBER = "9.8.7", "65"
IPA_NAME = f"Mai-An-{BUILD_NAME}-{BUILD_NUMBER}-ios-arm64-unsigned.ipa"
EXPORT_SYMBOL = "maian_fixture_export"


def _under(path: str, root: str) -> bool:
    path, root = os.path.realpath(path), os.path.realpath(root)
    return path == root or path.startswith(root.rstrip("/") + "/")


def assert_isolated() -> str:
    """Fail closed unless HOME, CFFIXED_USER_HOME and TMPDIR are a sandbox."""
    sandbox = os.environ.get("MAIAN_TEST_SANDBOX", "")
    real_home = pwd.getpwuid(os.getuid()).pw_dir
    problems = []
    if not sandbox or not os.path.isdir(sandbox):
        problems.append("MAIAN_TEST_SANDBOX is not set to a folder")
    elif _under(sandbox, real_home):
        problems.append("the sandbox is inside the account home")
    for var in ("HOME", "CFFIXED_USER_HOME", "TMPDIR"):
        val = os.environ.get(var, "")
        if not val or not sandbox or not _under(val, sandbox):
            problems.append(f"{var} is not inside the sandbox")
        elif _under(val, real_home):
            problems.append(f"{var} is inside the account home")
    if not sandbox or not _under(tempfile.gettempdir(), sandbox):
        problems.append("tempfile.gettempdir() is not inside the sandbox")
    if os.path.expanduser("~") == real_home:
        problems.append("~ still expands to the account home")
    if problems:
        sys.stderr.write("refusing to run: " + "; ".join(problems) + "\n")
        sys.exit(3)
    return sandbox


def run(cmd, **kw) -> subprocess.CompletedProcess:
    return subprocess.run(cmd, capture_output=True, text=True, **kw)


def clang(out: str, src: str, extra: list[str], cwd: str) -> None:
    r = run(
        ["xcrun", "--sdk", "iphoneos", "clang", "-target", "arm64-apple-ios17.0", "-O1", *extra,
         "-o", out, src],
        cwd=cwd,
    )
    if r.returncode != 0:
        raise RuntimeError("clang failed: " + r.stderr[-2000:])


def sha256(path: str) -> str:
    with open(path, "rb") as f:
        return hashlib.sha256(f.read()).hexdigest()


class Fixtures:
    """Builds the clean Mach-O pieces once per run."""

    def __init__(self, root: str) -> None:
        self.root = root
        src = os.path.join(root, "src")
        os.makedirs(src)
        runner_c = os.path.join(src, "runner.c")
        with open(runner_c, "w") as f:
            f.write(
                f"int {EXPORT_SYMBOL}(void) {{ return 42; }}\n"
                f"int main(void) {{ return {EXPORT_SYMBOL}() == 42 ? 0 : 1; }}\n"
            )
        lib_c = os.path.join(src, "lib.c")
        with open(lib_c, "w") as f:
            f.write("int maian_fixture_lib(void) { return 7; }\n")
        dirty_c = os.path.join(src, "dirty.c")
        with open(dirty_c, "w") as f:
            f.write(
                f'const char *maian_fixture_registrant = "{REGISTRANT_URL}";\n'
                "int maian_fixture_lib(void) { return maian_fixture_registrant[0]; }\n"
            )
        self.runner = os.path.join(root, "Runner")
        clang(self.runner, runner_c, ["-g0"], src)
        self.lib = os.path.join(root, "lib.dylib")
        clang(self.lib, lib_c, ["-g0", "-dynamiclib", "-install_name", "@rpath/App.framework/App"], src)
        # A dylib whose debug stabs name a home-folder SDK path, as a Release
        # Flutter plugin framework does when built from a home checkout.
        self.lib_stabs = os.path.join(root, "lib_stabs.dylib")
        clang(self.lib_stabs, lib_c,
              ["-g", f"-fdebug-prefix-map={src}={FAKE_SDK}/packages/maian_native",
               "-dynamiclib", "-install_name", "@rpath/maian_native.framework/maian_native"], src)
        # App.framework-like dylib holding the plugin registrant file:// URL.
        self.lib_url = os.path.join(root, "lib_url.dylib")
        clang(self.lib_url, dirty_c, ["-g0", "-dynamiclib", "-install_name", "@rpath/App.framework/App"], src)

    def make_app(self, dest: str) -> str:
        app = os.path.join(dest, "Runner.app")
        os.makedirs(os.path.join(app, "Frameworks", "App.framework", "flutter_assets"))
        shutil.copy2(self.runner, os.path.join(app, "Runner"))
        shutil.copy2(self.lib, os.path.join(app, "Frameworks", "App.framework", "App"))
        assets = os.path.join(app, "Frameworks", "App.framework", "flutter_assets")
        with open(os.path.join(assets, "AssetManifest.json"), "w") as f:
            f.write('{"assets/icon.png":["assets/icon.png"]}')
        with open(os.path.join(assets, "NOTICES.Z"), "wb") as f:
            f.write(zlib.compress(b"Third-party notices for a synthetic fixture.\n" * 50))
        with open(os.path.join(app, "Info.plist"), "w") as f:
            f.write(INFO_PLIST)
        # A bundle-relative link, which packaging must keep as a link.
        os.symlink("App", os.path.join(app, "Frameworks", "App.framework", "AppAlias"))
        return app


INFO_PLIST = f"""<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>org.example.maian.fixture</string>
  <key>CFBundleShortVersionString</key><string>{BUILD_NAME}</string>
  <key>CFBundleVersion</key><string>{BUILD_NUMBER}</string>
  <key>CFBundleExecutable</key><string>Runner</string>
  <key>CFBundleURLTypes</key>
  <array><dict><key>CFBundleURLSchemes</key><array><string>maian</string></array></dict></array>
</dict>
</plist>
"""

STUB_FLUTTER = """#!/bin/bash
set -euo pipefail
case "${1:-}" in
  --version) echo "Flutter 0.0.0-fixture"; exit 0 ;;
  pub) exit 0 ;;
  build)
    rm -rf build/ios/iphoneos/Runner.app
    mkdir -p build/ios/iphoneos
    /usr/bin/ditto "$MAIAN_FIXTURE_APP" build/ios/iphoneos/Runner.app
    # Special entries are planted in the built app here, after the stub's
    # own copy, so they sit in the app the script itself has to stage.
    case "${MAIAN_FIXTURE_SPECIAL:-}" in
      fifo) mkfifo "build/ios/iphoneos/Runner.app/Frameworks/$MAIAN_FIXTURE_NAME" ;;
      unlistable) mkdir "build/ios/iphoneos/Runner.app/$MAIAN_FIXTURE_NAME"
                  chmod 000 "build/ios/iphoneos/Runner.app/$MAIAN_FIXTURE_NAME" ;;
    esac
    exit 0 ;;
esac
echo "stub flutter: unexpected $*" >&2; exit 64
"""

STUB_POD = """#!/bin/bash
case "${1:-}" in
  --version) echo "1.16.2"; exit 0 ;;
  install) exit 0 ;;
esac
echo "stub pod: unexpected $*" >&2; exit 64
"""


class Base(unittest.TestCase):
    sandbox: str
    fx: Fixtures

    @classmethod
    def setUpClass(cls) -> None:
        cls.sandbox = assert_isolated()
        if not hasattr(Base, "_fx"):
            Base._fx = Fixtures(tempfile.mkdtemp(prefix="fx-", dir=cls.sandbox))
        cls.fx = Base._fx

    def setUp(self) -> None:
        self.work = tempfile.mkdtemp(prefix="case-", dir=self.sandbox)
        self.addCleanup(self._rmtree, self.work)

    @staticmethod
    def _rmtree(path: str) -> None:
        for dp, dns, fns in os.walk(path):
            for n in dns + fns:
                p = os.path.join(dp, n)
                if not os.path.islink(p):
                    os.chmod(p, 0o700)
        shutil.rmtree(path, ignore_errors=True)

    def assertNoMarker(self, text: str) -> None:
        self.assertNotIn(MARKER, text, "output echoed the planted identifying text")
        self.assertNotIn(FAKE_HOME, text)


# --------------------------------------------------------------------------
# Scanner on its own


class ScannerTests(Base):
    def scan(self, app: str, account_home: str = "/opt/maian-fixture-home", env_terms: str | None = None):
        env = dict(os.environ)
        env.pop("MAIAN_PRIVACY_TERMS", None)
        if env_terms is not None:
            env["MAIAN_PRIVACY_TERMS"] = env_terms
        r = run([sys.executable, "-I", SCANNER, "--account-home", account_home, app], env=env)
        self.assertNoMarker(r.stdout + r.stderr)
        return r

    def app(self) -> str:
        return self.fx.make_app(self.work)

    def write(self, app: str, rel: str, data: bytes) -> str:
        p = os.path.join(app, rel)
        os.makedirs(os.path.dirname(p), exist_ok=True)
        with open(p, "wb") as f:
            f.write(data)
        return p

    def test_clean_app_passes(self):
        r = self.scan(self.app())
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("privacy check: clean", r.stdout)

    def test_home_sdk_debug_stabs_in_nested_framework(self):
        app = self.app()
        dst = os.path.join(app, "Frameworks", "maian_native.framework", "maian_native")
        os.makedirs(os.path.dirname(dst))
        shutil.copy2(self.fx.lib_stabs, dst)
        r = self.scan(app)
        self.assertEqual(r.returncode, 1, r.stderr)
        self.assertIn("Frameworks/maian_native.framework/maian_native: macOS home root", r.stderr)

    def test_app_framework_file_url(self):
        app = self.app()
        shutil.copy2(self.fx.lib_url, os.path.join(app, "Frameworks", "App.framework", "App"))
        r = self.scan(app)
        self.assertEqual(r.returncode, 1)
        self.assertIn("Frameworks/App.framework/App: macOS home root (text or encoded URL)", r.stderr)

    def test_percent_encoded_file_url(self):
        app = self.app()
        enc = REGISTRANT_URL.replace("/", "%2F").encode()
        self.write(app, "Frameworks/App.framework/flutter_assets/AssetManifest.json", b'{"u":"' + enc + b'"}')
        r = self.scan(app)
        self.assertEqual(r.returncode, 1)
        self.assertIn("AssetManifest.json: macOS home root (text or encoded URL)", r.stderr)

    def test_lowercase_percent_and_json_escaped(self):
        for payload in (FAKE_SDK.replace("/", "%2f"), FAKE_SDK.replace("/", "\\/")):
            with self.subTest(payload=payload[:6]):
                app = tempfile.mkdtemp(dir=self.work)
                app = self.fx.make_app(app)
                self.write(app, "config.json", payload.encode())
                self.assertEqual(self.scan(app).returncode, 1)

    def test_utf16_both_orders(self):
        for enc in ("utf-16-le", "utf-16-be"):
            with self.subTest(enc=enc):
                app = self.fx.make_app(tempfile.mkdtemp(dir=self.work))
                self.write(app, "en.lproj/Main.strings", FAKE_SDK.encode(enc))
                r = self.scan(app)
                self.assertEqual(r.returncode, 1)
                self.assertIn(f"({enc})", r.stderr)

    def test_compressed_notices(self):
        for name, data in (
            ("NOTICES.Z", zlib.compress(f"license text {FAKE_SDK}/LICENSE".encode())),
            ("extra.gz", __import__("gzip").compress(FAKE_SDK.encode())),
        ):
            with self.subTest(name=name):
                app = self.fx.make_app(tempfile.mkdtemp(dir=self.work))
                self.write(app, f"Frameworks/App.framework/flutter_assets/{name}", data)
                r = self.scan(app)
                self.assertEqual(r.returncode, 1)
                self.assertIn("compressed content, macOS home root", r.stderr)

    def test_account_home_outside_users(self):
        app = self.app()
        self.write(app, "x.txt", b"cache at /opt/maian-fixture-home/.pub-cache/hosted")
        r = self.scan(app)
        self.assertEqual(r.returncode, 1)
        self.assertIn("account home (text or encoded URL)", r.stderr)
        self.assertNotIn("maian-fixture-home", r.stderr)

    def test_symlink_target_and_withheld_name(self):
        app = self.app()
        os.symlink(f"{FAKE_SDK}/bin/cache", os.path.join(app, "link"))
        self.write(app, f"{MARKER}-notes.txt", b"harmless")
        r = self.scan(app, env_terms=MARKER)
        self.assertEqual(r.returncode, 1)
        self.assertIn("link: symlink target, macOS home root", r.stderr)
        self.assertIn("[name withheld]: file name, extra term 1", r.stderr)

    def test_scanner_never_modifies_files(self):
        app = self.app()
        shutil.copy2(self.fx.lib_url, os.path.join(app, "Frameworks", "App.framework", "App"))
        before = {os.path.relpath(os.path.join(d, n), app): sha256(os.path.join(d, n))
                  for d, _, fs in os.walk(app) for n in fs}
        self.scan(app)
        after = {os.path.relpath(os.path.join(d, n), app): sha256(os.path.join(d, n))
                 for d, _, fs in os.walk(app) for n in fs}
        self.assertEqual(before, after)

    # Inspection errors: exit 2

    def test_unreadable_file_is_error(self):
        app = self.app()
        p = self.write(app, "secret.bin", b"x")
        os.chmod(p, 0)
        r = self.scan(app)
        self.assertEqual(r.returncode, 2)
        self.assertIn("secret.bin: cannot read", r.stderr)

    def test_unlistable_folder_is_error(self):
        app = self.app()
        d = os.path.join(app, "locked")
        os.makedirs(d)
        self.write(app, "locked/inner.txt", b"x")
        os.chmod(d, 0)
        r = self.scan(app)
        self.assertEqual(r.returncode, 2)
        self.assertIn("cannot list", r.stderr)

    def test_corrupt_compressed_file_is_error(self):
        app = self.app()
        self.write(app, "Frameworks/App.framework/flutter_assets/NOTICES.Z", b"not zlib at all")
        r = self.scan(app)
        self.assertEqual(r.returncode, 2)
        self.assertIn("NOTICES.Z: cannot decompress", r.stderr)

    def test_fifo_is_error(self):
        app = self.app()
        os.mkfifo(os.path.join(app, "pipe"))
        r = self.scan(app)
        self.assertEqual(r.returncode, 2)
        self.assertIn("pipe: not a regular file", r.stderr)

    def test_missing_and_empty_folders_are_errors(self):
        self.assertEqual(self.scan(os.path.join(self.work, "absent")).returncode, 2)
        empty = os.path.join(self.work, "Empty.app")
        os.makedirs(empty)
        self.assertEqual(self.scan(empty).returncode, 2)


# --------------------------------------------------------------------------
# End to end through build_ios_unsigned_ipa.sh


class BuildScriptTests(Base):
    def setUp(self) -> None:
        super().setUp()
        repo = os.path.join(self.work, "repo")
        os.makedirs(os.path.join(repo, "scripts"))
        shutil.copy2(BUILD_SH, os.path.join(repo, "scripts", "build_ios_unsigned_ipa.sh"))
        shutil.copy2(SCANNER, os.path.join(repo, "scripts", "ios_ipa_privacy_check.py"))
        app_dir = os.path.join(repo, "mai_an_flutter")
        os.makedirs(os.path.join(app_dir, "ios", "Runner.xcodeproj"))
        with open(os.path.join(app_dir, "pubspec.yaml"), "w") as f:
            f.write(f"name: mai_an\nversion: {BUILD_NAME}+{BUILD_NUMBER}\n")
        with open(os.path.join(app_dir, "ios", "Runner.xcodeproj", "project.pbxproj"), "w") as f:
            f.write("// synthetic\n")
        stubs = os.path.join(self.work, "bin")
        os.makedirs(stubs)
        for name, body in (("flutter", STUB_FLUTTER), ("pod", STUB_POD)):
            p = os.path.join(stubs, name)
            with open(p, "w") as f:
                f.write(body)
            os.chmod(p, 0o755)
        self.repo, self.stubs = repo, stubs
        self.out = os.path.join(self.work, "out")
        self.fixture_parent = os.path.join(self.work, "fixture")
        os.makedirs(self.fixture_parent)
        self.fixture_app = self.fx.make_app(self.fixture_parent)

    def build(self, env_terms: str | None = None, extra_env: dict[str, str] | None = None,
              timeout: float = 120) -> subprocess.CompletedProcess:
        env = {
            "PATH": f"{self.stubs}:/usr/bin:/bin:/usr/sbin:/sbin",
            "HOME": os.environ["HOME"],
            "CFFIXED_USER_HOME": os.environ["CFFIXED_USER_HOME"],
            "TMPDIR": os.environ["TMPDIR"],
            "LANG": "C",
            "MAIAN_FIXTURE_APP": self.fixture_app,
        }
        if env_terms is not None:
            env["MAIAN_PRIVACY_TERMS"] = env_terms
        env.update(extra_env or {})
        cmd = ["/bin/bash", os.path.join(self.repo, "scripts", "build_ios_unsigned_ipa.sh"),
               "--no-p2p", "--no-direct", "--offline", "--output-dir", self.out]
        # Own process group, so a hang is bounded and nothing outlives the test.
        p = subprocess.Popen(cmd, env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             text=True, start_new_session=True)
        try:
            out, err = p.communicate(timeout=timeout)
        except subprocess.TimeoutExpired:
            os.killpg(p.pid, 9)
            p.communicate()
            self.fail(f"build script hung for more than {timeout:.0f} s")
        r = subprocess.CompletedProcess(cmd, p.returncode, out, err)
        self.assertNoMarker(r.stdout + r.stderr)
        return r

    def seed_outputs(self) -> dict[str, bytes]:
        os.makedirs(self.out, exist_ok=True)
        seeded = {IPA_NAME: b"previous ipa bytes", IPA_NAME + ".sha256": b"previous sha\n"}
        for n, b in seeded.items():
            with open(os.path.join(self.out, n), "wb") as f:
                f.write(b)
        return seeded

    def assertOutputsUnchanged(self, seeded: dict[str, bytes]) -> None:
        self.assertEqual(sorted(os.listdir(self.out)), sorted(seeded))
        for n, b in seeded.items():
            with open(os.path.join(self.out, n), "rb") as f:
                self.assertEqual(f.read(), b, f"{n} was changed")

    def assertStagingRemoved(self) -> None:
        left = [n for n in os.listdir(os.environ["TMPDIR"]) if n.startswith("maian-ios-ipa.")]
        self.assertEqual(left, [], "staging folder left behind")

    def test_clean_build_packages_and_preserves_code(self):
        self.seed_outputs()  # a previous output of the same name is replaced
        r = self.build()
        self.assertEqual(r.returncode, 0, r.stdout[-3000:] + r.stderr[-3000:])
        self.assertIn("privacy check: clean", r.stdout)
        ipa = os.path.join(self.out, IPA_NAME)
        self.assertEqual(sorted(os.listdir(self.out)), sorted([IPA_NAME, IPA_NAME + ".sha256"]))
        chk = run(["shasum", "-a", "256", "-c", IPA_NAME + ".sha256"], cwd=self.out)
        self.assertEqual(chk.returncode, 0, chk.stdout + chk.stderr)
        unz = os.path.join(self.work, "unz")
        self.assertEqual(run(["ditto", "-x", "-k", ipa, unz]).returncode, 0)
        app = os.path.join(unz, "Payload", "Runner.app")
        self.assertEqual(sha256(os.path.join(app, "Runner")), sha256(self.fx.runner))
        self.assertEqual(sha256(os.path.join(app, "Frameworks", "App.framework", "App")), sha256(self.fx.lib))
        self.assertTrue(os.stat(os.path.join(app, "Runner")).st_mode & stat.S_IXUSR)
        nm = run(["xcrun", "nm", "-gU", os.path.join(app, "Runner")])
        self.assertIn("_" + EXPORT_SYMBOL, nm.stdout)
        nm2 = run(["xcrun", "nm", "-gU", os.path.join(app, "Frameworks", "App.framework", "App")])
        self.assertIn("_maian_fixture_lib", nm2.stdout)
        alias = os.path.join(app, "Frameworks", "App.framework", "AppAlias")
        self.assertTrue(os.path.islink(alias), "bundle link was not kept as a link")
        self.assertEqual(os.readlink(alias), "App")
        self.assertStagingRemoved()

    def contaminate_and_expect(self, mutate, expected_status: int, expect_text: str) -> None:
        mutate(self.fixture_app)
        seeded = self.seed_outputs()
        r = self.build()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(f"Privacy check failed (status {expected_status})", r.stderr)
        self.assertIn(expect_text, r.stderr)
        self.assertNotIn("Packaging", r.stdout)
        self.assertOutputsUnchanged(seeded)
        self.assertStagingRemoved()

    def test_home_sdk_stabs_in_nested_framework_blocks(self):
        def m(app):
            d = os.path.join(app, "Frameworks", "maian_native.framework")
            os.makedirs(d)
            shutil.copy2(self.fx.lib_stabs, os.path.join(d, "maian_native"))
        self.contaminate_and_expect(m, 1, "Frameworks/maian_native.framework/maian_native: macOS home root")

    def test_app_framework_registrant_url_blocks(self):
        def m(app):
            shutil.copy2(self.fx.lib_url, os.path.join(app, "Frameworks", "App.framework", "App"))
        self.contaminate_and_expect(m, 1, "Frameworks/App.framework/App: macOS home root")

    def test_percent_encoded_url_blocks(self):
        def m(app):
            with open(os.path.join(app, "Frameworks", "App.framework", "flutter_assets", "AssetManifest.json"), "w") as f:
                f.write('{"src":"' + REGISTRANT_URL.replace("/", "%2F") + '"}')
        self.contaminate_and_expect(m, 1, "AssetManifest.json: macOS home root (text or encoded URL)")

    def test_compressed_notices_blocks(self):
        def m(app):
            with open(os.path.join(app, "Frameworks", "App.framework", "flutter_assets", "NOTICES.Z"), "wb") as f:
                f.write(zlib.compress(f"see {FAKE_SDK}/packages/LICENSE".encode()))
        self.contaminate_and_expect(m, 1, "NOTICES.Z: compressed content, macOS home root")

    def test_utf16_blocks(self):
        def m(app):
            with open(os.path.join(app, "Main.strings"), "wb") as f:
                f.write(FAKE_SDK.encode("utf-16-le"))
        self.contaminate_and_expect(m, 1, "Main.strings: macOS home root (utf-16-le)")

    def test_corrupt_compressed_file_is_inspection_failure(self):
        def m(app):
            with open(os.path.join(app, "Frameworks", "App.framework", "flutter_assets", "NOTICES.Z"), "wb") as f:
                f.write(b"\x78\x9c truncated")
        self.contaminate_and_expect(m, 2, "NOTICES.Z: cannot decompress")

    def special_file_blocks(self, kind: str, expect_text: str) -> None:
        # First a successful build, whose .ipa and .sha256 must survive.
        ok = self.build()
        self.assertEqual(ok.returncode, 0, ok.stderr[-2000:])
        before = {}
        for n in os.listdir(self.out):
            with open(os.path.join(self.out, n), "rb") as f:
                before[n] = f.read()
        self.assertEqual(sorted(before), sorted([IPA_NAME, IPA_NAME + ".sha256"]))
        r = self.build(extra_env={"MAIAN_FIXTURE_SPECIAL": kind,
                                  "MAIAN_FIXTURE_NAME": f"{MARKER}-{kind}"}, timeout=60)
        self.assertNotEqual(r.returncode, 0)
        self.assertIn(expect_text, r.stderr)
        self.assertNotIn("Staging Payload", r.stdout)
        self.assertNotIn("Packaging", r.stdout)
        self.assertOutputsUnchanged(before)
        self.assertStagingRemoved()

    def test_fifo_in_built_app_fails_without_hanging(self):
        self.special_file_blocks("fifo", "1 unsupported special file(s)")

    def test_unlistable_folder_in_built_app_fails_closed(self):
        self.special_file_blocks("unlistable", "Could not inspect file types in the built app")

    def test_missing_scanner_fails_closed(self):
        os.remove(os.path.join(self.repo, "scripts", "ios_ipa_privacy_check.py"))
        seeded = self.seed_outputs()
        r = self.build()
        self.assertNotEqual(r.returncode, 0)
        self.assertIn("ios_ipa_privacy_check.py", r.stderr)
        self.assertOutputsUnchanged(seeded)
        self.assertStagingRemoved()

    def test_extra_term_blocks_without_echo(self):
        def m(app):
            with open(os.path.join(app, "about.txt"), "w") as f:
                f.write(f"built by {MARKER}")
        m(self.fixture_app)
        seeded = self.seed_outputs()
        r = self.build(env_terms=MARKER)
        self.assertIn("Privacy check failed (status 1)", r.stderr)
        self.assertIn("about.txt: extra term 1", r.stderr)
        self.assertOutputsUnchanged(seeded)

    def test_flags_and_help_unchanged(self):
        r = run(["/bin/bash", os.path.join(self.repo, "scripts", "build_ios_unsigned_ipa.sh"), "--help"])
        self.assertEqual(r.returncode, 0)
        for flag in ("--build-name", "--build-number", "--output-dir", "--p2p-xcframework",
                     "--direct-xcframework", "--rebuild-frameworks", "--offline", "--no-direct",
                     "--no-p2p", "-h, --help"):
            self.assertIn(flag, r.stdout)
        self.assertNotIn("set -euo pipefail", r.stdout)


if __name__ == "__main__":
    assert_isolated()
    unittest.main(verbosity=2)
