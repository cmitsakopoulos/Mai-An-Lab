import 'catalogue.dart';

/// What a shared folder seems to hold, read from its path (5.3). People name
/// folders like `Artist\1975 - Album [FLAC 24-96]`: the rows show the album,
/// its artist and its year, and covers are looked up with them. Only for what
/// a row shows: downloads, matching and the text filter keep the real names.
typedef SharedAlbum = ({String album, String artist, String year, int? disc});

final _slash = RegExp(r'[\\/]');
final _disc = RegExp(
  r'^(?:(?:7|10|12)\s*)?(?:cd|disc|disk|vinyl|lp)\s*[-_#.]?\s*(\d{1,2})'
  r'(?:\s*[-–—:]?\s*[\[(].*[\])])?$',
  caseSensitive: false,
);

/// A name that says it holds many albums is no artist either.
final _shelf = RegExp(
  r'\b(?:albums|discography|discog|unsorted|downloads|soulseek|mp3|flac)\b',
  caseSensitive: false,
);

/// `1975 - Album`, `[1992] Album` or `Album (1988)`: an album with folders of
/// its own, so the artist is further up.
final _dated = RegExp(
  r'^[\[(]?(?:19|20)\d\d[\])]?\s*[-–—.]?\s+\S|\S\s*[\[(](?:19|20)\d\d[\])]',
);

/// `[EU, 537400-1]`: which pressing it is. `[2011 Remaster]` says more.
final _pressing = RegExp(r'\s*\[[^\[\]]*\d[^\[\]]*\]');
final _edition = RegExp(
  r'remaster|mix|edition|deluxe|expanded|anniversary|version|live|demo|bonus',
  caseSensitive: false,
);
final _release = RegExp(
  r'(?:-(?:\d*cd[smr]?|bootleg|web|(?:special|deluxe) edition|remastered))*'
  r'-(?:flac|mp3|web)-((?:19|20)\d\d)-\w+$',
  caseSensitive: false,
);
final _web = RegExp(r'\s*[-–—]\s*web$', caseSensitive: false);
final _uploader = RegExp(r'\s*\[PMEDIA\].*$', caseSensitive: false);

/// Folders that only sort others: never an artist.
const _shelves = {
  'music', 'my music', 'musik', 'musique', 'musica', 'audio', 'flac', 'mp3', //
  'lossless', 'lossy', 'hi res', 'hires', 'albums', 'album', 'studio albums',
  'eps', 'singles', 'live', 'compilations', 'discography', 'downloads',
  'download', 'complete', 'completed', 'incoming', 'shared', 'share',
  'soulseek', 'soulseek downloads', 'slsk', 'library', 'media', 'new',
  'ep',
  'studio',
  'bootlegs',
  'box sets',
  'various',
  'unsorted',
  'sorted',
  'artists',
  'vinyl',
  'cd',
  'cds',
  'itunes',
};

final _bracket = RegExp(r'\s*[\[({]([^\[\](){}]*)[\])}]');
final _year = RegExp(r'^(?:19|20)\d\d$');
final _yearFirst = RegExp(r'^((?:19|20)\d\d)\s*[-–—.]\s*(?=\S)');
final _yearLast = RegExp(r'\s+[-–—]\s*((?:19|20)\d\d)$');
final _depthRate = RegExp(
  r'^(?:16|24|32)\s*(?:bit|b)?\s*[-/ .x@]\s*'
  r'(?:44(?:[.,]1)?|48|88(?:[.,]2)?|96|176(?:[.,]4)?|192)\s*(?:k|khz)?$',
  caseSensitive: false,
);
final _bitrate = RegExp(r'^(?:128|160|192|224|256|320)$');
final _format = RegExp(
  r'^(?:flac|mp3|aac|m4a|alac|wav|aiff?|ape|ogg|opus|wma|cbr|vbr|v0|v2|web|'
  r'cd|cdrip|rip|webrip|lossless|hi|res|hires|eac|log|cue|'
  r'\d+(?:[.,]\d+)?(?:k|khz|kbps|kbit|bits?|b))$',
  caseSensitive: false,
);
final _formatLast = RegExp(
  r'[\s,.–—-]+(?:flac|mp3|alac|aac|lossless|(?:16|24)[ -]?bit|'
  r'(?:16|24)[-/](?:44(?:[.,]1)?|48|96|192)(?:khz)?|\d{3}\s?kbps)$',
  caseSensitive: false,
);
final _number = RegExp(r'^\d{1,3}[-.]?\s+(?=\S)');
final _spaces = RegExp(r'\s+');
final _edges = RegExp(r'^[\s\-–—_.]+|[\s\-–—_]+$');

/// `Pink_Floyd` as it is said, and `Radio 1968_ Live`, whose colon a file name
/// can't have.
String _spaced(String s) => s.contains(' ')
    ? s.replaceAll(' _ ', ' / ').replaceAll(_colon, ': ')
    : s.replaceAll('_', ' ').trim();
final _colon = RegExp(r'(?<=[\p{L}\p{N}])_ (?=[\p{L}\p{N}])', unicode: true);

