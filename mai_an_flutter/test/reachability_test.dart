import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/reachability.dart';

/// Reachable.kt's side, as Dart sees it over `mai_an/reachable`.
class FakePlatform implements ReachabilityPlatform {
  Map<String, Object?> s = {
    'on': false,
    'until': 0,
    'available': false,
    'timer_min': 60,
    'battery_floor': 15,
    'off_reason': '',
    'activity': true,
  };
  final sent = <String>[];
  bool refuse = false;
  void Function(Map<String, Object?>)? changed;

  @override
  set onChanged(void Function(Map<String, Object?>)? f) => changed = f;
  @override
  Future<Map<String, Object?>> state() async => Map.of(s);
  @override
  Future<bool> turnOn() async {
    if (refuse || s['available'] != true) return false;
    s['on'] = true;
    final t = s['timer_min']! as int;
    s['until'] = t == 0 ? 0 : 1000 + t * 60000;
    return true;
  }

  @override
  Future<void> turnOff() async {
    s['on'] = false;
    s['off_reason'] = 'you';
  }

  @override
  Future<void> extend(int minutes) async =>
      s['until'] = (s['until']! as int) + minutes * 60000;
  @override
  Future<Map<String, Object?>> configure({
    int? timerMinutes,
    int? batteryFloor,
  }) async {
    if (timerMinutes != null) s['timer_min'] = timerMinutes;
    if (batteryFloor != null) s['battery_floor'] = batteryFloor;
    return Map.of(s);
  }

  @override
  Future<void> setAvailable(bool v) async {
    sent.add('available $v');
    s['available'] = v;
  }

  @override
  Future<void> setInfo(Map<String, Object?> info) async =>
      sent.add('info ${info['title']}');

  void Function()? retry;
  @override
  set onRetry(void Function()? f) => retry = f;
}

void main() {
  late FakePlatform p;
  late Reachability r;
  setUp(() async {
    p = FakePlatform();
    r = Reachability(p);
    await r.init();
  });

  test('mirrors the Android side, and needs a Mac to reach', () async {
    expect(r.on, isFalse);
    expect(r.startedWithScreen, isTrue);
    expect(await r.turnOn(), isFalse, reason: 'nothing paired');
    r.setAvailable(true);
    await Future<void>.delayed(Duration.zero);
    expect(await r.turnOn(), isTrue);
    expect(r.on, isTrue);
    expect(r.until, DateTime.fromMillisecondsSinceEpoch(1000 + 3600000));
    await r.extend();
    expect(r.until, DateTime.fromMillisecondsSinceEpoch(1000 + 7200000));
    await r.turnOff();
    expect(r.on, isFalse);
    expect(r.offReasonText, isNull, reason: 'the user turned it off');
  });

  test('auto-off and the tile reach Dart as changes', () async {
    var notified = 0;
    r.addListener(() => notified++);
    p.changed!({...p.s, 'on': false, 'off_reason': 'battery'});
    expect(notified, 1);
    expect(r.offReasonText, 'Turned itself off: the battery ran low.');
    p.changed!({...p.s, 'on': true, 'until': 0});
    expect(r.on, isTrue);
    expect(r.until, isNull, reason: 'never turns itself off');
  });

  test('timer "never" and the battery floor are settings', () async {
    await r.configure(timerMinutes: 0, batteryFloor: 20);
    expect(r.timerMinutes, 0);
    expect(r.batteryFloor, 20);
    r.setAvailable(true);
    await Future<void>.delayed(Duration.zero);
    await r.turnOn();
    expect(r.until, isNull);
    expect(Reachability.timerLabel(0), 'Never');
    expect(Reachability.timerLabel(120), '2 hours');
    expect(Reachability.floorLabel(15), 'Below 15%');
  });

  test('a screenless start is reported, and repeats are not sent', () async {
    p.s['activity'] = false;
    final r2 = Reachability(p);
    await r2.init();
    expect(r2.startedWithScreen, isFalse);
    r2
      ..setInfo({'title': 'Looking for your Mac…'})
      ..setInfo({'title': 'Looking for your Mac…'})
      ..setAvailable(true)
      ..setAvailable(true);
    expect(p.sent, ['info Looking for your Mac…', 'available true']);
  });

  group('the notification says which link is up', () {
    final since = DateTime.fromMillisecondsSinceEpoch(1000000);
    test('remote and direct, with the round trip and the phone\'s network', () {
      final n = reachNotice(
        peer: 'Studio Mac',
        connected: true,
        link: 'remote',
        tunnel: {
          'home_relay': 'https://relay.example.org./',
          'path': {
            'selected': {'kind': 'direct', 'rtt_ms': 14.2},
          },
        },
        net: {'transport': 'cell', 'metered': true},
        since: since,
        downloading: 3,
      );
      expect(n['title'], 'Connected to Studio Mac');
      expect(n['text'], 'Remote · direct · 14 ms');
      expect(n['short'], 'Direct · 14 ms');
      expect(n['lines'], [
        'Link: remote, direct (peer to peer)',
        'Round trip: 14 ms',
        'This phone is on mobile data (metered)',
        'Now: getting 3 songs from Studio Mac',
      ]);
      expect(n['since'], 1000000);
      expect(n['retry'], false);
    });

    test('relayed names the relay', () {
      final n = reachNotice(
        peer: 'Studio Mac',
        connected: true,
        link: 'remote',
        tunnel: {
          'home_relay': 'https://relay.example.org/',
          'path': {
            'selected': {'kind': 'relay', 'rtt_ms': 80},
          },
        },
        net: {'transport': 'vpn', 'under': 'wifi'},
      );
      expect(n['text'], 'Remote · relayed · 80 ms');
      expect(n['lines'], [
        'Link: remote, through the relay relay.example.org',
        'Round trip: 80 ms',
        'This phone is on a VPN over Wi-Fi',
      ]);
    });

    test('a remote path not settled yet', () {
      final n = reachNotice(
        peer: 'Studio Mac',
        connected: true,
        link: 'remote',
        tunnel: {
          'path': {'selected': null},
        },
      );
      expect(n['text'], 'Remote · connecting');
      expect(n['short'], 'Connecting');
      expect(n['lines'], ['Link: remote, finding the best path']);
    });

    test('home Wi-Fi and the cable', () {
      expect(
        reachNotice(peer: 'M', connected: true, link: 'wifi')['text'],
        'Home Wi-Fi',
      );
      expect(reachNotice(peer: 'M', connected: true, link: 'usb')['lines'], [
        'Link: USB cable',
      ]);
    });

    test('not connected: looking, or why not, with Retry', () {
      final looking = reachNotice(
        peer: 'Studio Mac',
        connected: false,
        net: {'transport': 'wifi'},
      );
      expect(looking['title'], 'Looking for Studio Mac…');
      expect(looking['text'], 'This phone is on Wi-Fi');
      expect(looking['retry'], true);
      expect(looking['since'], 0);
      final stuck = reachNotice(
        peer: 'Studio Mac',
        connected: false,
        detail: 'the relay does not answer',
      );
      expect(stuck['title'], "Can't reach Studio Mac");
      expect(stuck['text'], 'the relay does not answer');
      expect(stuck['short'], "Can't reach");
    });

    test('Retry reaches Dart', () {
      var asked = 0;
      r.onRetry = () => asked++;
      p.retry!();
      expect(asked, 1);
    });
  });
}
