import 'dart:math';
import 'dart:typed_data';

import 'package:mai_an_core/acoustic_geometry.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_graph.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;
  late Catalogue cat;
  late int phone, mac;
  final paths = <String>[];

  setUp(() {
    db = sqlite3.openInMemory();
    cat = Catalogue(db, random: Random(1));
    phone = cat.ensureLocation(uid: 'p1', kind: 'phone', name: 'Pixel');
    mac = cat.ensureLocation(
      uid: 'm1',
      kind: 'folder',
      name: 'Music',
      root: '/Music',
    );
    paths.clear();
    final rnd = Random(7);
    for (var i = 0; i < 12; i++) {
      final artist = i < 6 ? 'Alpha' : 'Beta';
      final tags = {
        'title': 'Song $i',
        'artist': artist,
        'album_artist': artist,
        'album': '$artist LP',
        'genre': i < 6 ? 'Jazz' : 'Rock',
      };
      final r = cat.addFile(
        phone,
        '/sdcard/Music/$i.flac',
        tags: tags,
        facts: FileFacts(codec: 'flac', duration: 100.0 + i),
      );
      cat.addFile(
        mac,
        '/Music/$i.flac',
        tags: tags,
        facts: FileFacts(codec: 'flac', duration: 100.0 + i),
      );
      paths.add('/Music/$i.flac');
      final t = Float32List(kGraphEmbedDims);
      for (var j = 0; j < t.length; j++) {
        t[j] = (i < 6 ? 0.0 : 3.0) + rnd.nextDouble();
      }
      db.execute(
        'INSERT INTO song_features (song_id, version, bpm, energy, timbre, '
        'analysed) VALUES (?, 5, ?, ?, ?, ?)',
        [r.songId, 90 + i, rnd.nextDouble(), t.buffer.asUint8List(), i * 1.0],
      );
    }
  });
  tearDown(() => db.close());

  test('the stamp moves when analysis lands', () {
    final a = songGraphStamp(db);
    db.execute('UPDATE song_features SET analysed = 99 WHERE song_id = 1');
    expect(songGraphStamp(db), isNot(a));
  });

  test('a rebuild gives every analysed song coordinates and artist edges', () {
    expect(rebuildSongGraph(db), 12);
    expect(db.select('SELECT COUNT(*) AS n FROM song_pca').first['n'], 12);
    final edges = db.select(
      "SELECT COUNT(*) AS n FROM song_neighbors WHERE edge_kind = 'artist'",
    );
    expect(edges.first['n'], 2 * 6 * 5);
    // Idempotent.
    expect(rebuildSongGraph(db), 12);
    expect(
      db.select('SELECT COUNT(*) AS n FROM song_neighbors').first['n'],
      60,
    );
  });

  test('the roadmap names files where the current one plays', () {
    rebuildSongGraph(db);
    final m = songRoadmap(
      db,
      current: {'path': paths[0], 'title': 'Song 0', 'artist': 'Alpha'},
      upcoming: [
        {'path': paths[1]},
        {'path': '/nowhere.mp3', 'title': 'Gone'},
      ],
      distance: 1,
    );
    expect(m['hasPca'], true);
    expect((m['current'] as Map)['hasCoords'], true);
    final up = m['upcoming'] as List;
    expect(up, hasLength(2));
    expect((up[0] as Map)['title'], 'Song 1');
    expect((up[0] as Map)['x'], isNotNull);
    expect((up[1] as Map)['x'], isNull);
    final nb = (m['neighbors'] as List).cast<Map>();
    expect(nb, hasLength(4)); // Alpha's six less the current and next.
    for (final n in nb) {
      expect(n['artist'], 'Alpha');
      expect(n['path'], startsWith('/Music/'));
    }
    final cl = (m['clusters'] as List).cast<Map>();
    expect(cl.map((c) => c['label']), contains('Rock'));
    final rep = cl.first['representative'] as Map;
    expect(rep['path'], startsWith('/Music/'));
  });

  test('a phone path picks phone files', () {
    rebuildSongGraph(db);
    final m = songRoadmap(db, current: {'path': '/sdcard/Music/0.flac'});
    for (final n in (m['neighbors'] as List).cast<Map>()) {
      expect(n['path'], startsWith('/sdcard/'));
    }
  });

  test('a song ref names phone files', () {
    rebuildSongGraph(db);
    final m = songRoadmap(db, current: {'path': 'song:1'});
    expect((m['current'] as Map)['hasCoords'], true);
    final nb = (m['neighbors'] as List).cast<Map>();
    expect(nb, isNotEmpty);
    for (final n in nb) {
      expect(n['path'], startsWith('/sdcard/'));
    }
  });

  test('no graph means no roadmap', () {
    expect(songRoadmap(db, current: {'path': paths[0]})['hasPca'], false);
  });
}
