import 'dart:convert';
import 'dart:io';

import '../src/apk.dart';

/// Archive metadata for the phone interop test's Android platform stub.
void main(List<String> args) {
  final path = args.single;
  final info = ApkInfo.read(path);
  stdout.write(
    jsonEncode({
      'package': info.package,
      'versionCode': info.versionCode,
      'versionName': info.versionName,
      'apkPath': path,
      'signers': [?info.signer],
    }),
  );
}
