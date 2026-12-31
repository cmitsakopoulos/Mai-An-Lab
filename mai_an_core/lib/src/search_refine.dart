/// Sort and filters on search results (moved from the phone in 5.2 R3, so
/// the phone, the Companion page and a host rank and filter the same way).
///
/// Works on the result maps Search uses (see [SearchResult]). A Soulseek
/// file's quality is read from its `quality` map ([AudioQuality.toJson]),
/// else from its file name and `lossless` flag; nothing here needs a live
/// engine object, so the rules run anywhere.
library;

import 'search_result.dart';
import 'text_fold.dart';

/// How a result list is ordered. [relevance] keeps the source's own order
/// (Qobuz/Deezer ranking, or Soulseek's free slot → lossless → queue →
/// speed ranking).
enum SearchSort {
  relevance('Best match', 'Best first'),
  title('Title', 'A to Z'),
  artist('Artist', 'A to Z'),
  newest('Newest', 'Release year'),
  oldest('Oldest', 'Release year'),
  quality('Quality', 'Lossless, then bitrate'),
  size('Size', 'Largest first'),
  speed('Speed', "Fastest peer first"),
  queue('Queue', 'Shortest wait first'),
  peer('User', 'A to Z');

  const SearchSort(this.label, this.hint);
  final String label;
  final String hint;

  /// The sorts that mean something for [source].
  static List<SearchSort> forSource(String source) => source == 'soulseek'
      ? const [relevance, quality, size, speed, queue, title, artist, peer]
      : const [relevance, title, artist, newest, oldest];
}

/// Soulseek format groups the filter offers (a file matches a group by
/// extension).
enum SoulseekFormat {
  flac('FLAC', {'flac'}),
  alac('ALAC/WAV', {'alac', 'wav', 'aiff', 'aif', 'ape', 'wv'}),
  mp3('MP3', {'mp3'}),
  aac('AAC/M4A', {'m4a', 'aac'}),
  ogg('OGG/Opus', {'ogg', 'opus'});

  const SoulseekFormat(this.label, this.extensions);
  final String label;
  final Set<String> extensions;
}

/// The sort and filters on one source's results. Immutable; the controller
/// swaps it whole.
class SearchRefine {
  const SearchRefine({
    this.sort = SearchSort.relevance,
    this.text = '',
    this.hideOwned = false,
    this.losslessOnly = false,
    this.freeSlotOnly = false,
    this.formats = const {},
    this.minBitrate = 0,
  });

  final SearchSort sort;

  /// Narrow the results to ones whose title, artist, album, folder or
  /// filename contain this (case and accents ignored).
  final String text;
  final bool hideOwned;

  // Soulseek only.
  final bool losslessOnly;
  final bool freeSlotOnly;

  /// Empty: every format.
  final Set<SoulseekFormat> formats;

  /// kbps; lossy files below it are hidden (lossless files always pass).
  final int minBitrate;

  static const none = SearchRefine();

  /// Bitrate steps the filter offers.
  static const bitrateSteps = [0, 192, 256, 320];

  bool get hasFilters =>
      text.trim().isNotEmpty ||
      hideOwned ||
      losslessOnly ||
      freeSlotOnly ||
      formats.isNotEmpty ||
      minBitrate > 0;

  /// How many sort/filter groups are active (the filter button's badge).
  int get filterCount =>
      (sort != SearchSort.relevance ? 1 : 0) +
      (text.trim().isNotEmpty ? 1 : 0) +
      (hideOwned ? 1 : 0) +
      (losslessOnly ? 1 : 0) +
      (freeSlotOnly ? 1 : 0) +
      (formats.isNotEmpty ? 1 : 0) +
      (minBitrate > 0 ? 1 : 0);

  bool get isDefault => sort == SearchSort.relevance && !hasFilters;

  /// The file-level Soulseek filters are on (they also thin a folder's
  /// files when it is opened or downloaded).
  bool get hasFileFilters =>
      losslessOnly || formats.isNotEmpty || minBitrate > 0;

