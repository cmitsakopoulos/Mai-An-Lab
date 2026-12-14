import 'dart:async';
import 'dart:io';

import '../download_workflow.dart' show JobCancelled, isCompanionUrl;
import '../file_names.dart';
import '../metadata_objects.dart';
import 'deezer_client.dart';
import 'downloadable.dart';
import 'qobuz_client.dart';
import 'source_client.dart';
import 'source_config.dart';
import 'source_metadata.dart';

/// Port of `StreamripApp/utils/streamrip_api.py` (URL detection, client
/// construction, quality defaults, and Qobuz/Deezer download orchestration).

class ParsedSourceUrl {
  const ParsedSourceUrl({
    required this.mediaType,
    required this.id,
    required this.source,
  });

  final String mediaType;
  final String id;
  final String source;

  @override
  bool operator ==(Object other) =>
      other is ParsedSourceUrl &&
      other.mediaType == mediaType &&
      other.id == id &&
      other.source == source;

  @override
  int get hashCode => Object.hash(mediaType, id, source);

  @override
  String toString() => 'ParsedSourceUrl($mediaType, $id, $source)';
}

final List<(RegExp, String, String)> _kUrlPatterns = [
  (
    RegExp(r'qobuz\.com/.*?track/(?:.*/)?(?<id>\w+)(?:[/?#]|$)'),
    'track',
    'qobuz',
  ),
  (
    RegExp(r'qobuz\.com/.*?album/(?:.*/)?(?<id>\w+)(?:[/?#]|$)'),
    'album',
    'qobuz',
  ),
  (
    RegExp(r'qobuz\.com/.*?artist/(?:.*/)?(?<id>\w+)(?:[/?#]|$)'),
    'artist',
    'qobuz',
  ),
  (
    RegExp(r'qobuz\.com/.*?playlist/(?:.*/)?(?<id>\w+)(?:[/?#]|$)'),
    'playlist',
    'qobuz',
  ),
  (
    RegExp(r'deezer\.[a-z.]+/(?:[a-z]{2}/)?track/(?<id>\d+)'),
    'track',
    'deezer',
  ),
  (
    RegExp(r'deezer\.[a-z.]+/(?:[a-z]{2}/)?album/(?<id>\d+)'),
    'album',
    'deezer',
  ),
  (
    RegExp(r'deezer\.[a-z.]+/(?:[a-z]{2}/)?artist/(?<id>\d+)'),
    'artist',
    'deezer',
  ),
  (
    RegExp(r'deezer\.[a-z.]+/(?:[a-z]{2}/)?playlist/(?<id>\d+)'),
    'playlist',
    'deezer',
  ),
];

/// Parse a Qobuz, Deezer, or Companion URL into `(mediaType, id, source)`.
/// Matches `streamrip_api._detect_type_and_id`.
ParsedSourceUrl? detectTypeAndId(String url) {
  if (isCompanionUrl(url)) {
    return const ParsedSourceUrl(
      mediaType: 'track',
      id: 'companion_track',
      source: 'companion',
    );
  }
  for (final (pattern, mtype, source) in _kUrlPatterns) {
    final m = pattern.firstMatch(url);
    if (m != null) {
      return ParsedSourceUrl(
        mediaType: mtype,
        id: m.namedGroup('id')!,
        source: source,
      );
    }
  }
  return null;
}

/// Construct a [SourceClient] for [source] (`qobuz` or `deezer`).
SourceClient buildSourceClient(
  String source,
  SourceConfig config, {
  SourceHttpClient? http,
}) {
  if (source == 'deezer') return DeezerClient(config, http: http);
  return QobuzClient(config, http: http);
}

/// Default numeric quality for [source] from [config].
int defaultQualityForSource(String source, SourceConfig config) =>
    source == 'deezer' ? config.deezer.quality : config.qobuz.quality;

typedef SourceDownloadProgress =
    void Function(String status, int percent, String message);

