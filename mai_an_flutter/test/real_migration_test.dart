// The 4.5 migration on a real library: the newest state bundle, opened as the
// app opens it, must keep every play, every playlist entry and every
// analysis, leave a copy at `library.db.before-4.5`, pass the foreign-key
// check, and do nothing the second time. The bundle has no playlists, so
// some are made in the old tables first. Personal data: skipped when this
// machine has no bundle.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:sqlite3/sqlite3.dart';

/// The newest dated bundle of each place this machine keeps them.
List<File> _bundles() {
  final home = Platform.environment['HOME'] ?? '';
  final out = <File>[];
  for (final d in [
    '$home/Library/Application Support/MaiAn/state_backups',
    '../tools/state_backups',
  ]) {
    if (!Directory(d).existsSync()) continue;
    final dated = [
      for (final f in Directory(d).listSync().whereType<File>())
        if (RegExp(r'mai_an_lab_state_\d{8}_\d{6}\.zip$').hasMatch(f.path)) f,
    ]..sort((a, b) => a.path.compareTo(b.path));
    if (dated.isNotEmpty) out.add(dated.last);
  }
  return out;
}

int _n(Database db, String sql) => db.select(sql).first.values.first! as int;

void main() {
  final bundles = _bundles();
  if (bundles.isEmpty) {
    test(
      'a real library keeps every play, playlist entry and analysis',
      () {
        markTestSkipped('no state bundle on this machine');
      },
      skip: 'no state bundle on this machine',
    );
  }
  for (final bundle in bundles) {
    _check(bundle);
  }
}

void _check(File bundle) {
  test('a real library keeps every play, playlist entry and analysis: '
      '${bundle.uri.pathSegments.last}', () async {
    final tmp = Directory.systemTemp.createTempSync('real_migration');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final unzip = Process.runSync('unzip', [
      '-o',
      '-q',
      bundle.path,
      'library.db',
      '-d',
      tmp.path,
    ]);
    expect(unzip.exitCode, 0, reason: '${unzip.stderr}');
    final path = '${tmp.path}/library.db';

    // Playlists, in the tables the app had before 4.5.
    final old = sqlite3.open(path);
    final paths = [
      for (final r in old.select('SELECT path FROM tracks ORDER BY id'))
        r['path'] as String,
    ];
    old.execute(
      "INSERT INTO playlists (name, color) VALUES ('Road', '#FF8800')",
    );
    old.execute("INSERT INTO playlists (name) VALUES ('Calm')");
    old.execute("INSERT INTO playlists (name) VALUES ('Empty')");
    void put(int playlist, List<String> ps) {
      for (var i = 0; i < ps.length; i++) {
        old.execute(
          'INSERT INTO playlist_tracks (playlist_id, track_path, order_index) '
          'VALUES (?, ?, ?)',
          [playlist, ps[i], i],
        );
      }
    }

    int id(String name) =>
        _n(old, "SELECT id FROM playlists WHERE name = '$name'");
    put(id('Road'), paths.take(40).toList());
    put(id('Calm'), paths.skip(100).take(25).toList());
    // A path the library no longer has: the entry waits for the file.
    put(id('Calm'), ['/storage/emulated/0/Music/gone.flac']);
    final before = (
      tracks: _n(old, 'SELECT COUNT(*) FROM tracks'),
      history: _n(old, 'SELECT COUNT(*) FROM playback_history'),
      completed: _n(
        old,
        "SELECT COUNT(*) FROM playback_history WHERE event = 'completed'",
      ),
      entries: _n(old, 'SELECT COUNT(*) FROM playlist_tracks'),
      playlists: _n(old, 'SELECT COUNT(*) FROM playlists'),
      analysed: _n(
        old,
        'SELECT COUNT(*) FROM play_counts pc JOIN tracks t '
        'ON t.path = pc.track_path WHERE pc.features_version > 0',
      ),
    );
    old.close();
    expect(before.entries, 66);

    final repo = await LibraryRepository.open(path, writable: true);
    await repo.close();

    expect(File('$path.before-4.5').existsSync(), isTrue);
    final db = sqlite3.open(path);
    addTearDown(db.close);
    expect(db.select('PRAGMA foreign_key_check'), isEmpty);
    expect(db.select('PRAGMA integrity_check').first.values.first, 'ok');
    expect(_n(db, 'SELECT COUNT(*) FROM files'), before.tracks);
    expect(_n(db, 'SELECT COUNT(*) FROM songs'), greaterThan(0));
    // Every play: the ones of a song, and the ones kept for a path the
    // library no longer has.
    expect(
      _n(db, 'SELECT COUNT(*) FROM plays') +
          _n(db, 'SELECT COUNT(*) FROM play_orphans'),
      before.history,
    );
    expect(
      _n(db, "SELECT COUNT(*) FROM plays WHERE event = 'completed'") +
          _n(db, "SELECT COUNT(*) FROM play_orphans WHERE event = 'completed'"),
      before.completed,
    );
    expect(_n(db, 'SELECT COUNT(*) FROM playlists'), before.playlists);
    expect(
      _n(db, 'SELECT COUNT(*) FROM playlist_entries') +
          _n(db, 'SELECT COUNT(*) FROM playlist_missing'),
      before.entries,
    );
    // An analysis belongs to a song: two files of one recording share it.
    final twins =
        _n(db, 'SELECT COUNT(*) FROM files') -
        _n(db, 'SELECT COUNT(*) FROM songs');
    expect(
      _n(db, 'SELECT COUNT(*) FROM song_features'),
      inInclusiveRange(before.analysed - twins, before.analysed),
    );
    // The old change log is gone.
    expect(
      db.select(
        "SELECT name FROM sqlite_master WHERE name LIKE 'trg_cc_%' "
        "OR name IN ('companion_changes', 'companion_meta')",
      ),
      isEmpty,
    );
    final counts = {
      for (final t in [
        'songs',
        'files',
        'plays',
        'playlist_entries',
        'song_features',
        'sync_log',
      ])
        t: _n(db, 'SELECT COUNT(*) FROM $t'),
    };
    db.close();

    // Opened again: nothing moves.
    final again = await LibraryRepository.open(path, writable: true);
    await again.close();
    final db2 = sqlite3.open(path);
    addTearDown(db2.close);
    for (final e in counts.entries) {
      expect(
        _n(db2, 'SELECT COUNT(*) FROM ${e.key}'),
        e.key == 'sync_log' ? greaterThanOrEqualTo(e.value) : e.value,
        reason: e.key,
      );
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
