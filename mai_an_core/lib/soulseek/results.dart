import '../search_groups.dart';

import '../search_refine.dart';
import 'result_adapter.dart';
import 'models.dart';

/// Turns peer responses into the result maps the Search screen already
/// draws (`ui_title`, `ui_subtitle`, `ui_detail`, `media_type`), so Soulseek
/// reuses the hero card, Top Songs, album shelf and typed pages:
///
/// - each file is a `track`;
/// - each peer folder is an `album` whose children are its files (expanded
///   locally, no extra request);
/// - Soulseek has no artist objects, so the artist bucket stays empty.
///
/// Ranked the way people pick on Soulseek: free slot first, then lossless,
/// then short queue and fast upload.
class SoulseekResultSet {
  Set<(String, String)> _owned = const {};

  void markOwned(Set<(String, String)> owned) {
    _owned = owned;
    for (final track in _tracks.values) {
      _stamp(track);
    }
    for (final entry in _folders.entries) {
      final files = _folderFiles[entry.key]!;
      final count = files.where((file) => file['is_in_library'] == true).length;
      entry.value['owned_tracks'] = count;
      entry.value['is_in_library'] = count > 0 && count == files.length;
    }
  }

  void _stamp(Map<String, Object?> track) {
    final artist = '${track['artist']}'.trim().toLowerCase();
    final title = '${track['name']}'.trim().toLowerCase();
    // Many people name files `Artist - Title`, in folders named anything.
    final dash = title.indexOf(' - ');
    track['is_in_library'] =
        (artist.isNotEmpty && _owned.contains((title, artist))) ||
        (dash > 0 &&
            _owned.contains((
              title.substring(dash + 3).trim(),
              title.substring(0, dash).trim(),
            )));
  }

  SoulseekResultSet({this.includeAllFiles = false, bool countUsers = false})
    : _users = countUsers ? <String>{} : null;
  // Direct splits one native response into multiple <=64 KiB messages.
  final Set<String>? _users;
  final bool includeAllFiles;
  final _tracks = <String, Map<String, Object?>>{};
  final _folders = <String, Map<String, Object?>>{};
  final _folderFiles = <String, List<Map<String, Object?>>>{};
  final _read = <String, SharedAlbum>{};

  /// What the row [m] shows: the names read out of the folder [f] is in.
  void _name(Map<String, Object?> m, SoulseekFile f) {
    var at = _read[f.folder] ??= readSharedFolder(f.folder);
    String? title;
    if (m['media_type'] == 'track') {
      (:title, of: at) = readSharedSong('${m['ui_title']}', at);
    }
    m['about'] = {
      'title': ?title,
      'album': at.album,
      'artist': at.artist,
      'year': at.year,
      'disc': ?at.disc,
    };
  }

  int _responses = 0;

  // The sorted lists, until the next [add]. The page asks for them a few
  // times a second while answers stream in, and each sort of up to 25,000
  // maps ran on the UI thread.
  List<Map<String, Object?>>? _sortedTracks;
  List<Map<String, Object?>>? _sortedAlbums;

  int get responseCount => _users?.length ?? _responses;
  int get fileCount => _tracks.length;

  /// Peer responses are capped (Soulseek.NET defaults: 250 responses,
  /// 25,000 files) so a broad query can't swamp the phone.
  static const maxResponses = 250;
  static const maxFiles = 25000;
  static const maxFilenameLength = 1024;

  // Direct caps native responses before chunking. Finish the last user's
  // chunks even when that user is number 250.
  bool get full =>
      (_users == null && _responses >= maxResponses) ||
      _tracks.length >= maxFiles;

