import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Stay reachable (REMOTE_PARITY_PLAN.md, step A4): whether the paired Mac
/// can reach this phone with the app closed.
///
/// The switch and its auto-off live on the Android side (Reachable.kt),
/// because the Quick Settings tile and the notification work with no Dart
/// running; this mirrors that state and tells it two things: whether there
/// is a Mac to reach ([setAvailable]) and what the link is doing, for the
/// notification ([setInfo], laid out by [reachNotice]).
abstract interface class ReachabilityPlatform {
  Future<Map<String, Object?>> state();
  Future<bool> turnOn();
  Future<void> turnOff();
  Future<void> extend(int minutes);
  Future<Map<String, Object?>> configure({
    int? timerMinutes,
    int? batteryFloor,
  });
  Future<void> setAvailable(bool v);
  Future<void> setInfo(Map<String, Object?> info);

  /// State changes made on the Android side (tile, notification, auto-off).
  set onChanged(void Function(Map<String, Object?> state)? f);

  /// The notification's Retry button.
  set onRetry(void Function()? f);
}

class AndroidReachability implements ReachabilityPlatform {
  AndroidReachability() {
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'changed') _onChanged?.call(_map(call.arguments));
      if (call.method == 'retry') _onRetry?.call();
    });
  }

  static const _ch = MethodChannel('mai_an/reachable');
  void Function(Map<String, Object?>)? _onChanged;
  void Function()? _onRetry;

  @override
  set onRetry(void Function()? f) => _onRetry = f;

  static Map<String, Object?> _map(Object? v) =>
      v is Map ? v.map((k, v) => MapEntry('$k', v)) : const {};

  @override
  set onChanged(void Function(Map<String, Object?>)? f) => _onChanged = f;
  @override
  Future<Map<String, Object?>> state() async =>
      _map(await _ch.invokeMethod<Object?>('state'));
  @override
  Future<bool> turnOn() async =>
      await _ch.invokeMethod<bool>('turnOn') ?? false;
  @override
  Future<void> turnOff() => _ch.invokeMethod<void>('turnOff');
  @override
  Future<void> extend(int minutes) => _ch.invokeMethod<void>('extend', minutes);
  @override
  Future<Map<String, Object?>> configure({
    int? timerMinutes,
    int? batteryFloor,
  }) async => _map(
    await _ch.invokeMethod<Object?>('configure', {
      'timer_min': ?timerMinutes,
      'battery_floor': ?batteryFloor,
    }),
  );
  @override
  Future<void> setAvailable(bool v) =>
      _ch.invokeMethod<void>('setAvailable', v);
  @override
  Future<void> setInfo(Map<String, Object?> info) =>
      _ch.invokeMethod<void>('setInfo', info);
}

class Reachability extends ChangeNotifier {
  Reachability(this._platform) {
    _platform.onChanged = _apply;
  }

  final ReachabilityPlatform _platform;

  bool on = false;

  /// When it turns itself off, or null for never.
  DateTime? until;

  /// A Mac is paired for the remote link, so there is someone to be
  /// reachable for.
  bool available = false;

  /// Minutes until it turns itself off (0: never).
  int timerMinutes = 60;

  /// Under this battery percent it turns itself off (0: never).
  int batteryFloor = 15;

  /// Why it last turned itself off: timer, battery, saver, unpaired,
  /// android; you (the user) or empty otherwise.
  String offReason = '';

  /// Whether a screen was up when the app started; false when Stay
  /// reachable started it with no screen (from the tile).
  bool startedWithScreen = true;

  /// The choices the setting offers for [timerMinutes].
  static const timerChoices = [30, 60, 120, 240, 480, 0];
  static const floorChoices = [10, 15, 20, 30, 0];

  Future<void> init() async {
    try {
      final s = await _platform.state();
      startedWithScreen = s['activity'] != false;
      _apply(s);
    } catch (e) {
      debugPrint('Stay reachable unavailable: $e');
    }
  }

  void _apply(Map<String, Object?> s) {
    on = s['on'] == true;
    final u = s['until'];
    until = u is int && u > 0 ? DateTime.fromMillisecondsSinceEpoch(u) : null;
    available = s['available'] == true;
    if (s['timer_min'] case final int t) timerMinutes = t;
    if (s['battery_floor'] case final int f) batteryFloor = f;
    offReason = '${s['off_reason'] ?? ''}';
    notifyListeners();
  }

  /// False when Android refused, or nothing is paired.
  Future<bool> turnOn() async {
    final ok = await _platform.turnOn();
    _apply(await _platform.state());
    return ok;
  }

  Future<void> turnOff() async {
    await _platform.turnOff();
    _apply(await _platform.state());
  }

  Future<void> extend([int minutes = 60]) async {
    await _platform.extend(minutes);
    _apply(await _platform.state());
  }

  Future<void> configure({int? timerMinutes, int? batteryFloor}) async =>
      _apply(
        await _platform.configure(
          timerMinutes: timerMinutes,
          batteryFloor: batteryFloor,
        ),
      );

  bool? _sentAvailable;
  String? _sentInfo;

  /// Whether a Mac is paired for the remote link (sent when it changes).
  void setAvailable(bool v) {
    if (v == _sentAvailable) return;
    _sentAvailable = v;
    unawaited(_platform.setAvailable(v).catchError((_) {}));
  }

  /// The notification's Retry button was pressed.
  set onRetry(void Function()? f) => _platform.onRetry = f;

