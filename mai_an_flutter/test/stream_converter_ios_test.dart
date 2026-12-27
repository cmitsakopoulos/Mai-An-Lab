// The phone converts for the computer's player on iOS too (5.3 stream
// quality, Q2.7): the Swift `mai_an/transcode` bridge behind the same
// Transcoder the Android path uses. The channel here answers with the
// exact maps TranscodeBridge.swift returns; the Swift side itself is
// checked by RunnerTests (TranscodeBridgeTests) and the host harness in
// packages/maian_native/ios/host_harness.
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_lab/convert/transcoder.dart';
import 'package:mai_an_lab/stream/stream_converter.dart';
import 'package:mai_an_lab/sync/file_range_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel(kTranscodeChannelName);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late Directory dir;
  late File song;
  late List<Map<Object?, Object?>> calls;
  late Map<String, Object?> battery;
  late bool fail;
  late int active, most;
  late Completer<void>? hold;

  // What TranscodeBridge.swift answers (runSerializedJob / failureMap).
  Future<Object?> swift(MethodCall call) async {
    final a = (call.arguments as Map).cast<Object?, Object?>();
    switch (call.method) {
      case 'batteryStatus':
        return battery;
      case 'cancel':
        return true;
      case 'toAac':
        calls.add(a);
        active++;
        most = active > most ? active : most;
        try {
          await hold?.future;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          if (fail) {
            return {
              'ok': false,
              'outputPath': null,
              'durationMs': null,
              'inputDurationMs': 2000,
              'reason': 'Failed to open input audio (OSStatus 1718449215).',
              'code': 'codec_error',
              'cancelled': false,
            };
          }
          final out = a['outputPath'] as String;
          File(out).writeAsStringSync('AAC${a['kbps']}-encoded');
          return {
            'ok': true,
            'outputPath': out,
            'durationMs': 2010,
            'inputDurationMs': 2000,
            'reason': null,
            'code': null,
            'cancelled': false,
          };
        } finally {
          active--;
        }
    }
    return null;
  }

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_ios_stream_conv');
    song = File('${dir.path}/song.flac')..writeAsStringSync('fLaC-original');
    calls = [];
    battery = {
      'percent': 80,
      'plugged': false,
      'powerSave': false,
      'isLow': false,
    };
    fail = false;
    active = 0;
    most = 0;
    hold = null;
    messenger.setMockMethodCallHandler(channel, swift);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    dir.deleteSync(recursive: true);
  });

  Transcoder transcoder() => Transcoder(
    backend: MethodChannelTranscodeBackend(isSupportedOverride: true),
  );

  // As lib/main.dart builds it for file.range on Android and iOS, over a
  // Transcoder whose channel answers like TranscodeBridge.swift.
  StreamConverter ios({int keep = 4}) {
    final t = transcoder();
    return StreamConverter(
      dir: Directory('${dir.path}/conv'),
      toAac: (src, dst, kbps, cancel) =>
          t.toAac(src, dst, kbps: kbps, cancel: cancel),
      battery: () => t.batteryStatus(),
      keep: keep,
    );
  }

  FileRangeService service(StreamConverter? conv) => FileRangeService(
    find: ({sha, loc, path}) async => {
      'path': song.path,
      'sha': 'aa',
      'size': song.lengthSync(),
    },
    upload: () =>
        (bytes, _) async => String.fromCharCodes(bytes),
    convert: conv?.convert,
  );

  test('with the bridge the phone offers file.range version 2; without, '
      'version 1 and no conversion', () async {
    final v2 = RpcRegistry();
    service(ios()).registerRpc(v2);
    expect(v2.can['file.range'], 2);
    final v1 = RpcRegistry();
    service(null).registerRpc(v1);
    expect(v1.can['file.range'], 1);
    expect(isLocalPhoneTranscoderSupported, isFalse, reason: 'host test');
  });

  test('every tier goes through the bridge once; parts are of the AAC; '
      'the original is untouched', () async {
    final svc = service(ios());
    for (final (wire, kbps) in [
      ('aac_320k', 320),
      ('aac_256k', 256),
      ('aac_192k', 192),
    ]) {
      final first = await svc.range({
        'sha': 'aa',
        'start': 0,
        'length': 4,
        'as': wire,
      });
      final body = 'AAC$kbps-encoded';
      expect(first['handle'], body.substring(0, 4));
      expect(first['total'], body.length);
      expect(first.containsKey('sha'), isFalse, reason: 'not the file hash');
      final rest = await svc.range({
        'sha': 'aa',
        'start': 4,
        'length': 64,
        'as': wire,
      });
      expect(rest['handle'], body.substring(4));
    }
    expect([for (final c in calls) c['kbps']], [320, 256, 192]);
    for (final c in calls) {
      expect(c['inputPath'], song.path);
      expect('${c['outputPath']}', endsWith('.m4a.part'));
      expect(c['durationToleranceMs'], kTranscodeDurationToleranceMs);
    }
    expect(song.readAsStringSync(), 'fLaC-original');
    final left = Directory('${dir.path}/conv').listSync().map((e) => e.path);
    expect(left.where((p) => p.endsWith('.part')), isEmpty);
    expect(left.where((p) => p.endsWith('.m4a')), hasLength(3));
    // As it is, without `as`: the file and its hash, no conversion.
    final plain = await svc.range({'sha': 'aa', 'start': 0, 'length': 4});
    expect((plain['handle'], plain['sha']), ('fLaC', 'aa'));
    expect(calls, hasLength(3));
  });

  test('the Swift bridge failing, or a low battery off the charger, '
      'refuses: nothing half made is left', () async {
    final svc = service(ios());
    fail = true;
    await expectLater(
      svc.range({'sha': 'aa', 'start': 0, 'length': 4, 'as': 'aac_256k'}),
      throwsA(
        isA<RpcException>()
            .having((e) => e.code, 'code', RpcException.unavailable)
            .having((e) => e.message, 'message', contains('OSStatus')),
      ),
    );
    expect(Directory('${dir.path}/conv').listSync().whereType<File>(), isEmpty);
    fail = false;
    battery = {
      'percent': 9,
      'plugged': false,
      'powerSave': false,
      'isLow': true,
    };
    await expectLater(
      svc.range({'sha': 'aa', 'start': 0, 'length': 4, 'as': 'aac_256k'}),
      throwsA(
        isA<RpcException>().having(
          (e) => e.code,
          'code',
          RpcException.unavailable,
        ),
      ),
    );
    expect(calls, hasLength(1), reason: 'not tried on a low battery');
    // Low Power Mode on iOS reads as low (isLow), as Battery Saver does.
    battery = {
      'percent': 60,
      'plugged': false,
      'powerSave': true,
      'isLow': true,
    };
    await expectLater(
      svc.range({'sha': 'aa', 'start': 0, 'length': 4, 'as': 'aac_192k'}),
      throwsA(isA<RpcException>()),
    );
    expect(calls, hasLength(1));
  });

  test('asked at once: one conversion per song and tier, and never two '
      'in the bridge together', () async {
    final conv = ios();
    hold = Completer<void>();
    final same = [
      conv.convert(song.path, FormatProfile.aac256),
      conv.convert(song.path, FormatProfile.aac256),
      conv.convert(song.path, FormatProfile.aac192),
    ];
    await Future<void>.delayed(const Duration(milliseconds: 20));
    hold!.complete();
    final paths = await Future.wait(same);
    expect(paths[0], paths[1]);
    expect(paths[2], isNot(paths[0]));
    expect([for (final c in calls) c['kbps']], unorderedEquals([256, 192]));
    expect(most, 1, reason: 'the Transcoder queues one file at a time');
  });
}
