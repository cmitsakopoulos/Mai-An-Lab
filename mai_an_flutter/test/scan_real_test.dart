// Compare the tag reader and library scanner with Flet on isolated recordings.
// Manual: MAIAN_REAL_FIXTURES=1 with what tool/prepare_flet_reference.py made
// (see README).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/scan/library_scanner.dart';
import 'package:sqlite3/sqlite3.dart';

import 'support/flet_reference.dart';
import 'tinytag_test.dart' show expectSameTags, tagResult;

// The two schemas assign ids independently. Join by those ids inside each
// database, then compare every displayed field and the FTS documents.
Database _pythonScan(Map<String, dynamic> dump) {
  final db = sqlite3.openInMemory();
  final tables = dump['tables'] as Map<String, dynamic>;
  for (final name in ['artists', 'albums', 'tracks', 'fts_search']) {
    final table = tables[name] as Map<String, dynamic>;
    final columns = (table['columns'] as List).cast<String>().skip(1).toList();
    final names = columns
        .map((col) => '"${col.replaceAll('"', '""')}"')
        .join(',');
    db.execute('CREATE TABLE $name ($names)');
    final insert = db.prepare(
      'INSERT INTO $name VALUES (${List.filled(columns.length, '?').join(',')})',
    );
    try {
      for (final row in (table['rows'] as List).cast<List<dynamic>>()) {
        // The Flet exporter labels FTS rows with rowid but selects only
        // its three declared columns. Other rows include the leading id.
        final values = row.length == columns.length ? row : row.sublist(1);
        // Schema 2 trims display tags when it creates a catalogue entity.
        const display = {'title', 'album', 'artist', 'name', 'year', 'genre'};
        insert.execute([
          for (final (i, v) in values.indexed)
            if (v case {'real': final String x})
              double.parse(x)
            else if (v is String && display.contains(columns[i]))
              v.trim()
            else
              v,
        ]);
      }
    } finally {
      insert.close();
    }
  }
  return db;
}

void main() {
  final fixtures = fletFixtures();
  if (fixtures == null) {
    test('real scan goldens', () {}, skip: kNoFletFixtures);
    return;
  }
  final dir = fixtures.path('scan');
  final tagsFile = File(insideFolder(dir, 'tags.json'));
  final scanFile = File(insideFolder(dir, 'scan.json'));
  final tags = jsonDecode(tagsFile.readAsStringSync()) as Map<String, dynamic>;
  // The recordings the preparer copied. The scanner follows links to files.
  final music = fixtures.inside(tags['music'] as String);
  refuseLinks(music);

  test('tinytag reads every file as Python does', () {
    final files = tags['tags'] as Map<String, dynamic>;
    for (final MapEntry(:key, :value) in files.entries) {
      expectSameTags(
        tagResult(insideFolder(music, key)),
        value as Map<String, dynamic>,
        key,
      );
    }
  });

  test('scan writes the same tables', () async {
    final golden =
        jsonDecode(scanFile.readAsStringSync()) as Map<String, dynamic>;
    final tmp = Directory.systemTemp.createTempSync('scanreal');
    try {
      final repo = await LibraryRepository.open(
        '${tmp.path}/library.db',
        writable: true,
      );
      final count = await LibraryScanner(targetFolder: music, repo: repo).run();
      await repo.close();
      expect(count, golden['count']);
      final db = sqlite3.open(
        '${tmp.path}/library.db',
        mode: OpenMode.readOnly,
      );
      addTearDown(db.close);
      final python = _pythonScan(golden['db'] as Map<String, dynamic>);
      addTearDown(python.close);
      const queries = {
        'tracks':
            'SELECT t.path, t.title, t.track_num, t.format, t.duration, '
            'CAST(ROUND(t.bitrate) AS INTEGER), t.bpm, t.energy, t.brightness, '
            't.artist_tag, al.title, ar.name, t.added_date FROM tracks t '
            'JOIN albums al ON al.id = t.album_id JOIN artists ar ON ar.id = al.artist_id '
            'ORDER BY t.path',
        'albums':
            'SELECT ar.name, al.title, al.year, al.genre, al.genre_bucket, al.track_count '
            'FROM albums al JOIN artists ar ON ar.id = al.artist_id '
            'WHERE al.track_count > 0 ORDER BY ar.name COLLATE BINARY, al.title COLLATE BINARY',
        'artists':
            'SELECT name, album_count, track_count FROM artists '
            'WHERE album_count > 0 ORDER BY name COLLATE BINARY',
        'fts_search':
            'SELECT title, album, artist FROM fts_search '
            'ORDER BY title COLLATE BINARY, album COLLATE BINARY, artist COLLATE BINARY',
      };
      for (final entry in queries.entries) {
        final rows = db.select(entry.value), ref = python.select(entry.value);
        expect(rows.length, ref.length, reason: entry.key);
        for (var i = 0; i < ref.length; i++) {
          final got = rows[i].values.toList(), want = ref[i].values.toList();
          if (entry.key == 'tracks') {
            // FileStat exposes milliseconds; Python sees nanoseconds.
            final mtime = got.removeLast() as num,
                original = want.removeLast() as num;
            expect(
              (mtime - original).abs(),
              lessThan(0.001),
              reason: 'track $i mtime',
            );
          }
          expect(got, want, reason: '${entry.key} row $i');
        }
      }
    } finally {
      tmp.deleteSync(recursive: true);
    }
  });
}
