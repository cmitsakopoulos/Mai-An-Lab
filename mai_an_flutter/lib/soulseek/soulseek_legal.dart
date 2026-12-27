import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Legal notices for the Soulseek engine (a separate APK built on
/// Soulseek.NET, GPL-3.0 with section 7 Additional Terms).
///
/// The Additional Terms ask that the licence notices stay intact and
/// prominently visible in the interface (2a) and that the full licence,
/// Additional Terms included, goes with every copy (2d). Mai-An is the
/// engine's only interface, so the notices live here: in Settings → About
/// and in the Licenses page.
abstract final class SoulseekLegal {
  static const engineName = 'Mai-An Soulseek Engine';
  static const libraryUrl = 'https://github.com/jpdillingham/Soulseek.NET';
  static const licenseAsset = 'assets/licenses/soulseek_net_LICENSE.txt';

  /// Shown in About. The engine is built from the library with small patches
  /// (soulseek_engine/deps), so it says it is a modified version (3a), and
  /// doesn't use the library's name as branding (4d).
  static const notice =
      'Mai-An uses the $engineName, a modified '
      'version of Soulseek.NET by JP Dillingham. Soulseek.NET is licensed under '
      'the GNU General Public License v3.0 with Additional Terms under its '
      'Section 7; the engine is licensed under the same terms. Mai-An and the '
      'engine are not maintained by, endorsed by, or affiliated with the '
      'Soulseek.NET project, its author, or Soulseek.';

  static const directNotice =
      'Mai-An Direct is a modified version of Soulseek.NET by JP Dillingham. '
      'It uses typed callbacks for iOS. It is not maintained by, endorsed by, '
      'or affiliated with the Soulseek.NET project or its author(s).';

  /// Additional Terms 1: the library's authors disclaim endorsement.
  static const disclaimer =
      "Soulseek.NET's authors do not condone, endorse, or support the "
      'unauthorized sharing of copyrighted works. You are responsible for '
      'what you share and download, and for following the law and the '
      "network's rules.";

  /// Adds the full licence to Flutter's Licenses page.
  static void register() {
    LicenseRegistry.addLicense(() async* {
      final text = await rootBundle.loadString(licenseAsset);
      yield LicenseEntryWithLineBreaks(const [
        'Soulseek.NET',
        engineName,
      ], text);
    });
  }
}
