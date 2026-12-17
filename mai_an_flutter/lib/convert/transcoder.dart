import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../core/progress_notify.dart';

/// MethodChannel shared with `TranscodeBridge.kt` (registered in
/// `AppChannels.attach` so both activity and screenless foreground-service
/// engines expose it).
const kTranscodeChannelName = 'mai_an/transcode';

/// Default AAC-LC bitrate for the High quality tier (PLAN_5.2_SEARCH.md C1/C3).
const kTranscodeDefaultKbps = 320;

/// Supported on-device AAC-LC bitrates in kbps (nothing below 192 per plan).
const kTranscodeAllowedKbps = <int>{192, 256, 320};

/// Maximum permitted duration drift between source and verified AAC output.
const kTranscodeDurationToleranceMs = 500;

/// Default unplugged battery percentage at or below which transcoding pauses
/// (matches `Reachable.DEFAULT_FLOOR`). Ignored while plugged/charging (D6).
const kTranscodeDefaultLowBatteryFloor = 15;

/// Machine-readable error codes returned on [TranscodeOutcome.code].
abstract final class TranscodeErrorCode {
  static const cancelled = 'cancelled';
  static const unsupportedBitrate = 'unsupported_bitrate';
  static const inputMissing = 'input_missing';
  static const samePath = 'same_path';
  static const invalidOutput = 'invalid_output';
  static const durationMismatch = 'duration_mismatch';
  static const codecError = 'codec_error';
  static const unsupportedPlatform = 'unsupported_platform';
  static const lowBatteryTimeout = 'low_battery_timeout';
}

/// Supported on-device AAC-LC bitrate tiers (matching plan C6).
enum AacBitrateTier {
  high(320, 'AAC 320'),
  aac256(256, 'AAC 256'),
  aac192(192, 'AAC 192');

  const AacBitrateTier(this.kbps, this.label);

  final int kbps;
  final String label;

  static AacBitrateTier? fromKbps(int kbps) {
    for (final t in values) {
      if (t.kbps == kbps) return t;
    }
    return null;
  }
}

/// Cancellation token for [Transcoder.toAac].
///
/// Cancelling before a job starts prevents it from opening codecs or touching
/// disk; cancelling while active or paused for low battery immediately signals
/// the backend, cleans up any staged file, and leaves the input file intact.
class TranscodeCancel {
  bool _cancelled = false;
  final _listeners = <VoidCallback>[];

  bool get isCancelled => _cancelled;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    final snapshot = List<VoidCallback>.of(_listeners);
    _listeners.clear();
    for (final fn in snapshot) {
      try {
        fn();
      } catch (e) {
        debugPrint('TranscodeCancel listener failed: $e');
      }
    }
  }

  void addListener(VoidCallback listener) {
    if (_cancelled) {
      listener();
      return;
    }
    if (!_listeners.contains(listener)) {
      _listeners.add(listener);
    }
  }

  void removeListener(VoidCallback listener) {
    _listeners.remove(listener);
  }
}

/// Battery snapshot reported by the native side for low-battery pause checks.
class TranscodeBatteryStatus {
  const TranscodeBatteryStatus({
    required this.percent,
    required this.plugged,
    required this.powerSave,
    required this.isLow,
  });

  final int? percent;
  final bool plugged;
  final bool powerSave;
  final bool isLow;

  factory TranscodeBatteryStatus.fromMap(Map<Object?, Object?> map) {
    final pct = map['percent'];
    return TranscodeBatteryStatus(
      percent: pct is num ? pct.toInt() : null,
      plugged: map['plugged'] == true,
      powerSave: map['powerSave'] == true,
      isLow: map['isLow'] == true,
    );
  }
}

/// Result of a single [Transcoder.toAac] operation.
///
/// [Transcoder] never deletes the input file; the caller (C2 pipeline) only
/// removes the input after [ok] is `true`.
class TranscodeOutcome {
  const TranscodeOutcome({
    required this.ok,
    this.outputPath,
    this.durationMs,
    this.inputDurationMs,
    this.reason,
    this.code,
    this.cancelled = false,
  });

  const TranscodeOutcome.success({
    required String outputPath,
    required int durationMs,
    required int inputDurationMs,
  }) : this(
         ok: true,
         outputPath: outputPath,
         durationMs: durationMs,
         inputDurationMs: inputDurationMs,
       );

