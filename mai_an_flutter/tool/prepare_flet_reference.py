# /// script
# requires-python = "==3.12.*"
# dependencies = [
#   "aiofiles", "aiohttp>=3,<4", "aiosqlite", "certifi", "flet==1.0.5",
#   "flet-audio==1.0.5", "mutagen", "numpy==2.5.5", "tinytag==2.3.2",
#   "tomlkit==0.15.2",
# ]
# ///
"""Prepare the opt-in phone tests from Flet's own code and a real library.

From mai_an_flutter, run:
    uv run tool/prepare_flet_reference.py --music DIR --library /path/to/library.db
Then run the tests with the command it prints. Requires Git history, ffmpeg,
and readable audio. Alternatively use --bundle for an analysed pre-4.5 state
ZIP. One of the two is required: it never looks for a library or a backup.
"""
import argparse
import asyncio
import contextlib
import fcntl
from importlib.metadata import distribution
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import sqlite3
import subprocess
import sys
import tarfile
import tempfile
import traceback
import zipfile


PORT = Path(__file__).resolve().parents[1]
# Last revision with both the final Flet app and the Flutter port's exporters.
REVISION = "2d064f25647ec0e9d9bb689695c32c85ef7fcb23"
CACHE = PORT / ".dart_tool" / "flet_reference"
# Where else the archived code, or a library it loads, looks for its files.
APP_FOLDERS = (
    "APP_FILES_PATH", "FILES_DIR", "INTERNAL_STORAGE", "FLET_APP_STORAGE_DATA",
    "FLET_APP_STORAGE_TEMP", "APP_CACHE_PATH", "XDG_CONFIG_HOME", "XDG_DATA_HOME",
    "XDG_STATE_HOME", "XDG_CACHE_HOME",
)


def git(*args):
    return subprocess.check_output(["git", "-C", PORT.parent, *args])


def copy_database(src, dst):
    # SQLite's backup API includes committed changes still in the WAL.
    with contextlib.closing(sqlite3.connect(f"{src.resolve().as_uri()}?mode=ro", uri=True)) as reader:
        with contextlib.closing(sqlite3.connect(dst)) as writer:
            reader.backup(writer)
            writer.execute("PRAGMA journal_mode = DELETE")


