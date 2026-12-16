import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';

final _ed = DartEd25519();

final _hexRe = RegExp(r'^[0-9a-f]{64}$');

/// Whether [s] is a 32-byte key in lower-case hex (iroh's form, also used
/// for identity keys).
bool isKeyHex(Object? s) => s is String && _hexRe.hasMatch(s);

String hex(List<int> b) =>
    b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();

List<int> unhex(String s) => [
  for (var i = 0; i + 1 < s.length; i += 2)
    int.parse(s.substring(i, i + 2), radix: 16),
];

/// The household's friend identity key (Friends plan, section 5): ed25519,
/// signing only. It signs the roster and key rotations, never runs an
/// endpoint. Synced to phones and Companions as a sealed cell; the server
/// can't open it.
class FriendIdentity {
  FriendIdentity._(this._seed, this.publicHex, this.created, this._pair);

  final List<int> _seed;

  /// The public key, hex: how friends name this household.
  final String publicHex;

  /// When it was made (ms since the epoch).
  final int created;
  final SimpleKeyPair _pair;

  static Future<FriendIdentity> fromSeed(List<int> seed, int created) async {
    if (seed.length != 32) throw ArgumentError('seed must be 32 bytes');
    final pair = await _ed.newKeyPairFromSeed(seed);
    final pub = await pair.extractPublicKey();
    return FriendIdentity._(
      List.unmodifiable(seed),
      hex(pub.bytes),
      created,
      pair,
    );
  }

  static Future<FriendIdentity> generate({DateTime? now, Random? random}) {
    final r = random ?? Random.secure();
    return fromSeed(
      List<int>.generate(32, (_) => r.nextInt(256)),
      (now ?? DateTime.now()).millisecondsSinceEpoch,
    );
  }

  /// A signature over [message], base64url.
  Future<String> sign(List<int> message) async {
    final s = await _ed.sign(message, keyPair: _pair);
    return base64Url.encode(s.bytes);
  }

  /// Whether [signature] is [publicHex]'s over [message].
  static Future<bool> verify(
    String publicHex,
    List<int> message,
    Object? signature,
  ) async {
    if (!isKeyHex(publicHex) || signature is! String) return false;
    try {
      final bytes = base64Url.decode(signature);
      if (bytes.length != 64) return false;
      return await _ed.verify(
        message,
        signature: Signature(
          bytes,
          publicKey: SimplePublicKey(
            unhex(publicHex),
            type: KeyPairType.ed25519,
          ),
        ),
      );
    } catch (_) {
      return false;
    }
  }

  /// For the sealed cell only: never shown, logged or backed up in clear.
  String encodeSecret() =>
      jsonEncode({'seed': base64Url.encode(_seed), 'created': created});

  static Future<FriendIdentity?> decodeSecret(String? text) async {
    if (text == null || text.isEmpty) return null;
    try {
      final m = jsonDecode(text);
      if (m is! Map || m['seed'] is! String || m['created'] is! int) {
        return null;
      }
      final seed = base64Url.decode(m['seed'] as String);
      if (seed.length != 32) return null;
      return fromSeed(seed, m['created'] as int);
    } catch (_) {
      return null;
    }
  }
}
