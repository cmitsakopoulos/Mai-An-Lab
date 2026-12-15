// Resume album stall on iPhone 5.2.1 build 32 (366cd25). The real
// NativeSoulseekEngine decodes native events replayed from the host engine
// probe (soulseek_ios/tests/StallProbe), and the public entry points are
// driven: SoulseekSession.resumeDirectQueue, cancel, the Resume album
// control and the download rows.
import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/iphone_file_destination.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_ui.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'support/fake_soulseek_platform.dart';

class _Account extends IPhoneSoulseekAccount {
  const _Account();
  @override
  Future<({String username, String password})?> read() async =>
      (username: 'fixture-user', password: 'fixture-pass');
}

/// The iPhone engine's wire, scripted from the host probe's raw events.
class _Wire implements EngineWire {
  final native = StreamController<Map<String, Object?>>.broadcast();
  final setup = <(String, Map<String, Object?>)>[];
  int connects = 0;
  Map<String, Object?> queue = album(running: false);

  @override
  Stream<Map<String, Object?>> get events => native.stream;

  @override
  Future<Object?> call(String method, [Map<String, Object?>? a]) async {
    switch (method) {
      case 'soulseekEngineBind':
        return {'apiVersion': NativeSoulseekEngine.apiVersion};
      case 'soulseekEngineConnect':
        connects++;
        return null;
      case 'soulseekEngineQueueAdd':
        setup.add(('queueAdd', a ?? const {}));
        return jsonEncode(queue);
      case 'soulseekEngineCall':
        final name = a!['method']! as String;
        final args = jsonDecode(a['args'] as String) as Map<String, Object?>;
        setup.add((name, args));
        switch (name) {
          case 'communityInfo':
            return jsonEncode({'version': 1});
          case 'savedDownloads':
            return jsonEncode({'rows': <Object?>[]});
          case 'queueStatus':
            return jsonEncode(queue);
          case 'queueResume':
            queue = album(running: true);
            return jsonEncode(queue);
          case 'queueCancel':
            return jsonEncode(queue);
        }
        return '{}';
    }
    return null;
  }
}

/// Ten confirmed files like the reported folder: nine tracks and a cover.
Map<String, Object?> album({
  required bool running,
  bool? worker = true,
  String? pause,
  String transfer = 'queuedRemotely',
}) {
  final names = [for (var i = 1; i <= 9; i++) '0$i - Étude.flac', 'cover.jpg'];
  return {
    'state': running ? 'running' : 'paused',
    'pause': running
        ? null
        : {'reason': pause ?? 'relaunch', 'message': 'Saved.'},
    'worker': running ? worker : false,
    'bytesDone': 0,
    'bytesTotal': 10 * 8041737,
    'items': [
      for (final (i, n) in names.indexed)
        {
          'username': 'AlbumPeer',
          'filename': 'Originals\\Studio\\Stall album\\$n',
          'size': 8041737,
          'music': n.endsWith('.flac'),
          'key': 'K$i',
          'bytes': 0,
          'queueState': running && i == 0 ? 'active' : 'pending',
          if (running && i == 0) 'transfer': transfer,
          if (running && i == 0)
            'wait': {
              'phase': transfer,
              'since': '2026-12-15T14:05:00Z',
              'placeInQueue': 3,
            },
        },
    ],
  };
}

Future<void> settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

// Raw native events, as the host probe printed them.
const build32RouteEnd = {
  'kind': 'ended',
  'message':
      'The VPN route could not be verified any more. This iPhone has no '
      'route to the internet right now.',
};
const fixedRouteEnd = {
  'kind': 'ended',
  'reason': 'network',
  'code': 'vpnUnverified',
  'message':
      'The VPN route could not be verified any more. This iPhone has no '
      'route to the internet right now.',
};
const realKick = {
  'kind': 'ended',
  'reason': 'kicked',
  'message':
      'Another client signed in with this account. Start a session here to '
      'reconnect.',
};

