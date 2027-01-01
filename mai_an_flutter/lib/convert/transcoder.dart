import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/formats.dart' show FormatProfile;

import '../core/progress_notify.dart';

/// Whether on-device phone AAC transcoding is supported on this OS
/// (Android MediaCodec or iOS AudioToolbox).
bool get isLocalPhoneTranscoderSupported =>
    !kIsWeb && (Platform.isAndroid || Platform.isIOS);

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

/// Truthful on-device audio format conversion capabilities for the current
/// platform (Android MediaCodec or iOS AudioToolbox).
class TranscodeCapabilities {
  const TranscodeCapabilities({
    required this.platform,
    required this.supportsAacLc,
    required this.aacBitratesKbps,
    required this.supportsFlacDecode,
    required this.supportsFlacEncode,
    this.supportsAacVbr = false,
    this.supportsAlacEncode = false,
    this.maxAacSampleRate = 48_000,
    this.flacEncodeConstraint,
  });

  final String platform;
  final bool supportsAacLc;
  final Set<int> aacBitratesKbps;
  final bool supportsAacVbr;
  final bool supportsFlacDecode;
  final bool supportsFlacEncode;
  final bool supportsAlacEncode;
  final int maxAacSampleRate;
  final String? flacEncodeConstraint;

  /// Synchronous baseline capabilities for the current platform (or explicit
  /// overrides in tests).
  factory TranscodeCapabilities.forPlatform({bool? isAndroid, bool? isIOS}) {
    final ios = isIOS ?? (!kIsWeb && Platform.isIOS);
    final android = isAndroid ?? (!kIsWeb && Platform.isAndroid);
    if (ios) {
      return const TranscodeCapabilities(
        platform: 'ios',
        supportsAacLc: true,
        aacBitratesKbps: kTranscodeAllowedKbps,
        supportsAacVbr: false,
        supportsFlacDecode: true,
        supportsFlacEncode: false,
        supportsAlacEncode: true,
        maxAacSampleRate: 48_000,
        flacEncodeConstraint:
            'Local 16-bit FLAC encoding is not enabled on mai_an/transcode; Companion converts CD 16-bit FLAC and iPhone keeps hi-res lossless as-is.',
      );
    }
    if (android) {
      return const TranscodeCapabilities(
        platform: 'android',
        supportsAacLc: true,
        aacBitratesKbps: kTranscodeAllowedKbps,
        supportsAacVbr: false,
        supportsFlacDecode: true,
        supportsFlacEncode: false,
        supportsAlacEncode: false,
        maxAacSampleRate: 48_000,
        flacEncodeConstraint:
            'Android MediaCodec has no built-in 16-bit FLAC encoder/resampler.',
      );
    }
    return const TranscodeCapabilities(
      platform: 'other',
      supportsAacLc: false,
      aacBitratesKbps: <int>{},
      supportsAacVbr: false,
      supportsFlacDecode: false,
      supportsFlacEncode: false,
      supportsAlacEncode: false,
      maxAacSampleRate: 48_000,
      flacEncodeConstraint:
          'On-device mobile transcoding requires Android or iOS.',
    );
  }

  factory TranscodeCapabilities.fromMap(Map<Object?, Object?> map) {
    final rawBitrates = map['aacBitratesKbps'];
    final bitrates = <int>{};
    if (rawBitrates is List) {
      for (final item in rawBitrates) {
        if (item is num) bitrates.add(item.toInt());
      }
    }
    final constraint = map['flacEncodeConstraint']?.toString();
    return TranscodeCapabilities(
      platform: map['platform']?.toString() ?? 'other',
      supportsAacLc: map['supportsAacLc'] == true,
      aacBitratesKbps: Set<int>.unmodifiable(bitrates),
      supportsAacVbr: map['supportsAacVbr'] == true,
      supportsFlacDecode: map['supportsFlacDecode'] == true,
      supportsFlacEncode: map['supportsFlacEncode'] == true,
      supportsAlacEncode: map['supportsAlacEncode'] == true,
      maxAacSampleRate: (map['maxAacSampleRate'] as num?)?.toInt() ?? 48_000,
      flacEncodeConstraint: (constraint != null && constraint.isNotEmpty)
          ? constraint
          : null,
    );
  }

  /// Whether this device can transcode audio locally into [profile].
  ///
  /// Non-transcoding profiles ([FormatProfile.original], [FormatProfile.hiRes])
  /// return `false` because they pass through untouched.
  bool canEncodeLocally(FormatProfile profile) {
    if (!profile.transcodes || profile.byComputer) return false;
    if (profile == FormatProfile.cd) return supportsFlacEncode;
    if (profile == FormatProfile.aacVbr) return supportsAacVbr;
    final kbps = profile.bitrateKbps;
    return supportsAacLc && kbps != null && aacBitratesKbps.contains(kbps);
  }

  /// Whether [profile] is selectable as a per-device "Keep files here as"
  /// rule (including lossless choices that pass through or convert on Companion).
  bool supportsDeviceFormat(FormatProfile profile) =>
      FormatProfile.deviceFormats.contains(profile);

