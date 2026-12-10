import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/link_journal.dart';

/// The phone's link journal (PLAN_5.1_NETWORK.md, N0): the link's events
/// from the sync manager ([record], wired to `onLinkEvent`) and the phone's
/// own state from Android (LinkWatch.kt: network, screen, Doze, Battery
/// Saver, charger), kept in `link_journal.jsonl` and sent to whichever
/// computer is connected, so its page shows both sides of each drop.
///
/// Events recorded while away are sent at the next connection: the drop
/// itself is the most interesting part, and it is never sent live.
class PhoneJournal {
  PhoneJournal(this.journal, {required this.cursorFile});

  /// The journal and its cursors in [dataDir].
  factory PhoneJournal.open(String dataDir) => PhoneJournal(
    LinkJournal(file: File('$dataDir/link_journal.jsonl')),
    cursorFile: File('$dataDir/link_journal_sent.json'),
  );

  final LinkJournal journal;

  /// Per computer, the last of this phone's events it has.
  final File cursorFile;

  Map<String, int>? _cursors;
  bool _sending = false;
  Timer? _soon;

  static const _ch = MethodChannel('mai_an/link_watch');

  /// Android's own events as they arrive (5.1 N1: `net` reaches the sync
  /// manager's [SyncPaths.networkChanged]).
  void Function(String kind, Map<String, Object?> data)? onPlatform;

  /// Listen to Android's watcher, and note this start with the phone's
  /// state ([reason]: how the app was started).
  Future<void> attachPlatform({String reason = ''}) async {
    _ch.setMethodCallHandler((call) async {
      if (call.method != 'event') return;
      final a = call.arguments;
      if (a is! Map) return;
      final d = a['data'];
      if (d is Map) {
        onPlatform?.call('${a['kind']}', d.map((k, v) => MapEntry('$k', v)));
      }
      record('${a['kind']}', {
        if (d is Map) ...d.map((k, v) => MapEntry('$k', v)),
        // When Android saw it, if Dart heard much later (a held-up engine).
        if (a['at'] is int &&
            (DateTime.now().millisecondsSinceEpoch - (a['at'] as int)).abs() >
                2000)
          'os_at': a['at'],
      });
    });
    Map<String, Object?> state = const {};
    try {
      final s = await _ch.invokeMethod<Object?>('state');
      if (s is Map) state = s.map((k, v) => MapEntry('$k', v));
    } on PlatformException catch (_) {
    } on MissingPluginException catch (_) {}
    record('app.start', {'reason': reason, ...state});
  }

  /// Record [kind] now (the sync manager's link events come here).
  void record(String kind, Map<String, Object?> data) {
    journal.add(kind, data);
    // While connected, a new event goes out shortly (batched).
    _soon ??= Timer(const Duration(seconds: 3), () {
      _soon = null;
      _kick?.call();
    });
  }

  void Function()? _kick;

  /// Send through [send] (CompanionClient.postLinkJournal of the computer
  /// [computer] now connected) whenever [connected] says so: on each new
  /// event, and on [every] as a backstop.
  void attachSender({
    required String? Function() computer,
    required Future<int> Function(List<Map<String, Object?>> events)? Function()
    send,
    Duration every = const Duration(minutes: 1),
  }) {
    _kick = () {
      final who = computer();
      final s = send();
      if (who != null && s != null) unawaited(flush(who, s));
    };
    Timer.periodic(every, (_) => _kick?.call());
  }

  /// Send what [computer] has not got yet, in batches, through [send].
  Future<void> flush(
    String computer,
    Future<int> Function(List<Map<String, Object?>> events) send,
  ) async {
    if (_sending) return;
    _sending = true;
    try {
      final cursors = _cursors ??= _loadCursors();
      for (var i = 0; i < 20; i++) {
        final from = cursors[computer] ?? 0;
        final batch = journal.ownSince(from);
        if (batch.isEmpty) break;
        final got = await send([for (final e in batch) e.toJson()]);
        // An older computer answers nothing useful: stop rather than loop.
        if (got <= from) break;
        cursors[computer] = got;
        _saveCursors(cursors);
      }
    } catch (e) {
      // The link went down mid-send: the rest goes next time.
      debugPrint('Link journal not sent: $e');
    } finally {
      _sending = false;
    }
  }

  Map<String, int> _loadCursors() {
    try {
      final j = jsonDecode(cursorFile.readAsStringSync());
      if (j is Map) {
        return {
          for (final MapEntry(:key, :value) in j.entries)
            if (value is int) '$key': value,
        };
      }
    } catch (_) {}
    return {};
  }

  void _saveCursors(Map<String, int> c) {
    try {
      cursorFile.writeAsStringSync(jsonEncode(c));
    } on FileSystemException catch (_) {}
  }
}
