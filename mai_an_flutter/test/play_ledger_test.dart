// The play-ledger drain against Python's (PORT_MAP §0 rule 3): parsing,
// the scrobble rule, rounding, crash replay, what play_counts and
// playback_history hold after each drain.
//
//   ~/miniconda3/bin/python tool/export_db_goldens.py
//   flutter test test/play_ledger_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/py_num.dart';
import 'package:mai_an_lab/data/catalogue_sync.dart';
import 'package:mai_an_lab/data/library_schema.dart';
import 'package:mai_an_lab/data/play_ledger.dart';
import 'package:sqlite3/sqlite3.dart';

import 'db_golden_support.dart';

/// A library of the catalogue, with one song at `/a.flac` and one at
/// `/m/a.flac`.
Database ledgerLibrary() {
  final db = sqlite3.open(':memory:');
  migrateLibrary(db);
  db.execute("INSERT INTO artists (id, name) VALUES (1, 'Artist')");
  db.execute(
    'INSERT INTO albums (id, artist_id, title) VALUES (1, 1, \'Album\')',
  );
  for (final (i, p) in ['/a.flac', '/m/a.flac'].indexed) {
    db.execute(
      'INSERT INTO tracks (album_id, title, track_num, duration, path, '
      "format, added_date) VALUES (1, ?, ?, 61.4, ?, 'flac', 1)",
      ['T$i', i + 1, p],
    );
  }
  openLibraryJob(db, '');
  return db;
}

/// A play is a song, a time and an event: the history the Flet app kept
/// could hold the same one twice, and the catalogue keeps it once.
List<List<Object?>> oncePerPlay(List<Object?> rows) {
  final seen = <String>{};
  return [
    for (final r in rows.cast<List<Object?>>())
      if (seen.add(jsonEncode([r[0], r[1], r[2]]))) r,
  ];
}

