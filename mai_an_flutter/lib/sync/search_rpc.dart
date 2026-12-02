import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../data/library_repository.dart';
import '../downloads/download_queue.dart';
import '../search/landing_controller.dart';
import '../search/local_search.dart';
import '../search/new_releases.dart';
import '../search/search_history.dart';
import '../settings/config_controller.dart';
import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_shares.dart';
import '../soulseek/soulseek_store.dart';
import '../sources/streamrip_search.dart';
import 'rpc.dart';

/// What the library already holds for one online result (`is_in_library`
/// badges), or null when the library is not open yet.
typedef OwnershipLookup =
    Future<OwnershipInfo?> Function(Map<String, Object?> item);

/// The Search landing cards as JSON ([refresh] rebuilds them first).
typedef LandingLoader =
    Future<Map<String, Object?>> Function({required bool refresh});

/// A 30-second Deezer preview URL for a track id, or null.
typedef DeezerPreviewLookup = Future<String?> Function(String trackId);

/// Phone-side RPC service for online search (Qobuz / Deezer), Soulseek search
/// and session control, and the phone's download queue (Phase B6).
///
/// Parity & safety rules:
/// - Online searches and Soulseek searches stream results over `event {sub, data}`
///   and stop immediately when the Mac sends `cancel {id}` or disconnects.
/// - Soulseek going online from the Mac goes straight through
///   [SoulseekSession.goOnline], so the phone enforces its VPN gate, engine
///   signature check, notification check, cooldown, and foreground notification.
/// - Downloads enter the phone's [DownloadQueue] or [SoulseekSession] and are
///   streamed back to the Mac's Transfers page via `downloads.subscribe`.
class RemoteSearchService {
  RemoteSearchService({
    required this.searcher,
    required this.downloads,
    required this.config,
    this.soulseek,
    this.shares,
    this.history,
    this.landing,
    this.refreshReleases,
    this.ownership,
    DeezerPreviewLookup? deezerPreview,
    this.soulseekSearchTimeout = const Duration(seconds: 40),
    this.maxSoulseekResponses = 250,
  }) : deezerPreview = deezerPreview ?? fetchDeezerPreview;

  final StreamripSearcher searcher;
  final DownloadQueue downloads;
  final ConfigController config;
  final SoulseekSession? soulseek;

  /// What Soulseek shares (rescanned from the Mac like Settings → Soulseek).
  final ShareLibrary? shares;

  /// Recent searches; Mac searches are recorded like phone ones.
  final SearchHistoryStore? history;
  final LandingLoader? landing;
  final void Function()? refreshReleases;
  final OwnershipLookup? ownership;
  final DeezerPreviewLookup deezerPreview;
  final Duration soulseekSearchTimeout;
  final int maxSoulseekResponses;