  void add(SoulseekResponse r) {
    if (full || r.username.isEmpty || r.username.length > 64) return;
    final users = _users;
    if (users != null) {
      final user = r.username.toLowerCase();
      if (users.length >= maxResponses && !users.contains(user)) return;
      users.add(user);
    } else {
      _responses++;
    }
    _sortedTracks = null;
    _sortedAlbums = null;
    for (final f in r.files) {
      if (_tracks.length >= maxFiles) break;
      // Peers choose these strings: skip names no real library has, so a
      // hostile response can't stretch the layout or the sort.
      if ((!includeAllFiles && !_isAudio(f)) ||
          f.filename.isEmpty ||
          f.size < 0 ||
          f.filename.length > maxFilenameLength) {
        continue;
      }
      // A file seen already (a repeat inside one answer, or the same peer
      // answering twice) would be counted, listed and downloaded twice, and
      // repeats never reach maxFiles, so they could grow a folder forever.
      final id = '${r.username}|${f.filename}';
      if (_tracks.containsKey(id)) continue;
      final track = _track(r, f);
      _stamp(track);
      _name(track, f);
      _tracks[id] = track;
      final key = '${r.username}|${f.folder}';
      final folder = _folders.putIfAbsent(key, () {
        final m = _folder(r, f, key);
        _name(m, f);
        return m;
      });
      final files = _folderFiles.putIfAbsent(key, () => []);
      files.add(track);
      final owned =
          (folder['owned_tracks'] as int? ?? 0) +
          (track['is_in_library'] == true ? 1 : 0);
      folder['owned_tracks'] = owned;
      folder['is_in_library'] = owned == files.length;
      folder['num_tracks'] = files.length;
      folder['size'] = ((folder['size'] as int?) ?? 0) + f.size;
      // The folder's best file, for the Quality sort.
      final q = SearchRefine.qualityKey(qualityOfFile(f));
      final best = folder['best_quality'];
      if (best is! List<Object> || _lexLess(q, best)) {
        folder['best_quality'] = q;
      }
      if (f.isLossless) folder['lossless'] = true;
      folder['ui_detail'] = _folderDetail(folder, files);
    }
  }

  /// A fresh list each time (callers may change it); the sort is cached.
  List<Map<String, Object?>> get tracks =>
      List.of(_sortedTracks ??= _sorted(_tracks.values));

  List<Map<String, Object?>> get albums =>
      List.of(_sortedAlbums ??= _sorted(_folders.values));

  /// Peers in arrival order so a later answer cannot rename an existing group.
  List<Map<String, Object?>> ungrouped({required bool folders}) =>
      List.of(folders ? _folders.values : _tracks.values);

  /// Phone and Companion use the same filtering, grouping and ranking.
  List<Map<String, Object?>> grouped(
    List<Map<String, Object?>> raw,
    SearchRefine refine, {
    required bool folders,
    required String tier,
  }) {
    final matches = refine.hasFilters
        ? refine
              .copyWith(sort: SearchSort.relevance)
              .apply(raw, folderFiles: filesIn)
        : raw;
    // Compare the full shares, even when some tracks are hidden by a filter.
    final groups = folders
        ? groupFolders(matches, filesOf: filesIn, tier: tier)
        : groupTracks(matches, tier: tier);
    if (refine.sort == SearchSort.relevance) return groups;
    return SearchRefine(sort: refine.sort).apply(groups, folderFiles: filesIn);
  }

  /// Look up a single raw track map by its peer-scoped id (`user|filename`).
  Map<String, Object?>? trackById(String id) => _tracks[id];

  /// A folder's files as they arrived (no copy, no sort: the filters ask
  /// for every folder on each redraw). Resolves grouped folders via their
  /// active source's `member_id`.
  List<Map<String, Object?>> filesIn(Map<String, Object?> folder) =>
      _folderFiles[activeMemberId(folder)] ?? const [];

  /// A folder's files in track order by its raw `member_id` (`user|folder`).
  List<Map<String, Object?>> filesByMemberId(String memberId) {
    final files = [...?_folderFiles[memberId]];
    files.sort((a, b) => '${a['filename']}'.compareTo('${b['filename']}'));
    return files;
  }

  /// A folder's files in track order (its expanded children).
  List<Map<String, Object?>> filesOf(Map<String, Object?> folder) =>
      filesByMemberId(activeMemberId(folder));

  // ── Mapping ──────────────────────────────────────────────────────────

  static const _audio = {
    'flac', 'mp3', 'm4a', 'aac', 'ogg', 'opus', 'wav', 'aiff', 'aif', //
    'alac', 'ape', 'wv',
  };

  static bool _isAudio(SoulseekFile f) => _audio.contains(f.extension);

  static Map<String, Object?> _track(SoulseekResponse r, SoulseekFile f) {
    final segs = f.segments;
    final album = segs.length >= 2 ? segs[segs.length - 2] : '';
    final artist = segs.length >= 3 ? segs[segs.length - 3] : '';
    return {
      'source': 'soulseek',
      'media_type': 'track',
      'id': '${r.username}|${f.filename}',
      'ui_title': _isAudio(f) ? titleFromFilename(f.basename) : f.basename,
      'ui_subtitle': [artist, album].where((s) => s.isNotEmpty).join(' — '),
      'ui_detail':
          '${qualityLabel(f)} · ${formatSize(f.size)} · '
          '${peerLabel(r)}',
      // Ownership matching (search_controller `_annotateOne`) reads these.
      'artist': artist,
      'album': album,
      'name': titleFromFilename(f.basename),
      'previewable': false,
      'username': r.username,
      'filename': f.filename,
      'size': f.size,
      'lossless': f.isLossless,
      'free_slot': r.hasFreeUploadSlot,
      'queue_length': r.queueLength,
      'upload_speed': r.uploadSpeed,
      // What the shared sort and filters read (mai_an_core); JSON-safe, so
      // the same row can go to the Companion or into a job.
      'quality': qualityOfFile(f).toJson(),
      'slsk_file': f,
    };
  }

