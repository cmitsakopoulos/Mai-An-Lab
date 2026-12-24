import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  group('LRC', () {
    test('times, several per line, word times, offset, order', () {
      final l = parseLrc('''
[ar:Björk]
[offset:+500]
[00:12.30]First <00:12.50>line
[00:05.1][00:20.00]Chorus
[01:02.345]
plain words
''')!;
      expect([for (final x in l) x.ms], [4600, 11800, 19500, 61845]);
      expect(
        [for (final x in l) x.text],
        ['Chorus', 'First line', 'Chorus', ''],
      );
    });

    test('word times are kept beside the same text', () {
      List<(int, String)> words(String lrc) {
        final l = parseLrc(lrc)!.single;
        return [
          for (final (i, w) in l.words.indexed)
            (
              w.ms,
              l.text.substring(
                w.at,
                i + 1 < l.words.length ? l.words[i + 1].at : l.text.length,
              ),
            ),
        ];
      }

      expect(
        words(
          '[offset:100]\n[00:12.30] <00:12.30>First  <00:12.50> line '
          '<00:13.00>here<00:13.40>',
        ),
        [(12200, 'First '), (12400, 'line '), (12900, 'here'), (13300, '')],
      );
      // Words before the first time start with the line.
      expect(words('[00:12.30]First <00:12.50>line'), [
        (12300, 'First '),
        (12500, 'line'),
      ]);
      // Syllables, without a space between them.
      expect(words('[00:01.00]<00:01.00>Hal<00:01.20>le<00:01.40>lujah'), [
        (1000, 'Hal'),
        (1200, 'le'),
        (1400, 'lujah'),
      ]);
      // Nothing to gain from one time, times running backwards, or a chorus
      // whose word times fit only one of its places.
      expect(words('[00:12.30]<00:12.30>First line'), isEmpty);
      expect(words('[00:12.30]<00:12.90>First <00:12.50>line'), isEmpty);
      final chorus = parseLrc('[00:05.0][00:20.0]<00:05.0>Oh <00:06.0>no')!;
      expect(chorus.last.text, 'Oh no');
      expect(chorus.every((l) => l.words.isEmpty), isTrue);
    });

    test('text with no times is not LRC', () {
      expect(parseLrc('just\nwords'), isNull);
      expect(
        SongLyrics.fromText('just\nwords', source: 'manual').status,
        'plain',
      );
      expect(
        SongLyrics.fromText('[00:01.00]a', source: 'manual').status,
        'synced',
      );
      expect(SongLyrics.fromText('  ', source: 'manual').status, 'missing');
    });

    test('plain words of LRC, gaps folded', () {
      expect(
        lrcToPlain('[00:01.00]a\n[00:02.00]\n[00:03.00]\n[00:04.00]b'),
        'a\n\nb',
      );
      expect(lrcToPlain('[ar:x]\nhello'), 'hello');
    });

    test('the line playing', () {
      const lines = [
        LyricLine(1000, 'a'),
        LyricLine(2000, 'b'),
        LyricLine(3000, 'c'),
      ];
      expect(lyricIndexAt(lines, 0), -1);
      expect(lyricIndexAt(lines, 1000), 0);
      expect(lyricIndexAt(lines, 2999), 1);
      expect(lyricIndexAt(lines, 99999), 2);
    });
  });

  group('stored', () {
    late Dev a, b;
    setUp(() {
      a = Dev('a');
      b = Dev('b', seed: 2);
    });

    test('a row, else the tags; a miss defers to tags', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      expect(storedLyrics(a.db, x), isNull);
      a.db.execute("UPDATE songs SET lyrics = 'from tags' WHERE id = ?", [x]);
      expect(storedLyrics(a.db, x)!.source, 'tags');
      storeLyrics(
        a.db,
        x,
        const SongLyrics(status: 'missing', source: 'lrclib', fetched: 1),
      );
      expect(storedLyrics(a.db, x)!.text, 'from tags');
      storeLyrics(
        a.db,
        x,
        const SongLyrics(
          status: 'synced',
          text: '[00:01.00]hi',
          source: 'lrclib',
          fetched: 2,
        ),
      );
      expect(storedLyrics(a.db, x)!.lines.single.text, 'hi');
    });

    test('a song is found by uid, id or any file path', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      expect(songIdForRef(a.db, '/a/x.flac'), x);
      expect(songIdForRef(a.db, 'song:${a.uidOf(x)}'), x);
      expect(songIdForRef(a.db, 'song:$x'), x);
      expect(songIdForRef(a.db, '/nope'), isNull);
    });

    test('lyrics sync to the other device, newest wins', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      settle([a, b]);
      a.setNow(2000);
      storeLyrics(
        a.db,
        x,
        const SongLyrics(
          status: 'plain',
          text: 'one',
          source: 'lrclib',
          fetched: 2,
        ),
      );
      settle([a, b]);
      final ub = b.songId(a.uidOf(x))!;
      expect(storedLyrics(b.db, ub)!.text, 'one');
      b.setNow(3000);
      storeLyrics(
        b.db,
        ub,
        const SongLyrics(
          status: 'synced',
          text: '[00:01.00]two',
          source: 'manual',
          fetched: 3,
        ),
      );
      settle([a, b]);
      expect(storedLyrics(a.db, x)!.text, '[00:01.00]two');
      expect(dump(a), dump(b));
    });

    test('lyrics that arrive before their song wait for it', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      storeLyrics(
        a.db,
        x,
        const SongLyrics(
          status: 'plain',
          text: 'w',
          source: 'lrclib',
          fetched: 1,
        ),
      );
      final rows = a.engine.pull({}, limit: 1000);
      b.engine.apply(rows.where((r) => r.entity == 'lyrics').toList());
      expect(b.db.select('SELECT * FROM song_lyrics'), isEmpty);
      b.engine.apply(rows.where((r) => r.entity != 'lyrics').toList());
      expect(b.db.select('SELECT * FROM song_lyrics').length, 1);
    });

    test('a merged song keeps the newest lyrics, the same everywhere', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      final y = a.addSong('/a/y.flac', {'title': 'Y', 'artist': 'Ann'});
      a.setNow(2000);
      storeLyrics(
        a.db,
        x,
        const SongLyrics(
          status: 'plain',
          text: 'old',
          source: 'lrclib',
          fetched: 1,
        ),
      );
      a.setNow(3000);
      storeLyrics(
        a.db,
        y,
        const SongLyrics(
          status: 'plain',
          text: 'new',
          source: 'lrclib',
          fetched: 2,
        ),
      );
      a.setNow(4000);
      a.cat.mergeSongs(x, y, author: 'phone');
      settle([a, b]);
      expect(
        (dump(b)['lyrics'] as Map).values.single,
        containsPair('text', 'new'),
      );
      expect(dump(a), dump(b));
    });

    test('songs wanting lyrics, and coverage', () {
      final x = a.addSong('/a/x.flac', {'title': 'X', 'artist': 'Ann'});
      final y = a.addSong('/a/y.flac', {'title': 'Y', 'artist': 'Ann'});
      a.addSong('/a/z.flac', {'title': 'Z'}); // no artist: can't be looked up
      final now = DateTime.now().millisecondsSinceEpoch / 1000;
      storeLyrics(
        a.db,
        x,
        SongLyrics(
          status: 'synced',
          text: '[00:01.00]a',
          source: 'lrclib',
          fetched: now,
        ),
      );
      storeLyrics(
        a.db,
        y,
        SongLyrics(status: 'missing', source: kLyricsMissSource, fetched: now),
      );
      expect(songsWantingLyrics(a.db), isEmpty);
      storeLyrics(
        a.db,
        y,
        const SongLyrics(
          status: 'missing',
          source: kLyricsMissSource,
          fetched: 1,
        ),
      );
      expect(songsWantingLyrics(a.db), [y]);
      // A miss from before names were cleaned is asked again at once.
      final old = SongLyrics(status: 'missing', source: 'lrclib', fetched: now);
      expect(old.stale, isTrue);
      storeLyrics(a.db, y, old);
      expect(songsWantingLyrics(a.db), [y]);
      expect(lyricsCoverage(a.db), {
        'found': 1,
        'synced': 1,
        'none': 1,
        'songs': 3,
      });
    });
  });

  group('LRCLIB', () {
    late HttpServer server;
    late LrcLib lib;
    final asked = <Uri>[];
    Object? Function(Uri u) answer = (_) => null;
    var status = 200;

    setUp(() async {
      asked.clear();
      status = 200;
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((req) {
        asked.add(req.uri);
        final a = answer(req.uri);
        req.response.statusCode = a == null ? 404 : status;
        req.response.write(jsonEncode(a ?? {'message': 'not found'}));
        req.response.close();
      });
      lib = LrcLib(
        userAgent: 'test',
        base: 'http://127.0.0.1:${server.port}/api',
      );
    });
    tearDown(() async {
      lib.close();
      await server.close(force: true);
    });

    test('an exact match with timed lyrics', () async {
      answer = (u) => u.path.endsWith('/get')
          ? {
              'syncedLyrics': '[00:01.00]hi',
              'plainLyrics': 'hi',
              'duration': 200,
            }
          : null;
      final l = await lib.find(
        title: 'X',
        artist: 'Ann',
        album: 'A',
        seconds: 200.4,
      );
      expect(l.status, 'synced');
      expect(asked.single.queryParameters, {
        'track_name': 'X',
        'artist_name': 'Ann',
        'album_name': 'A',
        'duration': '200',
      });
    });

    test(
      'plain exact, a timed one of the same length found by search',
      () async {
        answer = (u) => u.path.endsWith('/get')
            ? {'plainLyrics': 'hi', 'duration': 200}
            : [
                {
                  'trackName': 'X (Remastered)',
                  'artistName': 'Ann',
                  'duration': 230,
                  'syncedLyrics': '[00:01.00]long',
                  'plainLyrics': 'long',
                },
                {
                  'trackName': 'X',
                  'artistName': 'Ann',
                  'duration': 201,
                  'syncedLyrics': '[00:01.00]same',
                  'plainLyrics': 'same',
                },
              ];
        final l = await lib.find(title: 'X', artist: 'Ann', seconds: 200);
        expect(l.text, '[00:01.00]same');
      },
    );

    test('a timed one of another length is taken as plain words', () async {
      answer = (u) => u.path.endsWith('/search')
          ? [
              {
                'trackName': 'X',
                'artistName': 'Ann',
                'duration': 209,
                'syncedLyrics': '[00:01.00]w',
                'plainLyrics': 'w',
              },
            ]
          : null;
      final l = await lib.find(title: 'X', artist: 'Ann', seconds: 200);
      expect(l.status, 'plain');
      expect(l.text, 'w');
    });

    test('names are cleaned when they find nothing as they are', () async {
      answer = (u) =>
          u.queryParameters['track_name'] == 'X' &&
              u.queryParameters['artist_name'] == 'Migos'
          ? {'syncedLyrics': '[00:01.00]hi', 'duration': 200}
          : u.path.endsWith('/search')
          ? <Object>[]
          : null;
      final l = await lib.find(
        title: 'X (feat. Bob) Explicit',
        artist: 'Migos/Lil Uzi Vert',
        seconds: 200,
      );
      expect(l.status, 'synced');
      expect(asked, hasLength(3));
    });

    test('instrumental, missing, busy', () async {
      answer = (u) => u.path.endsWith('/get') ? {'instrumental': true} : null;
      expect(
        (await lib.find(title: 'X', artist: 'Ann')).status,
        'instrumental',
      );
      answer = (u) => u.path.endsWith('/search') ? <Object>[] : null;
      expect((await lib.find(title: 'X', artist: 'Ann')).status, 'missing');
      answer = (u) => {'x': 1};
      status = 503;
      expect(
        lib.find(title: 'X', artist: 'Ann'),
        throwsA(isA<LyricsLookupError>()),
      );
    });
  });
}
