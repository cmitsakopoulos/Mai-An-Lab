import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';

import 'os/os.dart';
import 'store.dart';

/// Where the Mac side keeps its files: one folder, nothing else on disk.
///
///   companion.db      settings (the pairing token), the phone's library,
///                     health, transfer and update history, the reports
///                     index, the DSP feature cache ([Store])
///   catalogue.db      the 4.0 song catalogue (mai_an_core): the phone's
///                     songs, files and plays as it reports them
///   db_snapshots/     copies of companion.db taken before a migration
///   reports/          problem reports from the phone (attachments)
///   state_backups/    state bundles the phone uploaded
///   outbox/           files dropped into the web UI, waiting to go out
///   updates/          the phone app build on offer (current.apk + .json)
///   cache/            AAC transcodes, scratch audio
class MaiAnHome {
  MaiAnHome(String root, {String? deviceName, this.musicDir})
    : root = Directory(root),
      _deviceName = deviceName {
    for (final d in [this.root, backups, outbox, cache, tmp]) {
      d.createSync(recursive: true);
    }
    _restrictDir(this.root.path);
  }

  static void _restrictDir(String path) {
    if (Platform.isWindows) return;
    try {
      Process.runSync('chmod', ['700', path]);
    } catch (_) {}
  }

  /// `$MAIAN_HOME`, else the OS's own place: `~/Library/Application
  /// Support/MaiAn` on macOS, `~/.local/share/maian` on Linux.
  factory MaiAnHome.resolve([String? override]) =>
      MaiAnHome(override ?? defaultPath());

  /// Where [MaiAnHome.resolve] looks without an override.
  static String defaultPath() {
    final env = Platform.environment;
    return env['MAIAN_HOME'] ?? HostOs.current.defaultDataFolder(env);
  }

  final Directory root;

  /// In place of `~/Music/MaiAn`: a test never writes in someone's music.
  final String? musicDir;

  /// `companion.db`, opened (and migrated) on first use.
  late final Store store = Store.open(
    '${root.path}/companion.db',
    snapshots: Directory('${root.path}/db_snapshots'),
  );

  /// `catalogue.db`, opened on first use, with sync attached: it is **the
  /// library** (4.5), holding every device's songs, plays and playlists.
  ///
  /// The first time it is opened by 4.5 both databases are copied into
  /// `db_snapshots/` first (a bad migration can be undone by hand), the plays
  /// the old link copied from the phone are forgotten (the phone sends them
  /// again under its own name), and the log of what this Mac holds is begun.
  late final Catalogue catalogue = () {
    final path = '${root.path}/catalogue.db';
    final existed = File(path).existsSync();
    final db = sqlite3.open(path);
    try {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      db.execute('PRAGMA busy_timeout = 5000');
      // Sync has begun here once it has a device name for this catalogue.
      final has = db.select(
        "SELECT 1 FROM sqlite_master WHERE type = 'table' "
        "AND name = 'sync_state'",
      );
      final first =
          has.isEmpty ||
          db.select("SELECT 1 FROM sync_state WHERE k = 'device'").isEmpty;
      if (first && existed) _snapshotBefore45(db);
      final cat = Catalogue(db);
      if (first) cat.dropCopiedPlays();
      SyncEngine.attach(cat, deviceName: deviceName, deviceKind: 'mac');
      compactCatalogue(db);
      // Before 4.5 a song the phone held was this Mac's copy, edited only
      // through the phone. Now every song is the same song on every device and
      // edits are made where you are, so nothing is "held by" another device.
      // (After the attach: the log of what this Mac holds is begun first, and
      // `owner` is no part of what is synced, so this logs nothing.)
      db.execute('UPDATE songs SET owner = NULL WHERE owner IS NOT NULL');
      _catalogueOpen = true;
      return cat;
    } catch (_) {
      db.close();
      rethrow;
    }
  }();

  /// [catalogue] has been opened (opening it is what starts the log).
  bool get catalogueOpen => _catalogueOpen;
  bool _catalogueOpen = false;

  /// This Mac's name, as the other devices show it.
  String get deviceName => _deviceName ?? Platform.localHostname;
  final String? _deviceName;

  /// The sync engine of [catalogue].
  SyncEngine get sync => catalogue.sync! as SyncEngine;

  void _snapshotBefore45(Database db) {
    final dir = Directory('${root.path}/db_snapshots')
      ..createSync(recursive: true);
    // Its own folder: the store prunes the files beside it to the newest
    // five, and this copy is the way back from 4.5.
    final own = Directory('${dir.path}/catalogue')..createSync();
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final ts =
        '${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}'
        '${two(t.second)}';
    final f = File('${own.path}/catalogue_before_4.5_$ts.db');
    if (!f.existsSync()) db.execute('VACUUM INTO ?', [f.path]);
    store.snapshotTo(dir, 'before_4.5');
  }

