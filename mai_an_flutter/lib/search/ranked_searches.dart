import 'package:mai_an_core/search_groups.dart';

import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_results.dart';
import 'search_refine.dart';

/// The answers of the Companion's recent searches, kept on the phone so the
/// page asks for rows already filtered and ordered by the shared rules
/// instead of sorting on its own (5.2 R3, U17). Keyed by the RPC call id of
/// the search; the last [keep] searches are kept.
class RankedSearches {
  RankedSearches({this.keep = 3});

  final int keep;
  // Insertion-ordered: the oldest search is first.
  final _entries = <String, _Ranked>{};

  bool has(String id) => _entries.containsKey(id);

  /// Exact-file alternatives for a track sent from the Companion. A folder
  /// can contain several tracks, each with its own matching peers.
  Map<String, List<SoulseekPeerFile>> peerFiles(
    String id, {
    required String tier,
  }) {
    final set = _entries[id]?.soulseek;
    if (set == null) return const {};
    final index = <String, List<SoulseekPeerFile>>{};
    for (final group in set.grouped(
      set.ungrouped(folders: false),
      SearchRefine.none,
      folders: false,
      tier: tier,
    )) {
      final rows = group['sources'];
      if (rows is! List || rows.length < 2) continue;
      final files = <SoulseekPeerFile>[];
      for (final row in rows.whereType<Map<Object?, Object?>>()) {
        final match = set.trackById('${row['member_id']}');
        final file = match?['slsk_file'];
        final username = match?['username'];
        if (file is SoulseekFile && username is String) {
          files.add((username: username, file: file));
        }
      }
      for (final offer in files) {
        index['${offer.username}|${offer.file.filename}'] = files;
      }
    }
    return index;
  }

  /// Qobuz/Deezer results of one search.
  void putOnline(String id, String source, List<Map<String, Object?>> items) =>
      _put(id, _Ranked.online(source, items));

  /// More Qobuz/Deezer results for search [id] (the next page): appended
  /// after the ones it has, skipping any it has already. Returns how many
  /// were new; -1 when the search is unknown.
  int appendOnline(String id, List<Map<String, Object?>> items) {
    final e = _entries[id];
    if (e == null || e.soulseek != null) return -1;
    final known = {for (final m in e.items) '${m['media_type']}|${m['id']}'};
    var added = 0;
    for (final m in items) {
      if (known.add('${m['media_type']}|${m['id']}')) {
        e.items.add(m);
        added++;
      }
    }
    return added;
  }

  /// A new Soulseek search: answers are added to the returned set as they
  /// arrive.
  SoulseekResultSet putSoulseek(String id) {
    final set = SoulseekResultSet();
    _put(id, _Ranked.soulseek(set));
    return set;
  }

  void _put(String id, _Ranked r) {
    _entries.remove(id);
    _entries[id] = r;
    while (_entries.length > keep) {
      _entries.remove(_entries.keys.first);
    }
  }

  /// The rows of search [id] for [view] after [refine]:
  ///
  /// - Qobuz/Deezer: [view] is `all`, `track`, `album` or `artist`;
  ///   "Load more" rows are left out.
  /// - Soulseek: `files` (tracks) or `folders` (each with its `files` that
  ///   pass the file filters, in track order).
  ///
  /// `total` counts the view before the filters, `shown` after. Null when
  /// the search is unknown (too old, or the phone restarted).
  Map<String, Object?>? rows(
    String id,
    SearchRefine refine, {
    String view = 'all',
    String tier = '',
  }) {
    final e = _entries[id];
    if (e == null) return null;
    final slsk = e.soulseek;
    if (slsk != null) {
      final folders = view == 'folders';
      final raw = slsk.ungrouped(folders: folders);
      final grouped = slsk.grouped(raw, refine, folders: folders, tier: tier);
      final allGroups = refine.hasFilters
          ? slsk.grouped(raw, SearchRefine.none, folders: folders, tier: tier)
          : grouped;
      return {
        'source': 'soulseek',
        'view': folders ? 'folders' : 'files',
        'total': allGroups.length,
        'shown': grouped.length,
        'responses': slsk.responseCount,
        'files': slsk.fileCount,
        'rows': [
          for (final m in grouped)
            if (folders) _folderRow(m, slsk, refine) else _trackRow(m, slsk),
        ],
      };
    }
    final typed = [
      for (final m in e.items)
        if (_inView(m, view)) m,
    ];
    final shown = refine.apply(typed);
    return {
      'source': e.source,
      'view': view,
      'total': typed.length,
      'shown': shown.length,
      'rows': [for (final m in shown) wireRow(m)],
    };
  }

