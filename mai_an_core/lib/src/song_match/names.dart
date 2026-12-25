import '../catalogue.dart' show Catalogue;

/// Song names as services know them. Files carry what shops and rippers put
/// in them ("Better Things Explicit", "Migos/Lil Uzi Vert"); a search with
/// that finds nothing.

/// Another take of a song, which is another recording: never matched to the
/// plain one.
final _takes = <String, RegExp>{
  'live': RegExp(r'\b(live|unplugged|en vivo|ao vivo)\b'),
  'remix': RegExp(r'\b(remix|rmx|bootleg|mashup)\b'),
  'acoustic': RegExp(r'\bacoustic\b'),
  'instrumental': RegExp(r'\binstrumental\b'),
  'karaoke': RegExp(r'\bkaraoke\b'),
  'demo': RegExp(r'\bdemo\b'),
  'acapella': RegExp(r'\ba ?cap+ella\b'),
  'sped up': RegExp(r'\b(sped up|speed up|nightcore)\b'),
  'slowed': RegExp(r'\b(slowed|reverb)\b'),
};

final _bracket = RegExp(r'[(\[]([^()\[\]]*)[)\]]');

/// A bracket, or an end after " - ", that says something about the release
/// and nothing about the song.
final _noise = RegExp(
  r'^\s*(?:'
  r'(?:explicit|clean|dirty)(?: version| lyrics)?'
  r'|(?:feat|ft)\b.*|featuring\b.*|prod\b.*'
  r'|with (?!(?:you|me|us|my|the|a|or|your|love)\b).+'
  r'|(?:.*\b)?re-?master(?:ed)?\b.*'
  r'|(?:.*\b)?(?:bonus|hidden) track\b.*|bonus'
  r'|(?:.*\b)?(?:deluxe|anniversary|expanded)\b.*'
  r'|(?:original )?(?:album|single|main|lp|mono|stereo) (?:version|mix)'
  r'|original (?:version|mix)'
  r'|mono|stereo'
  r')\s*$',
  caseSensitive: false,
);

final _credit = RegExp(
  r'\s(?:feat\.?|ft\.?|featuring)\s.*$',
  caseSensitive: false,
);
final _explicitEnd = RegExp(r'\s+explicit\s*$', caseSensitive: false);

/// [title] without what only describes the release. What makes it another
/// take ("(Live)", "(X Remix)") stays. Never empty for a title that isn't.
String cleanTitle(String title) {
  bool drop(String part) => _noise.hasMatch(part) && _takesIn(part).isEmpty;
  var t = title.replaceAllMapped(_bracket, (m) => drop(m[1]!) ? ' ' : m[0]!);
  final dash = t.lastIndexOf(RegExp(r'\s[-–—]\s'));
  if (dash > 0 && drop(t.substring(dash + 3))) t = t.substring(0, dash);
  t = t.replaceFirst(_credit, '').replaceFirst(_explicitEnd, '');
  t = t.replaceAll(RegExp(r'\s+'), ' ').trim();
  return Catalogue.fold(t).isEmpty ? title.trim() : t;
}

Set<String> _takesIn(String s) {
  final f = Catalogue.fold(s);
  return {
    for (final e in _takes.entries)
      if (e.value.hasMatch(f)) e.key,
  };
}

/// Which take the song is: read from the brackets and the end after " - " of
/// its [title] (so "Live Forever" is no concert), and from [album] and [note]
/// (MusicBrainz's comment) for a live one.
Set<String> takesOf(String title, {String album = '', String note = ''}) {
  final out = <String>{};
  for (final m in _bracket.allMatches(title)) {
    out.addAll(_takesIn(m[1]!));
  }
  final dash = title.lastIndexOf(RegExp(r'\s[-–—]\s'));
  if (dash > 0) out.addAll(_takesIn(title.substring(dash + 3)));
  final a = Catalogue.fold(album);
  if (RegExp(r'^live (at|in|from|on)\b|\bunplugged\b|\blive$').hasMatch(a)) {
    out.add('live');
  }
  for (final m in _bracket.allMatches(album)) {
    if (_takesIn(m[1]!).contains('live')) out.add('live');
  }
  out.addAll(_takesIn(note));
  return out;
}