  /// Truthful constraint label when [profile] cannot be encoded locally on
  /// this device, or `null` when fully supported locally (or pass-through).
  String? localConstraintLabel(FormatProfile profile) {
    if (!profile.transcodes) return null;
    if (canEncodeLocally(profile)) return null;
    if (profile == FormatProfile.cd) {
      return platform == 'ios'
          ? 'Converted by Companion; iPhone keeps hi-res lossless as-is'
          : 'Converted by Companion; phone keeps hi-res lossless as-is';
    }
    return 'Available on a computer';
  }

  /// Truthful disabled/why reason for library "Convert copies" menus.
  String? libraryConversionWhy(FormatProfile profile, {required bool hasHost}) {
    if (hasHost) return null;
    if (canEncodeLocally(profile)) return null;
    if (profile == FormatProfile.cd) {
      return platform == 'ios'
          ? 'Available on a computer (CD 16-bit FLAC converts on Companion)'
          : 'Available on a computer';
    }
    return 'Available on a computer';
  }

  /// Truthful subtitle for the per-device "Keep files here as" picker.
  String deviceOptionSubtitle(FormatProfile profile) {
    if (!profile.transcodes) return profile.subtitle;
    if (canEncodeLocally(profile)) return profile.subtitle;
    if (profile == FormatProfile.cd) {
      return platform == 'ios'
          ? '16-bit FLAC (Companion converts hi-res; iPhone keeps lossless as-is)'
          : '16-bit FLAC (Companion converts hi-res; phone keeps lossless as-is)';
    }
    return '${profile.subtitle} (made by a computer)';
  }

  /// Truthful subtitle for download quality sheets.
  String localConversionSubtitle(
    FormatProfile profile, {
    Iterable<String> sources = const [],
  }) {
    final base = profile.subtitleForSources(sources);
    if (profile == FormatProfile.cd &&
        !supportsFlacEncode &&
        sources.any((s) => s.trim().toLowerCase() == 'soulseek')) {
      return platform == 'ios'
          ? '16-bit FLAC (hi-res kept lossless on iPhone)'
          : '16-bit FLAC (hi-res kept lossless on phone)';
    }
    return base;
  }

  /// Plain-language note surfaced when a lossless file could not be converted
  /// to [FormatProfile.cd] locally on this device.
  String? localSkipNote(FormatProfile profile) {
    if (profile == FormatProfile.cd && !supportsFlacEncode) {
      return platform == 'ios'
          ? 'Kept lossless as-is: CD 16-bit FLAC conversion runs on Companion'
          : 'Kept lossless as-is: this phone has no FLAC resampler';
    }
    if (profile.transcodes && !canEncodeLocally(profile)) {
      return 'Kept as-is: ${profile.shortLabel} conversion is only available on a computer';
    }
    return null;
  }
}

/// Platform contract behind [Transcoder] (`MethodChannelTranscodeBackend` on
/// Android/iOS, `FakeTranscodeBackend` in tests).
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
    bool quickCheck = false,
    void Function(double fraction)? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
  });

  Future<bool> cancel(String jobId);

  Future<TranscodeBatteryStatus?> batteryStatus({
    int lowBatteryFloor = kTranscodeDefaultLowBatteryFloor,
  });

  Future<TranscodeCapabilities> capabilities();
}

class _ActiveCallbacks {
  _ActiveCallbacks({this.onProgress, this.onPauseChanged});

  final void Function(double fraction)? onProgress;
  final void Function(bool paused, String? reason)? onPauseChanged;
}

/// Android/iOS `MethodChannel('mai_an/transcode')` implementation targeting
/// `TranscodeBridge.kt` (Android) and `TranscodeBridge.swift` (iOS).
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
      _isSupportedOverride ?? isLocalPhoneTranscoderSupported;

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
    bool quickCheck = false,
    void Function(double fraction)? onProgress,
    void Function(bool paused, String? reason)? onPauseChanged,
  }) async {
    if (!_isSupported) {
      return const TranscodeOutcome.failure(
        code: TranscodeErrorCode.unsupportedPlatform,
        reason: 'On-device AAC transcoding requires Android or iOS.',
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
        if (quickCheck) 'verify': 'container',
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

  @override
  Future<TranscodeCapabilities> capabilities() async {
    if (!_isSupported) {
      return TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: false);
    }
    try {
      final raw = await _channel.invokeMapMethod<Object?, Object?>(
        'capabilities',
      );
      if (raw != null) {
        return TranscodeCapabilities.fromMap(raw);
      }
    } catch (_) {
      // Older native bridge (e.g. Android without `capabilities` method):
      // fall back to truthful static platform baseline.
    }
    return TranscodeCapabilities.forPlatform();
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

  /// The one the app uses: one native handler and one job queue, shared by
  /// downloads and the computer's streams (two would take each other's
  /// progress calls).
  static final shared = Transcoder();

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

  /// Queries truthful on-device format conversion capabilities from the
  /// native bridge (falling back to platform baseline if unavailable).
  Future<TranscodeCapabilities> capabilities() => _backend.capabilities();

  /// Transcodes [inputPath] to AAC-LC (.m4a) at [outputPath].
  ///
  /// Never modifies or deletes [inputPath]. Returns [TranscodeOutcome] with
  /// `ok: true` only when the output decoded cleanly and matched the source
  /// duration within [durationToleranceMs] (default 500 ms).
  ///
  /// [quickCheck], for a passing copy that replaces nothing: Android checks
  /// the length the written file gives, without decoding all of it again.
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
    bool quickCheck = false,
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
        quickCheck: quickCheck,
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
