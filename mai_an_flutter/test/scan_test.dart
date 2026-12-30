// The library scan against Python's LibraryScanner (PORT_MAP §0 rule 3):
// the same folder trees, scanned into fresh databases, then changed and
// scanned again; every table must come out the same.
//
//   ~/miniconda3/bin/python tool/export_scan_goldens.py
//   flutter test test/scan_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/scan/library_scanner.dart';
import 'package:sqlite3/sqlite3.dart';

import 'scan_support.dart';

/// What the app's readers ask of a scanned library (the Flet names over the
/// catalogue): each file's tags with its album and artist, then the albums
/// and the artists with their counts. Python's tables hold one row per file;
/// the catalogue's songs, ids and stored counts differ by design, so ids and
/// rowids are not compared, and a bit rate (kbit/s) only to the whole number.
Map<String, Object?> readers(Database db) {
  List<Object?> row(Row r) => [
    for (final v in r.values)
      if (v is double) double.parse(v.toStringAsFixed(3)) else v,
  ];
  List<List<Object?>> q(String sql) => [for (final r in db.select(sql)) row(r)];
  return {
    'tracks': q(
      'SELECT t.path, t.title, t.track_num, t.format, t.added_date, '
      'CAST(ROUND(t.bitrate) AS INTEGER), al.title, ar.name, al.year, '
      'al.genre, t.artist_tag FROM tracks t '
      'JOIN albums al ON al.id = t.album_id '
      'JOIN artists ar ON ar.id = al.artist_id ORDER BY t.path',
    ),
    'albums': q(
      'SELECT ar.name, al.title, al.year, al.genre, al.track_count '
      'FROM albums al JOIN artists ar ON ar.id = al.artist_id '
      // (An album whose files have left stays, grey, with its songs.)
      'WHERE al.track_count > 0 ORDER BY ar.name, al.title',
    ),
    'artists': q(
      // (5.3: artists are those the songs are by. The golden has whose the
      // albums are, so only that they are counted right is compared.)
      'SELECT a.name, COUNT(DISTINCT t.album_id), COUNT(DISTINCT t.id) '
      'FROM artists a JOIN track_artists x ON x.artist_id = a.id '
      'JOIN tracks t ON t.id = x.track_id WHERE a.album_count > 0 '
      'GROUP BY a.id HAVING COUNT(DISTINCT t.album_id) <> a.album_count '
      'OR COUNT(DISTINCT t.id) <> a.track_count',
    ),
  };
}

/// [readers]' rows from the golden's tables.
Map<String, Object?> readersOfGolden(Map<String, dynamic> g) {
  final tables = g['tables'] as Map<String, dynamic>;
  Object? v(Object? x) => x is Map
      ? double.parse(double.parse(x['real'] as String).toStringAsFixed(3))
      : x;
  List<Map<String, Object?>> rows(String name) {
    final t = tables[name] as Map<String, dynamic>;
    final cols = (t['columns'] as List).cast<String>();
    return [
      for (final r in (t['rows'] as List).cast<List<dynamic>>())
        {for (final (i, c) in cols.indexed) c: v(r[i])},
    ];
  }

  final artists = {for (final a in rows('artists')) a['id']: a};
  final albums = {for (final a in rows('albums')) a['id']: a};
  int cmp(List<Object?> a, List<Object?> b) =>
      '${a[0]}|${a[1]}'.compareTo('${b[0]}|${b[1]}');
  Map<String, Object?> sorted(
    String k,
    List<List<Object?>> l, [
    int Function(List<Object?>, List<Object?>)? c,
  ]) => {k: l..sort(c ?? cmp)};
  return {
    ...sorted('tracks', [
      for (final t in rows('tracks'))
        [
          t['path'],
          t['title'],
          t['track_num'],
          t['format'],
          t['added_date'],
          (t['bitrate'] as num?)?.round(),
          albums[t['album_id']]!['title'],
          artists[albums[t['album_id']]!['artist_id']]!['name'],
          albums[t['album_id']]!['year'],
          albums[t['album_id']]!['genre'],
          t['artist_tag'],
        ],
    ], (a, b) => (a[0] as String).compareTo(b[0] as String)),
    ...sorted('albums', [
      for (final a in albums.values)
        [
          artists[a['artist_id']]!['name'],
          a['title'],
          a['year'],
          a['genre'],
          a['track_count'],
        ],
    ]),
    'artists': const <Object?>[],
  };
}

