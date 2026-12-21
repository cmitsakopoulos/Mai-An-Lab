import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/background_uploads.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

class _Host extends Fake implements SyncHost {
  @override
  Object? pref(String key) => null;
  @override
  bool get inBackground => false;
  @override
  TransferQueue? get queue => null;
}

class _Phone extends CompanionClient {
  _Phone([super.host = '192.168.1.11']) : super(authToken: 'fixture-only') {
    backgroundUpload = true;
  }
  final requests = <bool>[];
  bool skip = false;
  Completer<void>? hold;
  @override
  Future<Map<String, Object?>> reserveUpload(
    String path,
    int size,
    Map<String, Object?> meta, {
    required bool cacheOnly,
  }) async {
    requests.add(cacheOnly);
    await hold?.future;
    return skip
        ? {'skip': true}
        : {'id': requests.length.toString().padLeft(32, 'A')};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('mai_an/background_uploads');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory tmp;
  late List<String> paths;
  late _Phone client;
  late BackgroundUploads sender;
  final calls = <MethodCall>[];
  var confirmed = true;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('synthetic-songs-');
    paths = List.generate(
      4,
      (i) => (File('${tmp.path}/$i.flac')..writeAsStringSync('track $i')).path,
    );
    sender = BackgroundUploads(ios: true);
    client = _Phone();
    calls.clear();
    confirmed = true;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'send' && confirmed
          ? {'status': 'ok', 'duplicate': false}
          : null;
    });
  });
  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    tmp.deleteSync(recursive: true);
  });
  test('only negotiated paired private IPv4 on iOS', () {
    for (final host in [
      '127.0.0.1',
      '::1',
      '192.169.1.1',
      '172.32.1.1',
      'server.local',
      '10.0.0.1@outside',
    ]) {
      expect(sender.available(_Phone(host)), isFalse);
    }
    for (final host in [
      '172.16.2.1',
      '172.31.1.2',
      '10.1.2.3',
      '192.168.0.1',
    ]) {
      expect(sender.available(_Phone(host)), isTrue);
    }
    expect(BackgroundUploads(ios: false).available(client), isFalse);
    expect(sender.available(_Phone()..authToken = null), isFalse);
    expect(sender.available(_Phone()..linkBlocked = 'wrong protocol'), isFalse);
    expect(sender.available(_Phone()..backgroundUpload = false), isFalse);
  });
  test('handover schedules at most three unique temporary tracks', () async {
    await sender.keepAhead(client, [paths.first, ...paths], () => true);
    expect(client.requests, [true, true, true]);
    expect(calls.first.method, 'cancel');
    expect(calls.skip(1), hasLength(3));
    for (final call in calls.skip(1)) {
      final args = call.arguments as Map;
      expect(args['kind'], 'play');
      expect(args['url'], '${client.baseUrl}/api/v1/background/upload');
      expect(args['key'], hasLength(32));
      expect(args['receipt'], hasLength(64));
      expect(args.toString(), isNot(contains('fixture-only')));
    }
  });
  test('already cached or unselected tracks never start a task', () async {
    client.skip = true;
    await sender.keepAhead(client, paths, () => true);
    await sender.keepAhead(client, paths, () => false);
    expect(calls.map((c) => c.method), ['cancel']);
  });
  test('handover only schedules confirmed local library paths', () async {
    final m = CompanionSyncManager(_Host(), uploads: sender)
      ..client = client
      ..isConnected = true;
    await m.keepForPlayback(client, [
      'song:other',
      ...paths,
    ], (refs) async => {paths.first});
    expect(client.requests, [true]);
    expect(calls.last.arguments['path'], paths.first);
    m.dispose();
  });

  test('explicit send requires confirmation', () async {
    confirmed = false;
    await expectLater(
      sender.send(
        client,
        paths.first,
        {},
        cacheOnly: false,
        current: () => true,
      ),
      throwsStateError,
    );
    expect(client.requests, [false]);
    expect(calls.single.arguments['kind'], 'save');
  });
  test('revocation and cancellation during reservation stop staging', () async {
    for (final revoke in [false, true]) {
      client = _Phone()..hold = Completer<void>();
      final pending = sender.send(
        client,
        paths.first,
        {},
        cacheOnly: false,
        current: () => true,
      );
      while (client.requests.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      if (revoke) {
        client.authToken = 'other';
      } else {
        await sender.cancel(cacheOnly: false);
      }
      client.hold!.complete();
      await expectLater(pending, throwsStateError);
    }
    expect(calls.map((c) => c.method), ['cancel']);
  });
}
