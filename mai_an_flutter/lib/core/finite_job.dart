import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class JobInterrupted implements Exception {
  const JobInterrupted(this.reason);
  final String reason;
  @override
  String toString() => reason;
}

/// Owns a single foreground user request. Its id keeps late native expiry
/// callbacks from cancelling a newer run of the same operation.
class FiniteJob {
  FiniteJob._(this.id, this._onPause);
  final String id;
  final void Function(String reason) _onPause;
  static const channel = MethodChannel('mai_an/finite_jobs');
  static final _active = <String, FiniteJob>{};
  static int _serial = 0;
  static bool _installed = false;
  String? pauseReason;
  int _lastUpdate = -1000;
  final _clock = Stopwatch()..start();

  static Future<FiniteJob?> begin(
    String kind,
    String title,
    void Function(String reason) onPause, {
    bool userInitiated = true,
    List<String> workingPaths = const [],
  }) async {
    if (!userInitiated || defaultTargetPlatform != TargetPlatform.iOS) {
      return null;
    }
    if (!_installed) {
      _installed = true;
      channel.setMethodCallHandler((call) async {
        if (call.method == 'paused') {
          final args = call.arguments as Map;
          _active[args['id']]?._pause(args['reason'] as String);
        }
      });
    }
    final job = FiniteJob._('${pid}_${++_serial}', onPause);
    _active[job.id] = job;
    try {
      final reason = await channel.invokeMethod<String>('begin', {
        'id': job.id,
        'kind': kind,
        'title': title,
        'paths': workingPaths,
      });
      if (reason != null) job._pause(reason);
    } on MissingPluginException {
      // Older native builds have foreground execution only.
      _active.remove(job.id);
      return null;
    } on PlatformException {
      job._pause('Could not start the iPhone job.');
    }
    return job;
  }

  void _pause(String reason) {
    if (pauseReason != null) return;
    pauseReason = reason;
    _onPause(reason);
  }

  void progress(int done, int total, String detail) {
    if (pauseReason != null || !_active.containsKey(id)) return;
    final now = _clock.elapsedMilliseconds;
    if (now - _lastUpdate < 750 && (total <= 0 || done < total)) return;
    _lastUpdate = now;
    unawaited(
      _send('progress', {
        'id': id,
        'done': done,
        'total': total,
        'detail': detail,
      }),
    );
  }

  Future<void> end({required bool success}) async {
    if (_active.remove(id) == null) return;
    await _send('end', {'id': id, 'success': success && pauseReason == null});
  }

  static Future<void> _send(String method, Map<String, Object> args) async {
    try {
      await channel.invokeMethod<void>(method, args);
    } on PlatformException catch (e) {
      debugPrint('Finite job $method failed: ${e.code}');
    } on MissingPluginException {
      // Engine is shutting down.
    }
  }

  static Future<void> reportInterrupted(void Function(String) report) async {
    if (!Platform.isIOS) return;
    try {
      for (final kind
          in await channel.invokeListMethod<String>('interrupted') ??
              const <String>[]) {
        final text = switch (kind) {
          'analysis' =>
            'Analysis was interrupted. Choose Commence/Continue DSP Compute in Database Management to use saved features and finish the map.',
          'scan' =>
            'Library scan interrupted. Run Scan again to index remaining files.',
          'metadata' =>
            'Artist sync interrupted. Saved artist updates are available. Run Sync again to continue.',
          'research' =>
            'Research interrupted. Review saved suggestions before selecting more artists.',
          _ => null,
        };
        if (text != null) report(text);
      }
    } on MissingPluginException {
      return;
    } on PlatformException catch (e) {
      debugPrint('Job recovery unavailable: ${e.code}');
    }
  }
}
