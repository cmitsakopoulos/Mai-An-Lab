// Filling in what the matcher proved (5.3): blanks only, as edits that can be
// undone, one device doing it for the household, and a pass that stops when
// nobody answers, and once to have its first results looked at.
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

const _tags = {'title': 'X Song', 'artist': 'Ann', 'album': 'Days'};

FillPlan _plan(
  Database db, {
  int? id,
  Map<String, Object> fills = const {},
  Verdict verdict = Verdict.sure,
}) {
  final q = songsToMatch(db, all: true, id: id).first;
  return FillPlan(id: q.id, key: lookupKey(q), verdict: verdict, fills: fills);
}

/// Answers every song alike, or not at all.
class _Source implements SongSource {
  _Source(this.witness);
  @override
  final Witness witness;
  var away = false;
  var asked = 0;
  @override
  String get name => witness.name;
  @override
  Future<List<Candidate>> find(SongQuery q) async {
    asked++;
    if (away) throw const SourceUnavailable('away');
    return [
      Candidate(
        source: name,
        witness: witness,
        id: 'id-${q.title}',
        title: q.title,
        artist: q.artist,
        album: q.album,
        seconds: q.seconds,
        isrcs: {'USABC120000${q.id}'},
      ),
    ];
  }

  @override
  Future<Candidate> complete(Candidate c, SongQuery q) async => c;
  @override
  void close() {}
}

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

  group('filling', () {
    test('only what is blank, as one edit by "auto"', () {
      final id = a.addSong('/m/x.flac', {..._tags, 'year': '1999'});
      final r = applyFill(
        a.cat,
        _plan(a.db, fills: {'isrc': 'USABC1200001', 'year': '2001'}),
      );
      expect(r, 1);
      final s = a.cat.song(id)!;
      expect((s['isrc'], s['year']), ('USABC1200001', '1999'));
      expect(a.cat.history(id).single['author'], 'auto');
      expect(recentFills(a.db).single['fields'], {'isrc': 'USABC1200001'});
    });

    test('a song that changed since it was asked about is left alone', () {
      final id = a.addSong('/m/x.flac', _tags);
      final p = _plan(a.db, fills: {'isrc': 'USABC1200001'});
      a.cat.editSong(id, {'title': 'Y Song'}, author: 'mac');
      expect(applyFill(a.cat, p), 0);
      expect(a.cat.song(id)!['isrc'], isNull);
      expect(
        songsToFill(a.db, art: false),
        hasLength(1),
        reason: 'looked up again',
      );
    });

    test('undone, it stays empty and is not filled again', () {
      final id = a.addSong('/m/x.flac', _tags);
      final p = _plan(a.db, fills: {'isrc': 'USABC1200001', 'year': '2001'});
      applyFill(a.cat, p);
      a.cat.editSong(id, {'year': '2002'}, author: 'mac');
      expect(undoFills(a.cat), 1);
      expect(a.cat.song(id)!['isrc'], isNull);
      expect(a.cat.song(id)!['year'], '2002', reason: 'a person set it');
      expect(applyFill(a.cat, p), 0);
      expect(recentFills(a.db), isEmpty);
      expect(fillCounts(a.db)['filled'], 0);
    });

    test('undone on one device, another never fills it', () {
      final id = a.addSong('/m/x.flac', _tags);
      applyFill(a.cat, _plan(a.db, fills: {'isrc': 'USABC1200001'}));
      undoFills(a.cat, uid: a.uidOf(id));
      // The other device first hears of the song now: it saw no revision.
      settle([a, b]);
      expect(b.db.select('SELECT 1 FROM song_revisions'), isEmpty);
      final p = _plan(b.db, fills: {'isrc': 'USABC1200001'});
      expect(applyFill(b.cat, p), 0);
    });

    test('a year that the rest of the album contradicts is not used', () {
      final one = a.addSong('/m/1.flac', {..._tags, 'title': 'One'});
      a.addSong('/m/2.flac', {..._tags, 'title': 'Two', 'year': '2011'});
      expect(
        applyFill(a.cat, _plan(a.db, id: one, fills: {'year': '1991'})),
        0,
      );
      expect(
        applyFill(a.cat, _plan(a.db, id: one, fills: {'year': '2011'})),
        1,
      );
    });

    test('no file is behind for it', () {
      a.addSong('/m/x.flac', _tags);
      applyFill(
        a.cat,
        _plan(a.db, fills: {'mb_recording': 'mb1', 'year': '2001'}),
      );
      expect(a.cat.staleCount(), 0);
    });
  });

  test('a song is looked up again only when it is time, or it changed', () {
    final id = a.addSong('/m/x.flac', _tags);
    final t = DateTime(2026, 12, 24);
    int due(Duration later) =>
        songsToFill(a.db, art: false, now: t.add(later)).length;
    applyFill(a.cat, _plan(a.db, verdict: Verdict.later), now: t);
    expect(due(const Duration(hours: 1)), 0);
    expect(due(const Duration(hours: 7)), 1);
    applyFill(a.cat, _plan(a.db, verdict: Verdict.oneWitness), now: t);
    expect(due(const Duration(days: 30)), 0);
    expect(due(const Duration(days: 61)), 1);
    a.cat.editSong(id, {'album': 'Nights'}, author: 'mac');
    expect(due(Duration.zero), 1);
  });

  test('a source that stays away is asked less and less often', () {
    final id = a.addSong('/m/x.flac', _tags);
    var t = DateTime(2026, 12, 24);
    bool due(Duration later, {bool fresh = false}) => songsToFill(
      a.db,
      art: false,
      now: t.add(later),
      fresh: fresh,
    ).isNotEmpty;
    void away() =>
        applyFill(a.cat, _plan(a.db, verdict: Verdict.later), now: t);
    expect(due(Duration.zero, fresh: true), isTrue, reason: 'never asked');
    for (final hours in [6, 24, 72, 168, 168]) {
      away();
      expect(due(Duration(hours: hours - 1)), isFalse, reason: '$hours');
      expect(due(Duration(hours: hours)), isTrue, reason: '$hours');
      expect(due(Duration(hours: hours), fresh: true), isFalse);
      t = t.add(Duration(hours: hours));
    }
    // An answer, or a changed song, starts it over.
    applyFill(a.cat, _plan(a.db, verdict: Verdict.oneWitness), now: t);
    away();
    expect(due(const Duration(hours: 6)), isTrue);
    away();
    a.cat.editSong(id, {'album': 'Nights'}, author: 'mac');
    expect(due(Duration.zero, fresh: true), isTrue);
    away();
    expect(due(const Duration(hours: 6)), isTrue);
  });

  test('one computer does it for the household', () {
    final now = DateTime(2026, 12, 24);
    void say(Dev d, bool on, DateTime seen) => sayWhoIAm(
      d.cat,
      uid: d.uid,
      name: d.name,
      kind: d == b ? 'mac' : 'phone',
      role: d == b ? DeviceRole.companion : DeviceRole.phone,
      can: {DeviceCan.send, if (on) DeviceCan.facts},
      now: seen,
    );
    String? other({DateTime? at}) =>
        fillsInstead(a.db, self: a.uid, willing: false, now: at ?? now)?.uid;
    settle([a, b]);
    expect(other(), isNull);
    say(b, true, now);
    settle([a, b]);
    expect(other(), b.uid);
    expect(other(at: now.add(const Duration(days: 8))), isNull);
    say(b, false, now);
    settle([a, b]);
    expect(other(), isNull);
    // Switched off at the computer: the phones don't take over.
    sayWhoIAm(
      b.cat,
      uid: b.uid,
      name: b.name,
      kind: 'mac',
      role: DeviceRole.companion,
      can: {DeviceCan.send, DeviceCan.factsOff},
      now: now,
    );
    settle([a, b]);
    expect(other(), b.uid);
    expect(fillsInstead(a.db, self: 'dev-c', willing: true, now: now), isNull);
    // Where to ask: at a computer that is about, else on the phone.
    bool asks({DateTime? at}) =>
        computerAsks(a.db, self: a.uid, now: at ?? now);
    expect(asks(), isTrue);
    expect(asks(at: now.add(const Duration(days: 40))), isFalse);
    expect(computerAsks(b.db, self: b.uid, now: now), isFalse);
    // Two computers: the first by uid does it, whatever the other says.
    say(b, true, now);
    settle([a, b]);
    expect(
      fillsInstead(a.db, self: a.uid, willing: true, now: now),
      isNull,
      reason: '"dev-a" comes before "dev-b"',
    );
    expect(
      fillsInstead(b.db, self: b.uid, willing: true, now: now),
      isNull,
      reason: 'a says it does not',
    );
  });

  group('the pass', () {
    (FactFiller, _Source, _Source) filler({
      bool Function()? allowed,
      bool Function()? review,
    }) {
      final label = _Source(Witness.label), people = _Source(Witness.community);
      final f = FactFiller(
        next: (n) async => songsToFill(a.db, art: false, limit: n),
        apply: (p) async => applyFill(a.cat, p),
        matcher: () => SongMatcher(first: [label, people]),
        allowed: () async => allowed?.call() ?? true,
        review: () async => review?.call() ?? false,
      );
      addTearDown(f.close);
      return (f, label, people);
    }

    void songs(int n) {
      for (var i = 0; i < n; i++) {
        a.addSong('/m/$i.flac', {..._tags, 'title': 'Song $i'});
      }
    }

    test('goes through every song once', () async {
      songs(50);
      final (f, label, _) = filler();
      await f.run();
      expect((f.state, f.done, f.filled), ('idle', 50, 50));
      expect(label.asked, 50);
      expect(songsToFill(a.db, art: false), isEmpty);
      await f.run();
      expect(label.asked, 50);
    });

    test('offline, it stops soon and forgets nothing', () async {
      songs(50);
      final (f, label, people) = filler();
      label.away = people.away = true;
      await f.run();
      expect(f.state, 'waiting');
      expect(label.asked, lessThan(12));
      expect(songsToFill(a.db, art: false), hasLength(50));
      label.away = people.away = false;
      await f.run();
      expect((f.state, f.filled), ('idle', 50));
    });

    test('one source away: a few wait, the rest are not asked', () async {
      songs(50);
      final (f, label, people) = filler();
      people.away = true;
      await f.run();
      expect(f.state, 'waiting');
      expect(label.asked, lessThan(12));
      expect(songsToFill(a.db, art: false), hasLength(50 - FactFiller.tooMany));
      expect(recentFills(a.db), isEmpty);
    });

    test('it stops after the first songs until someone has looked', () async {
      songs(50);
      var seen = false;
      final (f, _, _) = filler(
        review: () => !seen && songsLooked(a.db) >= firstLook,
      );
      await f.run();
      expect((f.state, f.done), ('review', firstLook));
      await f.run();
      expect((f.state, f.done), ('review', firstLook));
      seen = true;
      await f.run();
      expect((f.state, f.done), ('idle', 50));
    });

    test('switched off, it stops at the next song', () async {
      songs(50);
      var looks = 0;
      final (f, _, _) = filler(allowed: () => looks++ < 10);
      await f.run();
      expect(f.done, 4, reason: 'once before the first, twice a song');
      await f.run();
      expect(f.done, 4);
    });
  });
}