  /// What the notification says about the link ([reachNotice]); sent when
  /// it changes.
  void setInfo(Map<String, Object?> info) {
    final key = jsonEncode(info);
    if (key == _sentInfo) return;
    _sentInfo = key;
    unawaited(_platform.setInfo(info).catchError((_) {}));
  }

  /// "Off after the timer" and the like, for the settings row.
  String? get offReasonText => switch (offReason) {
    'timer' => 'Turned itself off when the timer ran out.',
    'battery' => 'Turned itself off: the battery ran low.',
    'saver' => 'Turned itself off: Battery Saver came on.',
    'android' => 'Android stopped it.',
    _ => null,
  };

  static String timerLabel(int m) => m == 0
      ? 'Never'
      : m < 60
      ? '$m min'
      : m == 60
      ? '1 hour'
      : '${m ~/ 60} hours';

  static String floorLabel(int f) => f == 0 ? 'Never' : 'Below $f%';
}

/// What the Stay reachable notification says about the link (plan R1):
///
/// * `title`: "Connected to Studio Mac", "Looking for Studio Mac…",
///   "Can't reach Studio Mac".
/// * `text`: the collapsed line: "Remote · direct · 14 ms", "Home Wi-Fi",
///   "USB cable", or why it can't reach.
/// * `lines`: the expanded view, one fact a line.
/// * `short`: the Quick Settings tile's subtitle.
/// * `since`, `synced`: epoch ms (0: unknown), connected since and the last
///   library sync; Android formats them in the phone's time format.
/// * `retry`: offer Retry now.
///
/// [link] is `remote`, `usb` or `wifi` while connected; [tunnel] the remote
/// tunnel's status (`path.selected.{kind, rtt_ms}`, `home_relay`, `relay`);
/// [net] Android's default network (`transport`, `under`, `metered`).
Map<String, Object?> reachNotice({
  required String peer,
  required bool connected,
  String? link,
  String? detail,
  Map<String, Object?> tunnel = const {},
  Map<String, Object?>? net,
  DateTime? since,
  DateTime? synced,
  int downloading = 0,
  bool busy = false,
}) {
  final onNet = _netWords(net);
  final metered = net?['metered'] == true;
  final netLine = onNet == null
      ? null
      : 'This phone is on ${onNet.$1}${metered && onNet.$2 ? ' (metered)' : ''}';
  int ms(DateTime? t) => t?.millisecondsSinceEpoch ?? 0;
  if (!connected) {
    final why = detail?.trim() ?? '';
    return {
      'title': why.isEmpty ? 'Looking for $peer…' : "Can't reach $peer",
      'text': why.isEmpty ? (netLine ?? 'Looking on every network') : why,
      'lines': [if (why.isNotEmpty) why, ?netLine],
      'short': why.isEmpty ? 'Looking…' : "Can't reach",
      'since': 0,
      'synced': ms(synced),
      'retry': true,
    };
  }
  final String how, short;
  final lines = <String>[];
  switch (link) {
    case 'usb':
      how = short = 'USB cable';
      lines.add('Link: USB cable');
    case 'remote':
      final path = tunnel['path'];
      final sel = path is Map ? path['selected'] : null;
      final rtt = sel is Map && sel['rtt_ms'] is num
          ? (sel['rtt_ms'] as num).round()
          : null;
      final kind = sel is Map ? sel['kind'] : null;
      final relayed = kind == 'relay';
      final settled = kind != null;
      final word = !settled ? 'connecting' : (relayed ? 'relayed' : 'direct');
      how = ['Remote', word, if (rtt != null) '$rtt ms'].join(' · ');
      short = [
        '${word[0].toUpperCase()}${word.substring(1)}',
        if (rtt != null) '$rtt ms',
      ].join(' · ');
      final relay = _host(tunnel['home_relay']) ?? _host(tunnel['relay']);
      lines.add(
        !settled
            ? 'Link: remote, finding the best path'
            : relayed
            ? 'Link: remote, through the relay${relay == null ? '' : ' $relay'}'
            : 'Link: remote, direct (peer to peer)',
      );
      if (rtt != null) lines.add('Round trip: $rtt ms');
    default:
      how = 'Home Wi-Fi';
      short = 'Wi-Fi';
      lines.add('Link: home network');
  }
  if (netLine != null) lines.add(netLine);
  if (downloading > 0) {
    lines.add(
      'Now: getting $downloading song${downloading == 1 ? '' : 's'} '
      'from $peer',
    );
  } else if (busy) {
    lines.add('Now: a transfer is running');
  }
  return {
    'title': 'Connected to $peer',
    'text': how,
    'lines': lines,
    'short': short,
    'since': ms(since),
    'synced': ms(synced),
    'retry': false,
  };
}

/// The phone's network in words, and whether "metered" means anything on
/// it; null when not known.
(String, bool)? _netWords(Map<String, Object?>? net) {
  final t = net?['transport'];
  final under = net?['under'];
  String word(Object? t) => switch (t) {
    'wifi' => 'Wi-Fi',
    'cell' => 'mobile data',
    'ethernet' => 'Ethernet',
    'usb' => 'USB tethering',
    _ => 'a network',
  };
  return switch (t) {
    null => null,
    'none' => ('no network', false),
    'vpn' => (
      under == null || under == 'other' ? 'a VPN' : 'a VPN over ${word(under)}',
      true,
    ),
    _ => (word(t), true),
  };
}

String? _host(Object? url) {
  if (url is! String || url.isEmpty) return null;
  final h = Uri.tryParse(url)?.host ?? '';
  return h.isEmpty ? null : h;
}
