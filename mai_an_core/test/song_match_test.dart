// The automatic matcher (5.3, a trial): names as services know them, what
// counts as the same song, what is proven and what is only offered, and
// sources that can't be reached.
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

const _q = SongQuery(
  id: 1,
  title: 'X Song',
  artist: 'Ann',
  album: 'Days',
  seconds: 200,
);

Candidate _c({
  Witness witness = Witness.label,
  String title = 'X Song',
  String artist = 'Ann',
  String album = 'Days',
  double? seconds = 200,
  Set<String> isrcs = const {},
  String? albumDate,
  String? firstDate,
  int? trackNo,
  String note = '',
}) => Candidate(
  source: witness == Witness.label ? 'deezer' : 'musicbrainz',
  witness: witness,
  id: 'c',
  title: title,
  artist: artist,
  album: album,
  seconds: seconds,
  isrcs: isrcs,
  albumDate: albumDate,
  firstDate: firstDate,
  trackNo: trackNo,
  note: note,
);

SongFinding _judge(
  SongQuery q,
  List<Candidate> cs, [
  Map<String, String> away = const {},
]) => judge(q, {for (final c in cs) c.source: grade(q, c)}, unavailable: away);

FieldFinding? _field(SongFinding f, String name) =>
    f.fields.where((x) => x.field == name).firstOrNull;

