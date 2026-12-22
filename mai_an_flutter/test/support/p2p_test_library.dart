import 'dart:io';

final p2pTestLibrary =
    '../maian_p2p/target/release/libmaian_p2p.'
    '${Platform.isMacOS ? 'dylib' : 'so'}';

String? p2pTestSkip({bool needsInternet = false}) {
  final optedIn = Platform.environment['MAIAN_P2P_TEST'] == '1';
  if (needsInternet && !optedIn) {
    return 'set MAIAN_P2P_TEST=1 (needs the internet)';
  }
  if (File(p2pTestLibrary).existsSync()) return null;
  final missing =
      'Missing $p2pTestLibrary. Run maian_p2p/build.sh --mac (on Linux: '
      'cargo build --release in maian_p2p) from the '
      'repository root with current stable Rust.';
  if (optedIn) throw StateError(missing);
  return missing;
}
