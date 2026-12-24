import 'dart:async';
import 'dart:io';

import '../assistant/web_research.dart' show ResearchUnavailable;
import '../core/py_text.dart';
import '../data/library_repository.dart';
import '../metadata/metadata_service.dart';
import '../metadata/workbench_controller.dart';
import '../scan/tinytag.dart';
import '../sources/metadata_objects.dart';
import '../sources/tagger.dart';
import 'rpc.dart';

typedef RemoteTagWriter =
    Future<void> Function(
      String path,
      TrackMetadata meta, [
      String? coverPath,
      bool removeCover,
    ]);

/// Cover choices for an album (`meta.cover_options`); null when the
/// service can't be reached.
typedef CoverOptions =
    Future<List<Map<String, Object?>>?> Function({
      required String album,
      String artist,
      int limit,
    });
typedef RemoteBlobDownloader = Future<List<int>> Function(String handle);

/// Phone-side RPC service for track tag editing and the Artist Metadata
/// Workbench (Phase B5).
///
/// - Tag writes stay on the phone: `meta.apply {edits[], baseRev}` checks
///   optimistic concurrency (`baseRev`) and per-track `expected` snapshots,
///   reports conflicts without overwriting them, writes audio tags via
///   [tagFile], updates `library.db` in place, and schedules walk-model
///   refresh via [MetadataService].
/// - Cover images staged on the Mac via B1's `/api/rpc/blob` handle store are
///   fetched over `/api/v1/rpc/blob` and embedded by [tagFile];
///   `coverRemove` drops the embedded art instead (4.2.0). Afterwards
///   [coversChanged] lets the app forget the covers it had cached.
/// - `meta.cover_options {album, artist}` lists MusicBrainz / Cover Art
///   Archive covers for the Mac to choose from (open services: no VPN).
/// - Workbench audit, batch genre/country edits, MusicBrainz / Qobuz / AI
///   lookups, and cancellable streamed Sync / AI Research passes delegate
///   directly to [WorkbenchController].
class RemoteMetadataService {
  RemoteMetadataService({
    required this.repository,
    this.metadata,
    this.workbench,
    this.reloadLibrary,
    this.downloadBlob,
    this.folderCover,
    this.coversChanged,
    this.coverOptions,
    RemoteTagWriter? writeTag,
  }) : _writeTag = writeTag ?? _keepingTagFile {
    workbench?.addListener(_onWorkbenchChanged);
  }

  final LibraryRepository? Function() repository;
  final MetadataService? metadata;
  final WorkbenchController? workbench;
  final Future<void> Function()? reloadLibrary;
  final RemoteBlobDownloader? downloadBlob;
  final RemoteTagWriter _writeTag;

  /// The folder's cover file for a track (cover.jpg and the like), if any:
  /// it still shows after the embedded art is removed.
  final Future<String?> Function(String path)? folderCover;

  /// Called with the paths whose artwork changed.
  final void Function(List<String> paths)? coversChanged;

  final CoverOptions? coverOptions;

  /// The fields the editor sets. Writing only those keeps what else the
  /// file holds: before 4.0 an MP3 or M4A edited from the Mac lost its
  /// cover art, ReplayGain and MusicBrainz ids (**[added overnight]**,
  /// 2.7: found while writing the projection).
  static const _editorOwns = {
    'title',
    'artist',
    'albumartist',
    'album',
    'year',
    'genre',
    'tracknumber',
    'discnumber',
  };

  static Future<void> _keepingTagFile(
    String path,
    TrackMetadata meta, [
    String? coverPath,
    bool removeCover = false,
  ]) => tagFile(path, meta, coverPath, _editorOwns, removeCover);

  int _rev = 1;
  bool _writing = false;

  int get rev => _rev;

  static const maxTrackBatch = 200;

  static const rpcMethodNames = [
    'meta.track_tags',
    'meta.apply',
    'meta.workbench',
    'meta.artist_action',
    'meta.lookup',
    'meta.sync',
    'meta.research',
    'meta.cover_options',
  ];