final _joins = RegExp(
  r'\s*[;,]\s*|\s+/\s*|\s*/\s+|\s+(?:&|\+|x|×|·|vs\.?|feat\.?|ft\.?|featuring)\s+',
  caseSensitive: false,
);

/// The names in an artist credit, the lead first. Only a guess ("Tyler, The
/// Creator" comes apart too), so the whole credit is always tried as well.
List<String> creditedArtists(String artist) {
  final out = <String>[];
  for (final p in artist.split(_joins)) {
    // "Migos/Lil Uzi Vert" is two artists, "AC/DC" is one.
    final halves = p.split('/').map((h) => h.trim()).toList();
    final apart = halves.length > 1 && halves.any((h) => h.length > 3);
    for (final h in apart ? halves : [p.trim()]) {
      if (h.isNotEmpty && !out.contains(h)) out.add(h);
    }
  }
  return out.isEmpty ? [artist.trim()] : out;
}

String leadArtist(String artist) => creditedArtists(artist).first;

/// What a credit by several says before each place it comes apart, the longest
/// first: "Ann & The Bobs, Cy" is "Ann & The Bobs", or "Ann". Empty for a
/// credit in one piece.
List<String> namesBefore(String artist) {
  final cuts = <int>[];
  void slashes(int from, int to) {
    final p = artist.substring(from, to);
    // As in [creditedArtists]: "AC/DC" is one.
    if (!p.contains('/') || !p.split('/').any((h) => h.trim().length > 3)) {
      return;
    }
    for (final m in '/'.allMatches(p)) {
      cuts.add(from + m.start);
    }
  }

  var from = 0;
  for (final m in _joins.allMatches(artist)) {
    slashes(from, m.start);
    cuts.add(m.start);
    from = m.end;
  }
  slashes(from, artist.length);
  return {
    for (final c in cuts.reversed)
      if (artist.substring(0, c).trim() case final n when n.isNotEmpty) n,
  }.toList();
}

final _notWord = RegExp(r'[^\p{L}\p{N}*]+', unicode: true);

/// The words of a title with letters starred out ("N***a").
List<String> _starred(String title) => [
  for (final w in title.split(_notWord))
    if (w.isNotEmpty) w,
];

/// Whether [a] and [b] are the same title, one with letters starred out.
bool _sameButStars(String a, String b) {
  final (x, y) = a.contains('*') ? (a, b) : (b, a);
  final p = _starred(x), q = _starred(y);
  if (p.length != q.length) return false;
  for (var i = 0; i < p.length; i++) {
    if (!p[i].contains('*')) {
      if (Catalogue.fold(p[i]) != Catalogue.fold(q[i])) return false;
      continue;
    }
    final like = p[i].split(RegExp(r'\*+')).map(Catalogue.fold);
    // Nothing but stars could be any word.
    if (like.every((s) => s.isEmpty)) return false;
    if (!RegExp(
      '^${like.join(r'\p{L}{1,9}')}\$',
      unicode: true,
    ).hasMatch(Catalogue.fold(q[i].replaceAll('*', 'x')))) {
      return false;
    }
  }
  return p.isNotEmpty;
}

/// The words of [title] to look for when some of its letters are starred out;
/// empty when none are.
List<String> wordsBesideStars(String title) => !title.contains('*')
    ? const []
    : [
        for (final w in _starred(title))
          if (!w.contains('*')) w.toLowerCase(),
      ];