typedef TrackTagWriter =
    Future<void> Function(
      String filePath,
      TrackMetadata metadata,
      String? coverPath,
    );

/// Publishes an acquired track and returns its final path. The cover is
/// available only during this call. The caller owns the acquired audio.
typedef TrackCompletion =
    Future<String> Function(
      String rawPath,
      TrackMetadata metadata,
      String? coverPath,
    );

typedef SourceClientFactory =
    SourceClient Function(String source, SourceConfig config);

/// Orchestrate a Qobuz or Deezer download (`streamrip_api.download`).
///
/// Specify a [url] or an already-addressed [item]. [downloadDir] receives the
/// audio, and the result contains successfully completed paths. The ordinary
/// phone path uses [tagWriter] and [onFileSaved]. A caller owning the whole
/// completion pipeline can use [completeTrack] in their place.
Future<List<String>> downloadFromSource({
  String? url,
  ParsedSourceUrl? item,
  required String downloadDir,
  required SourceConfig config,
  int? quality,
  bool Function(String path)? isAppPrivate,
  SourceDownloadProgress? progressCallback,
  void Function(int received, int? total)? byteProgress,
  bool Function()? isCancelled,
  SourceClientFactory? clientFactory,
  TrackTagWriter? tagWriter,
  Future<void> Function(String path)? onFileSaved,
  TrackCompletion? completeTrack,
  Directory? tempDir,
}) async {
  if ((url == null) == (item == null)) {
    throw ArgumentError('Provide either a provider URL or a provider item');
  }
  if (completeTrack != null && (tagWriter != null || onFileSaved != null)) {
    throw ArgumentError('Use completeTrack in place of the legacy callbacks');
  }
  if (isAppPrivate != null && isAppPrivate(downloadDir)) {
    throw FileSystemException(
      'Refusing to download into app-private storage: $downloadDir',
      downloadDir,
    );
  }
  await Directory(downloadDir).create(recursive: true);

  final parsed = item ?? detectTypeAndId(url!);
  if (item != null &&
      (!const {'qobuz', 'deezer'}.contains(item.source) ||
          !const {
            'track',
            'album',
            'playlist',
            'artist',
          }.contains(item.mediaType) ||
          item.id.trim().isEmpty)) {
    throw ArgumentError('Expected a Qobuz or Deezer item with a kind and ID');
  }
  if (parsed == null || parsed.source == 'companion') {
    throw FormatException('Could not parse Qobuz or Deezer URL: $url');
  }

  void checkCancelled() {
    if (isCancelled?.call() ?? false) throw const JobCancelled();
  }

  checkCancelled();
  final client = (clientFactory ?? (s, c) => buildSourceClient(s, c))(
    parsed.source,
    config,
  );

  try {
    await client.login();
    checkCancelled();
    progressCallback?.call('Initializing', 0, 'Fetching metadata...');
    checkCancelled();

    final meta = await client.getMetadata(parsed.id, parsed.mediaType);
    checkCancelled();
    var tracks = <Map<String, Object?>>[];
    if (const {'track', 'album', 'playlist'}.contains(parsed.mediaType)) {
      tracks = extractTracks(parsed.source, parsed.mediaType, meta);
    } else if (parsed.mediaType == 'artist') {
      final rawAlbums = meta['albums'];
      final albumList = rawAlbums is Map
          ? (rawAlbums['items'] is List
                ? rawAlbums['items']! as List<Object?>
                : const <Object?>[])
          : (rawAlbums is List ? rawAlbums : const <Object?>[]);
      for (final a in albumList) {
        if (a is! Map || a['id'] == null) continue;
        final aMeta = await client.getMetadata('${a['id']}', 'album');
        checkCancelled();
        tracks.addAll(extractTracks(parsed.source, 'album', aMeta));
      }
    }

    if (tracks.isEmpty) return const [];

    progressCallback?.call('Preparing', 0, 'Resolving stream URLs...');
    final targetQuality =
        quality ?? defaultQualityForSource(parsed.source, config);

    final resolveSem = _Semaphore(10);
    Object? firstError;
    final resolved = await Future.wait([
      for (final t in tracks)
        resolveSem.run(() async {
          checkCancelled();
          try {
            final d = await client.getDownloadable('${t['id']}', targetQuality);
            checkCancelled();
            await d.size();
            return d;
          } on JobCancelled {
            rethrow;
          } catch (e) {
            firstError ??= e;
            return null;
          }
        }),
    ]);
    checkCancelled();

    final activeJobs = <(Map<String, Object?>, Downloadable)>[];
    var totalBytes = 0;
    var allSizesKnown = true;
    for (var i = 0; i < resolved.length; i++) {
      final d = resolved[i];
      if (d != null) {
        activeJobs.add((tracks[i], d));
        totalBytes += d.cachedSize ?? 0;
        allSizesKnown = allSizesKnown && (d.cachedSize ?? 0) > 0;
      }
    }
    if (activeJobs.isEmpty) {
      final reason = firstError != null ? ': $firstError' : '.';
      throw Exception('No tracks could be resolved for download$reason');
    }

    if (activeJobs.length != tracks.length) {
      throw StateError(
        'Could not resolve all tracks in this release. Check the source and try again.',
      );
    }

    var downloadedBytes = 0;
    var completedTracks = 0;
    var lastUpdateMs = 0;
    final maxConn = config.downloads.maxConnections > 0
        ? config.downloads.maxConnections
        : 6;
    final dlSem = _Semaphore(maxConn);
    final savedPaths = <String>[];
    final byteClock = Stopwatch()..start();
    var lastByteUpdate = 0;
    byteProgress?.call(0, allSizesKnown ? totalBytes : null);

    void triggerUpdate([String status = 'Downloading', bool force = false]) {
      final now = DateTime.now().millisecondsSinceEpoch;
      if (!force && now - lastUpdateMs < 100) return;
      lastUpdateMs = now;
      if (progressCallback == null) return;
      final pct = totalBytes > 0
          ? (downloadedBytes / totalBytes * 100).toInt()
          : 0;
      final msg =
          '${(downloadedBytes / 1e6).toStringAsFixed(1)}/'
          '${(totalBytes / 1e6).toStringAsFixed(1)} MB • '
          '$completedTracks/${activeJobs.length} tracks';
      progressCallback(status, pct.clamp(0, 100), msg);
    }

    final scratchDir = tempDir ?? Directory.systemTemp;

    await Future.wait([
      for (var i = 0; i < activeJobs.length; i++)
        () async {
          checkCancelled();
          final (trackMeta, downloadable) = activeJobs[i];
          await dlSem.run(() async {
            checkCancelled();
            final trackId = '${trackMeta['id']}';
            final norm = normalizeTrack(parsed.source, trackMeta, i + 1);
            final title = '${norm['title'] ?? 'Unknown'}';
            final trackNum = int.tryParse('${norm['track_number']}') ?? (i + 1);
            final padded = trackNum.toString().padLeft(2, '0');
            final filename = cleanFilename(
              '$padded. $title.${downloadable.extension}',
            );
            final destPath = _reserveDownload(downloadDir, filename);

            try {
              try {
                await downloadable.download(destPath, (len) {
                  downloadedBytes += len;
                  final elapsed = byteClock.elapsedMilliseconds;
                  if (byteProgress != null && elapsed - lastByteUpdate >= 100) {
                    lastByteUpdate = elapsed;
                    byteProgress(
                      downloadedBytes,
                      allSizesKnown && totalBytes >= downloadedBytes
                          ? totalBytes
                          : null,
                    );
                  }
                  triggerUpdate();
                }, isCancelled: isCancelled);
              } catch (_) {
                final partial = File(destPath);
                if (partial.existsSync()) partial.deleteSync();
                rethrow;
              }
              if (isCancelled != null && isCancelled()) {
                final partial = File(destPath);
                if (partial.existsSync()) partial.deleteSync();
                throw const JobCancelled();
              }

              triggerUpdate('Tagging', true);

              final saved = tagWriter == null && completeTrack == null
                  ? destPath
                  : await _completeTrack(
                      client,
                      scratchDir,
                      destPath,
                      norm,
                      trackId,
                      trackNum,
                      tagWriter: tagWriter,
                      completeTrack: completeTrack,
                    );
              if (onFileSaved != null) await onFileSaved(saved);
              savedPaths.add(saved);
            } finally {
              completedTracks++;
              triggerUpdate();
            }
          });
        }(),
    ]);

    byteProgress?.call(downloadedBytes, downloadedBytes);
    progressCallback?.call('Finished', 100, 'Download complete.');
    return savedPaths;
  } finally {
    await client.close();
  }
}