  const TranscodeOutcome.failure({
    required String reason,
    String? code,
    int? durationMs,
    int? inputDurationMs,
    bool cancelled = false,
  }) : this(
         ok: false,
         durationMs: durationMs,
         inputDurationMs: inputDurationMs,
         reason: reason,
         code: code,
         cancelled: cancelled,
       );

  const TranscodeOutcome.cancelled([
    String reason = 'Transcode cancelled.',
    int? inputDurationMs,
  ]) : this(
         ok: false,
         inputDurationMs: inputDurationMs,
         reason: reason,
         code: TranscodeErrorCode.cancelled,
         cancelled: true,
       );

  final bool ok;
  final String? outputPath;
  final int? durationMs;
  final int? inputDurationMs;
  final String? reason;
  final String? code;
  final bool cancelled;

  @override
  String toString() => ok
      ? 'TranscodeOutcome(ok: true, outputPath: $outputPath, '
            'durationMs: $durationMs, inputDurationMs: $inputDurationMs)'
      : 'TranscodeOutcome(ok: false, code: $code, cancelled: $cancelled, '
            'reason: $reason, durationMs: $durationMs, '
            'inputDurationMs: $inputDurationMs)';
}

/// Platform contract behind [Transcoder] (`MethodChannelTranscodeBackend` on
/// Android, `FakeTranscodeBackend` in tests).
abstract interface class TranscodeBackend {
  Future<TranscodeOutcome> toAac({
    required String jobId,
    required String inputPath,
    required String outputPath,
    required int kbps,
    required bool pauseOnLowBattery,
    required int lowBatteryFloor,
    required int durationToleranceMs,
    Duration? lowBatteryPauseTimeout,
    void Function(double fraction)? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
  });

  Future<bool> cancel(String jobId);

  Future<TranscodeBatteryStatus?> batteryStatus({
    int lowBatteryFloor = kTranscodeDefaultLowBatteryFloor,
  });
}

class _ActiveCallbacks {
  _ActiveCallbacks({this.onProgress, this.onPauseChanged});

  final void Function(double fraction)? onProgress;
  final void Function(bool paused, String? reason)? onPauseChanged;
}

/// Android `MethodChannel('mai_an/transcode')` implementation targeting
/// `TranscodeBridge.kt`.
class MethodChannelTranscodeBackend implements TranscodeBackend {
  MethodChannelTranscodeBackend({
    MethodChannel? channel,
    bool? isSupportedOverride,
  }) : _channel = channel ?? const MethodChannel(kTranscodeChannelName),
       _isSupportedOverride = isSupportedOverride;

  final MethodChannel _channel;
  final bool? _isSupportedOverride;
  final _callbacks = <String, _ActiveCallbacks>{};
  bool _handlerInstalled = false;

  bool get _isSupported =>
      _isSupportedOverride ?? (!kIsWeb && Platform.isAndroid);

