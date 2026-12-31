import '../search_groups.dart';
import '../search_refine.dart';
import 'models.dart';
import 'results.dart';

/// The answers of the Companion's recent searches, kept on the phone so the
/// page asks for rows already filtered and ordered by the shared rules
/// instead of sorting on its own (5.2 R3, U17). Keyed by the RPC call id of
/// the search; the last [keep] searches are kept.
class RankedSearches {
  RankedSearches({this.keep = 3});

  final int keep;
  // Insertion-ordered: the oldest search is first.
  final _entries = <String, SoulseekResultSet>{};

  bool has(String id) => _entries.containsKey(id);

  /// Exact-file alternatives for a track sent from the Companion. A folder
  /// can contain several tracks, each with its own matching peers.
  Map<String, List<SoulseekPeerFile>> peerFiles(
    String id, {
    required String tier,
  }) {
    final set = _entries[id];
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

  /// A new Soulseek search: answers are added to the returned set as they
  /// arrive.
  SoulseekResultSet putSoulseek(String id) {
    final set = SoulseekResultSet();
    _put(id, set);
    return set;
  }

  void _put(String id, SoulseekResultSet r) {
    _entries.remove(id);
    _entries[id] = r;
    while (_entries.length > keep) {
      _entries.remove(_entries.keys.first);
    }
  }

  /// The rows of Soulseek search [id] for [view] after [refine]: `files`
  /// (tracks) or `folders` (each with its `files` that pass the file
  /// filters, in track order). Qobuz and Deezer were removed in 5.3.
  ///
  /// `total` counts the view before the filters, `shown` after. Null when
  /// the search is unknown (too old, or the phone restarted).
  ///
  /// With [most], only so many rows are made and a folder's songs say only
  /// what the folder doesn't: a common search finds thousands of files, and
  /// all of them in full are close to 30 MB, twice a second.
  Map<String, Object?>? rows(
    String id,
    SearchRefine refine, {
    String view = 'all',
    String tier = '',
    int? most,
  }) {
    final slsk = _entries[id];
    if (slsk == null) return null;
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
        for (final m in most == null ? grouped : grouped.take(most))
          if (!folders)
            _trackRow(m, slsk)
          else if (most == null)
            _folderRow(m, slsk, refine)
          else
            _shortFolderRow(m, slsk, refine),
      ],
    };
  }

  /// [_folderRow] for a page that puts it together again: each source has its
  /// `songs`, and what they share is said once.
  static Map<String, Object?> _shortFolderRow(
    Map<String, Object?> m,
    SoulseekResultSet slsk,
    SearchRefine refine,
  ) {
    List<Map<String, Object?>> songs(String memberId) => [
      for (final row in slsk.filesByMemberId(memberId))
        if (row['slsk_file'] case final SoulseekFile f
            when !refine.hasFileFilters || refine.fileMatches(row))
          {
            'filename': f.filename,
            'size': f.size,
            'bitRate': ?f.bitRate,
            'bitDepth': ?f.bitDepth,
            'sampleRate': ?f.sampleRate,
            'lengthSeconds': ?f.lengthSeconds,
            if (f.isVbr) 'isVbr': true,
            if (f.isLossless) 'isLossless': true,
            if (row['about'] case final Map<Object?, Object?> about)
              'title': about['title'],
            if (row['is_in_library'] == true) 'owned': true,
          },
    ];
    final active = activeMemberId(m), rawSources = m['sources'];
    return {
      ...wireRow(m),
      'songs': songs(active),
      if (rawSources is List)
        'sources': [
          for (final s in rawSources)
            if (s is Map)
              {
                for (final e in s.entries) '${e.key}': e.value,
                if (s['member_id'] case final String id when id != active)
                  'songs': songs(id),
              },
        ],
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

/// How many rows the page asks for; null for a page before 5.3's last builds.
int? mostFromWire(Object? raw) =>
    raw is num ? raw.toInt().clamp(1, 20000) : null;

/// The refine the page sends: the saved form plus the one-off `text`.
SearchRefine refineFromWire(Object? raw, {required String source}) {
  final r = SearchRefine.fromJson(raw, source: source);
  final text = raw is Map ? raw['text'] : null;
  return text is String && text.trim().isNotEmpty ? r.copyWith(text: text) : r;
}
