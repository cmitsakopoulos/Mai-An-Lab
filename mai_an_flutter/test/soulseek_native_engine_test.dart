import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_native_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/sources/source_config.dart';

import 'support/fake_soulseek_platform.dart';

/// Mai-An's half of the binder link: what NativeSoulseekEngine asks
/// SoulseekEngineLink.kt for, and how the engine's events become streams.

/// SoulseekEngineLink.kt, scripted: records calls, answers like the engine.
class FakeWire implements EngineWire {
  final calls = <String>[];

  /// The `soulseekEngineCall` methods, in order, with their JSON args.
  final engineCalls = <(String, String?)>[];
  final args = <String, Map<String, Object?>?>{};
  final eventsCtl = StreamController<Map<String, Object?>>.broadcast();
  int version = NativeSoulseekEngine.apiVersion;
  String? loginError;
  String? bindError;

  /// `soulseekEngineCall` replies by method, as the engine's JSON string.
  final callReplies = <String, Object?>{};

  void emit(Map<String, Object?> e) => eventsCtl.add(e);

  @override
  Stream<Map<String, Object?>> get events => eventsCtl.stream;

  @override
  Future<Object?> call(String method, [Map<String, Object?>? a]) async {
    calls.add(method);
    args[method] = a;
    switch (method) {
      case 'soulseekEngineInspectQueue':
        return {'state': 'none'};
      case 'soulseekEngineBind':
        if (bindError != null) throw SoulseekEngineException(bindError!);
        return {'apiVersion': version};
      case 'soulseekEngineConnect':
        return loginError;
      case 'soulseekEngineCall':
        engineCalls.add((a!['method']! as String, a['args'] as String?));
        return callReplies[a['method']] ?? '{}';
    }
    return null;
  }

  int idOf(String method) => (args[method]!['id']! as num).toInt();
}

String response(String user, List<String> names) => jsonEncode({
  'username': user,
  'hasFreeUploadSlot': true,
  'uploadSpeed': 2048,
  'queueLength': 0,
  'files': [
    for (final n in names)
      {'filename': '@@m\\Artist\\Album\\$n', 'size': 1000, 'bitDepth': 16},
  ],
});

Future<void> pump() => Future<void>.delayed(Duration.zero);

class _Socket extends StreamView<dynamic> implements WebSocket {
  _Socket(this.closeCode, Stream<dynamic> events) : super(events);

  @override
  final int closeCode;
  final request = Completer<int>();
  @override
  void add(dynamic data) {
    final frame = jsonDecode(data as String);
    if (frame['method'] == 'download' && !request.isCompleted) {
      request.complete(frame['id'] as int);
    }
  }

