import 'dart:io';

const p2pTestLibrary = '../maian_p2p/target/release/libmaian_p2p.dylib';

String? p2pTestSkip({bool needsInternet = false}) {
  final optedIn = Platform.environment['MAIAN_P2P_TEST'] == '1';
  if (needsInternet && !optedIn) {
    return 'set MAIAN_P2P_TEST=1 (needs the internet)';
  }
  if (File(p2pTestLibrary).existsSync()) return null;
  const missing =
      'Missing $p2pTestLibrary. Run maian_p2p/build.sh --mac from the '
      'repository root with current stable Rust.';
  if (optedIn) throw StateError(missing);
  return missing;
}
