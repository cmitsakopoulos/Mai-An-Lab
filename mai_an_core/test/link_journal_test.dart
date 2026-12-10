import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/link_journal.dart';
import 'package:test/test.dart';

void main() {
  late Directory dir;
  var clock = 1000;
  int now() => clock;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('journal');
    clock = 1000;
  });
  tearDown(() => dir.deleteSync(recursive: true));

  File f() => File('${dir.path}/link_journal.jsonl');

  test('events are numbered, timed and kept across a restart', () {
    final j = LinkJournal(file: f(), now: now);
    j.add('link.up', {'via': 'wifi'});
    clock = 2000;
    j.add('link.down', {'why': 'keep-alive'});
    final again = LinkJournal(file: f(), now: now);
    expect(again.lastSeq, 2);
    expect(again.events.map((e) => e.kind), ['link.up', 'link.down']);
    expect(again.events.last.at, 2000);
    expect(again.events.first.data['via'], 'wifi');
    expect(again.add('net').seq, 3);
  });

  test('another device\'s events are taken once, under its name', () {
    final phone = LinkJournal(now: now)
      ..add('screen', {'on': false})
      ..add('idle', {'doze': true});
    final mac = LinkJournal(file: f(), now: now)..add('link.up');
    final batch = phone.ownSince(0).map((e) => e.toJson()).toList();
    expect(mac.addFrom('Pixel', batch), 2);
    // The reply was lost: the same batch comes again.
    expect(mac.addFrom('Pixel', batch), 2);
    expect(mac.events.length, 3);
    expect(mac.events[1].dev, 'Pixel');
    expect(mac.events[1].data['rseq'], 1);
    // The cursor survives a restart.
    final again = LinkJournal(file: f(), now: now);
    expect(again.addFrom('Pixel', batch), 2);
    expect(again.events.length, 3);
    // Only this device's own events are sent on.
    expect(again.ownSince(0).map((e) => e.kind), ['link.up']);
  });

  test('keeps the newest, and rewrites the file once it doubles', () {
    final j = LinkJournal(file: f(), keep: 3, now: now);
    for (var i = 0; i < 7; i++) {
      j.add('n$i');
    }
    expect(j.events.map((e) => e.kind), ['n4', 'n5', 'n6']);
    expect(f().readAsLinesSync().length, lessThanOrEqualTo(6));
    final again = LinkJournal(file: f(), keep: 3, now: now);
    expect(again.events.map((e) => e.kind), ['n4', 'n5', 'n6']);
    expect(again.lastSeq, 7);
  });

  test('a line cut short by a crash is skipped', () {
    f().writeAsStringSync(
      '${jsonEncode({'seq': 1, 'at': 5, 'kind': 'a'})}\n{"seq": 2, "at"',
    );
    final j = LinkJournal(file: f(), now: now);
    expect(j.events.map((e) => e.kind), ['a']);
    expect(j.add('b').seq, 2);
  });

  test('since gives the oldest or the newest page', () {
    final j = LinkJournal(now: now);
    for (var i = 0; i < 5; i++) {
      j.add('n$i');
    }
    expect(j.since(1, limit: 2).map((e) => e.kind), ['n1', 'n2']);
    expect(j.since(0, limit: 2, newest: true).map((e) => e.kind), ['n3', 'n4']);
  });

  test('added streams each event', () async {
    final j = LinkJournal(now: now);
    final got = <String>[];
    j.added.listen((e) => got.add(e.kind));
    j.add('a');
    j.addFrom('Pixel', [
      {'seq': 1, 'at': 1, 'kind': 'b'},
    ]);
    expect(got, ['a', 'b']);
  });
}
