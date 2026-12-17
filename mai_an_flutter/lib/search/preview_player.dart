import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../player/playback_backend.dart';
import '../player/player_controller.dart';
import '../player/queue_entry.dart';
import '../sources/source_config.dart';
import '../sources/streamrip_api.dart';
import '../sources/streamrip_search.dart';
import 'local_search.dart';

const kProgressConnecting = 'Connecting…';

typedef PreviewDownloader =
    Future<List<String>> Function({
      required String url,
      required String downloadDir,
      required SourceConfig config,
      required SourceDownloadProgress progressCallback,
      required bool Function() isCancelled,
    });

/// 30-second previews of Qobuz/Deezer results (5.2 R2): stream when the
/// source gives a URL, else download the preview and play the file. One
/// at a time; a newer request or [cancel] makes an older one stale.
class PreviewPlayer extends ChangeNotifier {
  PreviewPlayer({
    required this.keyOf,
    required this.sourceConfig,
    this.player,
    this.searcher,
    this.dataDir,
    this.downloader,
    this.onSnack,
    this.streamTimeout = const Duration(seconds: 6),
    this.fallbackSource,
  }) {
    player?.addListener(_bindPlayer);
    _bindPlayer();
  }

  /// What a result is identified by (the selection's key).
  final String Function(Map<String, Object?> r) keyOf;
  final SourceConfig Function() sourceConfig;
  final ValueListenable<PlayerController?>? player;
  final StreamripSearcher? searcher;
  final String? dataDir;
  final PreviewDownloader? downloader;
  final void Function(String message)? onSnack;
  final Duration streamTimeout;
  final String Function()? fallbackSource;

  PlayerController? _bound;
  bool _disposed = false;

  String? _activeKey;
  String _state = 'idle'; // 'idle', 'loading', 'playing'
  bool _cardVisible = false;
  String _status = 'Loading Preview...';
  String _detail = kProgressConnecting;
  int _gen = 0;
  bool _cancelled = false;

  bool get cardVisible => _cardVisible;
  String get status => _status;
  String get detail => _detail;

  /// `idle`, `loading` or `playing` for [r].
  String stateFor(Map<String, Object?> r) =>
      _activeKey == keyOf(r) ? _state : 'idle';

  /// True when the player is playing this result (its preview or a file
  /// with the same title and artist).
  bool isPlaying(Map<String, Object?> r) {
    final pl = player?.value;
    if (pl == null || pl.stopped) return false;
    final cur = pl.nowPlaying;
    if (cur == null) return false;
    final title = stripMarkup('${r['ui_title'] ?? r['name'] ?? 'Unknown'}');
    final artist = stripMarkup('${r['ui_subtitle'] ?? r['artist'] ?? ''}');
    return (cur.title == title || cur.title == '(Preview) $title') &&
        cur.artist == artist;
  }

  /// Forgets which row was previewing (a new search or source).
  void reset() {
    _activeKey = null;
    _state = 'idle';
  }

  void _bindPlayer() {
    _bound?.removeListener(_onPlayerChanged);
    _bound = player?.value;
    _bound?.addListener(_onPlayerChanged);
  }

  void _onPlayerChanged() {
    if (_state == 'playing') {
      final pl = _bound;
      if (pl == null || pl.stopped) reset();
    }
    _notify();
  }