void main() {
  group('names', () {
    test('what describes the release goes, what makes a take stays', () {
      const want = {
        'Better Things Explicit': 'Better Things',
        '(Dirty) 142': '142',
        'Song (feat. Bob) [2011 Remaster]': 'Song',
        'Song - Remastered 2009': 'Song',
        'Song ft. Bob': 'Song',
        'Song (Original Album Version)': 'Song',
        'Song (Bonus)': 'Song',
        'Song (Extended Version)': 'Song (Extended Version)',
        'Stay (with Someone)': 'Stay',
        'Song (Live)': 'Song (Live)',
        'Song (Live, 2011 Remaster)': 'Song (Live, 2011 Remaster)',
        'Song (Bob Remix)': 'Song (Bob Remix)',
        'Alone (With You)': 'Alone (With You)',
        'Explicit': 'Explicit',
        '(Explicit)': '(Explicit)',
        'Clean': 'Clean',
        'Αγάπη (Remastered)': 'Αγάπη',
        // An English translation behind a Greek title, not a version of it.
        'Θάλασσες (Seas)': 'Θάλασσες',
        'Θάλασσες (Live)': 'Θάλασσες (Live)',
        'Θάλασσες (Extended Version)': 'Θάλασσες (Extended Version)',
        'Θάλασσες (Μέρος Α)': 'Θάλασσες (Μέρος Α)',
        'Thalasses (Seas)': 'Thalasses (Seas)',
        'Παρέα μ_ έναν ήλιο': "Παρέα μ' έναν ήλιο",
      };
      want.forEach((k, v) => expect(cleanTitle(k), v, reason: k));
    });

    test('Greek names are the ones shops write in Latin letters', () {
      for (final (greek, latin) in const [
        ('Σβήσε το φεγγάρι', 'Svise To Fegari'),
        ('Σβήσε το φεγγάρι', 'Svise to Feggari'),
        ('Πάντα επιστρέφεις', 'Pada Epistrefis'),
        ('Πάντα επιστρέφεις', 'Panta Epistrefeis'),
        ('Πως μου μιλάς', 'Pos Mou Milas'),
        ('Σ_ αναζητώ στη Σαλονίκη', "S' Anazito Sti Saloniki"),
        ('Αύριο', 'Avrio'),
      ]) {
        expect(titleAgreement(greek, latin), 2, reason: latin);
        expect(titleAgreement(latin, greek), 2, reason: latin);
      }
      expect(titleAgreement('Θάλασσες', 'Thalassa'), 0);
      expect(titleAgreement('Εδώ (Live)', 'Edo'), 0);
      const m = 'Δημήτρης Μητροπάνος';
      expect(artistAgrees(m, 'Dimitris Mitropanos'), isTrue);
      expect(artistAgrees('$m & Πέγκυ Ζήνα', 'Dimitris Mitropanos'), isTrue);
      expect(artistAgrees(m, 'Dimitris Basis'), isFalse);
      expect(
        albumAgrees('Η εθνική μας μοναξιά', 'I Ethniki Mas Monaxia'),
        isTrue,
      );
    });

    test('takes come from the brackets, not the name', () {
      expect(takesOf('Live Forever'), isEmpty);
      expect(takesOf('Song (Live at Home)'), {'live'});
      expect(takesOf('Song - Acoustic'), {'acoustic'});
      expect(takesOf('Song', album: 'MTV Unplugged'), {'live'});
      expect(takesOf('Song', album: 'Live Through This'), isEmpty);
      expect(takesOf('Song', note: 'live, 1997: Somewhere'), {'live'});
    });

    test('artists', () {
      expect(creditedArtists('Migos/Lil Uzi Vert'), ['Migos', 'Lil Uzi Vert']);
      expect(creditedArtists('Nas/Damian Marley'), ['Nas', 'Damian Marley']);
      expect(creditedArtists('AC/DC'), ['AC/DC']);
      expect(leadArtist('FLY LO, Trannos, BLVD'), 'FLY LO');
      expect(artistAgrees('Karras Vasilis', 'Vasilis Karras'), isTrue);
      expect(artistAgrees('Tyler, The Creator', 'Tyler, The Creator'), isTrue);
      expect(artistAgrees('Migos/Lil Uzi Vert', 'Migos'), isTrue);
      expect(artistAgrees('Nirvana', 'Nirvana Tribute Band'), isFalse);
      expect(artistAgrees('Ann', ''), isFalse);
    });

    test('titles and albums', () {
      expect(titleAgreement('XO TOUR Llif3', 'XO Tour Llif3'), 2);
      expect(titleAgreement('Somebody to Love', 'Somebody to Lov'), 1);
      expect(titleAgreement('Interlude Part 1', 'Interlude Part 2'), 0);
      expect(titleAgreement('Home', 'Hope'), 0);
      expect(titleAgreement('Song [Extended]', 'Song (Extended Version)'), 2);
      expect(titleAgreement('Song', 'Song (Extended Version)'), 0);
      expect(titleAgreement('Rich N***a Song', 'Rich Nobba Song'), 2);
      expect(titleAgreement('Rich N***a Song', 'Rich Man Song'), 0);
      expect(titleAgreement('*** Song', 'Any Song'), 0);
      expect(albumAgrees('In Utero', 'In Utero (Deluxe Edition)'), isTrue);
      expect(albumAgrees('Unplugged', 'Unplugged (Live)'), isTrue);
      expect(albumAgrees('Days', 'Days (Part Two)'), isFalse);
      expect(albumAgrees('Oplo', 'Oplo 2'), isFalse);
      expect(albumAgrees('', ''), isFalse);
    });

    test('ISRCs in tags', () {
      expect(isrcOf('us-rc1-76-07839'), 'USRC17607839');
      expect(isrcOf('GBAAA9800322;GBAAA9800323'), 'GBAAA9800322');
      expect(isrcOf('none'), isNull);
    });
  });

  group('grading', () {
    test('another take, artist or length is another song', () {
      expect(grade(_q, _c(title: 'X Song (Live)')).fit, Fit.none);
      expect(grade(_q, _c(note: 'live, 1997')).fit, Fit.none);
      expect(grade(_q, _c(artist: 'Bob')).fit, Fit.none);
      expect(grade(_q, _c(seconds: 240)).fit, Fit.none);
    });
    test('exact needs the album or the ISRC', () {
      expect(grade(_q, _c()).fit, Fit.exact);
      expect(grade(_q, _c(album: 'Best of')).fit, Fit.good);
      // Elsewhere the length has to say it.
      expect(grade(_q, _c(album: 'Best of', seconds: 206)).fit, Fit.maybe);
      expect(grade(_q, _c(album: 'Best of', seconds: null)).fit, Fit.maybe);
      // A slip in the title is never more than good.
      expect(grade(_q, _c(title: 'X Sonf')).fit, Fit.good);
      expect(grade(_q, _c(title: 'X Sonf', album: 'Best of')).fit, Fit.maybe);
    });

    test('on the same album a few seconds off is the song, not surely the '
        'recording', () {
      for (final s in <double?>[206, null]) {
        final g = grade(_q, _c(seconds: s));
        expect((g.fit, g.proven), (Fit.exact, false));
      }
      final f = _judge(_q, [
        _c(seconds: 205, trackNo: 3, isrcs: {'USABC1200001'}),
        _c(witness: Witness.community, seconds: 205, albumDate: '2012'),
      ]);
      expect(f.verdict, Verdict.sure);
      expect(_field(f, 'track_no')!.action, FieldAction.fill);
      expect(_field(f, 'year')!.action, FieldAction.fill);
      expect(_field(f, 'mb_recording')!.action, FieldAction.hold);
      expect(_field(f, 'isrc')!.action, FieldAction.hold);
    });

    test('the file’s ISRC settles it when the length isn’t known', () {
      const q = SongQuery(
        id: 1,
        title: 'X Song',
        artist: 'Ann',
        album: 'Days',
        isrc: 'USABC1200001',
      );
      final f = _judge(q, [
        _c(album: 'Best of', isrcs: {'USABC1200001'}),
        _c(witness: Witness.community, isrcs: {'USABC1200001'}),
      ]);
      expect(f.verdict, Verdict.sure);
      expect(_field(f, 'mb_recording')!.action, FieldAction.fill);
    });
  });

  group('judging', () {
    test('two shops are one witness', () {
      final f = verdictOf({
        'deezer': grade(_q, _c()),
        'itunes': grade(_q, _c()),
      }, allAnswered: true);
      expect(f, Verdict.oneWitness);
    });

    test('a shop alone fills nothing', () {
      final f = _judge(_q, [
        _c(isrcs: {'USABC1200001'}, trackNo: 3),
      ]);
      expect(f.verdict, Verdict.oneWitness);
      expect(f.fields.map((x) => x.action).toSet(), {FieldAction.hold});
    });

    test('the ISRC in the file is a second witness', () {
      const q = SongQuery(
        id: 1,
        title: 'X Song',
        artist: 'Ann',
        album: 'Days',
        seconds: 200,
        isrc: 'USABC1200001',
      );
      final f = _judge(q, [
        _c(isrcs: {'USABC1200001'}, trackNo: 3, albumDate: '2011-01-01'),
      ]);
      expect(f.verdict, Verdict.sure);
      expect(_field(f, 'track_no')!.action, FieldAction.fill);
      // Still a shop's date: it may be the reissue's.
      expect(_field(f, 'year')!.action, FieldAction.hold);
    });

    test('a source that is away settles nothing, and hides nothing', () {
      final f = _judge(_q, [_c(trackNo: 3)], {'musicbrainz': 'busy'});
      expect(f.verdict, Verdict.later);
      expect(_judge(_q, [], {'deezer': 'busy'}).verdict, Verdict.later);
      expect(_judge(_q, []).verdict, Verdict.unknown);
    });

    test('a different year is a question, and only when two say it', () {
      SongQuery q(String year) => SongQuery(
        id: 1,
        title: 'X Song',
        artist: 'Ann',
        album: 'Days',
        seconds: 200,
        year: year,
      );
      final people = _c(witness: Witness.community, albumDate: '1991-09-24');
      final reissue = _c(albumDate: '2011-01-01');
      final first = _c(albumDate: '1991-09-24');
      expect(_field(_judge(q('1991'), [people, reissue]), 'year'), isNull);
      expect(_field(_judge(q('2011'), [people, reissue]), 'year'), isNull);
      final ask = _field(_judge(q('2011'), [people, first]), 'year')!;
      expect(ask.action, FieldAction.ask);
      expect(ask.value, '1991');
    });

    test('a recording from another release is offered, not used', () {
      final f = _judge(_q, [
        _c(trackNo: 3),
        _c(
          witness: Witness.community,
          album: 'A Soundtrack',
          firstDate: '2023-01-01',
        ),
      ]);
      expect(f.verdict, Verdict.sure);
      expect(_field(f, 'track_no')!.action, FieldAction.fill);
      expect(_field(f, 'mb_recording')!.action, FieldAction.hold);
      expect(_field(f, 'year')!.action, FieldAction.hold);
    });

    test('a shop and people agree on the song, whatever the album', () {
      final cs = [
        _c(album: 'A Single', albumDate: '2020-01-01', trackNo: 1),
        _c(
          witness: Witness.community,
          album: 'A Soundtrack',
          firstDate: '2023-01-01',
          trackNo: 9,
        ),
      ];
      final f = _judge(_q, cs);
      expect(f.verdict, Verdict.sure);
      // Nothing of the wrong album is filled in.
      expect(f.fields.where((x) => x.action == FieldAction.fill), isEmpty);
      expect(f.covers, isEmpty);
      // Two shops are one witness; a length that is off is no proof.
      expect(_judge(_q, [cs.first]).verdict, Verdict.unsure);
      expect(
        _judge(_q, [
          cs.first,
          _c(witness: Witness.community, album: 'B', seconds: 206),
        ]).verdict,
        Verdict.unsure,
      );
    });

    test('a field emptied on purpose stays empty', () {
      const q = SongQuery(
        id: 1,
        title: 'X Song',
        artist: 'Ann',
        album: 'Days',
        seconds: 200,
        locked: {'track_no'},
      );
      final f = _judge(q, [_c(trackNo: 3), _c(witness: Witness.community)]);
      expect(f.verdict, Verdict.sure);
      expect(_field(f, 'track_no'), isNull);
    });
  });

  group('engine', () {
    final fixture =
        jsonDecode(File('test/fixtures/song_match.json').readAsStringSync())
            as Map<String, Object?>;

    test('the shared example, from the catalogue, writing nothing', () async {
      final db = sqlite3.openInMemory();
      addTearDown(db.close);
      final cat = Catalogue(db);
      final loc = cat.ensureLocation(uid: 'l', kind: 'folder', name: 'Music');
      final song = {...fixture['song'] as Map<String, Object?>};
      final seconds = song.remove('duration') as double;
      cat.addFile(
        loc,
        'a.flac',
        tags: song,
        facts: FileFacts(codec: 'flac', duration: seconds),
      );
      final q = songsToMatch(db).single;
      final before = db.select('SELECT total_changes() AS n').first['n'];
      final m = SongMatcher.standard(
        userAgent: 'test',
        fetch: (u, _) async {
          final a = (fixture['answers'] as Map)['${u.host}${u.path}'];
          return (status: a == null ? 404 : 200, body: jsonEncode(a));
        },
      );
      final f = await m.matchAll([q]).single;
      expect(f.verdict.name, fixture['verdict']);
      expect({
        for (final x in f.fields) x.field: [x.action.name, x.value],
      }, fixture['fields']);
      expect(f.covers, ['https://img/cover/cd/1.jpg']);
      expect(db.select('SELECT total_changes() AS n').first['n'], before);
    });

    test("the shop's grey figure is no picture", () async {
      const none = 'd41d8cd98f00b204e9800998ecf8427e';
      Future<SongFinding> found(String cover, String artist) =>
          SongMatcher.standard(
            userAgent: 'test',
            fetch: (u, _) async {
              final a = (fixture['answers'] as Map)['${u.host}${u.path}'];
              return (
                status: a == null ? 404 : 200,
                body: jsonEncode(a)
                    .replaceAll('/cover/cd/', '/cover/$cover/')
                    .replaceAll('/artist/ab/', '/artist/$artist/'),
              );
            },
          ).matchAll([
            const SongQuery(
              id: 1,
              title: 'Better Things',
              artist: 'Ann',
              album: 'Days',
              seconds: 200,
              artists: [
                ArtistWant('a:ann', ['Ann'], picture: true),
              ],
            ),
          ]).single;

      final real = await found('cd', 'ab');
      expect(real.covers, isNotEmpty);
      expect(real.artists['a:ann']!.picture, isNotNull);
      for (final hash in ['', none]) {
        final f = await found(hash, hash);
        expect(f.verdict, real.verdict);
        expect(f.covers, isEmpty, reason: hash);
        expect(f.artists['a:ann']!.picture, isNull, reason: hash);
      }
    });

    test('busy is retried, then told apart from "not found"', () async {
      var asked = 0;
      WebFetch say(int status, [String body = '{}']) => (u, _) async {
        asked++;
        return (status: status, body: body);
      };
      PacedJson web(WebFetch f) => PacedJson(
        name: 'S',
        gap: Duration.zero,
        backoff: Duration.zero,
        userAgent: 't',
        retries: 2,
        fetch: f,
      );
      final u = Uri.parse('https://x/');
      await expectLater(
        web(say(503)).get(u),
        throwsA(isA<SourceUnavailable>()),
      );
      expect(asked, 3);
      expect(await web(say(404)).get(u), isNull);

      // Turned away twice in a row, it is left alone.
      asked = 0;
      final tired = PacedJson(
        name: 'S',
        gap: Duration.zero,
        backoff: Duration.zero,
        userAgent: 't',
        retries: 0,
        patience: 2,
        fetch: say(503),
      );
      for (var i = 0; i < 5; i++) {
        await expectLater(tired.get(u), throwsA(isA<SourceUnavailable>()));
      }
      expect(asked, 2);

      // Closed while waiting: an answer like any other, not a crash.
      final web2 = web(say(503));
      final waiting = expectLater(
        web2.get(u),
        throwsA(isA<SourceUnavailable>()),
      );
      web2.close();
      await waiting;
      await expectLater(
        web(say(200, '<html>')).get(u),
        throwsA(isA<SourceUnavailable>()),
      );
    });

    test('MusicBrainz is asked by ISRC and every artist name', () {
      expect(
        MusicBrainzSource.queryFor(
          const SongQuery(
            id: 1,
            title: 'S "Q" (Explicit)',
            artist: 'Ann, Bob',
            isrc: 'USABC1200001',
          ),
        ),
        r'isrc:USABC1200001 OR (recording:"S \"Q\"" AND '
        r'(artist:"Ann, Bob" OR artist:"Ann" OR artist:"Bob"))',
      );
      expect(
        MusicBrainzSource.queryFor(
          const SongQuery(id: 1, title: 'Rich N***a Song', artist: 'Ann'),
        ),
        'recording:(rich AND song) AND (artist:"Ann")',
      );
    });
  });
}
