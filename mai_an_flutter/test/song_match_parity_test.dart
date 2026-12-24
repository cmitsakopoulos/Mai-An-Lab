// One matcher for both apps (5.3): a library made by the phone gets the same
// answer as the core's own test gets from the same example
// (mai_an_core/test/fixtures/song_match.json).
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('the phone judges the shared example the same', () async {
    final fixture =
        jsonDecode(
              File(
                '../mai_an_core/test/fixtures/song_match.json',
              ).readAsStringSync(),
            )
            as Map<String, Object?>;
    final song = fixture['song'] as Map<String, Object?>;
    final dir = Directory.systemTemp.createTempSync('match_parity');
    addTearDown(() => dir.deleteSync(recursive: true));
    final repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
      fletSeed: [
        ('INSERT INTO artists (id, name) VALUES (1, ?)', [song['artist']]),
        (
          'INSERT INTO albums (id, artist_id, title) VALUES (1, 1, ?)',
          [song['album']],
        ),
        (
          'INSERT INTO tracks (id, album_id, title, path, duration, format, '
              "added_date) VALUES (1, 1, ?, '/m/a.flac', ?, 'flac', 100)",
          [song['title'], song['duration']],
        ),
      ],
    );
    await repo.close();
    final db = sqlite3.open('${dir.path}/library.db', mode: OpenMode.readOnly);
    final q = songsToMatch(db).single;
    db.close();
    final m = SongMatcher.standard(
      userAgent: 'test',
      fetch: (u, _) async {
        final a = (fixture['answers'] as Map)['${u.host}${u.path}'];
        return (status: a == null ? 404 : 200, body: jsonEncode(a));
      },
    );
    final f = await m.match(q);
    expect(f.verdict.name, fixture['verdict']);
    expect({
      for (final x in f.fields) x.field: [x.action.name, x.value],
    }, fixture['fields']);
  });
}
