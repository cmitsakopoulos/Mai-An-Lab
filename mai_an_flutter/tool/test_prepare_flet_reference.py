"""Synthetic tests for prepare_flet_reference.py: it never looks for a library.

From mai_an_flutter, with any Python 3.12 or later (no packages needed):
    python3 -I -B tool/test_prepare_flet_reference.py

Home, checkout and every file here are made up in a temporary folder. The
export is replaced, or runs on made-up modules in place of the archived ones:
no Flet code, ffmpeg, Git or real library is used.
"""
import argparse
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import sqlite3
import stat
import sys
import tarfile
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

SCRIPT = Path(__file__).resolve().with_name("prepare_flet_reference.py")
BACKUP = "mai_an_lab_state_20990101_000000.zip"

_asked = None


def _audit(event, args):
    if _asked is not None and event in (
            "open", "os.listdir", "os.scandir", "os.mkdir", "os.remove", "os.rename", "glob.glob", "pathlib.Path.glob",
            "pathlib.Path.rglob", "sqlite3.connect", "subprocess.Popen"):
        _asked.append((event, str(args[0]) if args else ""))


sys.addaudithook(_audit)


class PrepareTest(unittest.TestCase):
    def setUp(self):
        global _asked
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        # Where the preparer used to look, under a made-up home and checkout.
        for backups in (self.root / "home/Library/Application Support/MaiAn/state_backups",
                        self.root / "checkout/tools/state_backups"):
            backups.mkdir(parents=True)
            (backups / BACKUP).write_text("sentinel")
        self.port = self.root / "checkout/mai_an_flutter"
        self.port.mkdir()
        self.music = self.root / "music"
        self.music.mkdir()
        self.library = self.root / "library.db"
        self.library.write_text("synthetic")

        spec = importlib.util.spec_from_file_location("preparer", SCRIPT)
        self.tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.tool)
        self.export = self.tool.prepare
        self.prepared = []

        def prepare(work, args):
            self.prepared.append(args)
            return {"source": str(work / "source.db")}

        for patch in (
                mock.patch.dict(os.environ, HOME=str(self.root / "home")),
                mock.patch.multiple(
                    self.tool, PORT=self.port, prepare=prepare,
                    CACHE=self.port / ".dart_tool/flet_reference"),
                mock.patch.object(self.tool.shutil, "which", return_value="/usr/bin/true")):
            patch.start()
            self.addCleanup(patch.stop)
        _asked = []
        self.addCleanup(self._stop_audit)

    @staticmethod
    def _stop_audit():
        global _asked
        _asked = None

    def run_main(self, *argv):
        """The exit code (None when it finished) and everything it printed."""
        out = io.StringIO()
        code = None
        with (mock.patch.object(sys, "argv", [str(SCRIPT), *argv]),
              contextlib.redirect_stdout(out), contextlib.redirect_stderr(out)):
            try:
                self.tool.main()
            except SystemExit as e:
                code = e.code
        return code, out.getvalue()

    def assert_nothing_touched(self):
        self.assertEqual([a for a in _asked if str(self.root) in a[1]], [])
        self.assertEqual([a for a in _asked if "state" in a[1] or a[0] == "subprocess.Popen"], [])
        self.assertEqual(self.prepared, [])
        self.assertFalse(self.tool.CACHE.exists())

    def test_no_input_is_refused_before_any_look_up(self):
        code, said = self.run_main("--music", str(self.music))
        self.assertEqual(code, 2)
        self.assertIn("--library", said)
        self.assertIn("--bundle", said)
        self.assertNotIn(BACKUP, said)
        self.assert_nothing_touched()

    def test_an_input_that_is_not_a_file_is_refused(self):
        for given in ("", str(self.root / "gone.db"), str(self.root / "home")):
            for option in ("--library", "--bundle"):
                with self.subTest(option=option, given=given):
                    code, _ = self.run_main("--music", str(self.music), option, given)
                    self.assertEqual(code, 2)
                    self.assert_nothing_touched()

    def test_a_caller_of_prepare_without_an_input_is_refused(self):
        for args in (argparse.Namespace(music=self.music, library=None, bundle=None),
                     argparse.Namespace(music=self.music)):
            with self.assertRaises(ValueError):
                self.export(self.root / "work", args)
            self.assert_nothing_touched()

    def test_an_explicit_input_is_the_one_used(self):
        for option in ("library", "bundle"):
            with self.subTest(option=option):
                self.prepared.clear()
                code, said = self.run_main(
                    "--music", str(self.music), f"--{option}", str(self.library))
                self.assertIsNone(code, said)
                self.assertEqual([getattr(a, option) for a in self.prepared], [self.library])
                manifest = json.loads((self.tool.CACHE / "current.json").read_text())
                self.assertTrue(manifest["source"].startswith(str(self.tool.CACHE)))
                # The tests need this named: they don't look for it.
                self.assertIn(f"MAIAN_FLET_REFERENCE={self.tool.CACHE}", said.replace("'", ""))
                self.assertIn("MAIAN_REAL_FIXTURES=1", said)
        self.assertEqual([a for a in _asked if BACKUP in a[1] or "state_backups" in a[1]], [])


