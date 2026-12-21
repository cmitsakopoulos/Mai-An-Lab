import 'dart:async';
import 'dart:io';

import '../analysis/library_analysis.dart';
import '../core/py_text.dart';
import '../library/library_controller.dart';
import 'rpc.dart';

typedef FileExistsCheck = bool Function(String path);
typedef FileSizeCheck = int? Function(String path);
typedef SendToMacCallback = Future<int> Function(List<String> paths);

/// Phone-side RPC service for Library upkeep (Phase B8) and Mac-initiated
/// track pulls (Pack 2): rescan, missing-file cleanup, duplicate
/// detection/removal, acoustic analysis status + streamed runs, similarity
/// graph rebuild, and pulling tracks from the phone to the Mac.
class RemoteUpkeepService {
  RemoteUpkeepService({
    required this.library,
    FileExistsCheck? fileExists,
    FileSizeCheck? fileSize,
    this.sendToMac,
  }) : _fileExists = fileExists ?? _defaultExists,
       _fileSize = fileSize ?? _defaultSize;

  final LibraryController library;
  final FileExistsCheck _fileExists;
  final FileSizeCheck _fileSize;
  final SendToMacCallback? sendToMac;

  static const rpcMethodNames = [
    'library.status',
    'library.rescan',
    'library.missing',
    'library.remove_missing',
    'library.duplicates',
    'library.delete_tracks',
    'library.hash',
    'library.analyse',
    'library.rebuild_graph',
    'library.send_to_mac',
  ];

