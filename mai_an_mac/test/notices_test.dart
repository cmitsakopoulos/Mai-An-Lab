import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart'
    show DeviceRole, FormatProfile, SongCopy, StreamPlan;
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/notices.dart';
import '../src/os/net_watch.dart';
import '../src/os/os.dart';
import '../src/server.dart';
import '../src/ui_server.dart';

/// Records what would reach the desktop.
class _Desk extends OtherOs {
  final posted = <Notice>[];
  final opened = <String>[];

  @override
  void notify(Notice n) => posted.add(n);

  @override
  Future<void> open(String target) async => opened.add(target);

  bool? allowed;
  int checks = 0;
  int settingsOpened = 0;

  @override
  bool? get notificationsAllowed => allowed;

  @override
  void checkNotifications([void Function()? changed]) => checks++;

  @override
  Future<void> openNotificationSettings() async => settingsOpened++;
}

void main() {
  group('Notice', () {
    test('keys and timeouts by kind', () {
      expect(const Notice('Library', 'Saved').id, 'done:Library');
      expect(
        const Notice('Sync', 'x', kind: NoticeKind.problem).id,
        'problem:Sync',
      );
      expect(const Notice('a', 'b', kind: NoticeKind.confirm).id, 'confirm');
      expect(const Notice('a', 'b', key: 'k').id, 'k');
      expect(
        const Notice('a', 'b', kind: NoticeKind.confirm).timeout,
        Notice.confirmFor,
      );
      expect(
        const Notice(
          'a',
          'b',
          kind: NoticeKind.confirm,
          buttons: [(id: 'u', label: 'Undo')],
        ).timeout,
        Notice.confirmWithButtonFor,
      );
      expect(const Notice('a', 'b').timeout, Duration.zero);
    });

    test('round-trips through JSON', () {
      final n = Notice.fromJson(
        const Notice(
          'Transfers',
          'Sent 3 songs',
          kind: NoticeKind.problem,
          route: '#transfers',
          buttons: [(id: 'r', label: 'Retry')],
        ).toJson(),
      );
      expect(n.kind, NoticeKind.problem);
      expect(n.route, '#transfers');
      expect(n.buttons.single.label, 'Retry');
    });
  });

  test('the helper: posts as JSON lines, clicks come back', () async {
    final dir = Directory.systemTemp.createTempSync('notify_helper');
    addTearDown(() => dir.deleteSync(recursive: true));
    final log = File('${dir.path}/in.txt');
    // Stands in for MaiAnNotify: says it's allowed, keeps what it's sent,
    // and answers each post with a click and a press.
    final script = File('${dir.path}/fake.sh')
      ..writeAsStringSync('''#!/bin/bash
echo '{"op":"status","status":"authorized"}'
while IFS= read -r line; do
  echo "\$line" >> "${log.path}"
  echo '{"op":"click","id":"done:Library","route":"#library"}'
  echo '{"op":"press","id":"done:Library","button":"srv:1"}'
done
''');
    await Process.run('chmod', ['+x', script.path]);
    final h = MacNotifyHelper(script.path);
    final events = <NoticeEvent>[];
    final sub = noticeEvents.stream.listen(events.add);
    addTearDown(sub.cancel);
    expect(h.post(const Notice('Library', 'Saved', route: '#library')), isTrue);
    for (var i = 0; i < 50 && events.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(h.allowed, isTrue);
    expect(log.readAsStringSync(), contains('"op":"post"'));
    expect(log.readAsStringSync(), contains('"thread":"done"'));
    expect(events.first, (id: 'done:Library', route: '#library', button: null));
    expect(events[1].button, 'srv:1');
    expect(events[1].route, '#library');
  });

  test('a helper that can\'t start falls back', () async {
    final h = MacNotifyHelper('/nonexistent/MaiAnNotify');
    expect(h.post(const Notice('a', 'b')), isTrue);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(h.usable, isFalse);
    expect(h.post(const Notice('a', 'b')), isFalse);
  });

  group('the server', () {
    late Directory tmp;
    late _Desk desk;
    late HostOs was;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('notices_srv');
      was = HostOs.current;
      HostOs.current = desk = _Desk();
    });
    tearDown(() {
      HostOs.current = was;
      tmp.deleteSync(recursive: true);
    });

    CompanionServer make({bool headless = false}) {
      final home = MaiAnHome('${tmp.path}/home');
      return CompanionServer(
        home: home,
        settings: Settings.load(home),
        port: 0,
        beaconUdpPort: 0,
        beaconTargets: const [],
        headless: headless,
      )..pageUrl = 'http://localhost:8946';
    }

    test('a Companion posts; a click opens the page there', () {
      final s = make();
      s.post(const Notice('Transfers', 'Sent', route: '#transfers'));
      expect(desk.posted.single.title, 'Transfers');
      noticeEvents.add((
        id: 'done:Transfers',
        route: '#transfers',
        button: null,
      ));
      expect(desk.opened, ['http://localhost:8946/#transfers']);
    });

    test('a button runs its callback once', () {
      final s = make();
      var undone = 0;
      s.post(
        const Notice('Library', 'Removed', kind: NoticeKind.confirm),
        press: ('Undo', () => undone++),
      );
      final b = desk.posted.single.buttons.single;
      expect(b.label, 'Undo');
      noticeEvents.add((id: 'confirm', route: '', button: b.id));
      noticeEvents.add((id: 'confirm', route: '', button: b.id));
      expect(undone, 1);
    });

    test('the player\'s pick ends between metered and unmetered, said '
        'in a notification (5.3)', () {
      final s = make();
      final shown = <String>[];
      s.notifier = (t, b) => shown.add('$t: $b');
      s.setStreamPick(FormatProfile.aac192);
      expect(s.streamQuality.pick, FormatProfile.aac192);
      s.meteredChanged();
      expect((s.streamQuality.pick, shown.length), (FormatProfile.aac192, 0));
      s.macMetered = true;
      s.meteredChanged();
      expect(s.streamQuality.pick, isNull);
      expect(shown.single, startsWith('Streaming: Back to your streaming'));
      expect(shown.single, contains('stream as AAC 320'));
      // Picked on the metered network, then off it: originals again.
      s.setStreamPick(FormatProfile.cd);
      s.macMetered = false;
      s.meteredChanged();
      expect(s.streamQuality.pick, isNull);
      expect(shown.last, contains('stream as originals'));
      // No pick: nothing to say.
      s.macMetered = true;
      s.meteredChanged();
      expect(shown, hasLength(2));
    });

    test('the original after a failed phone conversion only on a direct, '
        'unmetered path (5.3 handoff §4)', () {
      final s = make();
      final direct = s.playback.phoneDirectUnmetered!;
      // No phone away and this Mac unmetered: at home or on the cable.
      expect(direct(), isTrue);
      s.macMetered = true;
      expect(direct(), isFalse, reason: 'this Mac is metered');
      s.macMetered = false;
      s.phoneNetForTests = (relayed: false, metered: true);
      expect(direct(), isFalse, reason: 'metered, direct');
      s.phoneNetForTests = (relayed: true, metered: false);
      expect(direct(), isFalse, reason: 'through the relay');
      s.phoneNetForTests = (relayed: true, metered: true);
      expect(direct(), isFalse);
      s.phoneNetForTests = (relayed: false, metered: false);
      expect(direct(), isTrue);
    });

    test('only the relay: Optimised, said once per stretch (5.3)', () {
      final s = make();
      final shown = <String>[];
      s.notifier = (t, b) => shown.add('$t: $b');
      final phone = StreamPlan(
        copy: SongCopy(
          fileId: 1,
          songId: 1,
          path: '/sdcard/a.flac',
          locationUid: 'l',
          locationKind: 'phone',
          location: 'Pixel',
          device: 'p',
          deviceName: 'Pixel',
        ),
        variant: 'aac256',
      );
      s.phoneNetForTests = (relayed: false, metered: false);
      s.sayRelayOnly(phone);
      expect(shown, isEmpty, reason: 'direct');
      s.phoneNetForTests = (relayed: true, metered: false);
      s.sayRelayOnly(phone);
      s.sayRelayOnly(phone);
      expect(shown.single, contains('Optimised (AAC 256)'));
      // Direct again (seen as the next song is planned), then the relay.
      s.phoneNetForTests = (relayed: false, metered: false);
      s.playback.phoneCap!();
      s.phoneNetForTests = (relayed: true, metered: false);
      s.sayRelayOnly(phone);
      expect(shown, hasLength(2));
      // AAC 192 on a metered path: the relay lowers nothing.
      s.phoneNetForTests = (relayed: false, metered: false);
      s.playback.phoneCap!();
      s.setStreamQuality(metered: FormatProfile.aac192);
      s.phoneNetForTests = (relayed: true, metered: true);
      s.sayRelayOnly(phone);
      expect(shown, hasLength(2));
    });

    test('MaiAnNet\'s lines', () async {
      expect(NetWatch.parse('{"event":"net","metered":true}'), isTrue);
      expect(NetWatch.parse('{"event":"net","metered":false}'), isFalse);
      expect(NetWatch.parse('{"event":"sleep"}'), isNull);
      expect(NetWatch.parse('nonsense'), isNull);
      final out = Stream<List<int>>.value(
        utf8.encode(
          '{"event":"net","metered":true}\nx\n'
          '{"event":"net","metered":false}\n',
        ),
      );
      expect(await NetWatch.read(out).toList(), [true, false]);
    });

    test('a server sends none, nor does the notify setting off', () {
      final s = make()..role = DeviceRole.server;
      s.post(const Notice('a', 'b'));
      expect(desk.posted, isEmpty);
      s.role = DeviceRole.companion;
      s.settings.set('notify', false);
      s.post(const Notice('a', 'b'));
      expect(desk.posted, isEmpty);
    });

    test('the page\'s messages arrive through /api/notify', () async {
      final s = make();
      final shown = <String>[];
      s.notifier = (t, b) => shown.add('$t: $b');
      final ui = UiServer(s, port: 0);
      await ui.start();
      addTearDown(ui.stop);
      Future<int> send(Map<String, Object?> body) async {
        final c = HttpClient();
        final req = await c.postUrl(
          Uri.parse('http://127.0.0.1:${ui.port}/api/notify'),
        );
        req.headers
          ..set('x-maian', '1')
          ..contentType = ContentType.json;
        req.write(jsonEncode(body));
        final r = await req.close();
        await r.drain<void>();
        c.close();
        return r.statusCode;
      }

      expect(
        await send({'title': 'Library', 'body': 'Saved', 'kind': 'confirm'}),
        200,
      );
      expect(shown, ['Library: Saved']);
      // A server takes them and drops them.
      s.role = DeviceRole.server;
      expect(await send({'title': 'Library', 'body': 'Again'}), 200);
      expect(shown, hasLength(1));
    });

    test('a phone gone a while is said, and its return', () async {
      final s = make()..awayAfter = const Duration(milliseconds: 20);
      // Back before the minute: nothing.
      s.phoneWentAway('Pixel');
      s.phoneReturned('Pixel');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(desk.posted, isEmpty);
      s.phoneWentAway('Pixel');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(desk.posted.single.body, 'Pixel went away');
      s.phoneReturned('Pixel');
      expect(desk.posted.last.body, 'Pixel is back');
      // The same key: the return replaces the going.
      expect(desk.posted.last.id, desk.posted.first.id);
      s.phoneReturned('Pixel');
      expect(desk.posted, hasLength(2));
    });

    test('notifications off: the card, its Close, and back on a miss', () {
      final s = make();
      // Can't tell (AppleScript's, Linux): no card.
      expect(s.notificationsState(), isNull);
      expect(desk.checks, 1);
      desk.allowed = false;
      expect(s.notificationsState(), {'off': true, 'closed': false});
      // Asked again at most every 30 s.
      expect(desk.checks, 1);
      s.closeNotificationsCard();
      expect(s.notificationsState()!['closed'], isTrue);
      // A message that can't be seen brings it back.
      s.post(const Notice('Library', 'Saved'));
      expect(s.notificationsState()!['closed'], isFalse);
      // A server has no card.
      s.role = DeviceRole.server;
      expect(s.notificationsState(), isNull);
    });

    test('a headless computer sends none', () {
      final s = make(headless: true);
      s.post(const Notice('a', 'b'));
      expect(desk.posted, isEmpty);
    });
  });
}