def sample(items, limit):
    if len(items) <= limit:
        return items
    return [items[i * (len(items) - 1) // (limit - 1)] for i in range(limit)]


def given_library(args):
    """The database or bundle the caller named. Nothing is looked for."""
    given = getattr(args, "bundle", None) or getattr(args, "library", None)
    if given is None:
        raise ValueError("supply an analysed pre-4.5 database with --library or a state ZIP with --bundle")
    if not given.is_file():
        raise ValueError("the supplied database or bundle does not exist")
    return given


@contextlib.contextmanager
def private_settings(work):
    """A new home, settings file and temporary folder inside `work`.

    Imported, the archived code makes a folder in the home and reads, and may
    rewrite, a settings file that can hold logins. It also decodes recordings
    into the temporary folder. The caller's environment, temporary folder and
    import path come back afterwards, whatever happened.
    """
    environ, temporary, path = dict(os.environ), tempfile.tempdir, sys.path[:]
    with tempfile.TemporaryDirectory(prefix="settings-", dir=work, ignore_cleanup_errors=True) as own:
        home, temp = Path(own, "home"), Path(own, "tmp")
        home.mkdir()
        temp.mkdir()
        try:
            for name in APP_FOLDERS:
                os.environ.pop(name, None)
            os.environ.update(
                HOME=str(home), USERPROFILE=str(home), CFFIXED_USER_HOME=str(home),
                STREAMRIP_CONFIG_PATH=str(home / "streamrip.toml"), TMPDIR=str(temp))
            tempfile.tempdir = str(temp)
            yield
        finally:
            for name in os.environ.keys() - environ.keys():
                del os.environ[name]
            os.environ.update(environ)
            tempfile.tempdir = temporary
            sys.path[:] = path


def prepare(work, args):
    given_library(args)
    exporters = ["acoustic", "db", "dsp", "library", "network", "scan", "station"]
    sources = git(
        "archive", REVISION, "StreamripApp/utils", "StreamripApp/ui",
        "flet_audio_service/src/flet_audio_service",
        "mai_an_flutter/tool/companion_test_server.py",
        *(f"mai_an_flutter/tool/export_{name}_goldens.py" for name in exporters),
    )
    with tarfile.open(fileobj=io.BytesIO(sources)) as archive:
        archive.extractall(work, filter="data")
    with private_settings(work):
        return export(work, args)


def export(work, args):
    """Run the archived exporters. Only inside `private_settings`."""
    tool = work / "mai_an_flutter" / "tool"
    # The original scanner asserts it loaded the tinytag bundled on Android.
    pydeps = tool / ".pydeps"
    shutil.copytree(distribution("tinytag").locate_file("tinytag"), pydeps / "tinytag")
    sys.path[:0] = [str(pydeps), str(tool), str(work / "StreamripApp"),
                    str(work / "flet_audio_service" / "src")]

    import export_db_goldens as schema
    import export_dsp_goldens as dsp
    import export_library_goldens as library
    import export_network_goldens as network
    import export_scan_goldens as scan
    import export_station_goldens as stations
    from utils import track_graph
    from utils.db_manager import DatabaseManager

    # Take only the database. State bundles can also hold credentials and prefs.
    source = work / "source.db"
    if args.bundle:
        with (zipfile.ZipFile(args.bundle) as archive,
              tempfile.TemporaryDirectory(dir=work) as extracted):
            for name in ("library.db", "library.db-wal"):
                if name == "library.db" or name in archive.namelist():
                    archive.extract(name, extracted)
            copy_database(Path(extracted) / "library.db", source)
    else:
        copy_database(args.library, source)
    graph_db = work / "reference.db"
    shutil.copyfile(source, graph_db)

    async def open_graph():
        db = DatabaseManager(str(graph_db))
        await db.initialize()
        try:
            if not await db.has_pca_coords():
                # The historical archive has the extracted timbre vectors.
                # Opening it in Flet and building the graph supplies its PCA.
                await track_graph.build_acoustic_edges(db)
            await track_graph.build_metadata_edges(db)
        finally:
            await db.close()

    asyncio.run(open_graph())
    goldens = Path(asyncio.run(stations.real(str(graph_db)))).parent
    library_db = str(goldens / "library.db")
    asyncio.run(library.real(library_db))
    asyncio.run(network._real(library_db))
    migrated = goldens / "library_migrated.db"
    shutil.copyfile(source, migrated)
    asyncio.run(schema._open(str(migrated)))
    with contextlib.closing(sqlite3.connect(migrated)) as db:
        db.execute("PRAGMA journal_mode = DELETE")

    # Scan isolated copies so the test and the exporter read identical files.
    music = args.music.resolve()
    supported = scan.LibraryScanner(str(music), None).supported_extensions
    recordings = work / "recordings"
    tracks = []
    available = sorted(p for p in music.rglob("*")
                       if p.suffix.lower() in supported and p.is_file()
                       and not p.is_relative_to(CACHE))
    for path in sample(available, 24):
        dest = recordings / path.relative_to(music)
        dest.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(path, dest)
        tracks.append(str(dest))
    if not tracks:
        raise ValueError("the music folder contains no supported audio")
    scan.real(str(recordings))
    dsp.export_real(sample(tracks, 6))

    # This exporter instruments NumPy's SVD. Load it after the other exporters.
    import export_acoustic_goldens as acoustic
    result = acoustic.real(str(goldens))
    (goldens / "acoustic.json").write_text(json.dumps(result, ensure_ascii=False))

    return {
        "goldens": str(goldens), "source": str(source), "scan": scan.REAL,
        "dsp": str(dsp.CACHE), "server": str(tool / "companion_test_server.py"),
        "python": sys.executable,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--music", required=True, type=Path, help="sample up to 24 recordings from this directory")
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument("--library", type=Path, help="an analysed Flet library.db")
    group.add_argument("--bundle", type=Path, help="an analysed Flet state ZIP")
    args = parser.parse_args()
    try:
        given_library(args)
    except ValueError as error:
        parser.error(str(error))
    if not args.music.is_dir():
        parser.error("--music must name a directory containing recordings")
    if shutil.which("ffmpeg") is None:
        parser.error("ffmpeg is required for the Python DSP comparison")
    CACHE.mkdir(parents=True, exist_ok=True, mode=0o700)
    with (CACHE / "prepare.lock").open("w") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX)
        current = CACHE / "current.json"
        previous = Path(json.loads(current.read_text())["source"]).parent if current.exists() else None
        work = Path(tempfile.mkdtemp(prefix="run-", dir=CACHE))
        try:
            # The historical exporters print paths and track names. Keep them local.
            with ((work / "export.log").open("w") as log, contextlib.redirect_stdout(log),
                  contextlib.redirect_stderr(log)):
                manifest = prepare(work, args)
            ready = work / "ready.json"
            ready.write_text(json.dumps(manifest, indent=2))
            ready.replace(current)
        except BaseException:
            error = CACHE / "last_error.log"
            with (work / "export.log").open("a") as log:
                traceback.print_exc(file=log)
            (work / "export.log").chmod(0o600)
            (work / "export.log").replace(error)
            shutil.rmtree(work)
            raise SystemExit(f"Reference export failed. See the local log at {error}.") from None
        if previous is not None and previous.parent == CACHE and previous.name.startswith("run-"):
            shutil.rmtree(previous)
    print("Flet reference fixtures are ready. From mai_an_flutter, run:\n"
          f"  MAIAN_REAL_FIXTURES=1 MAIAN_FLET_REFERENCE={shlex.quote(str(CACHE))} flutter test")


if __name__ == "__main__":
    main()