void main() {
  final golden = loadDbGolden()['ledger'] as Map<String, dynamic>;
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('ledger'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('round(x, 1) as Python', () {
    for (final [ms as int, want]
        in (golden['rounding'] as List).cast<List<Object?>>()) {
      expect(
        dbValue(pyRound1(ms / 1000.0)),
        goldenValue(want),
        reason: '$ms ms',
      );
    }
    expect(pyRound1(-61.25), -61.2);
    expect(pyRound1(0.05), 0.1); // 0.05 is stored just above .05
  });

  test('parse_lines as Python', () {
    final lines = ((golden['steps'] as List).first['lines'] as List)
        .cast<String>();
    expect(
      [
        for (final e in parseLedgerLines(lines))
          [e.path, e.listenedS, e.durationS, e.endedAt],
      ],
      [
        for (final e in (golden['parsed'] as List).cast<Map<String, Object?>>())
          [
            e['path'],
            double.parse((e['listened_s'] as Map)['real'] as String),
            double.parse((e['duration_s'] as Map)['real'] as String),
            e['ended_at'],
          ],
      ],
    );
  });

  test('a line that is JSON but not an object is dropped, not fatal', () {
    expect(parseLedgerLines(['[1, 2]', '5', '"x"', 'null']), isEmpty);
  });

  test('drains write what record_listens writes', () async {
    final db = sqlite3.open('${dir.path}/library.db');
    addTearDown(db.close);
    for (final sql in (golden['setup_sql'] as List).cast<String>()) {
      db.execute(sql);
    }
    migrateLibrary(db);
    db.execute(golden['setup_update'] as String);
    // The library as the 4.5 app holds it: plays are the catalogue's, and
    // the Flet names are views over it.
    openLibraryJob(db, '');

    final drain = LedgerDrain(
      dir.path,
      (e) async => recordListens(db, e),
      settle: Duration.zero,
    );
    var i = 0;
    for (final step in (golden['steps'] as List).cast<Map<String, dynamic>>()) {
      final reason = 'drain ${i++}';
      if (step['draining'] case final List<Object?> lines) {
        File(
          drain.drainingPath,
        ).writeAsStringSync(lines.map((l) => '$l\n').join());
      }
      final lines = (step['lines'] as List).cast<String>();
      if (lines.isNotEmpty) {
        File(drain.livePath).writeAsStringSync(lines.map((l) => '$l\n').join());
      }
      expect(await drain.drain(), step['counted'], reason: reason);
      expect(
        dir
            .listSync()
            .map((f) => f.uri.pathSegments.last)
            .where((n) => n.startsWith(kLedgerName)),
        isEmpty,
        reason: reason,
      );
      // The catalogue holds the plays of files it knows; those of a path
      // with no file are kept aside, to come back with the file.
      final inLibrary = {
        for (final r in db.select('SELECT path FROM files')) r['path'],
      };
      final history = oncePerPlay(step['playback_history'] as List);
      bool known(List<Object?> row) => inLibrary.contains(row[0]);
      expect(
        dbRows(
          db.select(
            'SELECT track_path, played_at, event, listened_s, seed_path '
            'FROM playback_history ORDER BY id',
          ),
        ),
        goldenRows(history.where(known).toList()),
        reason: '$reason: playback_history',
      );
      expect(
        dbRows(
          db.select(
            'SELECT path, at, event, seconds, NULL FROM play_orphans '
            'ORDER BY at',
          ),
        ),
        goldenRows([
          for (final r in history)
            if (!known(r)) [r[0], r[1], r[2], r[3], null],
        ]),
        reason: '$reason: play_orphans',
      );
      expect(
        dbRows(
          db.select(
            'SELECT track_path, count, last_played, bpm, energy, brightness '
            'FROM play_counts ORDER BY track_path',
          ),
        ),
        goldenRows([
          for (final r in (step['play_counts'] as List).cast<List<Object?>>())
            // The 3.x count was bumped on every track change; here it is
            // the completed plays, as adoption recounts it.
            if (known(r))
              [
                r[0],
                history
                    .where((h) => h[0] == r[0] && h[2] == 'completed')
                    .length,
                ...r.skip(2),
              ],
        ]),
        reason: '$reason: play_counts',
      );
    }
  });

  test('play counts are rebuilt from listens, not track changes', () {
    final db = sqlite3.open(':memory:');
    addTearDown(db.close);
    migrateLibrary(db);
    // As the Flet app left it: a count bumped on every track change.
    db.execute(
      'INSERT INTO play_counts (track_path, count, last_played) VALUES '
      "('/a.flac', 44, 1), ('/b.flac', 3, 1), ('/c.flac', 0, 1)",
    );
    db.execute(
      'INSERT INTO playback_history (track_path, played_at, event) VALUES '
      "('/a.flac', 10, 'completed'), ('/a.flac', 20, 'skipped_early'), "
      "('/a.flac', 30, 'completed'), ('/c.flac', 40, 'completed'), "
      "('/b.flac', 50, 'played')",
    );
    int count(String p) =>
        db.select('SELECT count FROM play_counts WHERE track_path = ?', [
              p,
            ]).first['count']
            as int;
    expect(recountPlays(db), 3);
    expect([count('/a.flac'), count('/b.flac'), count('/c.flac')], [2, 0, 1]);
    // Already in step: nothing to write.
    expect(recountPlays(db), 0);
  });

  test('in the catalogue a count is its completed plays', () {
    final db = ledgerLibrary();
    expect(
      recordListens(db, [
        (
          path: '/a.flac',
          listenedS: 200,
          durationS: 240,
          endedAt: 10,
          source: null,
        ),
        (
          path: '/a.flac',
          listenedS: 4,
          durationS: 240,
          endedAt: 20,
          source: null,
        ),
        (
          path: '/a.flac',
          listenedS: 31,
          durationS: 240,
          endedAt: 30,
          source: null,
        ),
        // A file the library has none of: kept until it has.
        (
          path: '/gone.flac',
          listenedS: 60,
          durationS: 0,
          endedAt: 40,
          source: null,
        ),
      ]),
      3, // the listens that counted: a skip is kept but not counted
    );
    int count(String p) =>
        db.select('SELECT count FROM play_counts WHERE track_path = ?', [
              p,
            ]).first['count']
            as int;
    expect(count('/a.flac'), 2);
    expect(db.select('SELECT COUNT(*) AS n FROM plays').first['n'], 3);
    expect(
      db.select('SELECT path FROM play_orphans').single['path'],
      '/gone.flac',
    );
  });

  test('a line without an end time is stamped now', () {
    final db = ledgerLibrary();
    final entries = parseLedgerLines([
      '{"id": "file:///m/a.flac", "ms": 40000, "dur": 0, "end": 0}',
    ]);
    expect(entries.single.endedAt, isNull);
    expect(recordListens(db, entries, now: 1234), 1);
    expect(db.select('SELECT at, event FROM plays').single.values, [
      1234.0,
      'completed',
    ]);
  });

  test('a failed write keeps the file for the next drain', () async {
    final drain = LedgerDrain(
      dir.path,
      (_) async => throw StateError('disk full'),
      settle: Duration.zero,
    );
    File(
      drain.livePath,
    ).writeAsStringSync('{"id": "file:///m/a.flac", "ms": 40000, "end": 5}\n');
    await expectLater(drain.drain(), throwsStateError);
    expect(File(drain.drainingPath).existsSync(), isTrue);

    var got = 0;
    final retry = LedgerDrain(
      dir.path,
      (e) async => got = e.length,
      settle: Duration.zero,
    );
    expect(await retry.drain(), 1);
    expect(got, 1);
    expect(File(drain.drainingPath).existsSync(), isFalse);
  });

  test('schedule coalesces while a drain is pending', () async {
    var drains = 0;
    final drain = LedgerDrain(dir.path, (e) async {
      drains++;
      return e.length;
    }, settle: Duration.zero);
    File(
      drain.livePath,
    ).writeAsStringSync('{"id": "file:///m/a.flac", "ms": 40000, "end": 5}\n');
    drain.schedule(const Duration(milliseconds: 10));
    drain.schedule(const Duration(milliseconds: 10));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(drains, 1);
    expect(File(drain.livePath).existsSync(), isFalse);
  });
}