  /// A grouped track row with each source enriched with its exact
  /// `soulseek.download` wire `file` map (5.2 E1/G10).
  static Map<String, Object?> _trackRow(
    Map<String, Object?> m,
    SoulseekResultSet slsk,
  ) {
    final base = wireRow(m);
    final rawSources = m['sources'];
    if (rawSources is List && rawSources.isNotEmpty) {
      base['sources'] = [
        for (final s in rawSources)
          if (s is Map) _wireTrackSource(s, slsk),
      ];
    }
    return base;
  }

  static Map<String, Object?> _wireTrackSource(
    Map<Object?, Object?> s,
    SoulseekResultSet slsk,
  ) {
    final out = <String, Object?>{
      for (final e in s.entries) '${e.key}': e.value,
    };
    final memberId = out['member_id'];
    if (memberId is String) {
      final member = slsk.trackById(memberId);
      if (member != null) {
        final w = wireRow(member);
        if (w['file'] != null) out['file'] = w['file'];
      }
    }
    return out;
  }

  /// A grouped folder with its active source's filtered `files` (and each
  /// alternate source's filtered `files` so G10's "Choose source" can submit
  /// the exact peer file paths) plus its `best` file.
  static Map<String, Object?> _folderRow(
    Map<String, Object?> m,
    SoulseekResultSet slsk,
    SearchRefine refine,
  ) {
    List<Map<String, Object?>> filteredFor(String memberId) {
      final fs = slsk.filesByMemberId(memberId);
      if (!refine.hasFileFilters) return fs;
      return [
        for (final f in fs)
          if (refine.fileMatches(f)) f,
      ];
    }

    final files = filteredFor(activeMemberId(m));
    final best = files.isEmpty
        ? null
        : const SearchRefine(sort: SearchSort.quality).apply(files).first;
    final base = wireRow(m);
    final rawSources = m['sources'];
    if (rawSources is List && rawSources.isNotEmpty) {
      base['sources'] = [
        for (final s in rawSources)
          if (s is Map)
            {
              for (final e in s.entries) '${e.key}': e.value,
              if (s['member_id'] is String)
                'files': [
                  for (final f in filteredFor(s['member_id'] as String))
                    wireRow(f),
                ],
            },
      ];
    }
    return {
      ...base,
      'files': [for (final f in files) wireRow(f)],
      if (best != null) 'best': wireRow(best),
    };
  }

  static bool _inView(Map<String, Object?> m, String view) {
    final t = '${m['media_type'] ?? 'track'}';
    if (t == 'load_more_artist' || t == 'search_exhausted') return false;
    return view == 'all' || t == view;
  }

  /// A result as it goes over the link: no live objects or cached keys; a
  /// Soulseek file also carries `file` in the shape `soulseek.download`
  /// takes.
  static Map<String, Object?> wireRow(Map<String, Object?> m) {
    final f = m['slsk_file'];
    return {
      for (final e in m.entries)
        if (e.key != 'slsk_file' && !e.key.startsWith('_')) e.key: e.value,
      if (f is SoulseekFile)
        'file': {
          'filename': f.filename,
          'basename': f.basename,
          'folder': f.folder,
          'extension': f.extension,
          'isLossless': f.isLossless,
          'size': f.size,
          'bitRate': f.bitRate,
          'bitDepth': f.bitDepth,
          'sampleRate': f.sampleRate,
          'lengthSeconds': f.lengthSeconds,
          'isVbr': f.isVbr,
        },
    };
  }
}

class _Ranked {
  _Ranked.online(this.source, List<Map<String, Object?>> items)
    : items = [...items],
      soulseek = null;
  _Ranked.soulseek(SoulseekResultSet this.soulseek)
    : source = 'soulseek',
      items = const [];

  final String source;
  final List<Map<String, Object?>> items;
  final SoulseekResultSet? soulseek;
}

/// The refine the page sends: the saved form plus the one-off `text`.
SearchRefine refineFromWire(Object? raw, {required String source}) {
  final r = SearchRefine.fromJson(raw, source: source);
  final text = raw is Map ? raw['text'] : null;
  return text is String && text.trim().isNotEmpty ? r.copyWith(text: text) : r;
}