  void _ensureHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    _channel.setMethodCallHandler(_onNativeCall);
  }

  Future<Object?> _onNativeCall(MethodCall call) async {
    final args = call.arguments;
    if (args is! Map) return null;
    final jobId = args['jobId']?.toString();
    if (jobId == null || jobId.isEmpty) return null;
    final cb = _callbacks[jobId];
    if (cb == null) return null;

    switch (call.method) {
      case 'progress':
        final raw = args['fraction'];
        if (raw is num) {
          cb.onProgress?.call(raw.toDouble().clamp(0.0, 1.0));
        }
      case 'pauseState':
        final paused = args['paused'] == true;
        final reason = args['reason']?.toString();
        cb.onPauseChanged?.call(paused, reason);
    }
    return null;
  }

  @override
  Future<TranscodeOutcome> toAac({
    required String jobId,
    required String inputPath,
    required String outputPath,
    required int kbps,
    required bool pauseOnLowBattery,
    required int lowBatteryFloor,
    required int durationToleranceMs,
    Duration? lowBatteryPauseTimeout,
    void Function(double fraction)? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
  }) async {
    if (!_isSupported) {
      return const TranscodeOutcome.failure(
        code: TranscodeErrorCode.unsupportedPlatform,
        reason: 'On-device MediaCodec AAC transcoding requires Android.',
      );
    }
    _ensureHandler();
    _callbacks[jobId] = _ActiveCallbacks(
      onProgress: onProgress,
      onPauseChanged: onPauseChanged,
    );
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>('toAac', {
        'jobId': jobId,
        'inputPath': inputPath,
        'outputPath': outputPath,
        'kbps': kbps,
        'pauseOnLowBattery': pauseOnLowBattery,
        'lowBatteryFloor': lowBatteryFloor,
        'durationToleranceMs': durationToleranceMs,
        if (lowBatteryPauseTimeout != null)
          'lowBatteryPauseTimeoutMs': lowBatteryPauseTimeout.inMilliseconds,
      });
      if (raw == null) {
        return const TranscodeOutcome.failure(
          code: TranscodeErrorCode.codecError,
          reason: 'Native transcoder returned an empty response.',
        );
      }
      return _parseOutcome(raw);
    } on MissingPluginException {
      return const TranscodeOutcome.failure(
        code: TranscodeErrorCode.unsupportedPlatform,
        reason: 'mai_an/transcode channel is not registered on this platform.',
      );
    } on PlatformException catch (e) {
      return TranscodeOutcome.failure(
        code: e.code.isNotEmpty ? e.code : TranscodeErrorCode.codecError,
        reason: e.message ?? 'Native transcoder failed (${e.code}).',
      );
    } catch (e) {
      return TranscodeOutcome.failure(
        code: TranscodeErrorCode.codecError,
        reason: 'Transcoder bridge error: $e',
      );
    } finally {
      _callbacks.remove(jobId);
    }
  }

  @override
  Future<bool> cancel(String jobId) async {
    if (!_isSupported) return false;
    try {
      return await _channel.invokeMethod<bool>('cancel', {'jobId': jobId}) ??
          false;
    } catch (_) {
      return false;
    }
  }

  @override
  Future<TranscodeBatteryStatus?> batteryStatus({
    int lowBatteryFloor = kTranscodeDefaultLowBatteryFloor,
  }) async {
    if (!_isSupported) return null;
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'batteryStatus',
        {'lowBatteryFloor': lowBatteryFloor},
      );
      if (raw == null) return null;
      return TranscodeBatteryStatus.fromMap(raw);
    } catch (_) {
      return null;
    }
  }

  static TranscodeOutcome _parseOutcome(Map<Object?, Object?> map) {
    final ok = map['ok'] == true;
    final outputPath = map['outputPath']?.toString();
    final durationMs = (map['durationMs'] as num?)?.toInt();
    final inputDurationMs = (map['inputDurationMs'] as num?)?.toInt();
    final reason = map['reason']?.toString();
    final code = map['code']?.toString();
    final cancelled =
        map['cancelled'] == true || code == TranscodeErrorCode.cancelled;

    if (ok) {
      if (outputPath == null ||
          outputPath.isEmpty ||
          durationMs == null ||
          durationMs <= 0 ||
          inputDurationMs == null ||
          inputDurationMs <= 0) {
        return TranscodeOutcome.failure(
          code: TranscodeErrorCode.invalidOutput,
          reason: 'Native transcoder returned incomplete output metadata.',
          durationMs: durationMs,
          inputDurationMs: inputDurationMs,
        );
      }
      return TranscodeOutcome.success(
        outputPath: outputPath,
        durationMs: durationMs,
        inputDurationMs: inputDurationMs,
      );
    }

    return TranscodeOutcome.failure(
      code:
          code ??
          (cancelled
              ? TranscodeErrorCode.cancelled
              : TranscodeErrorCode.codecError),
      reason: (reason != null && reason.isNotEmpty)
          ? reason
          : (cancelled ? 'Transcode cancelled.' : 'Transcode failed.'),
      durationMs: durationMs,
      inputDurationMs: inputDurationMs,
      cancelled: cancelled,
    );
  }
}

/// Injectable on-device audio transcoder (Search 5.2 C3).
///
/// Serializes all [toAac] requests strictly one file at a time, enforces
/// allowed bitrates (192/256/320 kbps), protects the input path from
/// overwrite or deletion, checks decoded output duration within 0.5 s before
/// reporting `ok`, and surfaces low-battery pause transitions via
/// [onPauseChanged].
class Transcoder {
  Transcoder({
    TranscodeBackend? backend,
    this.defaultPauseOnLowBattery = true,
    this.defaultLowBatteryFloor = kTranscodeDefaultLowBatteryFloor,
    this.durationToleranceMs = kTranscodeDurationToleranceMs,
    this.verifyInputOnDisk = true,
  }) : _backend = backend ?? MethodChannelTranscodeBackend();

