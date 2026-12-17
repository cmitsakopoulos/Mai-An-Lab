import 'dart:convert';

import '../data/library_repository.dart';
import '../stations/station.dart';

/// Smart playlists: a playlist with a rule (`playlist_rules`) that says how
/// to fill it. The tracks still live in `playlist_tracks`, so playing,
/// the Mac and the assistant see an ordinary playlist.
///
/// Two families:
/// - **Live** rules (most played, recently added, never played, recently
///   played, a genre) refill themselves whenever the playlist is opened or
///   played, so the order is the rule's and can't be edited by hand.
/// - A **seed walk** is a snapshot: the stations' walk from one song
///   ([StationSource.walk], the path auto-play and the Roadmap preview
///   take), written once. It is yours to edit afterwards; Rebuild walks it
///   again and Extend continues the walk past what is there.
enum SmartKind {
  walk('Seed walk', 'Songs that flow on from one song'),
  mostPlayed('Most played', 'Your most listened songs'),
  recentlyAdded('Recently added', 'The newest songs in your library'),
  recentlyPlayed('Recently played', 'What you listened to lately'),
  neverPlayed('Never played', 'Songs you have not listened to yet'),
  genre('Genre', 'The newest songs of one genre');

  const SmartKind(this.label, this.blurb);
  final String label;
  final String blurb;
}

class SmartRule {
  const SmartRule({
    required this.kind,
    this.size = 25,
    this.seed,
    this.seedLabel,
    this.focused = false,
    this.genre,
  });

  final SmartKind kind;

  /// How many songs (a walk counts its seed).
  final int size;

  /// The walk's first song (a path) and how to show it ("Title · Artist").
  final String? seed;
  final String? seedLabel;

  /// The walk stays under the seed's genre umbrella.
  final bool focused;

  final String? genre;

  static const sizes = [10, 25, 50, 100];

  /// Refills itself; hand edits would be overwritten, so none are offered.
  bool get live => kind != SmartKind.walk;

  /// One line for the playlist's header.
  String get describe => switch (kind) {
    SmartKind.walk =>
      'Seed walk from ${seedLabel ?? 'a song'}'
          '${focused ? ' · same genre' : ''}',
    SmartKind.genre => '${genre ?? 'Genre'} · newest $size',
    _ => '${kind.label} · $size songs',
  };

  /// What a new playlist from this rule is called.
  String get suggestedName => switch (kind) {
    SmartKind.walk => 'Walk from ${_short(seedLabel ?? 'a song')}',
    SmartKind.genre => genre ?? 'Genre',
    _ => kind.label,
  };

  static String _short(String s) {
    final title = s.split(' · ').first;
    return title.length > 40 ? '${title.substring(0, 39)}…' : title;
  }

  SmartRule copyWith({int? size, bool? focused}) => SmartRule(
    kind: kind,
    size: size ?? this.size,
    seed: seed,
    seedLabel: seedLabel,
    focused: focused ?? this.focused,
    genre: genre,
  );

  String encode() => jsonEncode({
    'kind': kind.name,
    'size': size,
    'seed': ?seed,
    'seed_label': ?seedLabel,
    if (focused) 'focused': true,
    'genre': ?genre,
  });

  /// Null for a missing or unreadable rule (a newer app's kind, say): the
  /// playlist then behaves as a plain one.
  static SmartRule? decode(String? raw) {
    if (raw == null || raw.isEmpty) return null;
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return null;
      final kind = SmartKind.values.asNameMap()[m['kind']];
      if (kind == null) return null;
      return SmartRule(
        kind: kind,
        size: ((m['size'] as num?)?.toInt() ?? 25).clamp(1, 500),
        seed: m['seed'] as String?,
        seedLabel: m['seed_label'] as String?,
        focused: m['focused'] == true,
        genre: m['genre'] as String?,
      );
    } catch (_) {
      return null;
    }
  }
}

/// A rule that can't be filled right now, with a message to show.
class SmartRuleException implements Exception {
  const SmartRuleException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The paths [rule] picks, in order.
Future<List<String>> resolveSmartRule(
  SmartRule rule,
  LibraryRepository repo,
  Future<StationSource?> Function() stations,
) async {
  final n = rule.size;
  switch (rule.kind) {
    case SmartKind.mostPlayed:
      return repo.mostPlayedPaths(n);
    case SmartKind.recentlyAdded:
      return repo.recentlyAddedPaths(n);
    case SmartKind.recentlyPlayed:
      return repo.recentlyPlayedPaths(n);
    case SmartKind.neverPlayed:
      return repo.neverPlayedPaths(n);
    case SmartKind.genre:
      final g = rule.genre;
      if (g == null || g.isEmpty) return const [];
      return [for (final t in (await repo.tracksByGenre(g)).take(n)) t.path];
    case SmartKind.walk:
      return _walk(rule, stations, avoid: const []);
  }
}

/// [count] more songs walked on past [have]. From the walk's seed by
/// default (Extend: the walk carries on), or from [from], one of the
/// playlist's songs (Walk from the last song), which any playlist the user
/// edits can do, so [rule] may be null there.
Future<List<String>> extendWalk(
  SmartRule? rule,
  Future<StationSource?> Function() stations, {
  required List<String> have,
  int count = 10,
  String? from,
}) async {
  final start = from ?? rule?.seed;
  final src = await _source(start, stations);
  return src
      .open(
        start!,
        avoid: have,
        focused: rule?.focused ?? false,
        maxPerArtist: 2,
      )
      .take(count);
}

Future<List<String>> _walk(
  SmartRule rule,
  Future<StationSource?> Function() stations, {
  required List<String> avoid,
}) async {
  final src = await _source(rule.seed, stations);
  final seed = rule.seed!;
  return [
    seed,
    ...src.walk(
      seed,
      length: rule.size - 1,
      avoid: avoid,
      focused: rule.focused,
    ),
  ];
}

Future<StationSource> _source(
  String? seed,
  Future<StationSource?> Function() stations,
) async {
  if (seed == null || seed.isEmpty) {
    throw const SmartRuleException('This walk has no seed song.');
  }
  final src = await stations();
  if (src == null || src.length == 0) {
    throw const SmartRuleException(
      'No songs are analysed yet, so there is nothing to walk. '
      'Analyse the library first (Settings → Audio).',
    );
  }
  if (!src.contains(seed)) {
    throw const SmartRuleException(
      "This song isn't analysed yet, so a walk can't start from it. "
      'Pick another song, or analyse the library first.',
    );
  }
  return src;
}