  static bool _defaultExists(String path) {
    try {
      return File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  static int? _defaultSize(String path) {
    try {
      final f = File(path);
      return f.existsSync() ? f.lengthSync() : null;
    } catch (_) {
      return null;
    }
  }

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(
        name: 'library.status',
        version: 1,
        mutates: false,
        handler: (_, _) => status(),
      ),
      RpcMethod(
        name: 'library.rescan',
        version: 1,
        mutates: true,
        summarize: (_) => 'rescan',
        handler: (_, ctx) => rescan(ctx),
      ),
      RpcMethod(
        name: 'library.missing',
        version: 1,
        mutates: false,
        handler: (_, _) => findMissing(),
      ),
      RpcMethod(
        name: 'library.remove_missing',
        version: 1,
        mutates: true,
        summarize: (p) =>
            'paths=${p['paths'] is List ? (p['paths']! as List).length : 'all'}',
        handler: (p, _) => removeMissing(p),
      ),
      RpcMethod(
        name: 'library.duplicates',
        version: 1,
        mutates: false,
        handler: (_, _) => findDuplicates(),
      ),
      RpcMethod(
        name: 'library.delete_tracks',
        version: 1,
        mutates: true,
        summarize: (p) =>
            'paths=${p['paths'] is List ? (p['paths']! as List).length : 0}',
        handler: (p, _) => deleteTracks(p),
      ),
      RpcMethod(
        name: 'library.hash',
        version: 1,
        mutates: false,
        handler: (p, _) => hashTracks(p),
      ),
      RpcMethod(
        name: 'library.analyse',
        version: 1,
        mutates: true,
        summarize: (p) => 'mode=${p['mode'] ?? 'missing'}',
        handler: (p, ctx) => runAnalysis(p, ctx),
      ),
      RpcMethod(
        name: 'library.rebuild_graph',
        version: 1,
        mutates: true,
        summarize: (_) => 'rebuild_graph',
        handler: (_, _) => rebuildGraph(),
      ),
      if (sendToMac != null)
        RpcMethod(
          name: 'library.send_to_mac',
          version: 1,
          mutates: false,
          summarize: (p) =>
              'paths=${p['paths'] is List ? (p['paths']! as List).length : 0}',
          handler: (p, _) => pullToMac(p),
        ),
    ]);
  }

  Future<Map<String, Object?>> pullToMac(Map<String, Object?> params) async {
    final cb = sendToMac;
    if (cb == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Sending tracks to the computer is not configured',
      );
    }
    final raw = params['paths'];
    if (raw is! List || raw.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing paths');
    }
    final paths = [
      for (final x in raw.take(200))
        if (x is String && x.trim().isNotEmpty) x.trim(),
    ];
    if (paths.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'No valid track paths');
    }
    final count = await cb(paths);
    if (count == 0) {
      throw const RpcException(
        'busy',
        'Already sending tracks to this computer, or none of those files exist on the phone.',
      );
    }
    return {'ok': true, 'queued': count};
  }

  Future<Map<String, Object?>> status() async {
    await library.refreshDspCoverage();
    final folder = await library.libraryFolderPath();
    final analysis = library.analysis;
    return {
      'totalTracks': library.total,
      'canScan': library.canScan,
      'canWrite': library.canWrite,
      'libraryFolder': folder ?? '',
      'scanning': library.scanning,
      'scanProgress': library.scanProgress,
      'scanStatus': library.scanStatus,
      'analysis': {
        'running': analysis.running,
        'progress': analysis.progress,
        'status': analysis.status,
        'total': library.dspTotal,
        'analysed': library.dspAnalysed,
        'missing': library.dspMissing,
      },
      'graph': {
        'ready': library.stationsAvailable,
        'tracks': library.graph?.length ?? 0,
        'error': library.graphError,
      },
    };
  }

  /// Run a library rescan on the phone, streaming scan progress events.
  Future<Map<String, Object?>> rescan(RpcContext ctx) async {
    if (!library.canScan) {
      throw const RpcException(
        RpcException.unavailable,
        'Library scanning is unavailable on this phone (read-only or no folder)',
      );
    }
    if (library.scanning) {
      throw const RpcException(
        RpcException.conflict,
        'A library scan is already running on the phone',
      );
    }
    void onProgress() {
      ctx.emit({
        'phase': 'scan',
        'progress': library.scanProgress,
        'status': library.scanStatus,
      });
    }

    library.scanState.addListener(onProgress);
    try {
      await library.scan(userInitiated: false);
      return await status();
    } finally {
      library.scanState.removeListener(onProgress);
    }
  }

  /// List tracks in `library.db` whose audio file no longer exists on disk.
  Map<String, Object?> findMissing() {
    final missing = <Map<String, Object?>>[];
    for (final t in library.allTracks) {
      if (!_fileExists(t.path)) {
        missing.add({
          'path': t.path,
          'title': t.title,
          'artist': t.artist,
          'album': t.album,
          'format': t.formatBadge,
        });
      }
    }
    return {'count': missing.length, 'tracks': missing.take(500).toList()};
  }

  /// Remove DB rows for tracks whose audio files are missing on disk.
  Future<Map<String, Object?>> removeMissing(
    Map<String, Object?> params,
  ) async {
    final repo = library.repository;
    if (repo == null || !repo.writable) {
      throw const RpcException(
        RpcException.unavailable,
        'Library is not writable on the phone',
      );
    }
    final requested = params['paths'] is List
        ? {
            for (final p in params['paths']! as List)
              if (p is String && p.isNotEmpty) p,
          }
        : null;

    final toRemove = <String>[];
    for (final t in library.allTracks) {
      if (requested != null && !requested.contains(t.path)) continue;
      if (!_fileExists(t.path)) toRemove.add(t.path);
    }

    if (toRemove.isNotEmpty) {
      await repo.deleteTracksByPaths(toRemove);
      await library.reload();
      await library.refreshDspCoverage();
    }
    return {'removed': toRemove.length, 'totalTracks': library.total};
  }

  /// Detect duplicate tracks grouped by normalized `(artist, title)`.
  Map<String, Object?> findDuplicates() {
    final byKey = <String, List<Map<String, Object?>>>{};
    for (final t in library.allTracks) {
      final a = alnumOnly(pyLower(t.artist));
      final ti = alnumOnly(pyLower(t.title));
      if (ti.isEmpty) continue;
      final key = '$a|$ti';
      (byKey[key] ??= []).add({
        'path': t.path,
        'title': t.title,
        'artist': t.artist,
        'album': t.album,
        'format': t.formatBadge,
        'bitrate': t.bitrate ?? 0,
        'duration': t.duration,
        'size': _fileSize(t.path),
      });
    }

    int qualityRank(Map<String, Object?> row) {
      final fmt = '${row['format']}'.toUpperCase();
      final lossless =
          const {'FLAC', 'WAV', 'ALAC', 'AIFF', 'WV', 'APE'}.contains(fmt)
          ? 100000
          : 0;
      final br = (row['bitrate'] as num?)?.toInt() ?? 0;
      return lossless + br;
    }

    final groups = <Map<String, Object?>>[];
    var duplicateCount = 0;
    for (final e in byKey.entries) {
      if (e.value.length < 2) continue;
      final items = List<Map<String, Object?>>.of(e.value)
        ..sort((a, b) => qualityRank(b).compareTo(qualityRank(a)));
      for (var i = 0; i < items.length; i++) {
        items[i]['recommendedKeep'] = i == 0;
      }
      duplicateCount += items.length - 1;
      groups.add({
        'key': e.key,
        'title': items.first['title'],
        'artist': items.first['artist'],
        'tracks': items,
      });
    }
    groups.sort(
      (a, b) => '${a['artist']} ${a['title']}'.toLowerCase().compareTo(
        '${b['artist']} ${b['title']}'.toLowerCase(),
      ),
    );
    return {
      'groupCount': groups.length,
      'duplicateCount': duplicateCount,
      'groups': groups.take(200).toList(),
    };
  }

  /// Delete the selected tracks' files from the phone (the songs stay in the
  /// library, grey here when another device has them), via
  /// [LibraryController.removeFromDevice].
  Future<Map<String, Object?>> deleteTracks(Map<String, Object?> params) async {
    if (!library.canWrite) {
      throw const RpcException(
        RpcException.unavailable,
        'Library is not writable on the phone',
      );
    }
    final rawPaths = params['paths'];
    if (rawPaths is! List || rawPaths.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing paths list');
    }
    // The Duplicates tool: the person picked which version to keep, so the
    // last-copy rule (5.0 D.4) is passed over.
    final duplicates = params['duplicates'] == true;
    final known = {for (final t in library.allTracks) t.path};
    final deleted = <String>[];
    final errors = <Map<String, Object?>>[];
    for (final raw in rawPaths.take(200)) {
      if (raw is! String || !known.contains(raw)) continue;
      final msg = await library.removeFromDevice(raw, anyway: duplicates);
      if (msg == LibraryController.removedFromPhone) {
        deleted.add(raw);
      } else {
        errors.add({'path': raw, 'error': msg});
      }
    }
    await library.refreshDspCoverage();
    return {'deleted': deleted, 'errors': errors, 'totalTracks': library.total};
  }

  /// The hashes of this phone's files at `paths` (5.0 D.4), for a computer
  /// weighing the last-copy rule: each is worked out now and kept, so it
  /// syncs. `{device, hashes: {path: sha256}}`; a file that can't be read,
  /// or isn't in the library, is left out.
  Future<Map<String, Object?>> hashTracks(Map<String, Object?> params) async {
    final rawPaths = params['paths'];
    if (rawPaths is! List) {
      throw const RpcException(RpcException.badArgs, 'Missing paths list');
    }
    final known = {for (final t in library.allTracks) t.path};
    final hashes = <String, String>{};
    for (final raw in rawPaths.take(500)) {
      if (raw is! String || !known.contains(raw)) continue;
      final sha = await LibraryController.hashOf(raw);
      if (sha != null) hashes[raw] = sha;
    }
    final device = await library.keepFileHashes(hashes);
    if (device == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Library is not writable on the phone',
      );
    }
    return {'device': device, 'hashes': hashes};
  }

  /// Run on-phone acoustic analysis (`missing` or `rebuild_all`), streaming
  /// progress events and cancelling cleanly on `cancel {id}`.
  Future<Map<String, Object?>> runAnalysis(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    if (!library.canWrite) {
      throw const RpcException(
        RpcException.unavailable,
        'Library is not writable on the phone',
      );
    }
    final analysis = library.analysis;
    if (analysis.running) {
      throw const RpcException(
        RpcException.conflict,
        'Audio analysis is already running on the phone',
      );
    }
    final mode = '${params['mode'] ?? 'missing'}';
    final entry = mode == 'rebuild_all'
        ? DspEntry.recomputeAll
        : DspEntry.settings;

    void onProgress() {
      ctx.emit({
        'phase': 'analysis',
        'progress': analysis.progress,
        'status': analysis.status,
      });
    }

    analysis.addListener(onProgress);
    unawaited(ctx.onCancel.then((_) => analysis.cancel()));
    String? noticeText;
    try {
      await analysis.run(
        entry,
        userInitiated: false,
        notice: (n) => noticeText = n.text,
      );
      await library.refreshDspCoverage();
      return {'notice': noticeText, 'status': await status()};
    } finally {
      analysis.removeListener(onProgress);
    }
  }

  Future<Map<String, Object?>> rebuildGraph() async {
    if (!library.canWrite) {
      throw const RpcException(
        RpcException.unavailable,
        'Library is not writable on the phone',
      );
    }
    final res = await library.rebuildSimilarityGraph(metadata: true);
    return {'tracks': res.tracks, 'dims': res.dims, 'status': await status()};
  }
}