/// Whether brackets around [s] only say how it was ripped.
bool _onlyFormat(String s) {
  final t = s.trim();
  if (t.isEmpty || _depthRate.hasMatch(t) || _bitrate.hasMatch(t)) return true;
  final words = t.split(RegExp(r'[\s,;+&/|_-]+')).where((w) => w.isNotEmpty);
  var says = false;
  for (final w in words) {
    if (_format.hasMatch(w)) {
      says = true;
    } else if (!RegExp(r'^\d+(?:[.,]\d+)?$').hasMatch(w)) {
      return false;
    }
  }
  return says;
}

/// [folder] is the whole path a person shares it under.
SharedAlbum readSharedFolder(String folder) {
  final segs = [
    for (final s in folder.split(_slash))
      if (s.trim().isNotEmpty) s.trim(),
  ];
  if (segs.isEmpty) return (album: '', artist: '', year: '', disc: null);
  int? disc;
  if (segs.length > 1) {
    if (_disc.firstMatch(segs.last) case final m?) {
      disc = int.parse(m[1]!);
      segs.removeLast();
    }
  }
  final raw = segs.removeLast();
  var artist = '';
  for (final s in segs.reversed) {
    if (s.startsWith('@@') || RegExp(r'^[A-Za-z]:$').hasMatch(s)) break;
    if (_shelves.contains(Catalogue.fold(s)) ||
        _year.hasMatch(s) ||
        _shelf.hasMatch(_spaced(s)) ||
        _dated.hasMatch(_spaced(s))) {
      continue;
    }
    artist = _spaced(s);
    break;
  }

  var year = '';
  var s = _spaced(raw).replaceFirst(_uploader, '').replaceAll(' • ', ' - ');
  if (_release.firstMatch(s) case final m?) {
    year = m[1]!;
    s = s.substring(0, m.start);
  }
  s = s.replaceAllMapped(_bracket, (m) {
    final inside = m[1]!.trim();
    if (_year.hasMatch(inside)) {
      if (year.isEmpty) year = inside;
      return ' ';
    }
    return _onlyFormat(inside) ? ' ' : m[0]!;
  });
  String tidy(String s) =>
      s.replaceAll(_spaces, ' ').replaceAll(_edges, '').trim();
  String noYear(String s) {
    for (final p in [_yearFirst, _yearLast]) {
      if (p.firstMatch(s) case final m?) {
        year = m[1]!;
        s = s.replaceFirst(p, '');
      }
    }
    return tidy(s);
  }

  final plain = tidy(
    s.replaceAllMapped(
      _pressing,
      (m) => _edition.hasMatch(m[0]!) ? m[0]! : ' ',
    ),
  );
  s = plain.isEmpty ? tidy(s) : plain;
  while (_formatLast.hasMatch(s)) {
    s = tidy(s.replaceFirst(_formatLast, ''));
  }
  // Only after a dash: Charlotte's Web is a name.
  s = tidy(s.replaceFirst(_web, ''));
  s = s.replaceAll('{', '(').replaceAll('}', ')');
  s = noYear(s);
  final dash = s.indexOf(' - ');
  if (dash > 0) {
    final first = s.substring(0, dash).trim();
    final said = Catalogue.fold(first);
    // The folder above is no artist when one further up has this name.
    if (artist.isEmpty || segs.any((s) => Catalogue.fold(_spaced(s)) == said)) {
      if (Catalogue.fold(artist) != said) artist = first;
      s = noYear(tidy(s.substring(dash + 3)));
    }
  }
  return (album: s.isEmpty ? raw : s, artist: artist, year: year, disc: disc);
}

final _inTitle = RegExp(r'^(.+?) - \d{1,3} - (.+)$');

/// What a song's row shows: [tidySongTitle], and the album its own name says
/// (`Artist - Album - 02 - Title`) when it lies loose in the artist's folder.
({String title, SharedAlbum of}) readSharedSong(String name, SharedAlbum of) {
  final title = tidySongTitle(name, of);
  final m = _inTitle.firstMatch(title);
  if (m == null) return (title: title, of: of);
  final loose = of.artist.isEmpty && of.album.isNotEmpty;
  return (
    title: m[2]!,
    of: loose
        ? (album: m[1]!, artist: of.album, year: of.year, disc: of.disc)
        : of,
  );
}

/// [title] (a file's name without its number) without the artist, album and
/// number some people put before it: `Artist - Album - 04 - Title`.
String tidySongTitle(String title, SharedAlbum of) {
  final spaced = _spaced(title);
  // Its number was not seen before, for want of a space after it.
  final parts = (spaced == title ? title : spaced.replaceFirst(_number, ''))
      .split(' - ');
  final known = {Catalogue.fold(of.artist), Catalogue.fold(of.album)}
    ..remove('');
  while (parts.length > 1 &&
      (known.contains(Catalogue.fold(parts.first)) ||
          RegExp(r'^\s*\d{1,3}\s*$').hasMatch(parts.first))) {
    parts.removeAt(0);
  }
  final s = parts.join(' - ').trim();
  return s.isEmpty ? title : s;
}
