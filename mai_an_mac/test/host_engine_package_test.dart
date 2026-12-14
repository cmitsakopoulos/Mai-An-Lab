import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart' show Ed25519, SimplePublicKey;
import 'package:test/test.dart';

import '../src/addressed_download_runner.dart';
import '../src/host_engine_package.dart';
import '../src/host_soulseek.dart';
import '../src/soulseek_download_runner.dart';

void main() {
  late Directory scratch;
  setUp(() {
    scratch = Directory.systemTemp.createTempSync('engine-package-');
    addTearDown(() => scratch.deleteSync(recursive: true));
  });
  test('only audio in the explicit share, with no symlink escape', () async {
    final folder = Directory('${scratch.path}/Soulseek Share')..createSync();
    final outside = File('${scratch.path}/private.flac')
      ..writeAsStringSync('private');
    Link('${folder.path}/hidden.flac').createSync(outside.path);
    File('${folder.path}/notes.txt').writeAsStringSync('not music');
    File('${folder.path}/track.flac').writeAsStringSync('audio');
    final entries = await hostShares(folder);
    expect(entries.single.path, endsWith('track.flac'));
  });
  test(
    'signed host package enforces release key, platform, version, engine and license hashes',
    () async {
      final rid = HostEnginePackage.rid;
      final platform = Directory('${scratch.path}/$rid')..createSync();
      final files = <Map<String, Object?>>[];
      for (final name in ['maian-soulseek-engine', 'LICENSE']) {
        final f = File('${platform.path}/$name')..writeAsStringSync(name);
        files.add({
          'rid': rid,
          'path': '$rid/$name',
          'size': f.lengthSync(),
          'sha256': sha256.convert(f.readAsBytesSync()).toString(),
        });
      }
      final m = File('${scratch.path}/manifest.json')
        ..writeAsStringSync(
          jsonEncode({
            'name': 'maian-soulseek-engine',
            'engineVersion': 7,
            'apiVersion': 2,
            'server': 'server.slsknet.org:2271',
            'files': files,
          }),
        );
      final signer = Ed25519();
      final pair = await signer.newKeyPair();
      final sig = await signer.sign(m.readAsBytesSync(), keyPair: pair);
      File('${m.path}.sig').writeAsStringSync(base64Encode(sig.bytes));
      final package = HostEnginePackage(
        scratch,
        key: base64Encode((sig.publicKey as SimplePublicKey).bytes),
      );
      expect((await package.verify()).version, 7);
      final refused = throwsA(isA<DownloadFailure>());
      await expectLater(package.verify(minimumVersion: 8), refused);
      await expectLater(HostEnginePackage(scratch, key: '').verify(), refused);
      File('${platform.path}/LICENSE').writeAsStringSync('CHANGED');
      await expectLater(package.verify(), refused);
      File('${platform.path}/LICENSE').writeAsStringSync('LICENSE');
      File(
        '${platform.path}/maian-soulseek-engine',
      ).writeAsStringSync('changed');
      await expectLater(package.verify(), refused);
    },
  );
  final binary = Platform.environment['MAIAN_TEST_HOST_ENGINE'];
  test(
    'real guarded binary uses private API v2, refuses unguarded connect and exits',
    () async {
      final engine = await HostSoulseek.start(binary!, scratch, 7);
      try {
        final result = await engine.call('apiVersion');
        expect(result['guardLeaseSeconds'], 15);
        await expectLater(
          engine.call('connect', {
            'username': 'fixture',
            'password': 'unused',
            'listenPort': 50000,
          }),
          throwsA(isA<DownloadFailure>()),
        );
      } finally {
        await engine.close();
      }
    },
    skip: binary == null
        ? 'Supply MAIAN_TEST_HOST_ENGINE for guarded package smoke test'
        : false,
  );
}