  SearchRefine copyWith({
    SearchSort? sort,
    String? text,
    bool? hideOwned,
    bool? losslessOnly,
    bool? freeSlotOnly,
    Set<SoulseekFormat>? formats,
    int? minBitrate,
  }) => SearchRefine(
    sort: sort ?? this.sort,
    text: text ?? this.text,
    hideOwned: hideOwned ?? this.hideOwned,
    losslessOnly: losslessOnly ?? this.losslessOnly,
    freeSlotOnly: freeSlotOnly ?? this.freeSlotOnly,
    formats: formats ?? this.formats,
    minBitrate: minBitrate ?? this.minBitrate,
  );

  /// Resets sort to Best match and clears every filter.
  SearchRefine cleared() => none;

  /// What is kept between searches and app starts: the sort and the
  /// standing Soulseek preferences, not the one-off text filter.
  Map<String, Object?> toJson() => {
    'sort': sort.name,
    'hide_owned': hideOwned,
    'lossless_only': losslessOnly,
    'free_slot_only': freeSlotOnly,
    'formats': [for (final f in formats) f.name],
    'min_bitrate': minBitrate,
  };

  static SearchRefine fromJson(Object? raw, {required String source}) {
    if (raw is! Map) return none;
    final sort = SearchSort.values.asNameMap()[raw['sort']];
    final formats = <SoulseekFormat>{
      if (raw['formats'] case final List<Object?> list)
        for (final n in list) ?SoulseekFormat.values.asNameMap()[n],
    };
    final bitrate = raw['min_bitrate'];
    return SearchRefine(
      sort: sort != null && SearchSort.forSource(source).contains(sort)
          ? sort
          : SearchSort.relevance,
      hideOwned: raw['hide_owned'] == true,
      losslessOnly: raw['lossless_only'] == true,
      freeSlotOnly: raw['free_slot_only'] == true,
      formats: formats,
      minBitrate: bitrate is int && bitrateSteps.contains(bitrate)
          ? bitrate
          : 0,
    );
  }

  // ── Applying ──────────────────────────────────────────────────────────

  /// [items] filtered and sorted. [folderFiles] gives a Soulseek folder's
  /// files, so a folder passes the file filters when any file does.
  List<Map<String, Object?>> apply(
    List<Map<String, Object?>> items, {
    List<Map<String, Object?>> Function(Map<String, Object?> folder)?
    folderFiles,
  }) {
    if (isDefault) return items;
    final needle = fold(text.trim());
    final kept = <Map<String, Object?>>[];
    for (final m in items) {
      if (!_passes(m, needle, folderFiles)) continue;
      kept.add(m);
    }
    if (sort == SearchSort.relevance) return kept;
    return _sorted(kept, sort);
  }

  /// A Soulseek file passes the file-level filters ([losslessOnly],
  /// [formats], [minBitrate]).
  bool fileMatches(Map<String, Object?> track) {
    final f = fileQuality(track);
    if (f == null) return !hasFileFilters;
    if (losslessOnly && !f.lossless) return false;
    if (formats.isNotEmpty &&
        !formats.any((g) => g.extensions.contains(f.extension))) {
      return false;
    }
    if (minBitrate > 0 && !f.lossless) {
      final br = f.bitRate;
      if (br == null || br < minBitrate) return false;
    }
    return true;
  }

  /// A file result's quality: its `quality` map, else what its name says;
  /// null when it names no file.
  static AudioQuality? fileQuality(Map<String, Object?> m) {
    final q = m['quality'];
    if (q is AudioQuality) return q;
    if (q is Map) return AudioQuality.fromJson(q.cast<String, Object?>());
    final name = m['filename'];
    if (name is! String || name.isEmpty) return null;
    final base = name.split(RegExp(r'[\\/]')).last;
    final dot = base.lastIndexOf('.');
    return AudioQuality.fromExtension(dot < 0 ? '' : base.substring(dot + 1));
  }

  bool _passes(
    Map<String, Object?> m,
    String needle,
    List<Map<String, Object?>> Function(Map<String, Object?>)? folderFiles,
  ) {
    final mType = '${m['media_type'] ?? 'track'}';
    if (mType == 'load_more_artist' || mType == 'search_exhausted') {
      return true;
    }
    if (hideOwned && m['is_in_library'] == true) return false;
    final soulseek = m['source'] == 'soulseek';
    if (soulseek) {
      if (freeSlotOnly && m['free_slot'] != true) return false;
      if (hasFileFilters) {
        if (mType == 'album') {
          final files = folderFiles?.call(m) ?? const [];
          if (!files.any(fileMatches)) return false;
        } else if (!fileMatches(m)) {
          return false;
        }
      }
    }
    if (needle.isNotEmpty && !_haystack(m).contains(needle)) {
      return false;
    }
    return true;
  }