  static const rpcMethodNames = [
    'search.online',
    'search.album_tracks',
    'search.artist_albums',
    'search.landing',
    'search.refresh_releases',
    'search.history',
    'search.preview',
    'downloads.state',
    'downloads.enqueue',
    'downloads.action',
    'downloads.subscribe',
    'soulseek.state',
    'soulseek.connect',
    'soulseek.disconnect',
    'soulseek.search',
    'soulseek.download',
    'soulseek.transfer_action',
    'soulseek.stay_online',
    'soulseek.wishlist',
    'soulseek.wishlist_add',
    'soulseek.wishlist_remove',
    'soulseek.wishlist_hits',
    'soulseek.share_rescan',
  ];

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(
        name: 'search.online',
        version: 1,
        mutates: false,
        handler: (p, ctx) => searchOnline(p, ctx),
      ),
      RpcMethod(
        name: 'search.album_tracks',
        version: 1,
        mutates: false,
        handler: (p, _) => albumTracks(p),
      ),
      RpcMethod(
        name: 'search.artist_albums',
        version: 1,
        mutates: false,
        handler: (p, _) => artistAlbums(p),
      ),
      RpcMethod(
        name: 'search.landing',
        version: 1,
        mutates: false,
        handler: (p, _) => landingState(p),
      ),
      RpcMethod(
        name: 'search.refresh_releases',
        version: 1,
        mutates: true,
        summarize: (_) => 'new_releases',
        handler: (_, _) => refreshNewReleases(),
      ),
      RpcMethod(
        name: 'search.history',
        version: 1,
        mutates: false,
        handler: (_, _) => searchHistory(),
      ),
      RpcMethod(
        name: 'search.preview',
        version: 1,
        mutates: false,
        handler: (p, _) => previewUrl(p),
      ),
      RpcMethod(
        name: 'downloads.state',
        version: 1,
        mutates: false,
        handler: (_, _) => downloadsState(),
      ),
      RpcMethod(
        name: 'downloads.enqueue',
        version: 1,
        mutates: true,
        summarize: (p) =>
            'items=${p['items'] is List ? (p['items']! as List).length : 0}',
        handler: (p, _) => enqueueDownloads(p),
      ),
      RpcMethod(
        name: 'downloads.action',
        version: 1,
        mutates: true,
        summarize: (p) => 'action=${p['action']}',
        handler: (p, _) => downloadAction(p),
      ),
      RpcMethod(
        name: 'downloads.subscribe',
        version: 1,
        mutates: false,
        handler: (p, ctx) => subscribeDownloads(p, ctx),
      ),
      RpcMethod(
        name: 'soulseek.state',
        version: 1,
        mutates: false,
        handler: (_, _) => soulseekState(),
      ),
      RpcMethod(
        name: 'soulseek.connect',
        version: 1,
        mutates: true,
        summarize: (_) => 'go_online',
        handler: (_, _) => soulseekConnect(),
      ),
      RpcMethod(
        name: 'soulseek.disconnect',
        version: 1,
        mutates: true,
        summarize: (_) => 'go_offline',
        handler: (_, _) => soulseekDisconnect(),
      ),
      RpcMethod(
        name: 'soulseek.search',
        version: 1,
        mutates: false,
        handler: (p, ctx) => soulseekSearch(p, ctx),
      ),
      RpcMethod(
        name: 'soulseek.download',
        version: 1,
        mutates: true,
        summarize: (p) =>
            'user=${p['username']} files=${p['files'] is List ? (p['files']! as List).length : 0}',
        handler: (p, _) => soulseekDownload(p),
      ),
      RpcMethod(
        name: 'soulseek.transfer_action',
        version: 1,
        mutates: true,
        summarize: (p) => 'action=${p['action']}',
        handler: (p, _) => soulseekTransferAction(p),
      ),
      RpcMethod(
        name: 'soulseek.stay_online',
        version: 1,
        mutates: true,
        summarize: (p) => 'on=${p['on'] == true}',
        handler: (p, _) => soulseekStayOnline(p),
      ),
      RpcMethod(
        name: 'soulseek.wishlist',
        version: 1,
        mutates: false,
        handler: (_, _) => soulseekWishlist(),
      ),
      RpcMethod(
        name: 'soulseek.wishlist_add',
        version: 1,
        mutates: true,
        summarize: (_) => 'add',
        handler: (p, _) => soulseekWishlistAdd(p),
      ),
      RpcMethod(
        name: 'soulseek.wishlist_remove',
        version: 1,
        mutates: true,
        summarize: (_) => 'remove',
        handler: (p, _) => soulseekWishlistRemove(p),
      ),
      RpcMethod(
        name: 'soulseek.wishlist_hits',
        version: 1,
        mutates: false,
        handler: (p, _) => soulseekWishlistHits(p),
      ),
      RpcMethod(
        name: 'soulseek.share_rescan',
        version: 1,
        mutates: true,
        summarize: (_) => 'rescan',
        handler: (_, _) => soulseekShareRescan(),
      ),
    ]);
  }

  // ── Online search (Qobuz / Deezer) ────────────────────────────────────────

  Future<Map<String, Object?>> searchOnline(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    final query = '${params['query'] ?? ''}'.trim();
    if (query.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing search query');
    }
    final source = '${params['source'] ?? 'qobuz'}'.trim().toLowerCase();
    if (!kSupportedSources.contains(source)) {
      throw RpcException(
        RpcException.badArgs,
        'Unsupported source "$source". Use qobuz or deezer.',
      );
    }
    final rawTypes = params['mediaTypes'];
    final mediaTypes = rawTypes is List && rawTypes.isNotEmpty
        ? [
            for (final t in rawTypes)
              if (t is String && _validMediaTypes.contains(t)) t,
          ]
        : const ['track', 'album', 'artist'];
    if (mediaTypes.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Invalid mediaTypes');
    }
    final limit = ((params['limit'] as num?)?.toInt() ?? 40).clamp(1, 100);
    final offset = ((params['offset'] as num?)?.toInt() ?? 0).clamp(0, 5000);

    final res = await searcher.search(
      query,
      source: source,
      mediaTypes: mediaTypes,
      limit: limit,
      offset: offset,
      progressCallback: (stage, detail) {
        if (!ctx.cancelled) {
          ctx.emit({'kind': 'progress', 'stage': stage, 'detail': detail});
        }
      },
    );

    if (ctx.cancelled) {
      throw const RpcException(RpcException.cancelled, 'Search cancelled');
    }
    if (res.error != null && res.items.isEmpty) {
      throw RpcException(RpcException.unavailable, res.error!);
    }
    if (offset == 0 && params['record'] != false) {
      unawaited(history?.add(query));
    }
    await _annotateOwnership(res.items);
    if (ctx.cancelled) {
      throw const RpcException(RpcException.cancelled, 'Search cancelled');
    }

    // Stream results in chunks so UI can render progressively.
    const chunkSize = 25;
    for (var i = 0; i < res.items.length; i += chunkSize) {
      if (ctx.cancelled) break;
      final end = (i + chunkSize).clamp(0, res.items.length);
      ctx.emit({'kind': 'items', 'items': res.items.sublist(i, end)});
    }

    return {
      'source': source,
      'query': query,
      'items': res.items,
      'error': res.error,
    };
  }

  Future<Map<String, Object?>> albumTracks(Map<String, Object?> params) async {
    final source = '${params['source'] ?? 'qobuz'}'.trim().toLowerCase();
    final albumId = '${params['albumId'] ?? ''}'.trim();
    if (albumId.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing albumId');
    }
    final items = await searcher.getAlbumTracks(albumId, source: source);
    await _annotateOwnership(items);
    return {'source': source, 'albumId': albumId, 'items': items};
  }

  Future<Map<String, Object?>> artistAlbums(Map<String, Object?> params) async {
    final source = '${params['source'] ?? 'qobuz'}'.trim().toLowerCase();
    final artistId = '${params['artistId'] ?? ''}'.trim();
    if (artistId.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing artistId');
    }
    final limit = ((params['limit'] as num?)?.toInt() ?? 30).clamp(1, 100);
    final offset = ((params['offset'] as num?)?.toInt() ?? 0).clamp(0, 5000);
    final items = await searcher.getArtistAlbums(
      artistId,
      source: source,
      limit: limit,
      offset: offset,
    );
    await _annotateOwnership(items);
    return {'source': source, 'artistId': artistId, 'items': items};
  }

  /// Adds `is_in_library` / `owned_tracks` / `owned_badge` to each result,
  /// as the phone's Search does. A failing lookup leaves the result as is.
  Future<void> _annotateOwnership(List<Map<String, Object?>> items) async {
    final lookup = ownership;
    if (lookup == null || items.isEmpty) return;
    await Future.wait([
      for (final r in items)
        () async {
          final mt = '${r['media_type'] ?? 'track'}';
          if (mt != 'track' && mt != 'album' && mt != 'artist') return;
          try {
            final info = await lookup(r);
            if (info == null) return;
            r['is_in_library'] = info.isInLibrary;
            r['owned_tracks'] = info.ownedTracks;
            r['owned_badge'] = info.badgeLabel;
          } catch (_) {}
        }(),
    ]);
  }

  /// [annotateOwnership] over [repo] for one result map.
  static Future<OwnershipInfo?> ownershipFor(
    LibraryRepository? repo,
    Map<String, Object?> r,
  ) async {
    if (repo == null) return null;
    return annotateOwnership(
      repo,
      mediaType: '${r['media_type'] ?? 'track'}',
      title: '${r['ui_title'] ?? r['name'] ?? ''}',
      artist: '${r['ui_subtitle'] ?? r['artist'] ?? ''}',
      numTracks: (r['num_tracks'] as num?)?.toInt() ?? 0,
    );
  }

  // ── Landing, history, previews ───────────────────────────────────────────

  Future<Map<String, Object?>> landingState(Map<String, Object?> params) async {
    final l = landing;
    if (l == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Search landing is not available on this phone',
      );
    }
    final out = await l(refresh: params['refresh'] == true);
    return {...out, 'recent': await _recent()};
  }

  Map<String, Object?> refreshNewReleases() {
    final r = refreshReleases;
    if (r == null) {
      throw const RpcException(
        RpcException.unavailable,
        'New releases are not available on this phone',
      );
    }
    r();
    return {'ok': true};
  }

  Future<Map<String, Object?>> searchHistory() async => {
    'recent': await _recent(),
  };

  Future<List<String>> _recent() async =>
      (await history?.load()) ?? const <String>[];

  /// A playable preview URL for one Qobuz / Deezer track: Qobuz's MP3 stream
  /// (the Mac plays its first 30 s) or Deezer's public 30 s preview (Deezer
  /// streams are encrypted). Played on the Mac only; the phone queue is
  /// untouched.
  Future<Map<String, Object?>> previewUrl(Map<String, Object?> params) async {
    final source = '${params['source'] ?? 'qobuz'}'.trim().toLowerCase();
    final id = '${params['id'] ?? ''}'.trim();
    if (id.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing track id');
    }
    String? url;
    try {
      if (source == 'qobuz') {
        url = await searcher.getTrackStreamUrl(id, quality: 1, source: source);
      } else if (source == 'deezer') {
        url = await deezerPreview(id);
      } else {
        throw RpcException(RpcException.badArgs, 'No previews for "$source"');
      }
    } on RpcException {
      rethrow;
    } catch (e) {
      throw RpcException(RpcException.unavailable, 'Preview unavailable: $e');
    }
    if (url == null || url.isEmpty) {
      throw const RpcException(
        RpcException.notFound,
        'No preview for this track',
      );
    }
    return {'source': source, 'id': id, 'url': url, 'maxSeconds': 30};
  }

  /// `api.deezer.com/track/<id>` → `preview` (public, no account).
  static Future<String?> fetchDeezerPreview(String trackId) async {
    if (!RegExp(r'^\d+$').hasMatch(trackId)) return null;
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse('$kDeezerApi/track/$trackId'));
      final resp = await req.close().timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return null;
      final body = await resp.transform(utf8.decoder).join();
      final j = jsonDecode(body);
      final p = j is Map ? j['preview'] : null;
      return p is String && p.startsWith('https://') ? p : null;
    } finally {
      client.close(force: true);
    }
  }

  /// [LandingController]'s cards as JSON for `search.landing`.
  static Future<Map<String, Object?>> landingJson(
    LandingController l, {
    required bool refresh,
  }) async {
    if (refresh || !l.hasCards) {
      await l.refresh();
    } else {
      l.onShow();
    }
    final sync = l.latestReleaseSync;
    final counts = l.counts;
    return {
      'sections': {
        'newReleases': l.sections.newReleases,
        'mostListened': l.sections.mostListened,
        'topArtists': l.sections.topArtists,
        'topGenres': l.sections.topGenres,
        'stats': l.sections.stats,
      },
      'refreshingReleases': l.isRefreshingReleases,
      'newReleases': [
        for (final r in l.newReleases)
          {...r.toJson(), 'dateLabel': releaseDateLabel(r.date)},
      ],
      'releaseSync': sync == null
          ? null
          : {
              'finishedAt': sync.finishedAt,
              'artistsChecked': sync.artistsChecked,
              'newFound': sync.newFound,
            },
      'mostPlayed': [
        for (final t in l.mostPlayed)
          {
            'path': t.path,
            'title': t.title,
            'artist': t.artist,
            'count': t.count,
          },
      ],
      'topArtists': [
        for (final a in l.topArtists)
          {'name': a.name, 'plays': a.plays, 'tracks': a.secondary},
      ],
      'topGenres': [
        for (final g in l.topGenres)
          {'name': g.name, 'plays': g.plays, 'albums': g.secondary},
      ],
      'counts': counts == null
          ? null
          : {
              'tracks': counts.tracks,
              'albums': counts.albums,
              'artists': counts.artists,
              'playlists': counts.playlists,
            },
    };
  }

  // ── Phone Download Queue ──────────────────────────────────────────────────

  Map<String, Object?> downloadsState() {
    final rawQuality = config.config.sources.defaultQuality;
    return {
      'defaultQuality': _normalizeTier(rawQuality),
      'activeCount': downloads.activeCount,
      'jobs': [for (final j in downloads.jobs) _jobJson(j)],
      'soulseek': soulseekState(),
    };
  }

  Map<String, Object?> enqueueDownloads(Map<String, Object?> params) {
    final rawItems = params['items'];
    if (rawItems is! List || rawItems.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing items list');
    }
    if (rawItems.length > 200) {
      throw const RpcException(
        RpcException.badArgs,
        'At most 200 items can be queued at once',
      );
    }
    final tier = _normalizeTier(
      params['qualityTier'] is String
          ? params['qualityTier']! as String
          : config.config.sources.defaultQuality,
    );
    final items = <Map<String, Object?>>[];
    for (final raw in rawItems) {
      if (raw is! Map) {
        throw const RpcException(
          RpcException.badArgs,
          'Each item must be an object',
        );
      }
      final m = _stringMap(raw);
      final source = '${m['source'] ?? 'qobuz'}'.trim().toLowerCase();
      if (!kSupportedSources.contains(source)) {
        throw RpcException(
          RpcException.badArgs,
          'Unsupported download source "$source"',
        );
      }
      items.add(m);
    }
    final jobs = downloads.enqueueMany(items, qualityTier: tier);
    return {
      'queued': jobs.length,
      'qualityTier': tier,
      'jobs': [for (final j in jobs) _jobJson(j)],
    };
  }

  Map<String, Object?> downloadAction(Map<String, Object?> params) {
    final action = params['action'];
    switch (action) {
      case 'remove':
        final id = '${params['id'] ?? ''}';
        if (id.isEmpty) {
          throw const RpcException(RpcException.badArgs, 'Missing job id');
        }
        return {'ok': downloads.remove(id), 'state': downloadsState()};
      case 'retry':
        final id = '${params['id'] ?? ''}';
        if (id.isEmpty) {
          throw const RpcException(RpcException.badArgs, 'Missing job id');
        }
        final retried = downloads.retry(id);
        return {
          'ok': retried != null,
          'job': retried == null ? null : _jobJson(retried),
          'state': downloadsState(),
        };
      case 'cancel_current':
        downloads.cancelCurrent();
        return {'ok': true, 'state': downloadsState()};
      case 'clear_finished':
        final removed = downloads.clearFinished();
        return {'removed': removed, 'state': downloadsState()};
      case 'clear_all':
        final cleared = downloads.clear();
        return {'cleared': cleared, 'state': downloadsState()};
      default:
        throw RpcException(
          RpcException.badArgs,
          'Unknown download action "$action"',
        );
    }
  }

  /// Long-lived subscription pushing phone download queue + Soulseek session
  /// updates whenever either changes.
  Map<String, Object?> subscribeDownloads(
    Map<String, Object?> params,
    RpcContext ctx,
  ) {
    Timer? debounce;
    var active = true;
    late final String subId;

    void pushNow() {
      if (!active) return;
      ctx.emit(downloadsState(), sub: subId);
    }

    void schedule() {
      if (!active || (debounce?.isActive ?? false)) return;
      debounce = Timer(const Duration(milliseconds: 120), pushNow);
    }

    downloads.addListener(schedule);
    soulseek?.addListener(schedule);

    subId = ctx.subscribe(() {
      active = false;
      debounce?.cancel();
      downloads.removeListener(schedule);
      soulseek?.removeListener(schedule);
    });

    // Send an immediate snapshot after subscribe returns.
    scheduleMicrotask(pushNow);
    return {'sub': subId, 'state': downloadsState()};
  }

  // ── Soulseek ──────────────────────────────────────────────────────────────

  SoulseekSession _requireSoulseek() {
    final s = soulseek;
    if (s == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Soulseek is not available on this phone',
      );
    }
    return s;
  }

  Map<String, Object?> soulseekState() {
    final s = soulseek;
    if (s == null) {
      return {
        'available': false,
        'enabled': false,
        'phase': 'offline',
        'connected': false,
        'transfers': const <Map<String, Object?>>[],
        'uploads': const <Map<String, Object?>>[],
      };
    }
    final cfg = config.config.sources.soulseek;
    return {
      'available': true,
      'enabled': cfg.enabled,
      'phase': s.phase.name,
      'connected': s.isConnected,
      'note': s.note,
      'endedUnseen': s.endedUnseen,
      'vpnUp': s.lastNetwork.isVpnUp,
      'stayOnline': s.stayOnline,
      'stayOnlineUntilMs': s.stayOnlineUntil?.millisecondsSinceEpoch,
      'onlineSinceMs': s.onlineSince?.millisecondsSinceEpoch,
      'activeCount': s.activeCount,
      'waitingCount': s.waitingCount,
      'pausedCount': s.pausedCount,
      'uploadingCount': s.uploadingCount,
      'transfers': [for (final t in s.transfers) _slskTransferJson(t)],
      'uploads': [for (final u in s.uploads) _slskUploadJson(u)],
      'shareFiles': shares?.entries == null ? null : shares!.fileCount,
      'shareScanning': shares?.scanning ?? false,
      'shareScannedAtMs': shares?.scannedAt?.millisecondsSinceEpoch,
      'wishlistCount': s.chat.store.wishlist.length,
      'wishlistNewHits': s.chat.newHitCount,
    };
  }

  Future<Map<String, Object?>> soulseekConnect() async {
    final s = _requireSoulseek();
    try {
      await s.goOnline();
      return soulseekState();
    } on SoulseekBlockedException catch (e) {
      throw RpcException(
        RpcException.denied,
        e.message,
        details: {'block': e.block.name},
      );
    }
  }

  Future<Map<String, Object?>> soulseekDisconnect() async {
    final s = _requireSoulseek();
    await s.goOffline(OfflineReason.user);
    return soulseekState();
  }

  /// Stream Soulseek search responses over `event {sub, data}` until the
  /// engine finishes, the response cap/timeout hits, or the Mac cancels.
  Future<Map<String, Object?>> soulseekSearch(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    final s = _requireSoulseek();
    final query = '${params['query'] ?? ''}'.trim();
    if (query.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing search query');
    }

    final Stream<SoulseekResponse> stream;
    try {
      stream = await s.search(query);
    } on SoulseekBlockedException catch (e) {
      throw RpcException(
        RpcException.denied,
        e.message,
        details: {'block': e.block.name},
      );
    }

    final done = Completer<void>();
    var responseCount = 0;
    var fileCount = 0;
    late final StreamSubscription<SoulseekResponse> sub;
    Timer? timer;

    void finish() {
      timer?.cancel();
      if (!done.isCompleted) done.complete();
    }

    sub = stream.listen(
      (resp) {
        if (ctx.cancelled) {
          unawaited(sub.cancel());
          finish();
          return;
        }
        responseCount++;
        fileCount += resp.files.length;
        ctx.emit({'kind': 'peer', 'response': _slskResponseJson(resp)});
        if (responseCount >= maxSoulseekResponses) {
          unawaited(sub.cancel());
          finish();
        }
      },
      onError: (Object e) {
        if (!ctx.cancelled) {
          ctx.emit({'kind': 'error', 'message': '$e'});
        }
        finish();
      },
      onDone: finish,
      cancelOnError: true,
    );

    timer = Timer(soulseekSearchTimeout, () {
      unawaited(sub.cancel());
      finish();
    });
    unawaited(
      ctx.onCancel.then((_) {
        unawaited(sub.cancel());
        finish();
      }),
    );

    await done.future;
    if (ctx.cancelled) {
      throw const RpcException(RpcException.cancelled, 'Search cancelled');
    }
    return {
      'query': query,
      'responses': responseCount,
      'files': fileCount,
      'soulseek': soulseekState(),
    };
  }

  Future<Map<String, Object?>> soulseekDownload(
    Map<String, Object?> params,
  ) async {
    final s = _requireSoulseek();
    final username = '${params['username'] ?? ''}'.trim();
    if (username.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing username');
    }
    final rawFiles = params['files'];
    if (rawFiles is! List || rawFiles.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing files list');
    }
    var queued = 0;
    var skipped = 0;
    try {
      for (final raw in rawFiles.take(100)) {
        if (raw is! Map) continue;
        final m = _stringMap(raw);
        final filename = '${m['filename'] ?? ''}';
        if (filename.isEmpty) continue;
        final file = SoulseekFile(
          filename: filename,
          size: (m['size'] as num?)?.toInt() ?? 0,
          bitRate: (m['bitRate'] as num?)?.toInt(),
          bitDepth: (m['bitDepth'] as num?)?.toInt(),
          sampleRate: (m['sampleRate'] as num?)?.toInt(),
          lengthSeconds: (m['lengthSeconds'] as num?)?.toInt(),
          isVbr: m['isVbr'] == true,
        );
        final added = await s.download(username, file);
        if (added) {
          queued++;
        } else {
          skipped++;
        }
      }
    } on SoulseekBlockedException catch (e) {
      throw RpcException(
        RpcException.denied,
        e.message,
        details: {'block': e.block.name},
      );
    }
    return {'queued': queued, 'skipped': skipped, 'soulseek': soulseekState()};
  }

  Future<Map<String, Object?>> soulseekTransferAction(
    Map<String, Object?> params,
  ) async {
    final s = _requireSoulseek();
    final action = params['action'];
    switch (action) {
      case 'cancel':
        final id = '${params['id'] ?? ''}';
        final match = s.transfers.where((t) => t.id == id).toList();
        if (match.isEmpty) {
          throw RpcException(RpcException.notFound, 'Unknown transfer "$id"');
        }
        s.cancel(match.first);
        return {'ok': true, 'soulseek': soulseekState()};
      case 'clear_finished':
        s.clearFinished();
        return {'ok': true, 'soulseek': soulseekState()};
      case 'cancel_upload':
        final id = (params['id'] as num?)?.toInt();
        final match = s.uploads.where((u) => u.id == id).toList();
        if (match.isEmpty) {
          throw RpcException(RpcException.notFound, 'Unknown upload "$id"');
        }
        await s.cancelUpload(match.first);
        return {'ok': true, 'soulseek': soulseekState()};
      case 'clear_finished_uploads':
        s.clearFinishedUploads();
        return {'ok': true, 'soulseek': soulseekState()};
      default:
        throw RpcException(
          RpcException.badArgs,
          'Unknown Soulseek transfer action "$action"',
        );
    }
  }

  /// Settings-free twin of the phone's "Stay online when I leave" switch:
  /// capped, with the phone's own reminders and notification.
  Map<String, Object?> soulseekStayOnline(Map<String, Object?> params) {
    final s = _requireSoulseek();
    final on = params['on'] == true;
    if (on && !s.isConnected) {
      throw const RpcException(
        RpcException.unavailable,
        'Go online on Soulseek first',
      );
    }
    s.setStayOnline(on);
    return soulseekState();
  }

  Future<Map<String, Object?>> soulseekWishlist() async {
    final s = _requireSoulseek();
    await s.chat.store.load();
    return {
      'max': SoulseekStore.maxWishlist,
      'terms': [
        for (final t in s.chat.store.wishlist)
          {
            'term': t,
            'hits': s.chat.hitsFor(t).length,
            'newHits': s.chat.newHitsFor(t),
          },
      ],
    };
  }

  Future<Map<String, Object?>> soulseekWishlistAdd(
    Map<String, Object?> params,
  ) async {
    final s = _requireSoulseek();
    final why = await s.chat.addWishlist('${params['term'] ?? ''}');
    if (why != null) throw RpcException(RpcException.badArgs, why);
    return soulseekWishlist();
  }

  Future<Map<String, Object?>> soulseekWishlistRemove(
    Map<String, Object?> params,
  ) async {
    final s = _requireSoulseek();
    await s.chat.removeWishlist('${params['term'] ?? ''}');
    return soulseekWishlist();
  }

  Map<String, Object?> soulseekWishlistHits(Map<String, Object?> params) {
    final s = _requireSoulseek();
    final term = '${params['term'] ?? ''}';
    final hits = s.chat.hitsFor(term);
    s.chat.sawHits(term);
    return {
      'term': term,
      'responses': [for (final r in hits) _slskResponseJson(r)],
    };
  }

  Future<Map<String, Object?>> soulseekShareRescan() async {
    final sh = shares;
    if (sh == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Soulseek sharing is not available on this phone',
      );
    }
    final list = await sh.rescan();
    return {'files': list.length, 'soulseek': soulseekState()};
  }

  // ── Serialization helpers ─────────────────────────────────────────────────

  static const _validMediaTypes = {'track', 'album', 'artist'};

  static String _normalizeTier(String raw) {
    final v = raw.trim().toLowerCase();
    if (v == 'mp3') return 'mp3';
    if (v == 'hires' || v == 'hires_96' || v == 'hires_192') return 'hires';
    return 'cd';
  }

  static Map<String, Object?> _jobJson(DownloadJob j) => {
    'id': j.id,
    'source': j.source,
    'mediaType': j.mediaType,
    'title': j.title,
    'artist': j.artist,
    'image': j.image,
    'qualityLabel': j.qualityLabel,
    'state': j.state.name,
    'percent': j.percent,
    'status': j.status,
    'detail': j.detail,
    'isCompanionTransfer': j.transferId != null,
  };

  static Map<String, Object?> _slskFileJson(SoulseekFile f) => {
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
  };

  static Map<String, Object?> _slskResponseJson(SoulseekResponse r) => {
    'username': r.username,
    'hasFreeUploadSlot': r.hasFreeUploadSlot,
    'uploadSpeed': r.uploadSpeed,
    'queueLength': r.queueLength,
    'files': [for (final f in r.files) _slskFileJson(f)],
  };

  static Map<String, Object?> _slskTransferJson(SoulseekTransfer t) => {
    'id': t.id,
    'username': t.username,
    'filename': t.file.filename,
    'basename': t.file.basename,
    'size': t.file.size,
    'bytes': t.bytes,
    'state': t.state.name,
    'queuePosition': t.queuePosition,
    'message': t.message,
  };

  static Map<String, Object?> _slskUploadJson(SoulseekUpload u) => {
    'id': u.id,
    'username': u.username,
    'filename': u.filename,
    'size': u.size,
    'bytes': u.bytes,
    'state': u.state.name,
  };

  static Map<String, Object?> _stringMap(Map<Object?, Object?> m) => {
    for (final e in m.entries) '${e.key}': e.value,
  };
}
