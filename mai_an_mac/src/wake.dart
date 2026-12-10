import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/link_journal.dart';

import 'device_keys.dart';

/// Posts [body] as JSON to [url]: (status, reply). Faked in tests.
typedef WakePost =
    Future<(int, Map<String, Object?>)> Function(
      Uri url,
      Map<String, Object?> body,
    );

/// Wakes a sleeping phone (PLAN_5.1_NETWORK.md, N3): the phone gave this
/// computer a *wake ticket* and its gateway's address
/// (`POST /api/v1/phone/wake`); posting the ticket to the gateway has
/// Firebase send the phone an empty high-priority message, and the phone
/// opens its link and collects what waits for it. The ticket opens only
/// at the gateway and says nothing about the phone.
///
/// One wake per phone a minute, not one per action: the woken phone takes
/// everything queued at once. A ticket the gateway calls gone (the app was
/// removed, or its data cleared) is forgotten.
class PhoneWaker {
  PhoneWaker(
    this.keys, {
    this.journal,
    WakePost? post,
    DateTime Function()? clock,
    this.gap = const Duration(seconds: 60),
  }) : _post = post ?? _httpPost,
       _clock = clock ?? DateTime.now;

  final DeviceKeys keys;
  final LinkJournal? journal;
  final WakePost _post;
  final DateTime Function() _clock;
  final Duration gap;

  final _last = <String, DateTime>{};

  /// What happened last per device id (the page shows it).
  final lastResult = <String, String>{};

  /// Wakes the device [id] names ([DeviceKeys.list]'s id) because of
  /// [why]: 'sent', 'waking' (sent within [gap]), 'not wakeable', 'gone'
  /// or 'failed: …'.
  Future<String> wake(String id, {required String why}) async {
    final w = keys.wakeOf(id);
    if (w == null) return 'not wakeable';
    final now = _clock();
    final was = _last[id];
    if (was != null && now.difference(was) < gap) return 'waking';
    _last[id] = now;
    String r;
    try {
      final url = Uri.parse(w.gateway).resolve('wake');
      final (status, reply) = await _post(url, {
        'ticket': w.ticket,
      }).timeout(const Duration(seconds: 15));
      if (status == 410 || reply['gone'] == true) {
        keys.setWake(id, null);
        _last.remove(id);
        r = 'gone';
      } else if (status == 200) {
        r = 'sent';
      } else {
        r = 'failed: ${reply['error'] ?? 'HTTP $status'}';
      }
    } catch (e) {
      r = 'failed: ${'$e'.split('\n').first}';
    }
    if (r.startsWith('failed')) _last.remove(id);
    lastResult[id] = r;
    journal?.add('wake', {'device': id, 'why': why, 'result': r});
    return r;
  }

  /// Wakes every wakeable phone; what each said, by id.
  Future<Map<String, String>> wakePhones({required String why}) async => {
    for (final id in keys.wakeablePhones()) id: await wake(id, why: why),
  };

  /// Whether any phone can be woken.
  bool get anyWakeable => keys.wakeablePhones().isNotEmpty;

  /// Whether a wake went out in the last [gap] (the phone may be on its
  /// way).
  bool get waking {
    final now = _clock();
    return _last.values.any((t) => now.difference(t) < gap);
  }

  /// The phone came: the next need wakes it again at once.
  void arrived() => _last.clear();

  static Future<(int, Map<String, Object?>)> _httpPost(
    Uri url,
    Map<String, Object?> body,
  ) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await c.postUrl(url);
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
      final resp = await req.close();
      final text = await resp.transform(utf8.decoder).join();
      Map<String, Object?> j = const {};
      try {
        final v = jsonDecode(text);
        if (v is Map) j = Map<String, Object?>.from(v);
      } catch (_) {}
      return (resp.statusCode, j);
    } finally {
      c.close(force: true);
    }
  }
}