/// How well two titles agree: 2 the same, 1 a slip of spelling apart, 0 not.
int titleAgreement(String a, String b) {
  final p = cleanTitle(a), q = cleanTitle(b);
  if ((p.contains('*') || q.contains('*')) && _sameButStars(p, q)) return 2;
  // "(Extended Version)" is "[Extended]".
  String key(String s) => Catalogue.fold(
    s,
  ).replaceFirst(RegExp(r'\bextended (?:version|mix)$'), 'extended');
  final x = key(p), y = key(q);
  if (x.isEmpty || y.isEmpty) return 0;
  if (x == y || x.replaceAll(' ', '') == y.replaceAll(' ', '')) return 2;
  // Numbers tell songs apart ("Part 1", "Part 2"): they must be the same.
  final digits = RegExp(r'\d+');
  String nums(String s) => digits.allMatches(s).map((m) => m[0]).join(' ');
  if (nums(x) != nums(y)) return 0;
  final longest = x.length > y.length ? x.length : y.length;
  if (longest < 6) return 0;
  return _distance(x, y) <= (longest / 8).ceil() ? 1 : 0;
}

/// Whether [theirs] names the artist (or one of the artists) of [ours].
/// "Karras Vasilis" is "Vasilis Karras".
bool artistAgrees(String ours, String theirs) {
  String key(String s) =>
      (Catalogue.fold(s).split(' ')..sort()).join(' ').trim();
  final a = key(ours), b = key(theirs);
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b) return true;
  final x = {for (final n in creditedArtists(ours)) key(n)}..remove('');
  final y = {for (final n in creditedArtists(theirs)) key(n)}..remove('');
  // The lead of one is in the other.
  return y.contains(key(leadArtist(ours))) ||
      x.contains(key(leadArtist(theirs)));
}

final _edition = RegExp(
  r'\b(deluxe|expanded|remaster(ed)?|anniversary|edition|version|explicit|'
  r'super|bonus tracks?|ep|single|disc \d+|cd ?\d+)\b|\b\d+(st|nd|rd|th)\b',
);

/// Whether two album names are the same album, whatever the edition.
bool albumAgrees(String a, String b) {
  final fa = Catalogue.fold(a), fb = Catalogue.fold(b);
  if (fa.isEmpty || fb.isEmpty) return false;
  if (fa == fb) return true;
  String core(String s) {
    // The edition is in brackets or after a dash; the name comes first.
    final head = s
        .replaceAllMapped(
          _bracket,
          (m) => _edition.hasMatch(Catalogue.fold(m[1])) ? ' ' : m[0]!,
        )
        .replaceFirstMapped(
          RegExp(r'\s[-–—]\s(.*)$'),
          (m) => _edition.hasMatch(Catalogue.fold(m[1])) ? ' ' : m[0]!,
        );
    return Catalogue.fold(head);
  }

  final x = core(a), y = core(b);
  return x.isNotEmpty && x == y;
}

int _distance(String a, String b) {
  var row = List<int>.generate(b.length + 1, (i) => i);
  for (var i = 1; i <= a.length; i++) {
    final next = List<int>.filled(b.length + 1, i);
    for (var j = 1; j <= b.length; j++) {
      final swap = row[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1);
      final step = (row[j] < next[j - 1] ? row[j] : next[j - 1]) + 1;
      next[j] = swap < step ? swap : step;
    }
    row = next;
  }
  return row.last;
}

/// What the shops call a genre that people call something else.
const _genreWords = {
  'rap': 'hip hop',
  'hiphop': 'hip hop',
  'electro': 'electronic',
  'electronica': 'electronic',
  'r and b': 'r b',
  'rnb': 'r b',
  'latin music': 'latin',
  'films': 'soundtrack',
};

String _genreKey(String g) {
  final s = Catalogue.fold(
    g,
  ).replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ').trim();
  return _genreWords[s] ?? s;
}

/// Whether [shop]'s broad word for a genre ("Rap/Hip Hop") is what [people]
/// say too, as such or more closely ("alternative hip hop").
bool genreAgrees(String shop, Iterable<String> people) {
  final broad = {
    for (final p in shop.split(RegExp(r'[/,;]|\s&\s')))
      if (_genreKey(p) case final k when k.isNotEmpty) k,
  };
  return people.any((g) {
    final k = ' ${_genreKey(g)} ';
    return broad.any((b) => k.contains(' $b '));
  });
}