# Stands in for Flet's utils/config.py and utils/streamrip_api.py: imported,
# it makes the settings folder in the home, makes or completes the settings
# file, and reads it. It leaves what it was given next to itself.
SETTINGS = """
import json, os, tempfile
from pathlib import Path
home = Path.home() / "Library/Application Support/streamrip"
os.makedirs(home, exist_ok=True)
path = os.environ.get("STREAMRIP_CONFIG_PATH") or str(home / "config.toml")
found = os.path.exists(path)
with open(path, "a+") as file:
    file.write("completed")
storage = [n for n in ("APP_FILES_PATH", "FILES_DIR", "INTERNAL_STORAGE", "FLET_APP_STORAGE_DATA",
                       "FLET_APP_STORAGE_TEMP", "APP_CACHE_PATH", "XDG_CONFIG_HOME") if n in os.environ]
for name in storage:
    with open(os.path.join(os.environ[name], "app.txt"), "a") as file:
        file.write("written")
with open(os.path.join(tempfile.gettempdir(), "decoded.pcm"), "w") as file:
    file.write("recording")
Path(__file__).with_name("seen.json").write_text(json.dumps({
    "home": str(Path.home()), "expanded": os.path.expanduser("~"), "config": path,
    "found": found, "temp": tempfile.gettempdir(), "storage": storage}))
os.environ["LEFT_BY_FLET"] = "1"
"""

STUBS = {
    "StreamripApp/utils/__init__.py": "",
    "StreamripApp/utils/settings.py": SETTINGS,
    "StreamripApp/utils/track_graph.py": """
async def build_acoustic_edges(db): pass
async def build_metadata_edges(db): pass
""",
    "StreamripApp/utils/db_manager.py": """
class DatabaseManager:
    def __init__(self, path): pass
    async def initialize(self): pass
    async def has_pca_coords(self): return True
    async def close(self): pass
""",
    "mai_an_flutter/tool/export_db_goldens.py": "async def _open(path): pass",
    "mai_an_flutter/tool/export_dsp_goldens.py": """
from pathlib import Path
CACHE = Path(__file__).parent / ".dsp_cache"
def export_real(paths): CACHE.mkdir()
""",
    "mai_an_flutter/tool/export_library_goldens.py": """
import utils.settings
async def real(path): pass
""",
    "mai_an_flutter/tool/export_network_goldens.py": "async def _real(path): pass",
    "mai_an_flutter/tool/export_scan_goldens.py": """
from types import SimpleNamespace
REAL = __file__
def LibraryScanner(folder, db): return SimpleNamespace(supported_extensions={".flac"})
def real(folder): pass
""",
    "mai_an_flutter/tool/export_station_goldens.py": """
from pathlib import Path
import shutil
async def real(path):
    out = Path(__file__).parents[2] / "goldens"
    out.mkdir()
    shutil.copyfile(path, out / "library.db")
    return str(out / "stations.json")
""",
    "mai_an_flutter/tool/export_acoustic_goldens.py": "def real(folder): return {}",
}


def archive(**changed):
    """The stand-in for `git archive`, with [changed] modules by file name."""
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w") as tar:
        for name, text in STUBS.items():
            content = changed.get(Path(name).stem, text).encode()
            entry = tarfile.TarInfo(name)
            entry.size = len(content)
            tar.addfile(entry, io.BytesIO(content))
    return data.getvalue()