  Directory get backups => Directory('${root.path}/state_backups');
  Directory get outbox => Directory('${root.path}/outbox');
  Directory get cache => Directory('${root.path}/cache');
  Directory get tmp => Directory('${root.path}/cache/tmp');

  // The JSON files before companion.db; each is imported once by its owner.
  File get stateFile => File('${root.path}/state.json');
  File get featuresFile => File('${root.path}/features.jsonl');
  File get transfersFile => File('${root.path}/transfers.json');
  File get receivedFile => File('${root.path}/received.json');
  File get sentFile => File('${root.path}/sent.json');

  /// The control page's port while `maian serve` runs, so `maian send` and
  /// `maian status` find it.
  File get uiPortFile => File('${root.path}/ui.port');

  /// Whether this process is now the one Companion on these files: false
  /// while another holds them. The system lets go of the lock when the
  /// process ends, however it ends.
  bool claim() {
    if (_claimed != null) return true;
    final f = File('${root.path}/running.lock').openSync(mode: FileMode.append);
    try {
      f.lockSync(FileLock.exclusive);
    } on FileSystemException catch (e) {
      // EAGAIN (Linux, macOS) and EACCES: another process has it. Anything
      // else is a disk that can't lock: carry on without.
      if (const {11, 13, 35}.contains(e.osError?.errorCode)) {
        f.closeSync();
        return false;
      }
    }
    // Whose it is, for `maian quit` when that one no longer answers.
    try {
      f
        ..truncateSync(0)
        ..writeStringSync('$pid')
        ..flushSync();
    } on FileSystemException {
      // A full disk: the lock itself holds.
    }
    _claimed = f;
    return true;
  }

  RandomAccessFile? _claimed;

  /// The process that holds these files, once [claim] said false; null when
  /// it is a version that didn't write it. Not for the holder itself: closing
  /// any handle on the file would let go of its lock.
  int? get holder {
    if (_claimed != null) return null;
    try {
      return int.tryParse(
        File('${root.path}/running.lock').readAsStringSync().trim(),
      );
    } on FileSystemException {
      return null;
    }
  }

  /// The key other apps use to reach the library over MCP (4.1), there
  /// only while that's on; readable by this user only.
  File get mcpKeyFile => File('${root.path}/mcp.key');

  /// The browsers signed in to the page from other devices (5.0 B2): the
  /// SHA-256 of each session's token, never the token; this user only.
  File get pageSessionsFile => File('${root.path}/page_sessions.json');

  /// The passwords of other music apps (Subsonic); this user only.
  File get musicAppsFile => File('${root.path}/music_apps.json');

  /// `~/Music/MaiAn`: where tracks sent from the phone land.
  String get defaultReceiveDir {
    if (musicDir case final dir?) return dir;
    final env = Platform.environment;
    final home = env['HOME'] ?? env['USERPROFILE'] ?? root.path;
    return '$home/Music/MaiAn';
  }
}

/// The few settings that outlive a run. The token is the important one: a
/// token minted per launch would unpair every phone each time the Mac
/// program restarts (the phone would look connected and then 401).
class Settings {
  Settings._(this._store, this._data);

  final Store _store;
  final Map<String, Object?> _data;

  static Settings load(MaiAnHome home) {
    final store = home.store;
    store.importLegacy(home.stateFile, (text) {
      final v = jsonDecode(text) as Map<String, Object?>;
      store.db.execute('DELETE FROM settings');
      for (final e in v.entries) {
        store.setValue('settings', e.key, e.value);
      }
    });
    return Settings._(store, store.values('settings'));
  }

  String? get token => _data['token'] as String?;
  String? get receiveDir => _data['receive_dir'] as String?;

  /// The folder Soulseek shares; null: `Soulseek Share` under the music.
  String? get soulseekShareDir => _data['soulseek_share_dir'] as String?;
  String get lastClient => (_data['last_client'] as String?) ?? '';
  bool get notify => _data['notify'] != false;

  /// Artist pictures (4.2.0): off until turned on in Settings, since the
  /// phone looks artists up on Deezer without the VPN.

  Object? get(String key) => _data[key];

  void set(String key, Object? value) {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
    _store.setValue('settings', key, value);
  }
}

/// Write-then-rename, so a crash never leaves half a JSON file.
void atomicWrite(File f, String text) {
  final tmp = File('${f.path}.tmp');
  tmp.writeAsStringSync(text);
  renameFileRetrying(tmp, f.path);
}
