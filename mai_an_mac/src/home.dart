import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';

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
  MaiAnHome(String root) : root = Directory(root) {
    for (final d in [this.root, backups, outbox, cache, tmp]) {
      d.createSync(recursive: true);
    }
  }

  /// `$MAIAN_HOME`, else `~/Library/Application Support/MaiAn` on macOS and
  /// `~/.maian` elsewhere.
  factory MaiAnHome.resolve([String? override]) =>
      MaiAnHome(override ?? defaultPath());

  /// Where [MaiAnHome.resolve] looks without an override.
  static String defaultPath() {
    final env = Platform.environment;
    final home = env['HOME'] ?? env['USERPROFILE'] ?? Directory.systemTemp.path;
    return env['MAIAN_HOME'] ??
        (Platform.isMacOS
            ? '$home/Library/Application Support/MaiAn'
            : '$home/.maian');
  }

  final Directory root;

  /// `companion.db`, opened (and migrated) on first use.
  late final Store store = Store.open(
    '${root.path}/companion.db',
    snapshots: Directory('${root.path}/db_snapshots'),
  );

  /// `catalogue.db`, opened on first use. Its own file: its `plays` table
  /// is song-keyed, unlike companion.db's.
  late final Catalogue catalogue = () {
    final db = sqlite3.open('${root.path}/catalogue.db');
    try {
      db.execute('PRAGMA journal_mode = WAL');
      db.execute('PRAGMA synchronous = NORMAL');
      db.execute('PRAGMA busy_timeout = 5000');
      return Catalogue(db);
    } catch (_) {
      db.close();
      rethrow;
    }
  }();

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

  /// The key other apps use to reach the library over MCP (4.1), there
  /// only while that's on; readable by this user only.
  File get mcpKeyFile => File('${root.path}/mcp.key');

  /// `~/Music/MaiAn`: where tracks sent from the phone land.
  String get defaultReceiveDir {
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
  String get lastClient => (_data['last_client'] as String?) ?? '';
  String get quality => (_data['quality'] as String?) ?? 'aac_vbr_max';
  bool get notify => _data['notify'] != false;

  /// Artist pictures (4.2.0): off until turned on in Settings, since the
  /// phone looks artists up on Deezer without the VPN.
  bool get artistPictures => _data['artist_pictures'] == true;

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
  tmp.renameSync(f.path);
}