  final TranscodeBackend _backend;
  final bool defaultPauseOnLowBattery;
  final int defaultLowBatteryFloor;
  final int durationToleranceMs;

  /// When true (the default), verifies [inputPath] exists and is non-empty
  /// before invoking the backend. Set false only in channel-only tests using
  /// virtual paths.
  final bool verifyInputOnDisk;

  Future<void> _serialTail = Future<void>.value();
  int _nextJobId = 0;

  /// Queries the device's current battery/saver state from the backend.
  Future<TranscodeBatteryStatus?> batteryStatus({int? lowBatteryFloor}) =>
      _backend.batteryStatus(
        lowBatteryFloor: lowBatteryFloor ?? defaultLowBatteryFloor,
      );

  /// Transcodes [inputPath] to AAC-LC (.m4a) at [outputPath].
  ///
  /// Never modifies or deletes [inputPath]. Returns [TranscodeOutcome] with
  /// `ok: true` only when the output decoded cleanly and matched the source
  /// duration within [durationToleranceMs] (default 500 ms).
  Future<TranscodeOutcome> toAac(
    String inputPath,
    String outputPath, {
    int kbps = kTranscodeDefaultKbps,
    void Function(double fraction)? onProgress,
    TranscodeCancel? cancel,
    void Function(bool paused, String? reason)? onPauseChanged,
    bool? pauseOnLowBattery,
    int? lowBatteryFloor,
    Duration? lowBatteryPauseTimeout,
  }) async {
    if (cancel?.isCancelled == true) {
      return const TranscodeOutcome.cancelled(
        'Transcode cancelled before starting.',
      );
    }

    if (!kTranscodeAllowedKbps.contains(kbps)) {
      return TranscodeOutcome.failure(
        code: TranscodeErrorCode.unsupportedBitrate,
        reason:
            'Unsupported AAC bitrate $kbps kbps (supported: 192, 256, 320).',
      );
    }

    final src = inputPath.trim();
    final dst = outputPath.trim();
    if (src.isEmpty || dst.isEmpty) {
      return const TranscodeOutcome.failure(
        code: TranscodeErrorCode.inputMissing,
        reason: 'Both inputPath and outputPath are required.',
      );
    }

    if (_samePath(src, dst)) {
      return const TranscodeOutcome.failure(
        code: TranscodeErrorCode.samePath,
        reason:
            'Output path must differ from input path so input is never overwritten.',
      );
    }

    if (verifyInputOnDisk) {
      final inputFile = File(src);
      if (!inputFile.existsSync() || inputFile.lengthSync() <= 0) {
        return TranscodeOutcome.failure(
          code: TranscodeErrorCode.inputMissing,
          reason: 'Input audio file is missing or empty: $src',
        );
      }
    }

    final jobId = 'tc-${++_nextJobId}';
    final effectivePause = pauseOnLowBattery ?? defaultPauseOnLowBattery;
    final effectiveFloor = (lowBatteryFloor ?? defaultLowBatteryFloor).clamp(
      0,
      95,
    );

    // Queue strictly one file at a time (FIFO). If cancelled while waiting
    // behind another job, resolve immediately without waiting for the active
    // job to finish.
    final prevTurn = _serialTail;
    final myTurnDone = Completer<void>();
    _serialTail = myTurnDone.future;

    final waitCanceled = Completer<void>();
    void onQueuedCancel() {
      if (!waitCanceled.isCompleted) waitCanceled.complete();
    }

    cancel?.addListener(onQueuedCancel);
    var cancelledWhileQueued = false;
    try {
      await Future.any<void>([prevTurn, waitCanceled.future]);
      if (cancel?.isCancelled == true) {
        cancelledWhileQueued = true;
      }
    } finally {
      cancel?.removeListener(onQueuedCancel);
    }

    if (cancelledWhileQueued) {
      // Hold our queue slot open until the predecessor finishes so the next
      // queued job still does not overlap with it.
      unawaited(
        prevTurn.whenComplete(() {
          if (!myTurnDone.isCompleted) myTurnDone.complete();
        }),
      );
      return const TranscodeOutcome.cancelled(
        'Transcode cancelled while queued.',
      );
    }

    void onActiveCancel() {
      unawaited(_backend.cancel(jobId));
    }

    cancel?.addListener(onActiveCancel);
    try {
      if (cancel?.isCancelled == true) {
        return const TranscodeOutcome.cancelled(
          'Transcode cancelled before starting.',
        );
      }

      if (verifyInputOnDisk) {
        final inputFile = File(src);
        if (!inputFile.existsSync() || inputFile.lengthSync() <= 0) {
          return TranscodeOutcome.failure(
            code: TranscodeErrorCode.inputMissing,
            reason: 'Input audio file is missing or empty: $src',
          );
        }
      }

      final outcome = await _backend.toAac(
        jobId: jobId,
        inputPath: src,
        outputPath: dst,
        kbps: kbps,
        pauseOnLowBattery: effectivePause,
        lowBatteryFloor: effectiveFloor,
        durationToleranceMs: durationToleranceMs,
        lowBatteryPauseTimeout: lowBatteryPauseTimeout,
        onProgress: onProgress == null
            ? null
            : (f) => onProgress(f.clamp(0.0, 1.0)),
        onPauseChanged: onPauseChanged,
      );

      return _enforceContract(outcome);
    } finally {
      cancel?.removeListener(onActiveCancel);
      if (!myTurnDone.isCompleted) myTurnDone.complete();
    }
  }

