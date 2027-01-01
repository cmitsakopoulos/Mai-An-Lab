import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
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

/// Optional, always-visible safety code derived symmetrically from two
/// household identity keys (PLAN_FRIENDS P1, §7.6). Both households see the
/// exact same six words and can compare them out-of-band if they wish.
String friendSafetyCode(String idA, String idB) {
  final first = idA.compareTo(idB) <= 0 ? idA : idB;
  final second = idA.compareTo(idB) <= 0 ? idB : idA;
  final digest = crypto.sha256
      .convert(utf8.encode('maian.safety.v1|$first|$second'))
      .bytes;
  final w = [for (var i = 0; i < 6; i++) _safetyWords[digest[i]]];
  return '${w[0]} ${w[1]} ${w[2]} · ${w[3]} ${w[4]} ${w[5]}';
}

/// [friendSafetyCode] when both keys are valid 64-hex identity keys, else null.
String? friendSafetyCodeOrNull(String? idA, String? idB) =>
    isKeyHex(idA) && isKeyHex(idB) ? friendSafetyCode(idA!, idB!) : null;

const _safetyWords = <String>[
  'acorn',
  'alder',
  'amber',
  'anchor',
  'apple',
  'apron',
  'arch',
  'aspen',
  'atlas',
  'autumn',
  'badge',
  'baker',
  'bamboo',
  'banjo',
  'barge',
  'basil',
  'basin',
  'beacon',
  'beech',
  'berry',
  'birch',
  'bison',
  'bloom',
  'bluff',
  'boulder',
  'breeze',
  'bridge',
  'brook',
  'brush',
  'cabin',
  'cairn',
  'camel',
  'canal',
  'candle',
  'canopy',
  'canyon',
  'caper',
  'cedar',
  'cello',
  'chalk',
  'chime',
  'cider',
  'cliff',
  'cloud',
  'clover',
  'coach',
  'coast',
  'cobalt',
  'cocoa',
  'comet',
  'compass',
  'copper',
  'coral',
  'cotton',
  'cove',
  'crane',
  'creek',
  'crest',
  'crocus',
  'crown',
  'crystal',
  'cypress',
  'daisy',
  'dawn',
  'delta',
  'dew',
  'diner',
  'dolphin',
  'dove',
  'drift',
  'drum',
  'dune',
  'eagle',
  'earth',
  'echo',
  'elder',
  'elm',
  'ember',
  'fable',
  'falcon',
  'fern',
  'fiddle',
  'field',
  'fig',
  'finch',
  'fjord',
  'flame',
  'flint',
  'flora',
  'flute',
  'fog',
  'forest',
  'forge',
  'fossil',
  'fox',
  'frost',
  'gable',
  'garden',
  'garnet',
  'gecko',
  'geyser',
  'ginger',
  'glade',
  'glass',
  'glen',
  'globe',
  'gold',
  'granite',
  'grape',
  'grove',
  'gull',
  'harbor',
  'harp',
  'harvest',
  'hawk',
  'hazel',
  'hearth',
  'heather',
  'heron',
  'hill',
  'hollow',
  'honey',
  'horizon',
  'hound',
  'ibis',
  'icicle',
  'indigo',
  'inlet',
  'iris',
  'island',
  'ivory',
  'ivy',
  'jade',
  'jasper',
  'jay',
  'juniper',
  'kayak',
  'kelp',
  'kestrel',
  'kettle',
  'key',
  'kiln',
  'kite',
  'knoll',
  'lagoon',
  'lake',
  'lamp',
  'lantern',
  'larch',
  'lark',
  'laurel',
  'lava',
  'leaf',
  'lemon',
  'lichen',
  'lilac',
  'lily',
  'lime',
  'linden',
  'linen',
  'lizard',
  'lodge',
  'lofty',
  'lotus',
  'lunar',
  'lynx',
  'magpie',
  'mango',
  'maple',
  'marble',
  'marina',
  'marsh',
  'meadow',
  'melon',
  'mesa',
  'mille',
  'mint',
  'mirror',
  'mist',
  'moose',
  'moss',
  'moth',
  'mural',
  'myrtle',
  'nectar',
  'needle',
  'nest',
  'nettle',
  'nickel',
  'north',
  'nutmeg',
  'oak',
  'oasis',
  'oar',
  'oat',
  'ocean',
  'ochre',
  'olive',
  'onyx',
  'opal',
  'orange',
  'orchid',
  'oriole',
  'osprey',
  'otter',
  'owl',
  'paddle',
  'palm',
  'panda',
  'pansy',
  'paper',
  'park',
  'parrot',
  'path',
  'peach',
  'peak',
  'pearl',
  'pebble',
  'pecan',
  'pelican',
  'penny',
  'peony',
  'pepper',
  'perch',
  'petal',
  'pewter',
  'piano',
  'pine',
  'piper',
  'planet',
  'plaza',
  'plum',
  'pocket',
  'pond',
  'poplar',
  'poppy',
  'porch',
  'prism',
  'puffin',
  'pulse',
  'quartz',
  'quail',
  'quill',
  'quince',
  'rabbit',
  'rain',
  'raven',
  'reed',
  'reef',
  'ridge',
  'ripple',
  'river',
  'robin',
  'rock',
  'rose',
  'rowan',
];
