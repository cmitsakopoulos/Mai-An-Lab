import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/convert/convert.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:maian_native/maian_native.dart' show NotificationAction;

class _FakeNotificationBridge implements NotificationBridge {
  final progressCalls = <Map<String, Object?>>[];
  final actionsController = StreamController<NotificationAction>.broadcast();

  @override
  Stream<NotificationAction> get actions => actionsController.stream;

  @override
  Future<void> showProgress({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
    Map<String, Object?> look = const {},
  }) async {
    progressCalls.add({
      'job': job,
      'title': title,
      'content': content,
      'progress': progress,
      'total': total,
      'done': done,
      'cancellable': cancellable,
    });
  }

  @override
  Future<void> showAlert({
    required String key,
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String icon = '',
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  }) async {}

  @override
  Future<void> cancelAlert(String key) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  File makeInput(String name, [String contents = 'FLAC_SOURCE_BYTES']) {
    final f = File('${tempDir.path}/$name');
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(contents, flush: true);
    return f;
  }

  List<String> partFiles(Directory dir) => dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((f) => f.path.endsWith('.part.m4a'))
      .map((f) => f.path)
      .toList();

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('maian_convert_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  group('Transcoder tiers, validation and input survival', () {
    test(
      'encodes at default 320 kbps and all allowed tiers (192, 256, 320)',
      () async {
        final backend = FakeTranscodeBackend(
          defaultInputDurationMs: 12_000,
          defaultOutputDurationMs: 11_980,
        );
        final transcoder = Transcoder(backend: backend);
        final input = makeInput('track.flac');

        // Default kbps = 320
        final outDefault = '${tempDir.path}/out_default.m4a';
        final progress = <double>[];
        final rDefault = await transcoder.toAac(
          input.path,
          outDefault,
          onProgress: progress.add,
        );
        expect(rDefault.ok, isTrue);
        expect(rDefault.outputPath, outDefault);
        expect(rDefault.durationMs, 11_980);
        expect(rDefault.inputDurationMs, 12_000);
        expect(rDefault.reason, isNull);
        expect(rDefault.cancelled, isFalse);
        expect(File(outDefault).existsSync(), isTrue);
        expect(backend.calls.single.kbps, 320);
        expect(progress, isNotEmpty);
        expect(progress.last, 1.0);
        expect(partFiles(tempDir), isEmpty);

        // Explicitly test 256 and 192 kbps tiers.
        for (final kbps in [256, 192]) {
          final outPath = '${tempDir.path}/out_$kbps.m4a';
          final r = await transcoder.toAac(input.path, outPath, kbps: kbps);
          expect(r.ok, isTrue);
          expect(File(outPath).existsSync(), isTrue);
          expect(backend.calls.last.kbps, kbps);
        }

        // Input file is NEVER deleted or modified by C3.
        expect(input.existsSync(), isTrue);
        expect(input.readAsStringSync(), 'FLAC_SOURCE_BYTES');
      },
    );

    test('rejects bitrates below 192 kbps or outside allowed tiers', () async {
      final backend = FakeTranscodeBackend();
      final transcoder = Transcoder(backend: backend);
      final input = makeInput('song.flac');

      for (final bad in [-1, 0, 64, 128, 160, 191, 200, 321, 512]) {
        final out = '${tempDir.path}/bad_$bad.m4a';
        final r = await transcoder.toAac(input.path, out, kbps: bad);
        expect(r.ok, isFalse, reason: 'kbps=$bad must fail');
        expect(r.code, TranscodeErrorCode.unsupportedBitrate);
        expect(r.outputPath, isNull);
        expect(File(out).existsSync(), isFalse);
      }
      expect(backend.calls, isEmpty);
      expect(input.existsSync(), isTrue);
    });

    test(
      'rejects missing/empty input and identical input/output paths',
      () async {
        final backend = FakeTranscodeBackend();
        final transcoder = Transcoder(backend: backend);

        final missing = await transcoder.toAac(
          '${tempDir.path}/does_not_exist.flac',
          '${tempDir.path}/out.m4a',
        );
        expect(missing.ok, isFalse);
        expect(missing.code, TranscodeErrorCode.inputMissing);

        final empty = makeInput('empty.flac', '');
        final emptyRes = await transcoder.toAac(
          empty.path,
          '${tempDir.path}/empty_out.m4a',
        );
        expect(emptyRes.ok, isFalse);
        expect(emptyRes.code, TranscodeErrorCode.inputMissing);

        final input = makeInput('keep_me.flac');
        final sameRes = await transcoder.toAac(input.path, input.path);
        expect(sameRes.ok, isFalse);
        expect(sameRes.code, TranscodeErrorCode.samePath);
        expect(input.readAsStringSync(), 'FLAC_SOURCE_BYTES');

        // Normalized relative-segment equivalence must also be caught.
        final dotSame = await transcoder.toAac(
          input.path,
          '${tempDir.path}/sub/../keep_me.flac',
        );
        expect(dotSame.ok, isFalse);
        expect(dotSame.code, TranscodeErrorCode.samePath);
        expect(backend.calls, isEmpty);
      },
    );
  });

  group('Staging, verification and duration tolerance (0.5 s)', () {
    test(
      'accepts duration drift up to +/- 500 ms and rejects > 500 ms',
      () async {
        final input = makeInput('dur.flac');

        for (final delta in [0, 500, -500]) {
          final backend = FakeTranscodeBackend(
            defaultInputDurationMs: 10_000,
            defaultOutputDurationMs: 10_000 + delta,
          );
          final transcoder = Transcoder(backend: backend);
          final out = '${tempDir.path}/ok_$delta.m4a';
          final r = await transcoder.toAac(input.path, out);
          expect(r.ok, isTrue, reason: 'delta=$delta ms should pass');
          expect(File(out).existsSync(), isTrue);
        }

        for (final delta in [501, -501, -9999]) {
          final backend = FakeTranscodeBackend(
            defaultInputDurationMs: 10_000,
            defaultOutputDurationMs: (10_000 + delta).clamp(1, 999_999),
          );
          final transcoder = Transcoder(backend: backend);
          final out = '${tempDir.path}/fail_$delta.m4a';
          final r = await transcoder.toAac(input.path, out);
          expect(r.ok, isFalse, reason: 'delta=$delta ms should fail');
          expect(r.code, TranscodeErrorCode.durationMismatch);
          expect(r.outputPath, isNull);
          expect(r.inputDurationMs, 10_000);
          expect(File(out).existsSync(), isFalse);
          expect(partFiles(tempDir), isEmpty);
        }

        expect(input.existsSync(), isTrue);
        expect(input.readAsStringSync(), 'FLAC_SOURCE_BYTES');
      },
    );

    test(
      'invalid/undecodable staged output is discarded and input survives',
      () async {
        final input = makeInput('corrupt_check.flac');
        final outPath = '${tempDir.path}/corrupt_out.m4a';
        String? observedStagedPath;

        final backend = FakeTranscodeBackend(
          defaultDecodable: false,
          verifier: (stagedPath) async {
            observedStagedPath = stagedPath;
            expect(File(stagedPath).existsSync(), isTrue);
            expect(File(outPath).existsSync(), isFalse);
            return (
              decodable: false,
              durationMs: null,
              reason: 'Decoder rejected corrupt AAC stream',
            );
          },
        );
        final transcoder = Transcoder(backend: backend);

        final r = await transcoder.toAac(input.path, outPath);
        expect(r.ok, isFalse);
        expect(r.code, TranscodeErrorCode.invalidOutput);
        expect(r.reason, contains('corrupt AAC'));
        expect(r.outputPath, isNull);
        expect(observedStagedPath, isNotNull);
        expect(File(observedStagedPath!).existsSync(), isFalse);
        expect(File(outPath).existsSync(), isFalse);
        expect(input.existsSync(), isTrue);
        expect(input.readAsStringSync(), 'FLAC_SOURCE_BYTES');
      },
    );

    test(
      'Dart enforces duration check even if a backend erroneously reports ok',
      () async {
        final input = makeInput('defensive.flac');
        final outPath = '${tempDir.path}/defensive.m4a';

        final transcoder = Transcoder(
          backend: _MisbehavingBackend(
            const TranscodeOutcome.success(
              outputPath: '/tmp/bogus.m4a',
              durationMs: 12_000,
              inputDurationMs: 10_000,
            ),
          ),
        );

        final r = await transcoder.toAac(input.path, outPath);
        expect(r.ok, isFalse);
        expect(r.code, TranscodeErrorCode.durationMismatch);
        expect(input.existsSync(), isTrue);
      },
    );
  });

  group('Serialization and cancellation', () {
    test(
      'serializes concurrent jobs strictly one at a time in FIFO order',
      () async {
        final started = <String>[];
        final gates = <String, Completer<void>>{};
        final backend = FakeTranscodeBackend(
          onJobStarted: (call) => started.add(call.inputPath),
          stageGate: (call) => gates[call.inputPath] = Completer<void>(),
        );
        final transcoder = Transcoder(backend: backend);

        final f1 = makeInput('one.flac');
        final f2 = makeInput('two.flac');
        final f3 = makeInput('three.flac');

        final p1 = transcoder.toAac(f1.path, '${tempDir.path}/one.m4a');
        final p2 = transcoder.toAac(f2.path, '${tempDir.path}/two.m4a');
        final p3 = transcoder.toAac(f3.path, '${tempDir.path}/three.m4a');

        await Future<void>.delayed(Duration.zero);
        expect(started, [f1.path]);
        expect(backend.activeCount, 1);

        gates[f1.path]!.complete();
        final r1 = await p1;
        expect(r1.ok, isTrue);

        await Future<void>.delayed(Duration.zero);
        expect(started, [f1.path, f2.path]);
        expect(backend.activeCount, 1);

        gates[f2.path]!.complete();
        final r2 = await p2;
        expect(r2.ok, isTrue);

        await Future<void>.delayed(Duration.zero);
        expect(started, [f1.path, f2.path, f3.path]);
        gates[f3.path]!.complete();
        final r3 = await p3;
        expect(r3.ok, isTrue);

        expect(backend.maxConcurrentObserved, 1);
      },
    );

    test(
      'cancelling a queued job resolves immediately without overlapping active job',
      () async {
        final started = <String>[];
        final gate1 = Completer<void>();
        final backend = FakeTranscodeBackend(
          onJobStarted: (call) => started.add(call.inputPath),
          stageGate: (call) => call.inputPath.endsWith('a.flac') ? gate1 : null,
        );
        final transcoder = Transcoder(backend: backend);

        final a = makeInput('a.flac');
        final b = makeInput('b.flac');
        final c = makeInput('c.flac');

        final cancelB = TranscodeCancel();
        final pA = transcoder.toAac(a.path, '${tempDir.path}/a.m4a');
        final pB = transcoder.toAac(
          b.path,
          '${tempDir.path}/b.m4a',
          cancel: cancelB,
        );
        final pC = transcoder.toAac(c.path, '${tempDir.path}/c.m4a');

        await Future<void>.delayed(Duration.zero);
        expect(started, [a.path]);

        // Cancel B while A is still running: B must resolve immediately, and C
        // must STILL wait for A to finish so A and C never overlap.
        cancelB.cancel();
        final rB = await pB;
        expect(rB.ok, isFalse);
        expect(rB.cancelled, isTrue);
        expect(rB.code, TranscodeErrorCode.cancelled);
        expect(started, [a.path]);
        expect(File('${tempDir.path}/b.m4a').existsSync(), isFalse);
        expect(b.existsSync(), isTrue);

        gate1.complete();
        final rA = await pA;
        final rC = await pC;
        expect(rA.ok, isTrue);
        expect(rC.ok, isTrue);
        expect(started, [a.path, c.path]);
        expect(backend.maxConcurrentObserved, 1);
      },
    );

    test(
      'cancel before start and mid-flight clean up staged files and keep input',
      () async {
        final input = makeInput('cancel_me.flac');
        final outPath = '${tempDir.path}/cancelled.m4a';

        // Pre-cancelled token never touches backend.
        final backend = FakeTranscodeBackend();
        final transcoder = Transcoder(backend: backend);
        final preCancel = TranscodeCancel()..cancel();
        final preRes = await transcoder.toAac(
          input.path,
          outPath,
          cancel: preCancel,
        );
        expect(preRes.ok, isFalse);
        expect(preRes.cancelled, isTrue);
        expect(backend.calls, isEmpty);

        // Mid-flight cancel signals backend, removes staged file, keeps input.
        final gate = Completer<void>();
        final midBackend = FakeTranscodeBackend(stageGate: (_) => gate);
        final midTranscoder = Transcoder(backend: midBackend);
        final midCancel = TranscodeCancel();

        final pending = midTranscoder.toAac(
          input.path,
          outPath,
          cancel: midCancel,
        );
        await Future<void>.delayed(Duration.zero);
        expect(midBackend.activeCount, 1);

        midCancel.cancel();
        final midRes = await pending;
        expect(midRes.ok, isFalse);
        expect(midRes.cancelled, isTrue);
        expect(midRes.code, TranscodeErrorCode.cancelled);
        expect(File(outPath).existsSync(), isFalse);
        expect(partFiles(tempDir), isEmpty);
        expect(input.existsSync(), isTrue);
        expect(input.readAsStringSync(), 'FLAC_SOURCE_BYTES');
      },
    );
  });

  group('Low-battery pause coordination (D6)', () {
    test(
      'pauses when unplugged low battery, resumes immediately when plugged in',
      () async {
        final input = makeInput('battery.flac');
        final outPath = '${tempDir.path}/battery.m4a';

        final backend = FakeTranscodeBackend(
          battery: const TranscodeBatteryStatus(
            percent: 12,
            plugged: false,
            powerSave: false,
            isLow: true,
          ),
        );
        final transcoder = Transcoder(backend: backend);

        final pauseEvents = <(bool, String?)>[];
        final pending = transcoder.toAac(
          input.path,
          outPath,
          onPauseChanged: (paused, reason) => pauseEvents.add((paused, reason)),
        );

        await Future<void>.delayed(Duration.zero);
        expect(pauseEvents, [(true, 'low_battery')]);
        expect(File(outPath).existsSync(), isFalse);

        // Plugging in resumes immediately even at 12% (D6: not limited to charging,
        // and charging clears low-battery pause).
        backend.setBattery(
          const TranscodeBatteryStatus(
            percent: 12,
            plugged: true,
            powerSave: false,
            isLow: false,
          ),
        );

        final res = await pending;
        expect(res.ok, isTrue);
        expect(File(outPath).existsSync(), isTrue);
        expect(pauseEvents, [(true, 'low_battery'), (false, null)]);
      },
    );

    test(
      'cancelling while paused on low battery aborts cleanly and preserves input',
      () async {
        final input = makeInput('paused_cancel.flac');
        final outPath = '${tempDir.path}/paused_cancel.m4a';

        final backend = FakeTranscodeBackend(
          battery: const TranscodeBatteryStatus(
            percent: 10,
            plugged: false,
            powerSave: true,
            isLow: true,
          ),
        );
        final transcoder = Transcoder(backend: backend);
        final cancel = TranscodeCancel();
        final pauseEvents = <(bool, String?)>[];

        final pending = transcoder.toAac(
          input.path,
          outPath,
          cancel: cancel,
          onPauseChanged: (paused, reason) => pauseEvents.add((paused, reason)),
        );

        await Future<void>.delayed(Duration.zero);
        expect(pauseEvents, [(true, 'battery_saver')]);

        cancel.cancel();
        final res = await pending;
        expect(res.ok, isFalse);
        expect(res.cancelled, isTrue);
        expect(res.code, TranscodeErrorCode.cancelled);
        expect(pauseEvents.last, (false, null));
        expect(File(outPath).existsSync(), isFalse);
        expect(partFiles(tempDir), isEmpty);
        expect(input.existsSync(), isTrue);
      },
    );
  });

  group('MethodChannel mai_an/transcode wire protocol', () {
    const channel = MethodChannel(kTranscodeChannelName);

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'forwards arguments, progress, pauseState, cancel and batteryStatus',
      () async {
        final calls = <MethodCall>[];
        final input = makeInput('wire.flac');
        final outPath = '${tempDir.path}/wire.m4a';

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (call) async {
              calls.add(call);
              if (call.method == 'batteryStatus') {
                return {
                  'percent': 74,
                  'plugged': false,
                  'powerSave': false,
                  'isLow': false,
                };
              }
              if (call.method == 'cancel') {
                return true;
              }
              if (call.method == 'toAac') {
                final args = (call.arguments as Map).cast<String, Object?>();
                final jobId = args['jobId']! as String;
                // Simulate native callbacks on mai_an/transcode.
                final messenger = TestDefaultBinaryMessengerBinding
                    .instance
                    .defaultBinaryMessenger;
                const codec = StandardMethodCodec();
                await messenger.handlePlatformMessage(
                  kTranscodeChannelName,
                  codec.encodeMethodCall(
                    MethodCall('progress', {'jobId': jobId, 'fraction': 0.25}),
                  ),
                  (_) {},
                );
                await messenger.handlePlatformMessage(
                  kTranscodeChannelName,
                  codec.encodeMethodCall(
                    MethodCall('pauseState', {
                      'jobId': jobId,
                      'paused': true,
                      'reason': 'low_battery',
                    }),
                  ),
                  (_) {},
                );
                await messenger.handlePlatformMessage(
                  kTranscodeChannelName,
                  codec.encodeMethodCall(
                    MethodCall('pauseState', {
                      'jobId': jobId,
                      'paused': false,
                      'reason': null,
                    }),
                  ),
                  (_) {},
                );
                await messenger.handlePlatformMessage(
                  kTranscodeChannelName,
                  codec.encodeMethodCall(
                    MethodCall('progress', {'jobId': jobId, 'fraction': 1.0}),
                  ),
                  (_) {},
                );
                return {
                  'ok': true,
                  'outputPath': outPath,
                  'durationMs': 180_100,
                  'inputDurationMs': 180_000,
                  'reason': null,
                  'code': null,
                  'cancelled': false,
                };
              }
              return null;
            });

        final backend = MethodChannelTranscodeBackend(
          channel: channel,
          isSupportedOverride: true,
        );
        final transcoder = Transcoder(backend: backend);

        final batt = await transcoder.batteryStatus();
        expect(batt?.percent, 74);
        expect(batt?.isLow, isFalse);

        final progress = <double>[];
        final pauses = <(bool, String?)>[];
        final res = await transcoder.toAac(
          input.path,
          outPath,
          kbps: 256,
          onProgress: progress.add,
          onPauseChanged: (p, r) => pauses.add((p, r)),
        );

        expect(res.ok, isTrue);
        expect(res.outputPath, outPath);
        expect(res.durationMs, 180_100);
        expect(res.inputDurationMs, 180_000);
        expect(progress, [0.25, 1.0]);
        expect(pauses, [(true, 'low_battery'), (false, null)]);

        final toAacCall = calls.firstWhere((c) => c.method == 'toAac');
        final sent = (toAacCall.arguments as Map).cast<String, Object?>();
        expect(sent['inputPath'], input.path);
        expect(sent['outputPath'], outPath);
        expect(sent['kbps'], 256);
        expect(sent['pauseOnLowBattery'], isTrue);
        expect(sent['lowBatteryFloor'], 15);
        expect(sent['durationToleranceMs'], 500);
      },
    );

    test(
      'surfaces PlatformException and unsupported platform cleanly',
      () async {
        final input = makeInput('err.flac');
        final outPath = '${tempDir.path}/err.m4a';

        final unsupported = Transcoder(
          backend: MethodChannelTranscodeBackend(
            channel: channel,
            isSupportedOverride: false,
          ),
        );
        final rUnsupported = await unsupported.toAac(input.path, outPath);
        expect(rUnsupported.ok, isFalse);
        expect(rUnsupported.code, TranscodeErrorCode.unsupportedPlatform);

        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (_) async {
              throw PlatformException(
                code: 'codec_error',
                message: 'No AAC encoder',
              );
            });

        final failing = Transcoder(
          backend: MethodChannelTranscodeBackend(
            channel: channel,
            isSupportedOverride: true,
          ),
        );
        final rFail = await failing.toAac(input.path, outPath);
        expect(rFail.ok, isFalse);
        expect(rFail.code, 'codec_error');
        expect(rFail.reason, 'No AAC encoder');
        expect(input.existsSync(), isTrue);
      },
    );
  });

  group('Existing job ProgressNotifier hook integration', () {
    test(
      'bridges progress, low-battery pause label and notification cancel',
      () async {
        final bridge = _FakeNotificationBridge();
        final clock = Stopwatch()..start();
        final notifier = ProgressNotifier(
          'download',
          'Downloads',
          bridge: bridge,
          clock: clock,
        );
        final hook = TranscodeProgressHook(notifier, itemLabel: 'Album Track');

        hook.onProgress(0.42);
        hook.onPauseChanged(true, 'low_battery');
        hook.onPauseChanged(false, null);

        expect(
          bridge.progressCalls.first['content'],
          'Converting Album Track (42%)',
        );
        expect(
          bridge.progressCalls[1]['content'],
          'Paused (low battery) · Album Track',
        );
        expect(hook.cancel.isCancelled, isFalse);

        bridge.actionsController.add((job: 'download', action: 'cancel'));
        await Future<void>.delayed(Duration.zero);
        expect(hook.cancel.isCancelled, isTrue);

        notifier.finish();
        await bridge.actionsController.close();
      },
    );
  });
}

class _MisbehavingBackend implements TranscodeBackend {
  _MisbehavingBackend(this.outcome);
  final TranscodeOutcome outcome;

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
  }) async => outcome;

  @override
  Future<bool> cancel(String jobId) async => false;

  @override
  Future<TranscodeBatteryStatus?> batteryStatus({
    int lowBatteryFloor = kTranscodeDefaultLowBatteryFloor,
  }) async => null;

  @override
  Future<TranscodeCapabilities> capabilities() async =>
      TranscodeCapabilities.forPlatform(isAndroid: false, isIOS: true);
}