void main() {
  final golden =
      jsonDecode(File('test/goldens/scan_synthetic.json').readAsStringSync())
          as Map<String, dynamic>;
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('scan'));
  tearDown(() => dir.deleteSync(recursive: true));

  for (final c in (golden['scan'] as List).cast<Map<String, dynamic>>()) {
    test('${c['name']}: same counts and tables as LibraryScanner', () async {
      final root = '${dir.path}/root';
      final db = '${dir.path}/library.db';
      final extra = extraSources(c['extra'] as Map<String, dynamic>);
      final steps = [
        c["layout"] as List<Object?>,
        ...(c["steps"] as List).cast<List<Object?>>(),
      ];
      final results = (c['results'] as List).cast<Map<String, dynamic>>();
      for (var i = 0; i < steps.length; i++) {
        applyLayout(root, steps[i], extra);
        final repo = await LibraryRepository.open(
          db,
          writable: true,
          // The aliases are in the library before the first scan, as the
          // 3.x app kept them.
          fletSeed: i == 0
              ? [
                  for (final a in (c["aliases"] as List).cast<List<Object?>>())
                    (
                      'INSERT OR IGNORE INTO artist_aliases '
                          '(alias, canonical, created_at) VALUES (?, ?, 0)',
                      [a[0], a[1]],
                    ),
                ]
              : null,
        );
        final count = await LibraryScanner(
          targetFolder: '$root/${c['target']}',
          repo: repo,
        ).run();
        await repo.close();
        expect(count, results[i]['count'], reason: 'step $i count');
        final conn = sqlite3.open(db, mode: OpenMode.readOnly);
        try {
          final want = readersOfGolden(
            results[i]['db'] as Map<String, dynamic>,
          );
          final got = relocate(readers(conn), root) as Map<String, Object?>;
          for (final k in want.keys) {
            expect(got[k], want[k], reason: 'step $i: $k');
          }
        } finally {
          conn.close();
        }
      }
    });
  }

  test('a folder that does not exist scans nothing', () async {
    final repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
    );
    expect(
      await LibraryScanner(targetFolder: '${dir.path}/nope', repo: repo).run(),
      0,
    );
    await repo.close();
  });

  test('FLAC in an M4A once taken for AAC is read again, once', () async {
    final music = Directory('${dir.path}/m4a')..createSync();
    for (final n in ['tagged.m4a', 'fragmented_flac.m4a']) {
      File('../mai_an_core/test/fixtures/$n').copySync('${music.path}/$n');
    }
    final path = '${dir.path}/again.db';
    Future<int?> scan() async {
      final repo = await LibraryRepository.open(path, writable: true);
      final n = await LibraryScanner(
        targetFolder: music.path,
        repo: repo,
      ).run();
      await repo.close();
      return n;
    }

    List<Object?> flac([String? change]) {
      final db = sqlite3.open(path);
      try {
        if (change != null) db.execute(change);
        return db
            .select(
              'SELECT codec, bit_depth, sample_rate FROM files '
              "WHERE path LIKE '%fragmented_flac.m4a'",
            )
            .single
            .values
            .toList();
      } finally {
        db.close();
      }
    }

    expect(await scan(), 2);
    expect(flac(), ['FLAC', 24, 44100]);
    expect(await scan(), 0);
    // As an older version listed it.
    flac(
      "UPDATE files SET codec = 'M4A', bitrate = NULL, bit_depth = NULL, "
      "duration = 0, "
      "sample_rate = NULL WHERE path LIKE '%fragmented_flac.m4a'",
    );
    expect(await scan(), 1);
    expect(flac(), ['FLAC', 24, 44100]);
    expect(await scan(), 0);
  });

  test('format: splitext rules', () {
    expect(formatOf('/a/b.flac'), 'FLAC');
    expect(formatOf('/a/.hidden.mp3'), 'MP3');
    expect(formatOf('/a/.mp3'), '');
    expect(formatOf('/a/..mp3'), '');
    expect(formatOf('/a.b/c'), '');
  });
}
