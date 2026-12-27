import 'dart:async';
import 'dart:io';

import 'transcoder.dart';

/// Recorded invocation made against [FakeTranscodeBackend].
class FakeTranscodeCall {
  const FakeTranscodeCall({
    required this.jobId,
    required this.inputPath,
    required this.outputPath,
    required this.kbps,
    required this.pauseOnLowBattery,
    required this.lowBatteryFloor,
    required this.durationToleranceMs,
    this.quickCheck = false,
  });

  final String jobId;
  final String inputPath;
  final String outputPath;
  final int kbps;
  final bool pauseOnLowBattery;
  final int lowBatteryFloor;
  final int durationToleranceMs;
  final bool quickCheck;
}

/// Result produced by a custom [FakeTranscodeEncoder] writing into [stagedPath].
class FakeEncodedFile {
  const FakeEncodedFile({
    required this.inputDurationMs,
    required this.outputDurationMs,
    this.decodable = true,
    this.failureReason,
    this.failureCode,
  });

  final int inputDurationMs;
  final int outputDurationMs;
  final bool decodable;
  final String? failureReason;
  final String? failureCode;
}

typedef FakeTranscodeEncoder =
    Future<FakeEncodedFile> Function({
      required String jobId,
      required String inputPath,
      required String stagedPath,
      required int kbps,
      required bool Function() isCancelled,
      required void Function(double fraction) emitProgress,
    });

typedef FakeOutputVerifier =
    Future<({bool decodable, int? durationMs, String? reason})> Function(
      String stagedPath,
    );

/// Deterministic [TranscodeBackend] fake for unit and C2 integration tests.
///
/// Mirrors `TranscodeBridge.kt`'s contract faithfully:
/// - Writes into a sibling staged `.part.m4a` file first.
/// - Verifies decodability and duration within [durationToleranceMs] before
///   atomically renaming into `outputPath`.
/// - Deletes the staged file on failure, invalid output, duration mismatch,
///   or cancellation, and never touches `inputPath`.
/// - Simulates low-battery pause/resume and mid-flight cancellation.
class FakeTranscodeBackend implements TranscodeBackend {
  FakeTranscodeBackend({
    this.encoder,
    this.verifier,
    this.defaultInputDurationMs = 10_000,
    this.defaultOutputDurationMs = 10_000,
    this.defaultDecodable = true,
    this.progressSteps = const [0.0, 0.5, 0.96],
    this.battery = const TranscodeBatteryStatus(
      percent: 80,
      plugged: false,
      powerSave: false,
      isLow: false,
    ),
    this.capabilitiesOverride,
    this.onJobStarted,
    this.stageGate,
  });

  /// Optional encoder hook (tests can supply a real ffmpeg/ffprobe encoder or
  /// a synthetic byte writer).
  FakeTranscodeEncoder? encoder;

  /// Optional verifier hook inspecting the staged file before promotion.
  FakeOutputVerifier? verifier;

  int defaultInputDurationMs;
  int defaultOutputDurationMs;
  bool defaultDecodable;
  List<double> progressSteps;
  TranscodeBatteryStatus battery;
  TranscodeCapabilities? capabilitiesOverride;

  /// Fires once a job begins executing inside the fake backend.
  void Function(FakeTranscodeCall call)? onJobStarted;

  /// Optional per-job gate that pauses execution mid-transcode until completed.
  Completer<void>? Function(FakeTranscodeCall call)? stageGate;

  final calls = <FakeTranscodeCall>[];
  final cancelledJobIds = <String>{};
  int activeCount = 0;
  int maxConcurrentObserved = 0;

  Completer<void>? _batteryWaiter;
  final _activeJobs = <String, _FakeJobState>{};

  /// Updates simulated battery state and wakes any paused job if no longer low.
  void setBattery(TranscodeBatteryStatus next) {
    battery = next;
    if (!next.isLow && _batteryWaiter != null && !_batteryWaiter!.isCompleted) {
      _batteryWaiter!.complete();
      _batteryWaiter = null;
    }
  }

  @override
  Future<TranscodeBatteryStatus?> batteryStatus({
    int lowBatteryFloor = kTranscodeDefaultLowBatteryFloor,
  }) async => battery;

