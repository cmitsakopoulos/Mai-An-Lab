import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Third-party licences for the Rust crates statically linked into
/// `libmaian_p2p.so` (iroh, rustls, ring, tokio, qrcode, rqrr, and their
/// transitive dependencies).
///
/// Regenerate `assets/licenses/maian_p2p_LICENSES.txt` by running
/// `python3 maian_p2p/collect_licenses.py` whenever `maian_p2p/Cargo.lock`
/// changes.
abstract final class P2pLegal {
  static const licenseAsset = 'assets/licenses/maian_p2p_LICENSES.txt';

  /// Adds the bundled Rust crate licences to Flutter's Licenses page.
  static void register() {
    LicenseRegistry.addLicense(() async* {
      final text = await rootBundle.loadString(licenseAsset);
      yield LicenseEntryWithLineBreaks(const [
        'maian_p2p (iroh & Rust crates)',
      ], text);
    });
  }
}
