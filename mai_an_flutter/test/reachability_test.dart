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
  Future<void> setStatus(String line) async => sent.add('status $line');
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
      ..setStatus('Looking for your Mac…')
      ..setStatus('Looking for your Mac…')
      ..setAvailable(true)
      ..setAvailable(true);
    expect(p.sent, ['status Looking for your Mac…', 'available true']);
  });
}