class SettingsTest(unittest.TestCase):
    """The archived code never meets the caller's own settings."""

    def setUp(self):
        global _asked
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.personal = self.root / "personal"
        settings = self.personal / "home/Library/Application Support/streamrip/config.toml"
        preset = self.personal / "preset/config.toml"
        for file in (settings, preset, self.personal / "storage/app.txt",
                     self.personal / "temp/keep.txt"):
            file.parent.mkdir(parents=True)
            file.write_text("sentinel")
        self.work = self.root / "work"
        self.work.mkdir()
        music = self.root / "music"
        music.mkdir()
        (music / "song.flac").write_text("synthetic")
        library = self.root / "library.db"
        with contextlib.closing(sqlite3.connect(library)) as db:
            db.execute("CREATE TABLE tracks (path TEXT)")
        tinytag = self.root / "site/tinytag"
        tinytag.mkdir(parents=True)
        self.args = argparse.Namespace(music=music, library=library, bundle=None)

        spec = importlib.util.spec_from_file_location("preparer", SCRIPT)
        self.tool = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.tool)
        storage = str(self.personal / "storage")
        for patch in (
                mock.patch.dict(sys.modules),
                mock.patch.object(sys, "path", sys.path[:]),
                mock.patch.object(tempfile, "tempdir", str(self.personal / "temp")),
                mock.patch.dict(
                    os.environ, HOME=str(self.personal / "home"), TMPDIR=str(self.personal / "temp"),
                    STREAMRIP_CONFIG_PATH=str(preset), APP_FILES_PATH=storage, FILES_DIR=storage,
                    INTERNAL_STORAGE=storage, FLET_APP_STORAGE_DATA=storage,
                    FLET_APP_STORAGE_TEMP=storage, APP_CACHE_PATH=storage, XDG_CONFIG_HOME=storage),
                mock.patch.multiple(
                    self.tool, CACHE=self.root / "cache", git=lambda *_: archive(),
                    distribution=lambda _: SimpleNamespace(locate_file=lambda _: tinytag))):
            patch.start()
            self.addCleanup(patch.stop)
        self.before = self.caller()
        self.files = self.personal_files()
        _asked = []
        self.addCleanup(PrepareTest._stop_audit)

    @staticmethod
    def caller():
        return dict(os.environ), tempfile.tempdir, sys.path[:]

    def personal_files(self):
        return {str(p): p.read_text() if p.is_file() else None
                for p in sorted(self.personal.rglob("*"))}

    def assert_personal_untouched(self):
        global _asked
        asked, _asked = _asked, None
        self.assertEqual([a for a in asked if str(self.personal) in a[1]], [])
        self.assertEqual(self.personal_files(), self.files)

    def seen(self):
        return json.loads((self.work / "StreamripApp/utils/seen.json").read_text())

    def test_the_settings_are_new_ones_even_when_preset(self):
        manifest = self.tool.prepare(self.work, self.args)
        self.assert_personal_untouched()
        seen = self.seen()
        for name in ("home", "expanded", "config", "temp"):
            self.assertTrue(seen[name].startswith(f"{self.work}/"), f"{name}: {seen[name]}")
        self.assertFalse(seen["found"])
        self.assertEqual(seen["storage"], [])
        self.assertTrue(Path(manifest["goldens"], "acoustic.json").is_file())

    def test_the_caller_gets_everything_back(self):
        self.tool.prepare(self.work, self.args)
        self.assertEqual(self.caller(), self.before)
        self.assertFalse(Path(self.seen()["home"]).exists())
        self.assertFalse(Path(self.seen()["temp"]).exists())

    def test_a_failed_export_gives_everything_back_too(self):
        for module, text in (("export_library_goldens", "import utils.settings\nraise OSError('import')"),
                             ("export_acoustic_goldens", "def real(folder): raise OSError('export')")):
            with self.subTest(module=module), mock.patch.dict(sys.modules):
                work = self.work = self.root / module
                work.mkdir()
                self.tool.git = lambda *_: archive(**{module: text})
                with self.assertRaises(OSError):
                    self.tool.prepare(work, self.args)
                self.assertEqual(self.caller(), self.before)
                self.assertFalse(Path(self.seen()["home"]).exists())
        self.assert_personal_untouched()

    def test_without_a_place_for_new_settings_nothing_is_imported(self):
        for failing in (OSError("full"), PermissionError("denied")):
            with (self.subTest(failing=failing),
                  mock.patch.object(tempfile, "mkdtemp", side_effect=failing),
                  self.assertRaises(type(failing))):
                self.tool.prepare(self.work, self.args)
            self.assertFalse((self.work / "StreamripApp/utils/seen.json").exists())
            self.assertNotIn("utils.settings", sys.modules)
            self.assertEqual(self.caller(), self.before)
        self.assert_personal_untouched()

    def test_a_link_left_in_the_new_home_is_not_followed_when_cleaning(self):
        self.tool.git = lambda *_: archive(export_network_goldens=(
            "import os\n"
            f"os.symlink({str(self.personal / 'storage')!r}, os.path.expanduser('~/link'))\n"
            "async def _real(path): pass"))
        self.tool.prepare(self.work, self.args)
        self.assertFalse(Path(self.seen()["home"]).exists())
        self.assert_personal_untouched()

    def test_the_command_itself_keeps_a_failure_private(self):
        self.tool.git = lambda *_: archive(
            export_library_goldens="import utils.settings\nraise OSError('import')")
        said = io.StringIO()
        with (mock.patch.object(sys, "argv", [
                str(SCRIPT), "--music", str(self.args.music), "--library", str(self.args.library)]),
              mock.patch.object(self.tool.shutil, "which", return_value="/usr/bin/true"),
              contextlib.redirect_stdout(said), contextlib.redirect_stderr(said),
              self.assertRaises(SystemExit)):
            self.tool.main()
        self.assertEqual(self.caller(), self.before)
        log = self.tool.CACHE / "last_error.log"
        self.assertEqual(stat.S_IMODE(log.stat().st_mode), 0o600)
        self.assertEqual(sorted(p.name for p in self.tool.CACHE.iterdir()),
                         ["last_error.log", "prepare.lock"])
        self.assert_personal_untouched()


if __name__ == "__main__":
    unittest.main()