  static Map<String, Object?> _folder(
    SoulseekResponse r,
    SoulseekFile f,
    String key,
  ) {
    final segs = f.segments;
    final album = segs.length >= 2 ? segs[segs.length - 2] : f.folder;
    final artist = segs.length >= 3 ? segs[segs.length - 3] : '';
    return {
      'source': 'soulseek',
      'media_type': 'album',
      'id': key,
      'ui_title': album,
      'ui_subtitle': artist,
      'name': album,
      'artist': artist,
      'username': r.username,
      'folder': f.folder,
      'lossless': f.isLossless,
      'free_slot': r.hasFreeUploadSlot,
      'queue_length': r.queueLength,
      'upload_speed': r.uploadSpeed,
      'peer_label': peerLabel(r),
      'num_tracks': 0,
      'size': 0,
    };
  }

  static String _folderDetail(
    Map<String, Object?> folder,
    List<Map<String, Object?>> files,
  ) {
    final n = files.length;
    return '$n file${n == 1 ? '' : 's'} · '
        '${formatSize((folder['size'] as int?) ?? 0)} · '
        '${folder['peer_label']}';
  }

  /// Best first: free slot, then lossless, then short queue, then fast
  /// upload. The keys are read once per item, not once per comparison.
  static List<Map<String, Object?>> _sorted(
    Iterable<Map<String, Object?>> items,
  ) {
    final keyed = [
      for (final m in items)
        (
          m: m,
          rank:
              (m['free_slot'] == true ? 0 : 2) +
              (m['lossless'] == true ? 0 : 1),
          queue: (m['queue_length'] as int?) ?? 0,
          speed: (m['upload_speed'] as int?) ?? 0,
        ),
    ];
    keyed.sort((a, b) {
      final r = a.rank.compareTo(b.rank);
      if (r != 0) return r;
      final q = a.queue.compareTo(b.queue);
      if (q != 0) return q;
      return b.speed.compareTo(a.speed);
    });
    return [for (final k in keyed) k.m];
  }

  static bool _lexLess(List<Object> a, List<Object> b) {
    for (var i = 0; i < a.length && i < b.length; i++) {
      final c = (a[i] as num).compareTo(b[i] as num);
      if (c != 0) return c < 0;
    }
    return false;
  }

  // ── Formatting ───────────────────────────────────────────────────────

  /// `03 - Title.flac`, `03. Title.flac`, `A1 Title.mp3` → `Title`.
  static String titleFromFilename(String basename) {
    var s = basename;
    final dot = s.lastIndexOf('.');
    if (dot > 0) s = s.substring(0, dot);
    s = s.replaceFirst(RegExp(r'^\s*(?:[A-Da-d]?\d{1,3})\s*[-._)]?\s+'), '');
    s = s.replaceFirst(RegExp(r'^\s*-\s*'), '');
    return s.trim().isEmpty ? basename : s.trim();
  }

  static String qualityLabel(SoulseekFile f) {
    final ext = f.extension.toUpperCase();
    if (f.isLossless) {
      if (f.bitDepth != null && f.sampleRate != null) {
        final khz = f.sampleRate! / 1000;
        final k = khz == khz.roundToDouble()
            ? khz.toStringAsFixed(0)
            : khz.toStringAsFixed(1);
        return '$ext ${f.bitDepth}/$k';
      }
      return ext;
    }
    if (f.bitRate != null) return '$ext ${f.bitRate}${f.isVbr ? ' VBR' : ''}';
    return ext;
  }

  static String formatSize(int bytes) {
    if (bytes >= 1 << 30) return '${(bytes / (1 << 30)).toStringAsFixed(1)} GB';
    if (bytes >= 1 << 20) return '${(bytes / (1 << 20)).toStringAsFixed(1)} MB';
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  static String peerLabel(SoulseekResponse r) => r.hasFreeUploadSlot
      ? '${r.username} · free slot'
      : '${r.username} · queue ${r.queueLength}';
}