  /// Folded once per result and kept on it: Soulseek redraws re-filter up
  /// to 25,000 results a few times a second while answers stream in.
  static String _haystack(Map<String, Object?> m) =>
      (m['_fold_hay'] ??= fold(
            [
              m['ui_title'],
              m['name'],
              m['ui_subtitle'],
              m['artist'],
              m['album'],
              m['folder'],
              m['filename'],
              m['username'],
            ].whereType<String>().join(' '),
          ))
          as String;

  static List<Map<String, Object?>> _sorted(
    List<Map<String, Object?>> items,
    SearchSort sort,
  ) {
    // Keys read once per item, not once per comparison (Soulseek lists
    // reach 25,000 files).
    final keyed = [
      for (final (i, m) in items.indexed) (i: i, m: m, k: _key(m, sort)),
    ];
    keyed.sort((a, b) {
      final c = _compare(a.k, b.k);
      return c != 0 ? c : a.i.compareTo(b.i); // stable
    });
    return [for (final e in keyed) e.m];
  }

  /// Ascending key: descending sorts negate. Missing values sort last.
  static List<Object> _key(Map<String, Object?> m, SearchSort sort) {
    String s(Object? v) => fold('${v ?? ''}'.trim());
    num n(Object? v) => v is num ? v : 0;
    return switch (sort) {
      SearchSort.relevance => const [],
      // By the name the row shows, where it was read out of a folder's.
      SearchSort.title => _text(
        s(switch (m['about']) {
          {'title': final Object t} => t,
          {'album': final Object a} => a,
          _ => m['ui_title'] ?? m['name'],
        }),
      ),
      SearchSort.artist => [
        ..._text(s(m['artist'] ?? m['ui_subtitle'])),
        ..._text(s(m['ui_title'] ?? m['name'])),
      ],
      SearchSort.newest => [-_year(m)],
      SearchSort.oldest => _year(m) == 0 ? [1, 0] : [0, _year(m)],
      SearchSort.quality => _quality(m),
      SearchSort.size => [-n(m['size'])],
      SearchSort.speed => [-n(m['upload_speed'])],
      SearchSort.queue => [
        m['free_slot'] == true ? 0 : 1,
        n(m['queue_length']),
        -n(m['upload_speed']),
      ],
      SearchSort.peer => [
        ..._text(s(m['username'])),
        ..._text(s(m['folder'] ?? m['filename'])),
      ],
    };
  }

  /// Empty text sorts after any text.
  static List<Object> _text(String v) => v.isEmpty ? [1, ''] : [0, v];

  static int _year(Map<String, Object?> m) {
    final y = RegExp(r'\d{4}').firstMatch('${m['year'] ?? ''}');
    return y == null ? 0 : int.parse(y.group(0)!);
  }

  /// Lossless first (higher bit depth and sample rate first), then lossy by
  /// bitrate. Folders use their best file.
  static List<Object> _quality(Map<String, Object?> m) {
    final best = m['best_quality'];
    if (best is List<Object>) return best;
    final f = m['media_type'] == 'album' ? null : fileQuality(m);
    if (f != null) return qualityKey(f);
    return [m['lossless'] == true ? 0 : 1, 0, 0, 0];
  }

  /// Ascending: lossless first, then higher bit depth, sample rate and
  /// bitrate.
  static List<Object> qualityKey(AudioQuality f) => [
    f.lossless ? 0 : 1,
    -(f.bitDepth ?? 0),
    -(f.sampleRate ?? 0),
    -(f.bitRate ?? 0),
  ];

  static int _compare(List<Object> a, List<Object> b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      final x = a[i], y = b[i];
      final c = x is num && y is num
          ? x.compareTo(y)
          : x is String && y is String
          ? x.compareTo(y)
          : 0;
      if (c != 0) return c;
    }
    return a.length.compareTo(b.length);
  }
}
