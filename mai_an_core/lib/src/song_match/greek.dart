import '../catalogue.dart' show Catalogue;

/// Greek names, which the shops often sell in Latin letters: "Σβήσε το
/// φεγγάρι" by Δημήτρης Μητροπάνος is "Svise To Fegari" by Dimitris
/// Mitropanos there.

final _greek = RegExp(r'\p{Script=Greek}', unicode: true);
final _latin = RegExp(r'\p{Script=Latin}', unicode: true);

bool hasGreek(String s) => _greek.hasMatch(s);

/// How the letters sound, pairs first.
const _pairs = {
  'ου': 'ou',
  'αι': 'e',
  'ει': 'i',
  'οι': 'i',
  'υι': 'i',
  'ντ': 'd',
  'μπ': 'b',
  'γκ': 'g',
  'γγ': 'g',
};
const _letters = {
  'α': 'a', 'β': 'v', 'γ': 'g', 'δ': 'd', 'ε': 'e', 'ζ': 'z', 'η': 'i', //
  'θ': 'th', 'ι': 'i', 'κ': 'k', 'λ': 'l', 'μ': 'm', 'ν': 'n', 'ξ': 'x',
  'ο': 'o', 'π': 'p', 'ρ': 'r', 'σ': 's', 'ς': 's', 'τ': 't', 'υ': 'i',
  'φ': 'f', 'χ': 'h', 'ψ': 'ps', 'ω': 'o',
};
final _upsilon = RegExp(r'([αε])υ(?=([αεηιουωβγδζλμνρ])|)');

/// [s] in Latin letters, as shops write it; anything else stays.
String latinOf(String s) {
  var t = Catalogue.fold(s).replaceAllMapped(
    _upsilon,
    // "αυριο" is "avrio", "ευχη" is "efhi".
    (m) => '${m[1] == 'α' ? 'a' : 'e'}${m[2] == null ? 'f' : 'v'}',
  );
  _pairs.forEach((k, v) => t = t.replaceAll(k, v));
  return t.split('').map((c) => _letters[c] ?? c).join();
}

/// Everybody spells Greek in Latin letters their own way ("Feggari",
/// "Fegari"; "Panta", "Pada"): what is left once those are the same.
String _sound(String s) {
  var t = latinOf(s);
  for (final (from, to) in const [
    ('ph', 'f'),
    ('ch', 'h'),
    ('kh', 'h'),
    ('ks', 'x'),
    ('ou', 'u'),
    ('ai', 'e'),
    ('ei', 'i'),
    ('oi', 'i'),
    ('y', 'i'),
    ('w', 'o'),
    ('nt', 'd'),
    ('mp', 'b'),
    ('gk', 'g'),
    ('ng', 'g'),
    ('j', 'x'),
  ]) {
    t = t.replaceAll(from, to);
  }
  return t.replaceAllMapped(RegExp(r'(.)\1+'), (m) => m[1]!);
}

/// Whether one of [a] and [b] is the other, written in Latin letters.
bool sameInLatin(String a, String b) {
  final (greek, latin) = hasGreek(a) ? (a, b) : (b, a);
  if (!hasGreek(greek) || hasGreek(latin) || !_latin.hasMatch(latin)) {
    return false;
  }
  final x = _sound(greek), y = _sound(latin);
  return x.isNotEmpty && x.replaceAll(' ', '') == y.replaceAll(' ', '');
}
