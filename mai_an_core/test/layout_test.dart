import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.0 D.3: what a device keeps of the shared library.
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

  test('own wants nothing; all wants what is elsewhere; picked its marks', () {
    final one = a.addSong('/m/1.flac', {'title': 'One'});
    a.setNow(1100);
    final two = a.addSong('/m/2.flac', {'title': 'Two'});
    b.addSong('/b/3.flac', {'title': 'Three'});
    settle([a, b]);
    final u1 = a.uidOf(one), u2 = a.uidOf(two);

    expect(wantedHere(b.cat, device: b.uid, mode: KeepMode.own), isEmpty);
    expect(
      wantedHere(b.cat, device: b.uid, mode: KeepMode.all),
      unorderedEquals([u1, u2]),
      reason: 'not Three: b has it',
    );
    expect(
      wantedHere(b.cat, device: b.uid, mode: KeepMode.all, limit: 1),
      hasLength(1),
    );
    expect(
      wantedHere(b.cat, device: b.uid, mode: KeepMode.picked, keep: {u2}),
      [u2],
    );
    expect(wantedHere(b.cat, device: b.uid, mode: KeepMode.picked), isEmpty);
    // A device holds what it holds: a has One and Two, wants Three.
    expect(wantedHere(a.cat, device: a.uid, mode: KeepMode.all), hasLength(1));
  });

  test('a song nobody holds is not wanted: it cannot come', () {
    final id = a.addSong('/m/1.flac', {'title': 'One'});
    settle([a, b]);
    a.setNow(3000);
    a.cat.removePath(a.loc, '/m/1.flac');
    settle([a, b]);
    expect(b.songId(a.uidOf(id)), isNotNull);
    expect(wantedHere(b.cat, device: b.uid, mode: KeepMode.all), isEmpty);
  });

  group('the same recording on two devices', () {
    const post = {'title': 'Isobel', 'artist': 'Björk', 'album': 'Post'};
    List<String> wants(Dev d) =>
        wantedHere(d.cat, device: d.uid, mode: KeepMode.all);

    test('is not fetched while the two are still to be joined', () {
      a.addSong('/m/i.flac', post, seconds: 200);
      a.addSong('/m/j.flac', {'title': 'Jóga', 'artist': 'Björk'});
      b.addSong('/p/i.m4a', post, seconds: 201);
      settle([a, b]);
      expect(wants(b), hasLength(1), reason: 'only Jóga');
      expect(wants(a), isEmpty);
      expect(b.cat.matchAcrossDevices(), (merged: 1, reviews: 0));
      settle([a, b]);
      expect(wants(b), hasLength(1));
      expect(wants(a), isEmpty);
    });

    test('an unsure one waits for the answer, then comes', () {
      a.addSong('/m/i.flac', post, seconds: 200);
      b.addSong('/p/i.m4a', {...post, 'album': 'Greatest Hits'}, seconds: 204);
      settle([a, b]);
      expect(wants(a), isEmpty);
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 1));
      settle([a, b]);
      expect(wants(a), isEmpty, reason: 'waits in To review');
      expect(wants(b), isEmpty);
      a.cat.keepApart(
        a.db.select('SELECT id FROM match_review').single['id'] as int,
      );
      settle([a, b]);
      expect(wants(a), hasLength(1), reason: 'two songs after all');
      expect(wants(b), hasLength(1));
    });

    test('a pair the matching left alone comes: nothing would ask again', () {
      a.addSong('/m/i.flac', post, seconds: 200);
      final other = b.addSong('/p/k.m4a', {
        'title': 'Unravel',
        'artist': 'Björk',
        'album': 'Post',
      }, seconds: 201);
      settle([a, b]);
      expect(b.cat.matchAcrossDevices(), (merged: 0, reviews: 0));
      b.setNow(3000);
      b.cat.editSong(other, {'title': 'Isobel'}, author: 'me');
      expect(wants(b), hasLength(1));
    });

    test('a third device takes one of the two, not both', () {
      final c = Dev('c', seed: 3);
      addTearDown(c.close);
      a.addSong('/m/i.flac', post, seconds: 200);
      b.addSong('/p/i.m4a', post, seconds: 201);
      settle([a, b, c]);
      expect(wants(c), hasLength(1));
    });

    test('one marked by hand comes as asked', () {
      final i = a.addSong('/m/i.flac', post, seconds: 200);
      b.addSong('/p/i.m4a', post, seconds: 201);
      settle([a, b]);
      final u = a.uidOf(i);
      expect(
        wantedHere(b.cat, device: b.uid, mode: KeepMode.picked, keep: {u}),
        [u],
      );
    });
  });

  test('parse', () {
    expect(KeepMode.parse('all'), KeepMode.all);
    expect(KeepMode.parse('picked'), KeepMode.picked);
    expect(KeepMode.parse(null), KeepMode.own);
    expect(KeepMode.parse('nonsense'), KeepMode.own);
  });
}