void main() {
  late _Wire wire;
  late SoulseekSession phone;

  setUp(() {
    wire = _Wire();
    phone = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
      engineFor: (_) => throw StateError('Android engine requested'),
      initialIPhoneMode: IPhoneSoulseekMode.direct,
      iphoneAccount: const _Account(),
      indexesFile: indexesSoulseekFile,
      iphoneDirectEngine: () => NativeSoulseekEngine(wire: wire),
      reconnectFloor: Duration.zero,
    );
  });
  tearDown(() => phone.dispose());

  Future<void> resumeAndRun() async {
    await phone.resumeDirectQueue();
    wire.native.add({
      'kind': 'event',
      'type': 'queue',
      'json': jsonEncode(album(running: true)),
    });
    await settle();
  }

  for (final (label, end) in [
    ('build 32 (no reason)', build32RouteEnd),
    ('fixed engine (reason network)', fixedRouteEnd),
  ]) {
    test(
      'a VPN route loss is not "signed in somewhere else": $label',
      () async {
        await resumeAndRun();
        expect(phone.isConnected, isTrue);
        wire.native.add(end);
        await settle();
        expect(phone.phase, SoulseekPhase.offline);
        expect(phone.kicked, isFalse);
        expect(phone.note, isNot(contains('somewhere else')));
        expect(phone.note, contains('VPN route could not be verified'));
        // Wi-Fi to cellular: the route came back; one Resume album continues.
        await phone.resumeDirectQueue();
        await settle();
        expect(wire.connects, 2);
        expect(phone.isConnected, isTrue);
        expect(phone.directQueue!.running, isTrue);
      },
    );
  }

  test('a real kick stays offline until the user acts', () async {
    await resumeAndRun();
    wire.native.add(realKick);
    await settle();
    expect(phone.kicked, isTrue);
    expect(phone.note, contains('somewhere else'));
    await expectLater(
      phone.goOnline(),
      throwsA(
        isA<SoulseekBlockedException>().having(
          (e) => e.block,
          'block',
          SoulseekBlock.kicked,
        ),
      ),
    );
    await settle();
    expect(wire.connects, 1, reason: 'nothing signs in again by itself');
    await phone.resumeDirectQueue();
    expect(wire.connects, 2, reason: 'Resume album is the user acting');
  });

  test('a peer wait says what the album waits for', () async {
    await resumeAndRun();
    final q = phone.directQueue!;
    expect(q.running, isTrue);
    expect(q.stalled, isFalse);
    expect(q.remaining, 10);
    expect(q.remainingTracks, 9, reason: 'the cover is not a track');
    expect(q.wait?.phase, 'queuedRemotely');
    expect(q.wait?.placeInQueue, 3);
    final active = q.active!;
    expect(active.state, TransferState.queuedRemotely);
    expect(
      active.message,
      startsWith("In AlbumPeer's queue, position 3 since "),
    );
    expect(
      active.message,
      endsWith('The rest of the album waits for this file.'),
    );
    final next = q.items[1];
    expect(next.message, 'Waiting for “01 - Étude” first (one file at a time)');
    expect(
      phone.statusLine,
      "Online on this iPhone · 10 files left · 1 in AlbumPeer's queue "
      '(position 3), 9 waiting for it',
    );
  });

  testWidgets('a dead worker is shown paused with one Resume album', (
    tester,
  ) async {
    await tester.runAsync(resumeAndRun);
    wire.native.add({
      'kind': 'event',
      'type': 'queue',
      'json': jsonEncode(album(running: true, worker: false)),
    });
    await tester.runAsync(settle);
    final q = phone.directQueue!;
    expect(q.paused, isTrue);
    expect(q.pause, DirectQueuePause.engineError);
    expect(q.message, contains('stopped moving'));
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(body: ResumeDirectDownloads(session: phone)),
      ),
    );
    expect(find.text('Resume album (9 tracks, 1 other file)'), findsOneWidget);
    final before = wire.setup.where((c) => c.$1 == 'queueResume').length;
    await tester.tap(find.text('Resume album (9 tracks, 1 other file)'));
    await tester.runAsync(settle);
    await tester.pump();
    expect(wire.setup.where((c) => c.$1 == 'queueResume').length, before + 1);
  });

  testWidgets('rows waiting behind the active file offer no peer switch', (
    tester,
  ) async {
    await tester.runAsync(resumeAndRun);
    phone.trySomeoneElse = (_) {};
    final q = phone.directQueue!;
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: ListView(
            children: [
              SoulseekDownloadRow(transfer: q.active!, session: phone),
              SoulseekDownloadRow(transfer: q.items[1], session: phone),
            ],
          ),
        ),
      ),
    );
    expect(find.text('Try someone else'), findsOneWidget);
    expect(find.byTooltip('Stop'), findsNWidgets(2));
  });

  test('every cancellation says who started it', () async {
    await resumeAndRun();
    final q = phone.directQueue!;
    phone.cancel(q.items[4]);
    phone.cancel(q.items[5], by: 'replaced', detail: 'OtherPeer');
    phone.cancel(q.items[6], by: 'remote', detail: 'your paired computer');
    await settle();
    final cancels = wire.setup.where((c) => c.$1 == 'queueCancel').toList();
    expect(cancels.map((c) => c.$2), [
      {'key': 'K4', 'by': 'user'},
      {'key': 'K5', 'by': 'replaced', 'detail': 'OtherPeer'},
      {'key': 'K6', 'by': 'remote', 'detail': 'your paired computer'},
    ]);
  });

  test(
    'cover image is sent with musicFile=false and legacy music=true rows stay other files',
    () async {
      await phone.goOnline(explicitStart: true);
      await phone.queueDirectSelection([
        (
          peer: 'AlbumPeer',
          file: const SoulseekFile(
            filename: r'Originals\Studio\Stall album\01 - Étude.flac',
            size: 8041737,
          ),
        ),
        (
          peer: 'AlbumPeer',
          file: const SoulseekFile(
            filename: r'Originals\Studio\Stall album\cover.jpg',
            size: 123456,
          ),
        ),
      ]);
      final add = wire.setup.lastWhere((c) => c.$1 == 'queueAdd').$2;
      final sent = (add['files']! as List).cast<Map<String, Object?>>();
      expect(sent[0]['musicFile'], isTrue);
      expect(sent[1]['musicFile'], isFalse);

      // Build 32 saved queues had music=true on cover.jpg because main.dart
      // did not wire indexesFile; indexesFile still classifies it as other.
      final legacy = album(running: false);
      for (final row in (legacy['items']! as List).cast<Map<String, Object?>>()) {
        row['music'] = true;
      }
      wire.native.add({
        'kind': 'event',
        'type': 'queue',
        'json': jsonEncode(legacy),
      });
      await settle();
      expect(phone.directQueue!.remaining, 10);
      expect(phone.directQueue!.remainingTracks, 9);
    },
  );
}