  void dispose() {
    workbench?.removeListener(_onWorkbenchChanged);
  }

  void _onWorkbenchChanged() {
    if (!_writing) _rev++;
  }

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(
        name: 'meta.track_tags',
        version: 1,
        mutates: false,
        handler: (p, _) => trackTags(p),
      ),
      RpcMethod(
        name: 'meta.apply',
        version: 1,
        mutates: true,
        summarize: (p) =>
            'edits=${p['edits'] is List ? (p['edits']! as List).length : 0}',
        handler: (p, _) => applyTrackEdits(p),
      ),
      RpcMethod(
        name: 'meta.workbench',
        version: 1,
        mutates: false,
        handler: (p, _) => workbenchState(p),
      ),
      RpcMethod(
        name: 'meta.artist_action',
        version: 1,
        mutates: true,
        summarize: (p) => 'action=${p['action']}',
        handler: (p, _) => artistAction(p),
      ),
      RpcMethod(
        name: 'meta.lookup',
        version: 1,
        mutates: false,
        handler: (p, _) => lookup(p),
      ),
      RpcMethod(
        name: 'meta.sync',
        version: 1,
        mutates: true,
        summarize: (p) => 'provider=${p['provider'] ?? 'default'}',
        handler: (p, ctx) => runSync(p, ctx),
      ),
      RpcMethod(
        name: 'meta.research',
        version: 1,
        mutates: true,
        summarize: (p) =>
            'artists=${p['artists'] is List ? (p['artists']! as List).length : 'auto'}',
        handler: (p, ctx) => runResearch(p, ctx),
      ),
      RpcMethod(
        name: 'meta.cover_options',
        version: 1,
        mutates: false,
        handler: (p, _) => coverChoices(p),
      ),
    ]);
  }

  LibraryRepository _requireWritableRepo() {
    final repo = repository();
    if (repo == null || !repo.writable) {
      throw const RpcException(
        RpcException.unavailable,
        'Library database is not writable on the phone',
      );
    }
    return repo;
  }

  WorkbenchController _requireWorkbench() {
    final wb = workbench;
    if (wb == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Metadata workbench is not available on this phone',
      );
    }
    return wb;
  }

  // ── Track tag reading & editing ───────────────────────────────────────────

  Future<Map<String, Object?>> trackTags(Map<String, Object?> params) async {
    final rawPaths = params['paths'];
    if (rawPaths is! List || rawPaths.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing paths list');
    }
    final paths = <String>[
      for (final p in rawPaths.take(maxTrackBatch))
        if (p is String && p.isNotEmpty) p,
    ];
    if (paths.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'No valid paths provided');
    }
    final repo = repository();
    if (repo == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Library is not loaded yet',
      );
    }
    final rows = await repo.trackMetadataByPaths(paths);
    final tracks = <Map<String, Object?>>[];
    for (final path in paths) {
      final dbRow = rows[path];
      if (dbRow == null) continue;
      final detail = _readTrackDetail(path, dbRow);
      final folder = folderCover;
      if (folder != null) {
        try {
          detail['folderCover'] = await folder(path) != null;
        } catch (_) {}
      }
      tracks.add(detail);
    }
    return {'rev': _rev, 'tracks': tracks};
  }

  /// `meta.cover_options {album, artist?}` → `{options: [{source, id,
  /// title, artist, year, thumb, full}]}`.
  Future<Map<String, Object?>> coverChoices(Map<String, Object?> params) async {
    final album = '${params['album'] ?? ''}'.trim();
    final artist = '${params['artist'] ?? ''}'.trim();
    if (album.isEmpty || album.length > 300 || artist.length > 300) {
      throw const RpcException(RpcException.badArgs, 'Missing album');
    }
    final find = coverOptions;
    if (find == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Cover search is not available on this phone',
      );
    }
    final found = await find(album: album, artist: artist, limit: 8);
    if (found == null) {
      throw const RpcException(
        RpcException.unavailable,
        'MusicBrainz could not be reached',
      );
    }
    return {'options': found};
  }

  Map<String, Object?> _readTrackDetail(
    String path,
    Map<String, Object?> dbRow,
  ) {
    TinyTag? tag;
    var exists = false;
    try {
      final f = File(path);
      exists = f.existsSync();
      if (exists) tag = TinyTag.get(path);
    } catch (_) {
      tag = null;
    }
    final container = containerForPath(path);
    final title = _nonEmpty(tag?.title) ?? '${dbRow['title'] ?? ''}';
    final artist = _nonEmpty(tag?.artist) ?? '${dbRow['artist'] ?? ''}';
    final albumartist =
        _nonEmpty(tag?.albumartist) ?? '${dbRow['artist'] ?? ''}';
    final album = _nonEmpty(tag?.album) ?? '${dbRow['album'] ?? ''}';
    final year = _nonEmpty(tag?.year) ?? '${dbRow['year'] ?? ''}';
    final genre = _nonEmpty(tag?.genre) ?? '${dbRow['genre'] ?? ''}';
    final trackNum = tag?.track ?? (dbRow['track_num'] as int?);
    final discNum = tag?.disc;
    return {
      'path': path,
      'title': title,
      'artist': artist,
      'albumartist': albumartist,
      'album': album,
      'year': year,
      'genre': genre,
      'tracknumber': trackNum,
      'discnumber': discNum,
      'format': '${dbRow['format'] ?? ''}',
      'duration': dbRow['duration'] ?? 0.0,
      'exists': exists,
      'tagWritable': exists && container != null,
    };
  }

  /// Apply single or batch track tag edits (`meta.apply {edits[], baseRev}`).
  /// Conflicts against `baseRev` or per-track `expected` snapshots are reported
  /// without overwriting those tracks.
  Future<Map<String, Object?>> applyTrackEdits(
    Map<String, Object?> params,
  ) async {
    final repo = _requireWritableRepo();
    final baseRev = params['baseRev'];
    if (baseRev is! num) {
      throw const RpcException(RpcException.badArgs, 'Missing baseRev');
    }
    final rawEdits = params['edits'];
    if (rawEdits is! List || rawEdits.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing edits list');
    }
    if (rawEdits.length > maxTrackBatch) {
      throw const RpcException(
        RpcException.badArgs,
        'At most $maxTrackBatch tracks can be edited in one call',
      );
    }

    final edits = <Map<String, Object?>>[];
    final paths = <String>[];
    for (final raw in rawEdits) {
      if (raw is! Map) {
        throw const RpcException(
          RpcException.badArgs,
          'Each edit must be an object',
        );
      }
      final m = _stringMap(raw);
      final path = m['path'];
      if (path is! String || path.isEmpty) {
        throw const RpcException(RpcException.badArgs, 'Edit missing path');
      }
      if (m['set'] is! Map || (m['set']! as Map).isEmpty) {
        throw RpcException(
          RpcException.badArgs,
          'Edit for $path has no fields',
        );
      }
      edits.add(m);
      paths.add(path);
    }

    final dbRows = await repo.trackMetadataByPaths(paths);
    final currentByPath = <String, Map<String, Object?>>{
      for (final p in paths)
        if (dbRows[p] case final row?) p: _readTrackDetail(p, row),
    };

    // Detect per-track field conflicts first.
    final conflicts = <Map<String, Object?>>[];
    final conflictedPaths = <String>{};

    for (final edit in edits) {
      final path = edit['path']! as String;
      final cur = currentByPath[path];
      if (cur == null) {
        conflicts.add({
          'path': path,
          'reason': 'Track no longer exists in the phone library',
          'fields': const <Map<String, Object?>>[],
        });
        conflictedPaths.add(path);
        continue;
      }
      final rawExpected = edit['expected'];
      if (rawExpected is Map) {
        final expected = _stringMap(rawExpected);
        final diffs = <Map<String, Object?>>[];
        for (final entry in expected.entries) {
          final k = entry.key;
          if (!_trackEditableFields.contains(k)) continue;
          final expStr = _normComparable(entry.value);
          final curStr = _normComparable(cur[k]);
          if (expStr != curStr) {
            diffs.add({'field': k, 'expected': entry.value, 'actual': cur[k]});
          }
        }
        if (diffs.isNotEmpty) {
          conflicts.add({
            'path': path,
            'title': cur['title'],
            'reason': 'Changed on the phone since loaded',
            'fields': diffs,
          });
          conflictedPaths.add(path);
        }
      }
    }

    if (baseRev.toInt() != _rev) {
      throw RpcException(
        RpcException.conflict,
        'Metadata changed on the phone. Refresh and review before applying.',
        details: {
          'rev': _rev,
          'conflicts': conflicts,
          'tracks': currentByPath.values.toList(),
        },
      );
    }

    // Download any referenced cover blobs once (deduped by handle).
    final coverTempFiles = <String, File>{};
    try {
      for (final edit in edits) {
        final path = edit['path']! as String;
        if (conflictedPaths.contains(path)) continue;
        final setMap = _stringMap(edit['set']! as Map);
        final blobHandle = setMap['coverBlob'];
        if (blobHandle is String &&
            blobHandle.isNotEmpty &&
            !coverTempFiles.containsKey(blobHandle)) {
          final fetcher = downloadBlob;
          if (fetcher == null) {
            throw const RpcException(
              RpcException.unavailable,
              'Cover art upload is not connected on this phone',
            );
          }
          final bytes = await fetcher(blobHandle);
          if (bytes.isEmpty) {
            throw const RpcException(
              RpcException.badArgs,
              'Cover image payload is empty',
            );
          }
          final tmp = File(
            '${Directory.systemTemp.path}/maian_cover_${DateTime.now().microsecondsSinceEpoch}_${coverTempFiles.length}.img',
          );
          await tmp.writeAsBytes(bytes, flush: true);
          coverTempFiles[blobHandle] = tmp;
        }
      }

      final dbPatches = <TrackMetadataPatch>[];
      final applied = <String>[];
      final errors = <Map<String, Object?>>[];
      final coverPaths = <String>[];
      var walkRelevantChanged = false;

      for (final edit in edits) {
        final path = edit['path']! as String;
        if (conflictedPaths.contains(path)) continue;
        final cur = currentByPath[path]!;
        final setMap = _stringMap(edit['set']! as Map);

        String pickStr(String key, String fallback) {
          if (!setMap.containsKey(key)) return fallback;
          final v = setMap[key];
          if (v == null) return '';
          if (v is! String) {
            throw RpcException(RpcException.badArgs, '$key must be a string');
          }
          final s = v.trim();
          if (s.length > 500) {
            throw RpcException(RpcException.badArgs, '$key is too long');
          }
          return s;
        }

        int? pickInt(String key, int? fallback) {
          if (!setMap.containsKey(key)) return fallback;
          final v = setMap[key];
          if (v == null || v == '') return null;
          final parsed = v is num ? v.toInt() : int.tryParse('$v'.trim());
          if (parsed == null || parsed < 0 || parsed > 9999) {
            throw RpcException(
              RpcException.badArgs,
              '$key must be an integer between 0 and 9999',
            );
          }
          return parsed;
        }

        final title = pickStr('title', '${cur['title'] ?? ''}');
        if (title.isEmpty) {
          throw const RpcException(
            RpcException.badArgs,
            'Track title cannot be empty',
          );
        }
        final artist = pickStr('artist', '${cur['artist'] ?? ''}');
        final albumartist = setMap.containsKey('albumartist')
            ? pickStr('albumartist', artist)
            : (setMap.containsKey('artist')
                  ? artist
                  : '${cur['albumartist'] ?? artist}');
        final album = pickStr('album', '${cur['album'] ?? ''}');
        final year = pickStr('year', '${cur['year'] ?? ''}');
        final genre = pickStr('genre', '${cur['genre'] ?? ''}');
        final trackNum = pickInt('tracknumber', cur['tracknumber'] as int?);
        final discNum = pickInt('discnumber', cur['discnumber'] as int?);

        if (artist != cur['artist'] || genre != cur['genre']) {
          walkRelevantChanged = true;
        }

        // Preserve untouched file tags where readable.
        TinyTag? existingTag;
        try {
          if (File(path).existsSync()) existingTag = TinyTag.get(path);
        } catch (_) {}

        final coverHandle = setMap['coverBlob'] as String?;
        final coverPath = coverHandle != null
            ? coverTempFiles[coverHandle]?.path
            : null;
        final removeCover = coverPath == null && setMap['coverRemove'] == true;

        // The library may know these although the file doesn't say them (found
        // online, or the album's): only an edit writes them into the file.
        final tag = existingTag;
        bool inFile(String key, Object? own) =>
            setMap.containsKey(key) || tag == null || '${own ?? ''}' != '';
        final yearInFile = inFile('year', tag?.year);
        final genreInFile = inFile('genre', tag?.genre);
        final trackInFile = inFile('tracknumber', tag?.track);

        final genres = (genreInFile ? genre : '')
            .split(',')
            .map((g) => g.trim())
            .where((g) => g.isNotEmpty)
            .toList();

        final trackMeta = TrackMetadata(
          id: path,
          title: title,
          artist: artist.isEmpty ? 'Unknown Artist' : artist,
          album: AlbumMetadata(
            id: album,
            album: album.isEmpty ? 'Unknown Album' : album,
            artist: albumartist.isEmpty
                ? (artist.isEmpty ? 'Unknown Artist' : artist)
                : albumartist,
            year: yearInFile ? year : '',
            tracktotal: existingTag?.trackTotal ?? 0,
            disctotal: existingTag?.discTotal ?? 0,
            genres: genres.isEmpty ? null : genres,
          ),
          tracknumber: trackInFile ? trackNum ?? 0 : 0,
          discnumber: discNum ?? 0,
          composer: existingTag?.composer,
        );

        try {
          var wrote = false;
          if (File(path).existsSync() && containerForPath(path) != null) {
            await _writeTag(path, trackMeta, coverPath, removeCover);
            wrote = true;
            if (coverPath != null || removeCover) coverPaths.add(path);
          }
          double? mtime;
          try {
            final f = File(path);
            if (f.existsSync()) {
              mtime = f.lastModifiedSync().millisecondsSinceEpoch / 1000.0;
            }
          } catch (_) {}

          final dbArtist = albumartist.isNotEmpty
              ? albumartist
              : (artist.isNotEmpty ? artist : 'Unknown Artist');
          dbPatches.add(
            TrackMetadataPatch(
              path: path,
              title: title,
              artist: dbArtist,
              album: album.isEmpty ? 'Unknown Album' : album,
              year: year.isEmpty ? null : year,
              genre: genre.isEmpty ? null : genre,
              trackNum: trackNum,
              addedDate: mtime,
              updateAlbumYear: setMap.containsKey('year'),
              updateAlbumGenre: setMap.containsKey('genre'),
              // What was written into the file, as the song holds it.
              songChanges: {
                'title': title,
                'artist': trackMeta.artist,
                'album_artist': trackMeta.album.artist,
                'album': trackMeta.album.album,
                if (yearInFile) 'year': year,
                if (genreInFile) 'genre': genre,
                if (trackInFile) 'track_no': trackNum,
                'disc_no': discNum,
              },
              author: 'mac',
              fileWritten: wrote,
            ),
          );
          applied.add(path);
        } catch (e) {
          errors.add({'path': path, 'error': '$e'});
        }
      }

      if (dbPatches.isNotEmpty) {
        _writing = true;
        try {
          final aliases = await repo.artistAliases();
          await repo.updateTracksMetadata(dbPatches, aliases);
          _rev++;
        } finally {
          _writing = false;
        }
        try {
          await reloadLibrary?.call();
        } catch (_) {}
        if (walkRelevantChanged) {
          unawaited(metadata?.refreshWalkModels());
        }
      }

      if (coverPaths.isNotEmpty) {
        try {
          coversChanged?.call(coverPaths);
        } catch (_) {}
      }
      return {
        'rev': _rev,
        'applied': applied,
        'covers': coverPaths,
        'conflicts': conflicts,
        'errors': errors,
      };
    } finally {
      for (final f in coverTempFiles.values) {
        try {
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }

  // ── Artist Metadata Workbench ─────────────────────────────────────────────

  Future<Map<String, Object?>> workbenchState(
    Map<String, Object?> params,
  ) async {
    final wb = _requireWorkbench();
    if (!wb.loaded || params['refresh'] == true) {
      await wb.reload();
    }

    final filter = '${params['filter'] ?? 'all'}';
    final sort = params['sort'] == 'most' ? 'most' : 'least';
    final q = pyLower(pyStrip('${params['q'] ?? ''}'));
    final offset = ((params['offset'] as num?)?.toInt() ?? 0).clamp(0, 100000);
    final limit = ((params['limit'] as num?)?.toInt() ?? 100).clamp(1, 500);

    final prevSort = wb.sort;
    final prevSearch = wb.search;
    wb.sort = sort;
    wb.search = '';
    final allOrdered = wb.visible();
    wb.sort = prevSort;
    wb.search = prevSearch;

    final gapNames = {for (final g in wb.allGaps) g['artist_name']! as String};
    final sugNames = {
      for (final g in wb.suggestionRows()) g['artist_name']! as String,
    };

    var filtered = <Map<String, Object?>>[];
    for (final g in allOrdered) {
      final name = g['artist_name']! as String;
      final reviews = wb.reviewByName[name] ?? const <Map<String, Object?>>[];
      final matchesFilter = switch (filter) {
        'review' => reviews.isNotEmpty,
        'gaps' => gapNames.contains(name),
        'suggestions' => sugNames.contains(name),
        _ => true,
      };
      if (!matchesFilter) continue;
      if (q.isNotEmpty) {
        final inName = pyLower(name).contains(q);
        final inGenres = genreNames(
          g['genres'],
        ).any((n) => pyLower(n).contains(q));
        final inSrc = ((g['source_genres'] as List?) ?? const []).any(
          (n) => pyLower('$n').contains(q),
        );
        if (!inName && !inGenres && !inSrc) continue;
      }
      filtered.add(g);
    }

    final total = filtered.length;
    final slice = filtered.skip(offset).take(limit).toList();
    final rows = <Map<String, Object?>>[];
    for (final g in slice) {
      final name = g['artist_name']! as String;
      final reviews = wb.reviewByName[name] ?? const <Map<String, Object?>>[];
      final fix = wb.fixOf(name);
      Map<String, Object?>? suggestion;
      if (sugNames.contains(name)) {
        final (sGenres, sCountry, sOrigin) = wb.suggestionOf(g);
        if (sGenres.isNotEmpty || sCountry.isNotEmpty) {
          suggestion = {
            'genres': sGenres,
            'country': sCountry,
            'origin': sOrigin,
          };
        }
      }
      rows.add({
        'artist_name': name,
        'track_count': (g['track_count'] as num?)?.toInt() ?? 0,
        'country': g['country'] as String? ?? '',
        'genres': genreNames(g['genres']),
        'source_genres': [
          for (final s in (g['source_genres'] as List?) ?? const []) '$s',
        ],
        'source': g['source'] as String? ?? '',
        'score': (g['score'] as num?)?.toDouble() ?? 0.0,
        'gap_severity': (g['gap_severity'] as num?)?.toInt() ?? 0,
        'sure_tier': wb.sureTier(g),
        'review': reviews,
        'has_fix': fix != null,
        'suggestion': suggestion,
      });
    }

    return {
      'rev': _rev,
      'coverage': wb.coverage,
      'counts': {
        'all': wb.everyone.length,
        'review': wb.reviewRows.length,
        'gaps': wb.allGaps.length,
        'suggestions': wb.suggestionRows().length,
        'research_targets': wb.researchTargets().length,
      },
      'syncProvider': wb.syncProvider,
      'syncing': wb.syncing,
      'researching': wb.researching,
      'aiReady': wb.aiReady,
      'recentGenres': wb.recentGenres(),
      'vocab': [
        for (final v in wb.vocab.take(80))
          {
            'name': '${v['name'] ?? ''}',
            'count': (v['count'] as num?)?.toInt() ?? 0,
          },
      ],
      'countries': kCountryNames,
      'total': total,
      'offset': offset,
      'artists': rows,
    };
  }

  Future<Map<String, Object?>> artistAction(Map<String, Object?> params) async {
    final wb = _requireWorkbench();
    if (!wb.loaded) await wb.reload();
    final action = params['action'];
    if (action is! String || action.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing action');
    }

    List<String> readNames(String key) {
      final raw = params[key];
      if (raw is! List) return const [];
      return [
        for (final x in raw)
          if (x is String && x.trim().isNotEmpty) x.trim(),
      ];
    }

    String reqStr(String key) {
      final v = params[key];
      if (v is! String || v.trim().isEmpty) {
        throw RpcException(RpcException.badArgs, 'Missing $key');
      }
      return v.trim();
    }

    _writing = true;
    try {
      switch (action) {
        case 'save_artist':
          final artist = reqStr('artist');
          final genres = readNames('genres');
          final country = '${params['country'] ?? ''}'.trim().toUpperCase();
          await wb.saveArtist(artist, genres, country);
        case 'save_genres':
          final artists = readNames('artists');
          if (artists.isEmpty) {
            throw const RpcException(
              RpcException.badArgs,
              'No artists selected',
            );
          }
          final genres = readNames('genres');
          final replace = params['replace'] == true;
          final rawCountry = params['country'];
          final country = rawCountry is String && rawCountry.trim().isNotEmpty
              ? rawCountry.trim().toUpperCase()
              : null;
          await wb.saveGenres(
            artists,
            genres,
            replace: replace,
            country: country,
          );
        case 'accept':
          final artists = readNames('artists');
          if (artists.isEmpty) {
            throw const RpcException(
              RpcException.badArgs,
              'No artists selected',
            );
          }
          await wb.accept(artists);
        case 'apply_fixes':
          final artists = readNames('artists');
          if (artists.isEmpty) {
            throw const RpcException(
              RpcException.badArgs,
              'No artists selected',
            );
          }
          await wb.applyFixes(artists);
        case 'looks_right':
          final artists = readNames('artists');
          if (artists.isEmpty) {
            throw const RpcException(
              RpcException.badArgs,
              'No artists selected',
            );
          }
          await wb.looksRight(artists);
        case 'reject_match':
          await wb.rejectMatch(reqStr('artist'));
        case 'merge':
          await wb.merge(reqStr('alias'), reqStr('canonical'));
        case 'separate':
          await wb.separate(reqStr('alias'), reqStr('canonical'));
        case 'dismiss_ai':
          await wb.dismissAi(reqStr('artist'));
        case 'use_mb_candidate':
          final artist = reqStr('artist');
          final cand = params['candidate'];
          if (cand is! Map) {
            throw const RpcException(RpcException.badArgs, 'Missing candidate');
          }
          await wb.useMbCandidate(artist, _stringMap(cand));
        case 'set_provider':
          // MusicBrainz is the only provider since Qobuz was removed (5.3).
          if (reqStr('provider') != 'musicbrainz') {
            throw const RpcException(
              RpcException.badArgs,
              'provider must be "musicbrainz"',
            );
          }
        default:
          throw RpcException(RpcException.badArgs, 'Unknown action "$action"');
      }
      _rev++;
    } finally {
      _writing = false;
    }

    return {
      'rev': _rev,
      'action': action,
      'coverage': wb.coverage,
      'counts': {
        'all': wb.everyone.length,
        'review': wb.reviewRows.length,
        'gaps': wb.allGaps.length,
        'suggestions': wb.suggestionRows().length,
      },
    };
  }

  /// MusicBrainz or AI lookup for one artist (`meta.lookup`).
  Future<Map<String, Object?>> lookup(Map<String, Object?> params) async {
    final wb = _requireWorkbench();
    final provider = params['provider'];
    final query = '${params['query'] ?? params['artist'] ?? ''}'.trim();
    if (query.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing query or artist');
    }

    switch (provider) {
      case 'musicbrainz':
        final candidates = await wb.mbCandidates(query);
        return {
          'provider': 'musicbrainz',
          'query': query,
          'candidates': candidates,
        };
      case 'ai':
        try {
          final res = await wb.researchOne(
            query,
            force: params['force'] == true,
            dispute: '${params['dispute'] ?? ''}',
          );
          return {'provider': 'ai', 'query': query, 'result': res};
        } on ResearchUnavailable catch (e) {
          throw RpcException(RpcException.unavailable, e.message);
        }
      default:
        throw const RpcException(
          RpcException.badArgs,
          'provider must be "musicbrainz" or "ai"',
        );
    }
  }

  /// Streamed, cancellable metadata sync pass (`meta.sync`).
  Future<Map<String, Object?>> runSync(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    final wb = _requireWorkbench();
    if (wb.syncing || wb.researching) {
      throw const RpcException(
        RpcException.conflict,
        'A metadata sync or research run is already in progress',
      );
    }
    void onProgress() {
      ctx.emit({
        'phase': 'sync',
        'cur': wb.sCur,
        'total': wb.sTotal,
        'name': wb.sName,
        'ok': wb.sOk,
        'blank': wb.sBlank,
        'err': wb.sErr,
      });
    }

    wb.addListener(onProgress);
    unawaited(ctx.onCancel.then((_) => wb.cancel()));
    try {
      await wb.startSync(userInitiated: false);
      _rev++;
      return {
        'rev': _rev,
        'provider': wb.syncProvider,
        'ok': wb.sOk,
        'blank': wb.sBlank,
        'err': wb.sErr,
        'total': wb.sTotal,
        'coverage': wb.coverage,
      };
    } finally {
      wb.removeListener(onProgress);
    }
  }

  /// Streamed, cancellable AI metadata research run (`meta.research`).
  Future<Map<String, Object?>> runResearch(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    final wb = _requireWorkbench();
    if (wb.syncing || wb.researching) {
      throw const RpcException(
        RpcException.conflict,
        'A metadata sync or research run is already in progress',
      );
    }
    if (!wb.loaded) await wb.reload();
    final rawArtists = params['artists'];
    final targets = rawArtists is List && rawArtists.isNotEmpty
        ? [
            for (final a in rawArtists)
              if (a is String && a.trim().isNotEmpty) a.trim(),
          ]
        : wb.researchTargets();
    if (targets.isEmpty) {
      return {'rev': _rev, 'total': 0, 'found': 0, 'unknown': 0};
    }

    void onProgress() {
      ctx.emit({
        'phase': 'research',
        'cur': wb.rCur,
        'total': wb.rTotal,
        'name': wb.rName,
        'found': wb.rFound,
        'unknown': wb.rUnknown,
        'searching': wb.rSearching,
      });
    }

    wb.addListener(onProgress);
    unawaited(ctx.onCancel.then((_) => wb.cancel()));
    try {
      await wb.startResearch(targets, userInitiated: false);
      _rev++;
      return {
        'rev': _rev,
        'total': wb.rTotal,
        'found': wb.rFound,
        'unknown': wb.rUnknown,
        'coverage': wb.coverage,
      };
    } finally {
      wb.removeListener(onProgress);
    }
  }

  static const _trackEditableFields = {
    'title',
    'artist',
    'albumartist',
    'album',
    'year',
    'genre',
    'tracknumber',
    'discnumber',
  };

  static String? _nonEmpty(String? s) =>
      s != null && s.trim().isNotEmpty ? s.trim() : null;

  static String _normComparable(Object? v) => v == null ? '' : '$v'.trim();

  static Map<String, Object?> _stringMap(Map<Object?, Object?> m) => {
    for (final e in m.entries) '${e.key}': e.value,
  };
}