  @override
  String get closeReason => '';
  @override
  Duration? pingInterval;
  @override
  Future<void> close([int? code, String? reason]) async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Pair extends CompanionLabPairing {
  _Pair(this.socket) : super('127.0.0.1', Uint8List.fromList([1]));
  final WebSocket socket;
  @override
  Future<WebSocket> open({bool live = false}) async => socket;
}

void main() {
  for (final (frame, closeCode, expected) in [
    (null, 1000, EngineEndReason.disconnected),
    (null, 1006, EngineEndReason.network),
    ('malformed', 1000, EngineEndReason.died),
    ('{"kind":"ended","reason":"network"}', 1000, EngineEndReason.disconnected),
    ('{"kind":"ended","reason":"kicked"}', 1000, EngineEndReason.kicked),
    (
      '{"kind":"ended","reason":"kicked","message":"The Soulseek server disconnected: timeout"}',
      1000,
      EngineEndReason.disconnected,
    ),
    ('{"kind":"ended"}', 1000, EngineEndReason.died),
  ]) {
    test('Companion live end $frame / $closeCode', () async {
      final events = StreamController<String>();
      final pair = _Pair(_Socket(closeCode, events.stream));
      addTearDown(pair.dispose);
      final mac = CompanionLabEngine(pair, Directory.systemTemp, live: true);
      events.add('{"kind":"ready","apiVersion":2,"network":"public"}');
      await mac.connect(
        username: '',
        password: '',
        listenPort: 0,
        networkId: 'companion',
      );
      final end = mac.ended.first;
      if (frame != null) events.add(frame);
      await events.close();
      expect((await end).reason, expected);
      await mac.disconnect();
    });
  }

  test('Companion accepts only a matching local fileEnd as a save', () async {
    for (final outcome in ['completed', 'partial', 'fileEnd']) {
      final root = Directory.systemTemp.createTempSync('fixture-companion');
      addTearDown(() => root.deleteSync(recursive: true));
      final events = StreamController<String>();
      final socket = _Socket(1000, events.stream);
      final pair = _Pair(socket);
      addTearDown(pair.dispose);
      final mac = CompanionLabEngine(pair, root, live: true);
      events.add('{"kind":"ready","apiVersion":2,"network":"public"}');
      await mac.connect(
        username: '',
        password: '',
        listenPort: 0,
        networkId: 'companion',
      );
      final last = mac
          .download(
            'peer',
            const SoulseekFile(filename: 'album/fixture.flac', size: 4),
          )
          .last;
      final id = await socket.request.future;
      if (outcome == 'completed') {
        events.add(
          jsonEncode({
            'kind': 'transfer',
            'id': id,
            'json': {
              'state': 'completed',
              'bytes': 4,
              'localPath': '/fixture/not-local.flac',
            },
          }),
        );
      } else {
        events.add(
          jsonEncode({
            'kind': 'fileChunk',
            'id': id,
            'offset': 0,
            'data': base64Encode(outcome == 'partial' ? [1] : [1, 2, 3, 4]),
          }),
        );
        events.add(jsonEncode({'kind': 'fileEnd', 'id': id, 'size': 4}));
      }
      final result = await last;
      if (outcome == 'fileEnd') {
        expect(result.state, TransferState.completed);
        expect(File(result.localPath!).readAsBytesSync(), [1, 2, 3, 4]);
      } else {
        expect(result.state, TransferState.failed);
        expect(result.localPath, isNull);
        expect(root.listSync(), isEmpty);
      }
      await mac.disconnect();
      await events.close();
    }
  });

  late FakeWire wire;
  late NativeSoulseekEngine engine;

  setUp(() {
    wire = FakeWire();
    engine = NativeSoulseekEngine(wire: wire);
  });

  Future<void> connect() => engine.connect(
    username: 'me',
    password: 'secret',
    listenPort: 50300,
    networkId: '100',
  );

  test('connect binds, then logs in on the checked VPN network', () async {
    await connect();
    expect(wire.calls, [
      'soulseekEngineBind',
      'soulseekEngineCall', // setClientVersion
      'soulseekEngineCall', // setUploadLimits
      'soulseekEngineCall', // setWishlist
      'soulseekEngineConnect',
    ]);
    // The default identity, unique to Mai-An (licence term 5).
    expect(wire.engineCalls.first, (
      'setClientVersion',
      '{"version":$kSoulseekDefaultClientVersion}',
    ));
    expect(wire.args['soulseekEngineConnect'], {
      'username': 'me',
      'password': 'secret',
      'listenPort': 50300,
      'networkId': '100',
    });
  });

  test('another contract version: refused before the password', () async {
    wire.version = 1; // an engine from before API version 2
    await expectLater(connect(), throwsA(isA<SoulseekEngineException>()));
    expect(wire.calls, ['soulseekEngineBind', 'soulseekEngineUnbind']);
  });

  test('a bind or login failure carries the reason and unbinds', () async {
    wire.bindError = "The Soulseek engine didn't answer.";
    await expectLater(
      connect(),
      throwsA(
        isA<SoulseekEngineException>().having(
          (e) => e.message,
          'message',
          contains("didn't answer"),
        ),
      ),
    );
    wire
      ..bindError = null
      ..loginError = 'Login rejected';
    await expectLater(connect(), throwsA(isA<SoulseekEngineException>()));
    expect(wire.calls.last, 'soulseekEngineUnbind');
  });

  test(
    'search: responses stream in, done closes, cancel reaches the engine',
    () async {
      await connect();
      final got = <SoulseekResponse>[];
      final done = Completer<void>();
      engine.search('artist album').listen(got.add, onDone: done.complete);
      await pump();
      final id = wire.idOf('soulseekEngineSearch');
      expect(wire.args['soulseekEngineSearch']!['query'], 'artist album');
      wire
        ..emit({
          'kind': 'searchResponse',
          'id': id,
          'json': response('a', ['1.flac']),
        })
        ..emit({'kind': 'searchResponse', 'id': id, 'json': 'not json'})
        ..emit({
          'kind': 'searchResponse',
          'id': id + 999,
          'json': response('x', ['y']),
        })
        ..emit({'kind': 'searchDone', 'id': id});
      await done.future;
      expect(got.single.username, 'a');
      expect(got.single.files.single.basename, '1.flac');
      expect(got.single.files.single.bitDepth, 16);
      expect(wire.calls, isNot(contains('soulseekEngineCancelSearch')));

      final sub = engine.search('other').listen((_) {});
      await pump();
      await sub.cancel();
      expect(wire.calls.last, 'soulseekEngineCancelSearch');
    },
  );

  test('a partial or pathless transfer cannot be reported as saved', () async {
    await connect();
    for (final path in [null, '/fixture/partial']) {
      const file = SoulseekFile(filename: 'fixture.flac', size: 4000);
      final result = engine.download('peer', file).single;
      await pump();
      final id = wire.idOf('soulseekEngineDownload');
      wire.emit({
        'kind': 'transfer',
        'id': id,
        'json': {
          'state': 'completed',
          'bytes': path == null ? 4000 : 100,
          'localPath': path,
        },
      });
      expect((await result).state, TransferState.failed);
    }
  });

  test('download: updates until a final state', () async {
    await connect();
    const file = SoulseekFile(filename: '@@m\\A\\B\\01.flac', size: 4000);
    final got = <TransferUpdate>[];
    final done = Completer<void>();
    engine.download('peer', file).listen(got.add, onDone: done.complete);
    await pump();
    final a = wire.args['soulseekEngineDownload']!;
    expect(
      [a['username'], a['filename'], a['size']],
      ['peer', file.filename, 4000],
    );
    final id = wire.idOf('soulseekEngineDownload');
    for (final u in [
      {'state': 'queuedRemotely', 'queuePosition': 3},
      {'state': 'transferring', 'bytes': 2000},
      {'state': 'paused'}, // not the engine's to say: dropped
      {'state': 'completed', 'bytes': 4000, 'localPath': '/x/B/01.flac'},
    ]) {
      wire.emit({'kind': 'transfer', 'id': id, 'json': jsonEncode(u)});
    }
    await done.future;
    expect(got.map((u) => u.state), [
      TransferState.queuedRemotely,
      TransferState.transferring,
      TransferState.completed,
    ]);
    expect(got.first.queuePosition, 3);
    expect(got.last.localPath, '/x/B/01.flac');
  });

  test(
    'the engine ending the session: once, streams closed, unbound',
    () async {
      await connect();
      final ends = <EngineEnd>[];
      engine.ended.listen(ends.add);
      final searchDone = Completer<void>();
      engine.search('q').listen((_) {}, onDone: searchDone.complete);
      await pump();
      wire
        ..emit({
          'kind': 'ended',
          'reason': 'died',
          'message': 'The engine process stopped',
        })
        ..emit({'kind': 'ended', 'reason': 'network'});
      await searchDone.future;
      await pump();
      expect(ends.single.reason, EngineEndReason.died);
      expect(ends.single.message, contains('stopped'));
      expect(wire.calls.last, 'soulseekEngineUnbind');
    },
  );

  for (final (message, expected) in [
    ('The Soulseek server disconnected: timeout', EngineEndReason.disconnected),
    (
      'You logged in to Soulseek somewhere else, so the server ended this session.',
      EngineEndReason.kicked,
    ),
  ]) {
    test('legacy Android engine distinguishes $expected', () async {
      await connect();
      final end = engine.ended.first;
      wire.emit({'kind': 'ended', 'reason': 'kicked', 'message': message});
      expect((await end).reason, expected);
    });
  }

  test('disconnect logs out, then unbinds; nothing ends twice', () async {
    await connect();
    final ends = <EngineEnd>[];
    engine.ended.listen(ends.add);
    await engine.disconnect();
    expect(wire.calls.sublist(wire.calls.length - 2), [
      'soulseekEngineDisconnect',
      'soulseekEngineUnbind',
    ]);
    wire.emit({'kind': 'ended', 'reason': 'kicked'});
    await pump();
    expect(ends, isEmpty);
  });

  test(
    'call: JSON both ways, the engine\'s error becomes the reason',
    () async {
      await connect();
      wire.callReplies['methods'] = '{"methods":["methods"]}';
      expect(await engine.call('methods'), {
        'methods': ['methods'],
      });
      expect(wire.args['soulseekEngineCall'], {
        'method': 'methods',
        'args': '{}',
      });

      wire.callReplies['joinRoom'] = '{"error":"No such room."}';
      await expectLater(
        engine.call('joinRoom', {'room': 'x'}),
        throwsA(
          isA<SoulseekEngineException>().having(
            (e) => e.message,
            'message',
            'No such room.',
          ),
        ),
      );
      expect(wire.args['soulseekEngineCall']!['args'], '{"room":"x"}');

      wire.callReplies['broken'] = 'not json';
      await expectLater(
        engine.call('broken'),
        throwsA(isA<SoulseekEngineException>()),
      );
    },
  );

  test('setup: a refused client version stops the login', () async {
    wire.callReplies['setClientVersion'] =
        '{"error":"Client version 760 belongs to another Soulseek client."}';
    await expectLater(
      engine.connect(
        username: 'me',
        password: 'secret',
        listenPort: 50300,
        networkId: '100',
        setup: const EngineSetup(clientVersion: 760),
      ),
      throwsA(isA<SoulseekEngineException>()),
    );
    expect(wire.engineCalls.single.$2, '{"version":760}');
    expect(wire.calls, isNot(contains('soulseekEngineConnect')));
  });

  test('setup: shares, then limits, then the login', () async {
    final part = {
      'part': 0,
      'parts': 1,
      'root': '/s',
      'files': [
        {
          'virtualPath': r'@@maian\A\B\x.flac',
          'path': '/s/A/B/x.flac',
          'size': 1,
        },
      ],
    };
    wire.callReplies['storageAccess'] = '{"granted":true}';
    await engine.connect(
      username: 'me',
      password: 'secret',
      listenPort: 50300,
      networkId: '100',
      setup: EngineSetup(shareParts: [part], uploadSlotsWifi: 4),
    );
    expect(wire.calls, [
      'soulseekEngineBind',
      'soulseekEngineCall', // setShares
      'soulseekEngineCall', // setClientVersion
      'soulseekEngineCall', // setUploadLimits
      'soulseekEngineCall', // setWishlist
      'soulseekEngineCall', // storageAccess
      'soulseekEngineConnect',
    ]);
  });

  test('setup: an engine without the wishlist still logs in', () async {
    wire.callReplies['setWishlist'] = '{"error":"Unknown call: setWishlist."}';
    await engine.connect(
      username: 'me',
      password: 'secret',
      listenPort: 50300,
      networkId: '100',
      setup: const EngineSetup(wishlist: ['plaid']),
    );
    expect(wire.calls.last, 'soulseekEngineConnect');
  });

  test('setup: no read access yet: Android asks, nothing logs in', () async {
    final part = {
      'part': 0,
      'parts': 1,
      'root': '/s',
      'files': [
        {
          'virtualPath': r'@@maian\A\B\x.flac',
          'path': '/s/A/B/x.flac',
          'size': 1,
        },
      ],
    };
    wire.callReplies['storageAccess'] = '{"granted":false}';
    await expectLater(
      engine.connect(
        username: 'me',
        password: 'secret',
        listenPort: 50300,
        networkId: '100',
        setup: EngineSetup(shareParts: [part]),
      ),
      throwsA(isA<SoulseekEngineException>()),
    );
    expect(wire.calls, contains('soulseekEngineGrantStorage'));
    expect(wire.calls, isNot(contains('soulseekEngineConnect')));
    expect(wire.calls.last, 'soulseekEngineUnbind');
  });

  test('setup: an empty share needs no read access', () async {
    await engine.connect(
      username: 'me',
      password: 'secret',
      listenPort: 50300,
      networkId: '100',
      setup: const EngineSetup(
        shareParts: [
          {'part': 0, 'parts': 1, 'root': '/s', 'files': <Object>[]},
        ],
      ),
    );
    expect(wire.calls, isNot(contains('soulseekEngineGrantStorage')));
    expect(wire.calls.last, 'soulseekEngineConnect');
  });

  test('call: too much at once is refused before the wire', () async {
    await connect();
    wire.calls.clear();
    final big = 'a' * NativeSoulseekEngine.maxCallArgsBytes;
    await expectLater(
      engine.call('setShares', {'chunk': big}),
      throwsA(isA<SoulseekEngineException>()),
    );
    expect(wire.calls, isEmpty);
  });

  test('events: typed, only during the session, bad JSON dropped', () async {
    final got = <EngineEvent>[];
    engine.events.listen(got.add);
    await connect();
    wire
      ..emit({'kind': 'event', 'type': 'message', 'json': '{"id":7}'})
      ..emit({'kind': 'event', 'type': 'message', 'json': 'nope'})
      ..emit({'kind': 'event', 'json': '{"id":8}'});
    await pump();
    expect(got.single.type, 'message');
    expect(got.single.data, {'id': 7});

    await engine.disconnect();
    wire.emit({'kind': 'event', 'type': 'message', 'json': '{"id":9}'});
    await pump();
    expect(got, hasLength(1));
  });

  test(
    'connected end to end: the session drives the engine over the wire',
    () async {
      final platform = FakePlatform();
      final session = SoulseekSession(
        platform: platform,
        config: () => const SoulseekConfig(
          enabled: true,
          username: 'me',
          password: 'secret',
          listenPort: 50300,
        ),
        engineFor: (_) => engine,
      );
      addTearDown(session.dispose);

      final results = await session.search('artist');
      expect(session.phase, SoulseekPhase.online);
      expect(wire.args['soulseekEngineConnect']!['networkId'], '100');
      final got = <SoulseekResponse>[];
      final done = Completer<void>();
      results.listen(got.add, onDone: done.complete);
      await pump();
      final id = wire.idOf('soulseekEngineSearch');
      wire
        ..emit({
          'kind': 'searchResponse',
          'id': id,
          'json': response('peer', ['01.flac']),
        })
        ..emit({'kind': 'searchDone', 'id': id});
      await done.future;
      expect(got.single.username, 'peer');

      // The engine's process dies: Mai-An goes offline and says why.
      wire.emit({'kind': 'ended', 'reason': 'died', 'message': 'gone'});
      await pump();
      await pump();
      expect(session.phase, SoulseekPhase.offline);
      expect(wire.calls.last, 'soulseekEngineUnbind');
    },
  );

  group('client version (step 8)', () {
    test('taken or invalid numbers are refused; the default is free', () {
      expect(
        soulseekClientVersionProblem(kSoulseekDefaultClientVersion),
        isNull,
      );
      for (final v in [0, -1, 100, 760, 7601, 52031, 7699999, 9999]) {
        expect(soulseekClientVersionProblem(v), isNotNull, reason: '$v');
      }
      for (final v in [1, 759, 7700000]) {
        expect(soulseekClientVersionProblem(v), isNull, reason: '$v');
      }
    });

    test('config: missing or taken falls back to the default', () {
      expect(
        SoulseekConfig.fromToml(const {}).clientVersion,
        kSoulseekDefaultClientVersion,
      );
      expect(
        SoulseekConfig.fromToml(const {'client_version': 760}).clientVersion,
        kSoulseekDefaultClientVersion,
      );
      expect(
        SoulseekConfig.fromToml(const {
          'client_version': 7700001,
        }).clientVersion,
        7700001,
      );
    });
  });
}