  TranscodeOutcome _enforceContract(TranscodeOutcome outcome) {
    if (!outcome.ok) return outcome;
    final outPath = outcome.outputPath;
    final outMs = outcome.durationMs;
    final inMs = outcome.inputDurationMs;
    if (outPath == null ||
        outPath.isEmpty ||
        outMs == null ||
        outMs <= 0 ||
        inMs == null ||
        inMs <= 0) {
      return TranscodeOutcome.failure(
        code: TranscodeErrorCode.invalidOutput,
        reason: 'Transcoder did not return a valid output path and duration.',
        durationMs: outMs,
        inputDurationMs: inMs,
      );
    }
    if ((outMs - inMs).abs() > durationToleranceMs) {
      return TranscodeOutcome.failure(
        code: TranscodeErrorCode.durationMismatch,
        reason:
            'Output duration (${outMs}ms) differs from input (${inMs}ms) '
            'by more than ${durationToleranceMs}ms.',
        durationMs: outMs,
        inputDurationMs: inMs,
      );
    }
    return outcome;
  }

  static bool _samePath(String a, String b) {
    final normA = _normalizePath(a);
    final normB = _normalizePath(b);
    if (normA == normB) return true;
    try {
      final fA = File(a);
      final fB = File(b);
      if (fA.existsSync() && fB.existsSync()) {
        return fA.resolveSymbolicLinksSync() == fB.resolveSymbolicLinksSync();
      }
    } catch (_) {}
    return false;
  }

  static String _normalizePath(String p) =>
      File(p).absolute.uri.normalizePath().path;
}

/// Optional adapter binding a [Transcoder.toAac] call to the app's existing
/// [ProgressNotifier] / `LibraryTaskService` foreground-service hook (e.g. for
/// standalone conversions or C2 progress/pause reporting).
class TranscodeProgressHook {
  TranscodeProgressHook(
    this.notifier, {
    required this.itemLabel,
    TranscodeCancel? cancel,
  }) : cancel = cancel ?? TranscodeCancel() {
    notifier.setCancelHandler(this.cancel.cancel);
  }

  final ProgressNotifier notifier;
  final String itemLabel;
  final TranscodeCancel cancel;

  int _lastPercent = 0;

  void onProgress(double fraction) {
    final pct = (fraction.clamp(0.0, 1.0) * 100).round();
    _lastPercent = pct;
    notifier.update(pct, 100, 'Converting $itemLabel ($pct%)');
  }

  void onPauseChanged(bool paused, String? reason) {
    if (paused) {
      notifier.stage('Paused (low battery) · $itemLabel');
    } else {
      notifier.update(
        _lastPercent,
        100,
        'Converting $itemLabel ($_lastPercent%)',
      );
    }
  }
}
