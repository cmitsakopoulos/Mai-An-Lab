import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/p2p_legal.dart';

void main() {
  test('bundled maian_p2p licence asset exists and names iroh', () {
    final file = File(P2pLegal.licenseAsset);
    expect(file.existsSync(), isTrue);
    final text = file.readAsStringSync();
    expect(text, contains('iroh'));
    expect(text, contains('Apache License'));
    expect(text, contains('MIT'));
  });

  test('P2pLegal.register adds maian_p2p entry to LicenseRegistry', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    P2pLegal.register();
    final entries = await LicenseRegistry.licenses.toList();
    expect(
      entries.any(
        (e) => e.packages.contains('maian_p2p (iroh & Rust crates)'),
      ),
      isTrue,
    );
  });
}
