// play.send (Library 4.0 step 2.9b): the Mac asks for a song only the
// phone holds; the phone sends it, asks first on a costly link, and never
// sends a file outside its library.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/link_cost.dart';
import 'package:mai_an_lab/sync/play_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

void main() {
  late Directory tmp;
  late File song;
  late List<(String, File?, String?)> sent;
  late bool connected;
  late (LinkCost?, HeavyVerdict) linkCost;
  late RemotePlayService svc;
  var failUpload = false;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('play_rpc');
    song = File('${tmp.path}/Isobel.m4a')
      ..writeAsBytesSync(List.filled(1234, 7));
    sent = [];
    connected = true;
    failUpload = false;
    linkCost = (null, HeavyVerdict.go);
    svc = RemotePlayService(
      hasTrack: (p) async => p == song.path,
      upload: () => connected
          ? (token, {file, error}) async {
              if (failUpload && file != null) throw StateError('cable out');
              sent.add((token, file, error));
            }
          : null,
      cost: () async => linkCost,
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('a library song is sent under the token', () async {
    final r = await svc.send({'path': song.path, 'token': 't1'});
    expect(r, {'started': true, 'bytes': 1234});
    await settle();
    expect(sent.single.$1, 't1');
    expect(sent.single.$2!.path, song.path);
  });

  test('a costly link asks first, unless confirmed', () async {
    linkCost = (
      const LinkCost(relayed: false, metered: true),
      HeavyVerdict.ask,
    );
    final q = await svc.send({'path': song.path, 'token': 't1'});
    expect(q['needsConfirm'], isTrue);
    expect(q['started'], isFalse);
    expect(q['message'], isA<String>());
    await settle();
    expect(sent, isEmpty);
    final y = await svc.send({
      'path': song.path,
      'token': 't2',
      'confirmed': true,
    });
    expect(y['started'], isTrue);
    await settle();
    expect(sent.single.$1, 't2');
  });

  test('a failure on the way is sent as an error', () async {
    failUpload = true;
    await svc.send({'path': song.path, 'token': 't1'});
    await settle();
    await settle();
    expect(sent.single.$3, contains('cable out'));
  });

  test('outside the library, missing, or unconnected: refused', () async {
    Future<String> code(Map<String, Object?> p) async {
      try {
        await svc.send(p);
      } on RpcException catch (e) {
        return e.code;
      }
      return 'none';
    }

    expect(await code({'path': song.path}), RpcException.badArgs);
    expect(
      await code({'path': '/etc/hosts', 'token': 't'}),
      RpcException.notFound,
    );
    song.deleteSync();
    expect(
      await code({'path': song.path, 'token': 't'}),
      RpcException.notFound,
    );
    connected = false;
    expect(
      await code({'path': song.path, 'token': 't'}),
      RpcException.unavailable,
    );
    expect(sent, isEmpty);
  });

  test('registered as play.send', () {
    final rpc = RpcRegistry();
    svc.registerRpc(rpc);
    expect(rpc.can.containsKey('play.send'), isTrue);
  });
}