String _reserveDownload(String dir, String name) {
  final parts = pyPathParts(name);
  for (var suffix = 1; ; suffix++) {
    final leaf = suffix == 1 ? name : '${parts.stem} ($suffix)${parts.suffix}';
    final path = normalizeNfc('$dir${Platform.pathSeparator}$leaf');
    try {
      File(path).createSync(exclusive: true);
      return path;
    } on PathExistsException {
      // Another occurrence already reserved it.
    }
  }
}

Future<String> _completeTrack(
  SourceClient client,
  Directory scratchDir,
  String rawPath,
  Map<String, Object?> normalized,
  String trackId,
  int trackNumber, {
  required TrackTagWriter? tagWriter,
  required TrackCompletion? completeTrack,
}) async {
  final album = normalized['album']! as Map<String, Object?>;
  final rawGenres = album['genres'];
  final metadata = TrackMetadata(
    id: trackId,
    title: '${normalized['title'] ?? 'Unknown'}',
    artist: '${normalized['artist'] ?? 'Unknown Artist'}',
    album: AlbumMetadata(
      id: '${album['id'] ?? ''}',
      album: '${album['album'] ?? 'Unknown Album'}',
      artist: '${album['artist'] ?? 'Unknown Artist'}',
      year: '${album['year'] ?? ''}',
      tracktotal: int.tryParse('${album['tracktotal']}') ?? 1,
      disctotal: int.tryParse('${album['disctotal']}') ?? 1,
      genres: rawGenres is List ? [for (final g in rawGenres) '$g'] : null,
      copyright: album['copyright'] as String?,
    ),
    tracknumber: trackNumber,
    discnumber: int.tryParse('${normalized['disc_number']}') ?? 1,
    isrc: normalized['isrc'] as String?,
    composer: normalized['composer'] as String?,
  );

  Directory? coverDir;
  String? coverPath;
  try {
    final coverUrl = '${album['cover_url'] ?? ''}';
    if (coverUrl.startsWith('http')) {
      try {
        final bytes = await client.fetchBytes(coverUrl);
        if (bytes != null && bytes.isNotEmpty) {
          coverDir = await scratchDir.createTemp('source-cover-');
          final cover = File(
            '${coverDir.path}${Platform.pathSeparator}cover.jpg',
          );
          await cover.writeAsBytes(bytes);
          coverPath = cover.path;
        }
      } catch (_) {
        // An unavailable cover doesn't prevent completing the audio.
      }
    }
    if (completeTrack != null) {
      return await completeTrack(rawPath, metadata, coverPath);
    }
    await tagWriter!(rawPath, metadata, coverPath);
    return rawPath;
  } finally {
    if (coverDir != null) await coverDir.delete(recursive: true);
  }
}

class _Semaphore {
  _Semaphore(this._permits);

  int _permits;
  final List<Completer<void>> _waiters = [];

  Future<T> run<T>(Future<T> Function() action) async {
    if (_permits <= 0) {
      final c = Completer<void>();
      _waiters.add(c);
      await c.future;
    } else {
      _permits--;
    }
    try {
      return await action();
    } finally {
      if (_waiters.isNotEmpty) {
        _waiters.removeAt(0).complete();
      } else {
        _permits++;
      }
    }
  }
}
