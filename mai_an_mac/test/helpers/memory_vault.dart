import '../../src/download_credentials.dart';

/// Keeps logins and the household key in memory, so a Companion made in a
/// test never asks the Mac's login Keychain.
class MemoryVault implements DownloadCredentialVault {
  final stored = <String, String>{};
  @override
  String? read(String source) => stored[source];
  @override
  void write(String source, String value) => stored[source] = value;
  @override
  void delete(String source) => stored.remove(source);
}