  @override
  Future<TranscodeCapabilities> capabilities() async =>
      capabilitiesOverride ??
      TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true);

  @override
  Future<bool> cancel(String jobId) async {
    cancelledJobIds.add(jobId);
    final active = _activeJobs[jobId];
    if (active != null) {
      active.cancelled = true;
      if (!active.cancelSignal.isCompleted) active.cancelSignal.complete();
      return true;
    }
    return false;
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
    final call = FakeTranscodeCall(
      jobId: jobId,
      inputPath: inputPath,
      outputPath: outputPath,
      kbps: kbps,
      pauseOnLowBattery: pauseOnLowBattery,
      lowBatteryFloor: lowBatteryFloor,
      durationToleranceMs: durationToleranceMs,
      quickCheck: quickCheck,
    );
    calls.add(call);

    final state = _FakeJobState(cancelled: cancelledJobIds.contains(jobId));
    _activeJobs[jobId] = state;
    activeCount++;
    if (activeCount > maxConcurrentObserved) {
      maxConcurrentObserved = activeCount;
    }

    final outFile = File(outputPath);
    final parent = outFile.parent;
    if (!parent.existsSync()) {
      parent.createSync(recursive: true);
    }
    final safeId = jobId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final stagedFile = File(
      '${parent.path}/.${outFile.uri.pathSegments.last}.$safeId.part.m4a',
    );
    var promoted = false;
    var currentlyPaused = false;

    Future<bool> waitBatteryGate() async {
      if (state.cancelled) return false;
      if (!pauseOnLowBattery || lowBatteryFloor <= 0) return true;
      if (!_isBatteryLow(lowBatteryFloor)) return true;

      currentlyPaused = true;
      onPauseChanged?.call(
        true,
        battery.powerSave ? 'battery_saver' : 'low_battery',
      );
      while (!state.cancelled && _isBatteryLow(lowBatteryFloor)) {
        final waiter = _batteryWaiter ??= Completer<void>();
        final racers = <Future<void>>[waiter.future, state.cancelSignal.future];
        var timedOut = false;
        if (lowBatteryPauseTimeout != null) {
          racers.add(
            Future<void>.delayed(lowBatteryPauseTimeout).then((_) {
              timedOut = true;
            }),
          );
        }
        await Future.any<void>(racers);
        if (timedOut && !state.cancelled && _isBatteryLow(lowBatteryFloor)) {
          return false;
        }
      }
      if (state.cancelled) return false;
      currentlyPaused = false;
      onPauseChanged?.call(false, null);
      return true;
    }

    try {
      onJobStarted?.call(call);

      if (state.cancelled) {
        return const TranscodeOutcome.cancelled();
      }

      if (!await waitBatteryGate()) {
        if (state.cancelled) {
          return const TranscodeOutcome.cancelled(
            'Transcode cancelled while paused for low battery.',
          );
        }
        return const TranscodeOutcome.failure(
          code: TranscodeErrorCode.lowBatteryTimeout,
          reason: 'Paused for low battery longer than timeout.',
        );
      }

      final gate = stageGate?.call(call);
      if (gate != null) {
        await Future.any<void>([gate.future, state.cancelSignal.future]);
        if (state.cancelled) {
          return const TranscodeOutcome.cancelled();
        }
        if (!await waitBatteryGate()) {
          if (state.cancelled) {
            return const TranscodeOutcome.cancelled(
              'Transcode cancelled while paused for low battery.',
            );
          }
          return const TranscodeOutcome.failure(
            code: TranscodeErrorCode.lowBatteryTimeout,
            reason: 'Paused for low battery longer than timeout.',
          );
        }
      }

      late final FakeEncodedFile encoded;
      if (encoder != null) {
        encoded = await encoder!(
          jobId: jobId,
          inputPath: inputPath,
          stagedPath: stagedFile.path,
          kbps: kbps,
          isCancelled: () => state.cancelled,
          emitProgress: (f) => onProgress?.call(f.clamp(0.0, 1.0)),
        );
      } else {
        for (final step in progressSteps) {
          if (state.cancelled) {
            return const TranscodeOutcome.cancelled();
          }
          onProgress?.call(step.clamp(0.0, 1.0));
          await Future<void>.delayed(Duration.zero);
        }
        if (defaultDecodable) {
          stagedFile.writeAsBytesSync(
            'FAKE_AAC_${kbps}K_${defaultOutputDurationMs}MS'.codeUnits,
            flush: true,
          );
        } else {
          stagedFile.writeAsBytesSync(const [
            0x00,
            0xFF,
            0x13,
            0x37,
          ], flush: true);
        }
        encoded = FakeEncodedFile(
          inputDurationMs: defaultInputDurationMs,
          outputDurationMs: defaultOutputDurationMs,
          decodable: defaultDecodable,
        );
      }

      if (state.cancelled) {
        return TranscodeOutcome.cancelled(
          'Transcode cancelled.',
          encoded.inputDurationMs > 0 ? encoded.inputDurationMs : null,
        );
      }

      if (encoded.failureReason != null) {
        return TranscodeOutcome.failure(
          code: encoded.failureCode ?? TranscodeErrorCode.codecError,
          reason: encoded.failureReason!,
          durationMs: encoded.outputDurationMs > 0
              ? encoded.outputDurationMs
              : null,
          inputDurationMs: encoded.inputDurationMs > 0
              ? encoded.inputDurationMs
              : null,
        );
      }

      if (!stagedFile.existsSync() || stagedFile.lengthSync() <= 0) {
        return TranscodeOutcome.failure(
          code: TranscodeErrorCode.invalidOutput,
          reason: 'Staged AAC output file is missing or empty.',
          inputDurationMs: encoded.inputDurationMs,
        );
      }

      var verifiedDecodable = encoded.decodable;
      var verifiedDurationMs = encoded.outputDurationMs;
      String? verifyReason;

      if (verifier != null) {
        final v = await verifier!(stagedFile.path);
        verifiedDecodable = v.decodable;
        if (v.durationMs != null) verifiedDurationMs = v.durationMs!;
        verifyReason = v.reason;
      }

      if (!verifiedDecodable) {
        return TranscodeOutcome.failure(
          code: TranscodeErrorCode.invalidOutput,
          reason: verifyReason ?? 'Staged AAC output failed decode check.',
          inputDurationMs: encoded.inputDurationMs,
        );
      }

      if (encoded.inputDurationMs <= 0 ||
          verifiedDurationMs <= 0 ||
          (verifiedDurationMs - encoded.inputDurationMs).abs() >
              durationToleranceMs) {
        return TranscodeOutcome.failure(
          code: TranscodeErrorCode.durationMismatch,
          reason:
              'Output duration (${verifiedDurationMs}ms) differs from input '
              '(${encoded.inputDurationMs}ms) by more than '
              '${durationToleranceMs}ms.',
          durationMs: verifiedDurationMs,
          inputDurationMs: encoded.inputDurationMs,
        );
      }

      if (state.cancelled) {
        return TranscodeOutcome.cancelled(
          'Transcode cancelled before finalizing output.',
          encoded.inputDurationMs,
        );
      }

      stagedFile.renameSync(outputPath);
      promoted = true;
      onProgress?.call(1.0);

      return TranscodeOutcome.success(
        outputPath: outputPath,
        durationMs: verifiedDurationMs,
        inputDurationMs: encoded.inputDurationMs,
      );
    } finally {
      if (currentlyPaused) {
        onPauseChanged?.call(false, null);
      }
      if (!promoted && stagedFile.existsSync()) {
        try {
          stagedFile.deleteSync();
        } catch (_) {}
      }
      _activeJobs.remove(jobId);
      activeCount--;
    }
  }

  bool _isBatteryLow(int floor) {
    if (battery.plugged) return false;
    if (battery.isLow) return true;
    if (battery.powerSave) return true;
    final pct = battery.percent;
    return pct != null && pct <= floor;
  }
}

class _FakeJobState {
  _FakeJobState({required this.cancelled});

  bool cancelled;
  final cancelSignal = Completer<void>();
}
