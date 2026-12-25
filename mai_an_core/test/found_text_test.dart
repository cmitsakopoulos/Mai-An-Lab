// What was found online stays in the library (5.3): no file is rewritten for
// it, on any device, and a rewrite for another reason leaves it out. A
// person's own words still reach the files.
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:mai_an_core/src/sync_schema.dart';
import 'package:mai_an_core/src/tinytag.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  late Dev a, b;
  setUp(() {
    a = Dev('a', seed: 1);
    b = Dev('b', seed: 2);
  });
  tearDown(() {
    a.close();
    b.close();
  });

  const tags = {'title': 'X Song', 'artist': 'Ann', 'album': 'Days'};
  void fill(Dev d, Map<String, Object> fills) {
    final q = songsToMatch(d.db, all: true).first;
    applyFill(
      d.cat,
      FillPlan(
        id: q.id,
        key: lookupKey(q),
        verdict: Verdict.sure,
        fills: fills,
      ),
    );
  }

  /// The song on both devices, each with a file of it.
  int both() {
    a.addSong('/m/x.flac', tags);
    b.addSong('/m/x.flac', tags);
    settle([a, b]);
    // Same song, told apart until reviewed: make it one where it isn't.
    final ids = [for (final r in a.db.select('SELECT id FROM songs')) r['id']];
    if (ids.length > 1) {
      a.cat.mergeSongs(ids[0] as int, ids[1] as int, author: 'mac');
    }
    settle([a, b]);
    for (final d in [a, b]) {
      expect(d.db.select('SELECT 1 FROM songs'), hasLength(1));
      d.db.execute(
        'UPDATE files SET written_rev = (SELECT meta_rev FROM songs)',
      );
    }
    return a.db.select('SELECT id FROM songs').first['id'] as int;
  }

  Map<String, Object?> song(Dev d) =>
      d.cat.song(d.db.select('SELECT id FROM songs').first['id'] as int)!;
  (int, int) stale() => (a.cat.staleCount(), b.cat.staleCount());

  test('filled in and undone, no file on any device is behind', () {
    both();
    fill(a, {'isrc': 'USABC1200001', 'year': '2001', 'track_no': 3});
    settle([a, b]);
    expect(song(b)['isrc'], 'USABC1200001');
    expect(song(b)['found_year'], song(a)['found_year']);
    expect(stale(), (0, 0));
    undoFills(a.cat);
    settle([a, b]);
    expect(song(b)['year'], isNull);
    expect(stale(), (0, 0));
    expect(dump(a), dump(b));
  });

  test('whatever order it arrives in', () {
    both();
    fill(a, {'isrc': 'USABC1200001', 'year': '2001', 'genre': 'Pop'});
    for (var i = 0; i < 50; i++) {
      if (pull(b, a, page: 1) == 0) break;
      expect(b.cat.staleCount(), 0);
    }
    expect(song(b)['genre'], 'Pop');
  });

  test('a device that first hears of the song leaves it out too', () {
    a.addSong('/m/x.flac', tags);
    fill(a, {'year': '2001'});
    settle([a, b]);
    expect(song(b)['year'], '2001');
    expect(Catalogue.leavesTag(song(b), 'year'), isTrue);
  });

  test('a person’s own words go into the files, on every device', () {
    final id = both();
    fill(a, {'year': '2001', 'isrc': 'USABC1200001'});
    settle([a, b]);
    a.cat.editSong(id, {'year': '1999'}, author: 'mac');
    settle([a, b]);
    expect(stale(), (1, 1));
    for (final d in [a, b]) {
      expect(Catalogue.leavesTag(song(d), 'year'), isFalse);
      expect(Catalogue.tagOf(song(d), 'year'), '1999');
      expect(Catalogue.leavesTag(song(d), 'isrc'), isTrue);
    }
    // Their undo brings the found year back, but not into a file.
    a.cat.revert(id, a.cat.song(id)!['meta_rev'] as int);
    settle([a, b]);
    for (final d in [a, b]) {
      expect(song(d)['year'], '2001');
      expect(Catalogue.leavesTag(song(d), 'year'), isFalse);
      expect(Catalogue.tagOf(song(d), 'year'), isNull);
    }
  });

  test('two that fill in different facts lose neither', () {
    both();
    fill(a, {'isrc': 'USABC1200001'});
    b.setNow(2000);
    fill(b, {'year': '2001'});
    settle([a, b]);
    for (final d in [a, b]) {
      expect(Catalogue.leavesTag(song(d), 'isrc'), isTrue);
      expect(Catalogue.leavesTag(song(d), 'year'), isTrue);
    }
    expect(stale(), (0, 0));
    expect(dump(a), dump(b));
  });

  test('merged songs are still filled in, but not where one was emptied', () {
    final keep = a.addSong('/m/x.flac', {...tags, 'year': '1999'});
    final other = a.addSong('/m/y.flac', {...tags, 'title': 'Y'}, seconds: 90);
    a.cat.editSong(keep, {'year': null}, author: 'mac');
    a.cat.mergeSongs(keep, other, author: 'mac');
    settle([a, b]);
    expect(songsToMatch(b.db).single.locked, {'year'});
    expect(dump(a), dump(b));
  });

  test('two songs that are one: what was found of either stays out', () {
    final keep = a.addSong('/m/x.flac', tags);
    final other = a.addSong('/m/y.flac', {...tags, 'title': 'Y'}, seconds: 90);
    a.cat.fillSong(other, {'year': '2001'}, author: kFillAuthor);
    a.cat.mergeSongs(keep, other, author: 'mac');
    expect(song(a)['year'], '2001');
    expect(Catalogue.leavesTag(song(a), 'year'), isTrue);
  });

  test('a file rewritten for an edit has the edit, not what was found', () {
    final tmp = Directory.systemTemp.createTempSync('found');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final path = '${tmp.path}/x.flac';
    File('test/fixtures/covered.flac').copySync(path);
    projectFile(path, {'title': 'X Song', 'artist': 'Ann', 'album': 'Days'});
    final id = a.addSong(path, tags);
    a.cat.fillSong(id, {'year': '2001', 'genre': 'Pop'}, author: kFillAuthor);
    a.cat.editSong(id, {'title': 'Y Song'}, author: 'mac');
    projectFile(path, a.cat.song(id)!);
    var t = TinyTag.get(path);
    expect((t.title, t.year ?? '', t.genre ?? ''), ('Y Song', '', ''));
    a.cat.editSong(id, {'year': '1999'}, author: 'mac');
    projectFile(path, a.cat.song(id)!);
    expect(TinyTag.get(path).year, '1999');
    a.cat.editSong(id, {'year': null}, author: 'undo');
    projectFile(path, a.cat.song(id)!);
    t = TinyTag.get(path);
    expect((t.year ?? '', t.genre ?? ''), ('', ''));
  });

  test('a library of the build before opens, and can be filled in', () {
    a.addSong('/m/x.flac', tags);
    // As that build left it: none of this version's columns.
    dropSyncTriggers(a.db);
    for (final (t, c) in [
      for (final f in Catalogue.foundFields) ('songs', 'found_$f'),
      ('artwork', 'origin'),
      ('artwork', 'url'),
      ('artists', 'picture'),
      ('artists', 'found'),
    ]) {
      a.db.execute('ALTER TABLE $t DROP COLUMN $c');
    }
    a.db.execute("DELETE FROM sync_state WHERE k = 'artwork_read'");

    final d = Dev.wrap(a.db, Catalogue(a.db), 'dev-a');
    d.db.execute('UPDATE songs SET owner = NULL');
    d.db.execute('UPDATE files SET written_rev = (SELECT meta_rev FROM songs)');
    fill(d, {'year': '1997'});
    expect((song(d)['year'], song(d)['found_year']), ('1997', '"1997"'));
    expect(d.cat.staleCount(), 0);
  });
}