  Future<void> toggle(int index, Map<String, Object?> item) async {
    if (item['source'] == 'soulseek') {
      onSnack?.call("Soulseek has no previews. Download the file to play it.");
      return;
    }
    if (Platform.isIOS && downloader == null) {
      onSnack?.call(
        'Provider previews need a verified VPN and DNS route on this iPhone.',
      );
      return;
    }
    final key = keyOf(item);
    final pl = player?.value;
    if (pl == null) {
      onSnack?.call('The player is still starting.');
      return;
    }

    if (_activeKey == key && _state == 'playing') {
      pl.stop();
      reset();
      _cardVisible = false;
      _notify();
      return;
    }

    // Cancel any in-flight preview.
    _cancelled = true;
    final gen = ++_gen;
    _cancelled = false;
    _activeKey = key;
    _state = 'loading';
    final title = stripMarkup(
      '${item['ui_title'] ?? item['name'] ?? ''}',
    ).trim();
    final artist = stripMarkup(
      '${item['ui_subtitle'] ?? item['artist'] ?? ''}',
    );
    final source = '${item['source'] ?? fallbackSource?.call() ?? ''}'
        .toLowerCase();
    final trackId = '${item['id'] ?? ''}';
    final streamable = source != 'deezer';

    _cardVisible = true;
    _status = 'Connecting...';
    _detail = streamable
        ? "Resolving stream URL for '$title'..."
        : "Fetching preview for '$title'...";
    _notify();

    try {
      String? streamUrl;
      if (streamable && trackId.isNotEmpty && searcher != null) {
        try {
          streamUrl = await searcher!.getTrackStreamUrl(
            trackId,
            quality: 1,
            source: source,
          );
        } catch (e) {
          debugPrint('Preview stream URL failed, falling back to download: $e');
          if (_isStale(gen)) return;
          _status = 'Streaming Unavailable';
          _detail = 'Falling back to preview download...';
          _notify();
        }
      }

      if (_isStale(gen)) return;

      if (streamUrl != null && streamUrl.isNotEmpty) {
        final ok = await _playSource(
          pl,
          path: streamUrl,
          title: title,
          artist: artist,
          imageUrl: '${item['image_url'] ?? item['image'] ?? ''}',
          gen: gen,
        );
        if (_isStale(gen)) return;
        if (ok) {
          _state = 'playing';
          _cardVisible = false;
          _notify();
          return;
        }
        _status = 'Stream Playback Failed';
        _detail = 'Falling back to preview download...';
        _notify();
      }

      // Fallback (and Deezer Blowfish path): download preview at quality 1.
      final url = '${item['url'] ?? ''}';
      if (url.isEmpty) {
        throw Exception('Missing track URL for preview.');
      }
      final base = dataDir ?? Directory.systemTemp.path;
      final safe = title
          .substring(0, title.length > 20 ? 20 : title.length)
          .replaceAll(RegExp(r'[^A-Za-z0-9]'), '_');
      final pdir =
          '$base${Platform.pathSeparator}previews${Platform.pathSeparator}${index}_$safe';
      await Directory(pdir).create(recursive: true);

      var audioFile = await _findAudioFile(pdir);
      if (audioFile == null) {
        _status = 'Downloading...';
        _detail = "Fetching preview for '$title'...";
        _notify();

        void onProg(String status, int pct, String msg) {
          if (_isStale(gen)) return;
          _status = 'Downloading ($pct%)...';
          _detail = msg;
          _notify();
        }

        if (downloader != null) {
          await downloader!(
            url: url,
            downloadDir: pdir,
            config: sourceConfig(),
            progressCallback: onProg,
            isCancelled: () => _isStale(gen),
          );
        } else {
          await downloadFromSource(
            url: url,
            downloadDir: pdir,
            config: sourceConfig(),
            quality: 1,
            progressCallback: onProg,
            isCancelled: () => _isStale(gen),
          );
        }
        if (_isStale(gen)) return;
        audioFile = await _findAudioFile(pdir);
      }

      if (audioFile == null) {
        throw Exception('Preview audio file was not created.');
      }

      final entry = QueueEntry({
        'path': audioFile,
        'track_title': '(Preview) $title',
        'artist_name': artist,
        'album_title': 'Streamrip Search',
        'image_url': '${item['image_url'] ?? item['image'] ?? ''}',
      });
      pl.setQueueEntries([entry], startIndex: 0);
      _state = 'playing';
      _cardVisible = false;
      _notify();
    } catch (e) {
      if (_isStale(gen)) return;
      debugPrint('Preview failed: $e');
      reset();
      _cardVisible = false;
      onSnack?.call('Preview failed: $e');
      _notify();
    }
  }

  /// Play a remote stream URL and watch up to [streamTimeout] for playback
  /// readiness or failure.
  Future<bool> _playSource(
    PlayerController pl, {
    required String path,
    required String title,
    required String artist,
    required String imageUrl,
    required int gen,
  }) async {
    var failed = false;
    final sub = pl.backend.failures.listen((_) => failed = true);
    try {
      final entry = QueueEntry({
        'path': path,
        'track_title': '(Preview) $title',
        'artist_name': artist,
        'album_title': 'Streamrip Search',
        'image_url': imageUrl,
      });
      pl.setQueueEntries([entry], startIndex: 0);

      final deadline = DateTime.now().add(streamTimeout);
      while (DateTime.now().isBefore(deadline)) {
        if (_isStale(gen)) return false;
        if (failed) return false;
        if (pl.playing &&
            (pl.duration > Duration.zero ||
                pl.position.value > Duration.zero ||
                pl.processing == Processing.ready)) {
          return true;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      return !failed && pl.playing;
    } finally {
      await sub.cancel();
    }
  }

  void cancel() {
    _cancelled = true;
    _gen++;
    player?.value?.stop();
    reset();
    _cardVisible = false;
    _notify();
  }

  bool _isStale(int gen) => _disposed || _cancelled || gen != _gen;

  Future<String?> _findAudioFile(String dirPath) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return null;
    const exts = ['.mp3', '.m4a', '.flac', '.wav'];
    await for (final entity in dir.list(recursive: true)) {
      if (entity is File) {
        final low = entity.path.toLowerCase();
        if (exts.any(low.endsWith)) return entity.path;
      }
    }
    return null;
  }

  /// Deletes the downloaded previews (a new search starts clean).
  void cleanDir() {
    final base = dataDir;
    if (base == null || base.isEmpty) return;
    unawaited(_delete(Directory('$base${Platform.pathSeparator}previews')));
  }

  Future<void> _delete(Directory dir) async {
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancelled = true;
    player?.removeListener(_bindPlayer);
    _bound?.removeListener(_onPlayerChanged);
    super.dispose();
  }
}
