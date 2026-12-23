// 5.1 N3: waking a sleeping phone through the gateway.
import 'dart:io';

import 'package:mai_an_core/link_journal.dart';
import 'package:test/test.dart';

import '../src/device_keys.dart';
import '../src/home.dart';
import '../src/server.dart';
import '../src/wake.dart';

void main() {
  late Directory tmp;
  late DeviceKeys keys;
  late LinkJournal journal;
  late List<(Uri, Map<String, Object?>)> posts;
  var reply = (200, <String, Object?>{'ok': true});
  var now = DateTime.utc(2026, 12, 10, 12);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maian_wake');
    keys = DeviceKeys(Settings.load(MaiAnHome('${tmp.path}/home')));
    journal = LinkJournal();
    posts = [];
    reply = (200, {'ok': true});
    now = DateTime.utc(2026, 12, 10, 12);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  PhoneWaker waker() => PhoneWaker(
    keys,
    journal: journal,
    clock: () => now,
    post: (url, body) async {
      posts.add((url, body));
      return reply;
    },
  );

  String phone() {
    final k = keys.issue(name: 'Pixel', uid: 'pixel-uid');
    return keys.check(k)!['id']! as String;
  }

  test('a ticket is kept, never shown, and forgotten on request', () {
    final id = phone();
    expect(keys.wakeOf(id), isNull);
    expect(keys.setWake(id, '1.sealed', gateway: 'https://g.example/'), isTrue);
    expect(keys.wakeOf(id), (
      ticket: '1.sealed',
      gateway: 'https://g.example/',
    ));
    final listed = keys.list().single;
    expect(listed['wakeable'], isTrue);
    expect(listed.containsKey('wake'), isFalse);
    expect('$listed', isNot(contains('1.sealed')));
    expect(keys.setWake(id, null), isTrue);
    expect(keys.wakeOf(id), isNull);
    expect(keys.list().single.containsKey('wakeable'), isFalse);
    expect(keys.setWake('nobody-at-all', 't', gateway: 'g'), isFalse);
  });

  test(
    'wakes once a minute, through the gateway, with the ticket only',
    () async {
      final id = phone();
      keys.setWake(id, '1.sealed', gateway: 'https://g.example/');
      final w = waker();
      expect(await w.wake(id, why: 'songs to send'), 'sent');
      expect(posts.single.$1.toString(), 'https://g.example/wake');
      expect(posts.single.$2, {'ticket': '1.sealed'});
      now = now.add(const Duration(seconds: 30));
      expect(await w.wake(id, why: 'again'), 'waking');
      expect(posts, hasLength(1));
      now = now.add(const Duration(seconds: 31));
      expect(await w.wakePhones(why: 'later'), {id: 'sent'});
      expect(posts, hasLength(2));
      expect(journal.since(0).map((e) => e.kind), ['wake', 'wake']);
    },
  );

  test(
    'a gone ticket is forgotten; a failure may be tried again at once',
    () async {
      final id = phone();
      keys.setWake(id, '1.sealed', gateway: 'https://g.example/');
      final w = waker();
      reply = (502, {'error': 'FCM 500'});
      expect(await w.wake(id, why: 'x'), 'failed: FCM 500');
      reply = (410, {'gone': true});
      expect(await w.wake(id, why: 'x'), 'gone');
      expect(keys.wakeOf(id), isNull);
      expect(await w.wake(id, why: 'x'), 'not wakeable');
      expect(await w.wakePhones(why: 'x'), isEmpty);
    },
  );

  test('a phone on the shared key from before 5.0 can be woken too', () async {
    const id = DeviceKeys.sharedId;
    expect(keys.wakeablePhones(), isEmpty);
    expect(keys.setWake(id, '1.old', gateway: 'https://g.example/'), isTrue);
    expect(keys.wakeOf(id), (ticket: '1.old', gateway: 'https://g.example/'));
    expect(keys.list(), isEmpty);
    final w = waker();
    expect(w.anyWakeable, isTrue);
    expect(await w.wakePhones(why: 'opened'), {id: 'sent'});
    expect(w.waking, isTrue);
    w.arrived();
    expect(w.waking, isFalse);
    keys.removeAll();
    expect(keys.wakeOf(id), isNull);
    expect(w.anyWakeable, isFalse);
  });

  test('one phone is woken once, however often it paired', () async {
    const g = 'https://g.example/', shared = DeviceKeys.sharedId;
    String pair(String? uid) =>
        keys.check(keys.issue(name: 'Pixel', uid: uid))!['id']! as String;
    // Paired by an app that said no id, then again by one that did.
    final old = pair(null);
    keys.setWake(old, '1.t', gateway: g);
    keys.setWake(shared, '1.t', gateway: g);
    expect(keys.wakeablePhones(), [old]);
    final id = pair('pixel-uid');
    keys.setWake(id, '1.t', gateway: g);
    expect(keys.wakeablePhones(), [id]);
    // Again: the new key replaces that one and keeps its ticket.
    final again = pair('pixel-uid');
    expect(again, isNot(id));
    expect(await waker().wakePhones(why: 'opened'), {again: 'sent'});
    expect(posts, hasLength(1));
    // Kept twice by an older version: still one call.
    keys.settings.set('shared_key_wake', {'ticket': '1.t', 'gateway': g});
    expect(keys.wakeablePhones(), [again]);
    // Another phone is another ticket.
    final other = pair('other-uid');
    keys.setWake(other, '1.other', gateway: g);
    expect(keys.wakeablePhones(), unorderedEquals([again, other]));
  });

  test('what a page only reads never wakes the phone', () {
    for (final m in [
      'player.play',
      'soulseek.search',
      'downloads.enqueue',
      'library.rescan',
      'assistant.send',
    ]) {
      expect(CompanionServer.wakesPhone(m), isTrue, reason: m);
    }
    for (final m in [
      'dsp.state',
      'assistant.subscribe',
      'dsp.meter_sub',
      'search.landing',
      'ui.confirms',
      'player.copies',
    ]) {
      expect(CompanionServer.wakesPhone(m), isFalse, reason: m);
    }
  });
}
