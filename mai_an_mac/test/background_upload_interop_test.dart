import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

import '../src/background_upload.dart';

void main() {
  test(
    'the iPhone sealer and the receiver agree across record boundaries',
    () async {
      final dir = await Directory.systemTemp.createTemp('upload-interop-');
      addTearDown(() => dir.delete(recursive: true));
      final swift = File('${dir.path}/main.swift');
      await swift.writeAsString(r'''
import Foundation
let args = CommandLine.arguments
let key = Data(base64Encoded: args[1])!
try UploadSealer.stage(URL(fileURLWithPath: args[2]), size: Int(args[3])!,
                       key: key, to: URL(fileURLWithPath: args[4]))
''');
      final program = '${dir.path}/stage';
      final build = await Process.run('xcrun', [
        'swiftc',
        'test/fixtures/UploadSealer.swift',
        swift.path,
        '-o',
        program,
      ]);
      expect(build.exitCode, 0, reason: build.stderr.toString());
      const token = 'synthetic phone';
      final tickets = BackgroundUploads();
      for (final size in [1, UploadTicket.block, 2 * UploadTicket.block + 7]) {
        final input = File('${dir.path}/$size.flac');
        final output = File('${dir.path}/$size.sealed');
        final data = List<int>.generate(size, (i) => i % 233);
        await input.writeAsBytes(data);
        final ticket = tickets.issue({}, token, size, input.path, {}, true)!;
        final key = Hmac(
          sha256,
          utf8.encode(token),
        ).convert(utf8.encode('mai-an-upload-v1:${ticket.id}')).bytes;
        final result = await Process.run(program, [
          base64Encode(key),
          input.path,
          '$size',
          output.path,
        ]);
        expect(result.exitCode, 0, reason: result.stderr.toString());
        expect(await output.length(), ticket.wireLength);
        final decoded = ticket.open(output.openRead());
        expect(await sha256.bind(decoded).first, sha256.convert(data));
      }
    },
    skip: !Platform.isMacOS,
    timeout: const Timeout(Duration(minutes: 2)),
  );
}
