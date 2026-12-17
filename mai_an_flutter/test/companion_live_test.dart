import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';

void main() {
  test(
    'public Companion uses the pinned live endpoint and imports a WAV',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'maian-public-controller-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final cert = '${dir.path}/cert.pem';
      final key = '${dir.path}/key.pem';
      final generate = await Process.run('openssl', [
        'req',
        '-x509',
        '-nodes',
        '-newkey',
        'rsa:2048',
        '-days',
        '1',
        '-subj',
        '/CN=localhost',
        '-keyout',
        key,
        '-out',
        cert,
      ]);
      expect(generate.exitCode, 0);
      final der = base64Decode(
        File(
          cert,
        ).readAsLinesSync().where((line) => !line.startsWith('-----')).join(),
      );
      final context = SecurityContext()
        ..useCertificateChain(cert)
        ..usePrivateKey(key);
      final server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        context,
      );
      addTearDown(() => server.close(force: true));
      final testZone = Zone.current;
      Future<T> withFixture<T>(Future<T> Function() action) =>
          IOOverrides.runZoned(
            action,
            socketStartConnect: (host, port, {sourceAddress, sourcePort = 0}) {
              expect(host, '127.0.0.1');
              expect(port, 47380);
              return testZone.run(() => Socket.startConnect(host, server.port));
            },
          );
      final operations = <String>[];
      var attempts = 0;
      final cancelled = Completer<void>();
      final audio = Uint8List(46);
      final header = ByteData.sublistView(audio);
      void tag(int offset, String value) =>
          audio.setAll(offset, ascii.encode(value));
      tag(0, 'RIFF');
      header.setUint32(4, 38, Endian.little);
      tag(8, 'WAVEfmt ');
      header.setUint32(16, 16, Endian.little);
      header.setUint16(20, 1, Endian.little);
      header.setUint16(22, 1, Endian.little);
      header.setUint32(24, 8000, Endian.little);
      header.setUint32(28, 16000, Endian.little);
      header.setUint16(32, 2, Endian.little);
      header.setUint16(34, 16, Endian.little);
      tag(36, 'data');
      header.setUint32(40, 2, Endian.little);
      const filename = r'@@Original\Local original.wav';
      server.listen((req) async {
        expect(req.uri.path, '/live/session');
        expect(
          req.headers.value('authorization'),
          'Bearer disposable-controller',
        );
        final ws = await WebSocketTransformer.upgrade(req);
        ws.add(
          jsonEncode({'kind': 'ready', 'apiVersion': 2, 'network': 'public'}),
        );
        await for (final line in ws) {
          final command = jsonDecode(line as String) as Map;
          operations.add(command['method'] as String);
          final id = command['id'];
          if (command['method'] == 'search') {
            ws.add(
              jsonEncode({
                'kind': 'searchResponse',
                'id': id,
                'json': {
                  'username': 'original-peer',
                  'files': [
                    {'filename': filename, 'size': audio.length},
                  ],
                },
              }),
            );
            ws.add(jsonEncode({'kind': 'searchDone', 'id': id}));
          } else if (command['received'] != null) {
            if (attempts == 2) continue; // Leave the first chunk on disk.
            expect(command['received'], audio.length);
            ws.add(
              jsonEncode({'kind': 'fileEnd', 'id': id, 'size': audio.length}),
            );
          } else if (command['method'] == 'download') {
            attempts++;
            ws.add(
              jsonEncode({
                'kind': 'fileChunk',
                'offset': attempts == 3 ? 1 : 0,
                'id': id,
                'data': base64Encode(
                  attempts == 2 ? audio.sublist(0, 12) : audio,
                ),
              }),
            );
          } else if (command['method'] == 'cancel' && attempts == 2) {
            if (!cancelled.isCompleted) cancelled.complete();
          }
        }
      });
      final wrong = CompanionLabPairing(
        '127.0.0.1',
        Uint8List.fromList(der)..[0] ^= 1,
        pairedDeviceKey: 'must-never-be-sent',
      );
      addTearDown(wrong.dispose);
      await expectLater(
        withFixture(() => wrong.open(live: true)),
        throwsA(isA<HandshakeException>()),
      );
      final pair = CompanionLabPairing(
        '127.0.0.1',
        der,
        pairedDeviceKey: 'disposable-controller',
      );
      addTearDown(pair.dispose);
      final engine = CompanionLabEngine(
        pair,
        Directory('${dir.path}/Music'),
        live: true,
      );
      addTearDown(engine.disconnect);
      await withFixture(
        () => engine.connect(
          username: '',
          password: '',
          listenPort: 0,
          networkId: 'companion',
        ),
      );
      // Build 27's public helper uses API 2 without a community capability.
      expect(engine.communityScope, isNull);
      await expectLater(engine.call('roomList'), throwsUnsupportedError);
      expect(operations, isNot(contains('call')));
      final hit = await engine.search('original').first;
      final completed = await engine
          .download(hit.username, hit.files.single)
          .firstWhere((u) => u.state == TransferState.completed);
      expect(File(completed.localPath!).readAsBytesSync(), audio);
      expect(operations, containsAllInOrder(['search', 'download']));
      final progress = Completer<void>();
      final second = engine.download(hit.username, hit.files.single).listen((
        u,
      ) {
        if (u.bytes == 12 && !progress.isCompleted) progress.complete();
      });
      await progress.future.timeout(const Duration(seconds: 5));
      await second.cancel();
      await cancelled.future.timeout(const Duration(seconds: 5));
      final failed = await engine.download(hit.username, hit.files.single).last;
      expect(failed.state, TransferState.failed);
      final files = Directory('${dir.path}/Music').listSync(recursive: true);
      expect(files.whereType<File>().map((f) => f.path), [completed.localPath]);
      expect(files.any((f) => f.path.contains('.soulseek-part-')), isFalse);
    },
    skip: !Platform.isMacOS,
  );
}
