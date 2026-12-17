import 'package:mai_an_core/formats.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/search_palette.dart';
import 'package:mai_an_core/download_jobs.dart' show DownloadJobPhase;

import '../data/library_repository.dart';
import '../downloads/download_queue.dart';
import '../downloads/quality_selector.dart' show normalizedDefaultTier;
import '../downloads/download_destinations.dart';
import '../search/landing_controller.dart';
import '../search/local_search.dart';
import '../search/new_releases.dart';
import '../search/ranked_searches.dart';
import '../search/search_messages.dart';
import '../search/search_history.dart';
import '../search/search_result_adapter.dart';
import '../settings/config_controller.dart';
import '../soulseek/soulseek_models.dart';
import '../soulseek/soulseek_platform.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_shares.dart';
import '../soulseek/soulseek_store.dart';
import '../sources/streamrip_search.dart';
import '../ui/tokens.dart';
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

/// The phone's network as Android reports it.
typedef NetworkLookup = Future<NetworkStatus> Function();

/// At most [maxBytes] of [url], following redirects only to hosts [allow]
/// accepts. Null when it can't be fetched.
typedef BytesFetch =
    Future<FetchedBytes?> Function(
      Uri url, {
      required int maxBytes,
      required bool Function(Uri) allow,
    });

/// Bytes the phone fetched for the Mac, so the Mac never contacts the
/// service itself.
class FetchedBytes {
  const FetchedBytes(this.bytes, this.contentType);
  final List<int> bytes;
  final String contentType;
}

/// What the Mac is told when it asks for Qobuz or Deezer without a VPN.
const kVpnRequiredMessage =
    'Turn on the VPN on the phone to search Qobuz or Deezer from the computer.';

/// Hosts that serve new-release covers (Deezer's free API, Cover Art
/// Archive). These need no VPN: the user ruled them within the services'
/// terms.
bool isReleaseCoverHost(Uri u) {
  if (u.scheme != 'https') return false;
  final h = u.host.toLowerCase();
  bool under(String d) => h == d || h.endsWith('.$d');
  return under('dzcdn.net') ||
      under('coverartarchive.org') ||
      under('archive.org');
}

/// Qobuz's image CDN. Covers from it go through the phone only while the
/// VPN is up, like every other Qobuz request from the Mac.
bool isQobuzImageHost(Uri u) {
  if (u.scheme != 'https') return false;
  final h = u.host.toLowerCase();
  return h == 'static.qobuz.com';
}

/// Phone-side RPC service for online search (Qobuz / Deezer), Soulseek search
/// and session control, and the phone's download queue (Phase B6).
///
/// Parity & safety rules:
/// - Qobuz and Deezer (search, album and artist lookups, previews, downloads)
///   answer the Mac only while the phone's VPN is up. An unknown network
///   counts as no VPN. New releases (Deezer's free API) are exempt.
/// - The Mac never contacts the services: previews and covers are fetched
///   here and sent as bytes.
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
    this.destinations,
    this.soulseek,
    this.shares,
    this.history,
    this.landing,
    this.refreshReleases,
    this.ownership,
    this.ownedTracks,
    DeezerPreviewLookup? deezerPreview,
    this.network,
    BytesFetch? fetchBytes,
    this.soulseekSearchTimeout = const Duration(seconds: 40),
    this.maxSoulseekResponses = 250,
  }) : deezerPreview = deezerPreview ?? fetchDeezerPreview,
       fetchBytes = fetchBytes ?? fetchLimited;

  final StreamripSearcher searcher;
  final DownloadQueue downloads;
  final ConfigController config;
  final DownloadDestinations? destinations;
  final SoulseekSession? soulseek;

  /// What Soulseek shares (rescanned from the Mac like Settings → Soulseek).
  final ShareLibrary? shares;

  /// Recent searches; Mac searches are recorded like phone ones.
  final SearchHistoryStore? history;
  final LandingLoader? landing;
  final void Function()? refreshReleases;
  final OwnershipLookup? ownership;
  final Future<Set<(String, String)>> Function()? ownedTracks;
  final DeezerPreviewLookup deezerPreview;

  /// Null (no Android network facts) counts as no VPN: fail closed.
  final NetworkLookup? network;
  final BytesFetch fetchBytes;

  /// Previews: about 37 s of a 320 kbps MP3, well inside one link frame.
  static const maxPreviewBytes = 1500000;

  /// Big enough for a full-size cover; base64 still fits one link frame.
  static const maxCoverBytes = 2500000;
  final Duration soulseekSearchTimeout;
  final int maxSoulseekResponses;

  /// Recent searches from the Mac, kept so `search.rows` can answer with
  /// rows ranked and filtered by the shared rules (5.2 R3).
  final ranked = RankedSearches();

  static const rpcMethodNames = [
    'search.online',
    'search.rows',
    'search.palette',
    'search.album_tracks',
    'search.artist_albums',
    'search.landing',
    'search.refresh_releases',
    'search.history',
    'search.vpn',
    'search.image',
    'search.preview_audio',
    'downloads.state',
    'downloads.targets',
    'downloads.enqueue',
    'downloads.action',
    'downloads.subscribe',
    'jobs.run_here',
    'jobs.stop',
    'jobs.try_else',
    'soulseek.state',
    'soulseek.connect',
    'soulseek.disconnect',
    'soulseek.release',
    'soulseek.search',
    'soulseek.download',
    'soulseek.try_else',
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
        name: 'search.rows',
        version: 1,
        mutates: false,
        handler: (p, _) async => searchRows(p),
      ),
      RpcMethod(
        name: 'search.palette',
        version: 1,
        mutates: false,
        handler: (_, _) async {
          final settings = config.config;
          final palette = CategoryPalette.resolve(
            accent: Tokens.legibleAccent(settings.accent ?? Tokens.accent),
            style: settings.libraryTabs.categoryStyle,
          );
          return {
            'sources': {
              for (final source in searchSourceColors.keys)
                source:
                    '#${palette.source(source).toARGB32().toRadixString(16).substring(2)}',
            },
          };
        },
      ),
      RpcMethod(
        name: 'search.album_tracks',
        version: 1,
        mutates: false,
        handler: (p, _) async {
          await requireVpn();
          return albumTracks(p);
        },
      ),
      RpcMethod(
        name: 'search.artist_albums',
        version: 1,
        mutates: false,
        handler: (p, _) async {
          await requireVpn();
          return artistAlbums(p);
        },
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
        name: 'search.vpn',
        version: 1,
        mutates: false,
        handler: (_, _) => vpnState(),
      ),
      RpcMethod(
        name: 'search.image',
        version: 1,
        mutates: false,
        handler: (p, _) => releaseCover(p),
      ),
      RpcMethod(
        name: 'search.preview_audio',
        version: 1,
        mutates: false,
        handler: (p, _) => previewAudio(p),
      ),
      RpcMethod(
        name: 'downloads.state',
        version: 1,
        mutates: false,
        handler: (_, _) => downloadsState(),
      ),
      RpcMethod(
        name: 'downloads.targets',
        version: 1,
        mutates: false,
        handler: (_, _) => downloadTargets(),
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
        handler: (p, _) async {
          if (p['action'] == 'retry') await requireVpn();
          return downloadAction(p);
        },
      ),
      RpcMethod(
        name: 'downloads.subscribe',
        version: 1,
        mutates: false,
        handler: (p, ctx) => subscribeDownloads(p, ctx),
      ),
      RpcMethod(
        name: 'jobs.run_here',
        version: 1,
        mutates: true,
        summarize: (_) => 'download_on_phone',
        handler: (p, _) async {
          await requireVpn();
          try {
            final count = await downloads.runAddressedHere(
              '${p['jobId'] ?? ''}',
            );
            return {'queued': count, 'soulseek': soulseekState()};
          } on StateError catch (e) {
            throw RpcException(RpcException.notFound, e.message);
          } on SoulseekBlockedException catch (e) {
            throw RpcException(RpcException.denied, e.message);
          }
        },
      ),
      RpcMethod(
        name: 'jobs.stop',
        version: 1,
        mutates: true,
        summarize: (_) => 'stop_delegated_job',
        handler: (p, _) async {
          final id = p['jobId'];
          final household = downloads.household;
          if (id is! String ||
              household == null ||
              !household.jobs.any((j) => j.uid == id)) {
            throw const RpcException(
              RpcException.notFound,
              'That download is no longer listed.',
            );
          }
          await household.stop(id);
          return {'ok': true};
        },
      ),
      RpcMethod(
        name: 'jobs.try_else',
        version: 1,
        mutates: true,
        summarize: (_) => 'retry_delegated_peer',
        handler: (p, _) async {
          final household = downloads.household;
          if (household == null) {
            throw const RpcException(
              RpcException.unavailable,
              'The download list is unavailable.',
            );
          }
          return {'jobId': await household.tryOtherPeer('${p['jobId'] ?? ''}')};
        },
      ),
    ]);
    if (soulseek == null) return;
    rpc.registerAll([
      RpcMethod(
        name: 'soulseek.state',
        version: 1,
        mutates: false,
        handler: (_, _) => soulseekState(),
      ),
      if (!soulseek!.isIPhone)
        RpcMethod(
          name: 'soulseek.connect',
          version: 1,
          mutates: true,
          summarize: (_) => 'go_online',
          handler: (p, _) => soulseekConnect(takeOver: p['takeOver'] == true),
        ),
      RpcMethod(
        name: 'soulseek.disconnect',
        version: 1,
        mutates: true,
        summarize: (_) => 'go_offline',
        handler: (_, _) => soulseekDisconnect(),
      ),
      RpcMethod(
        name: 'soulseek.release',
        version: 1,
        mutates: true,
        summarize: (_) => 'take_over',
        handler: (p, _) => soulseekRelease('${p['by'] ?? ''}'),
      ),
      RpcMethod(
        name: 'soulseek.search',
        version: 1,
        mutates: false,
        handler: (p, ctx) => soulseekSearch(p, ctx),
      ),
      if (!soulseek!.isIPhone) ...[
        RpcMethod(
          name: 'soulseek.download',
          version: 1,
          mutates: true,
          summarize: (p) =>
              'user=${p['username']} files=${p['files'] is List ? (p['files']! as List).length : 0}',
          handler: (p, _) => soulseekDownload(p),
        ),
        RpcMethod(
          name: 'soulseek.try_else',
          version: 1,
          mutates: true,
          summarize: (_) => 'retry_peer',
          handler: (p, _) => soulseekTryElse(p),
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
      ],
    ]);
  }

  // ── VPN gate ──────────────────────────────────────────────────────────────

  Future<NetworkStatus> _network() async {
    final n = network;
    if (n == null) return NetworkStatus.unknown;
    try {
      return await n();
    } catch (_) {
      return NetworkStatus.unknown;
    }
  }

  /// Throws `denied` unless the phone's VPN is up right now.
  Future<void> requireVpn() async {
    if (!(await _network()).isVpnUp) {
      throw const RpcException(RpcException.denied, kVpnRequiredMessage);
    }
  }

  Future<Map<String, Object?>> vpnState() async {
    final n = await _network();
    return {'known': n.known, 'vpnUp': n.isVpnUp};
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
    await requireVpn();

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

    // The next page of an earlier search joins its rows (5.2 P5).
    final appendTo = params['appendTo'];
    if (appendTo is String && ranked.has(appendTo)) {
      final added = ranked.appendOnline(appendTo, res.items);
      return {
        'source': source,
        'query': query,
        'items': res.items,
        'error': res.error,
        'searchId': appendTo,
        'added': added,
      };
    }
    ranked.putOnline(ctx.id, source, res.items);
    return {
      'source': source,
      'query': query,
      'items': res.items,
      'error': res.error,
      'searchId': ctx.id,
      'added': res.items.length,
    };
  }

  String _searchTier(Map<String, Object?> params) {
    final requested = params['tier'];
    final tier = requested is String
        ? requested
        : config.config.sources.defaultQuality;
    return normalizedDefaultTier(tier) ?? '';
  }

  /// Rows of a recent Mac search ([RankedSearches.rows]), ordered and
  /// filtered on the phone by the shared rules, so the page only draws.
  Map<String, Object?> searchRows(Map<String, Object?> params) {
    final id = '${params['searchId'] ?? ''}';
    final entry = ranked.has(id);
    if (!entry) {
      throw const RpcException(
        RpcException.notFound,
        'That search is no longer on the phone. Search again.',
      );
    }
    final source = '${params['source'] ?? ''}';
    final view = '${params['view'] ?? 'all'}';
    return ranked.rows(
      id,
      refineFromWire(params['refine'], source: source),
      view: view,
      tier: _searchTier(params),
    )!;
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

  /// A preview of one Qobuz / Deezer track, as bytes: the start of Qobuz's
  /// MP3 stream or Deezer's public 30 s preview (Deezer streams are
  /// encrypted). Fetched here behind the VPN so the Mac never contacts the
  /// service. Played on the Mac only; the phone queue is untouched.
  Future<Map<String, Object?>> previewAudio(Map<String, Object?> params) async {
    await requireVpn();
    final source = '${params['source'] ?? 'qobuz'}'.trim().toLowerCase();
    final id = '${params['id'] ?? ''}'.trim();
    final url = await _previewUrl(source, id);
    final got = await fetchBytes(
      Uri.parse(url),
      maxBytes: maxPreviewBytes,
      allow: (u) => u.scheme == 'https',
    );
    if (got == null || got.bytes.isEmpty) {
      throw const RpcException(
        RpcException.unavailable,
        'The preview could not be fetched',
      );
    }
    return {
      'source': source,
      'id': id,
      'type': got.contentType,
      'data': base64Encode(got.bytes),
      'maxSeconds': 30,
    };
  }

  /// A cover image as bytes, so the Mac's page never loads it from the
  /// service. Deezer's CDN and Cover Art Archive need no VPN (new releases
  /// are exempt); Qobuz's CDN needs the VPN like any Qobuz request. An image
  /// over [maxCoverBytes] is refused rather than sent cut off.
  Future<Map<String, Object?>> releaseCover(Map<String, Object?> params) async {
    final u = Uri.tryParse('${params['url'] ?? ''}');
    if (u == null) {
      throw const RpcException(RpcException.denied, 'Not a cover image');
    }
    final bool Function(Uri) allow;
    if (isReleaseCoverHost(u)) {
      allow = isReleaseCoverHost;
    } else if (isQobuzImageHost(u)) {
      await requireVpn();
      allow = isQobuzImageHost;
    } else {
      throw const RpcException(RpcException.denied, 'Not a cover image');
    }
    final got = await fetchBytes(u, maxBytes: maxCoverBytes + 1, allow: allow);
    if (got == null ||
        got.bytes.isEmpty ||
        !got.contentType.startsWith('image/')) {
      throw const RpcException(RpcException.notFound, 'No cover');
    }
    if (got.bytes.length > maxCoverBytes) {
      throw const RpcException(RpcException.unavailable, 'Cover is too large');
    }
    return {'type': got.contentType, 'data': base64Encode(got.bytes)};
  }

  Future<String> _previewUrl(String source, String id) async {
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
    return url;
  }

  /// GETs [url] (redirects followed only to hosts [allow] accepts, at most
  /// three) and reads at most [maxBytes]; a longer body is cut there, which
  /// suits a preview.
  static Future<FetchedBytes?> fetchLimited(
    Uri url, {
    required int maxBytes,
    required bool Function(Uri) allow,
  }) async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      var at = url;
      for (var hop = 0; hop < 4; hop++) {
        if (!allow(at)) return null;
        final req = await client.getUrl(at);
        req.followRedirects = false;
        final resp = await req.close().timeout(const Duration(seconds: 15));
        if (resp.isRedirect) {
          final loc = resp.headers.value(HttpHeaders.locationHeader);
          await resp.drain<void>().catchError((_) {});
          if (loc == null) return null;
          at = at.resolve(loc);
          continue;
        }
        if (resp.statusCode != 200 && resp.statusCode != 206) {
          await resp.drain<void>().catchError((_) {});
          return null;
        }
        final out = BytesBuilder(copy: false);
        await for (final chunk in resp.timeout(const Duration(seconds: 20))) {
          final room = maxBytes - out.length;
          out.add(chunk.length > room ? chunk.sublist(0, room) : chunk);
          if (out.length >= maxBytes) break;
        }
        final type =
            resp.headers.contentType?.mimeType ?? 'application/octet-stream';
        return FetchedBytes(out.takeBytes(), type);
      }
      return null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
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
    final household = downloads.household;
    return {
      'defaultQuality': _normalizeTier(rawQuality),
      'activeCount': downloads.activeCount,
      'jobs': [
        for (final j in downloads.jobs) _jobJson(j),
        if (household != null)
          for (final job in household.jobs)
            {
              'jobId': job.uid,
              'source': job.source,
              'phase': job.phase.wire,
              'title': job.items.first.title,
              'canRetryPeer':
                  job.requestedBy == household.self &&
                  job.otherPeerFiles().isNotEmpty,
              'say': SearchMessage(
                household.line(job),
                job.phase == DownloadJobPhase.failed
                    ? MessageTone.problem
                    : MessageTone.working,
                job.phase == DownloadJobPhase.failed &&
                        job.requestedBy == household.self &&
                        job.source != 'library'
                    ? MessageAction.downloadHere
                    : !job.phase.terminal && !job.cancelRequested
                    ? MessageAction.stop
                    : MessageAction.none,
              ).toJson(),
            },
      ],
      'soulseek': soulseekState(),
    };
  }

  Future<Map<String, Object?>> downloadTargets() {
    final picker =
        destinations ??
        DownloadDestinations(
          targets: () async => [
            DownloadDestination(
              uid: '',
              name: 'This phone',
              kind: 'phone',
              reachable: true,
              sources: {...kSupportedSources, if (soulseek != null) 'soulseek'},
              vpn: (await _network()).isVpnUp,
            ),
          ],
          defaults: () async => const {},
          enqueue:
              ({
                required target,
                required source,
                required items,
                required tier,
              }) => throw const RpcException(
                RpcException.unavailable,
                'Download device unavailable.',
              ),
        );
    return picker.describe(config.config.sources.defaultQuality);
  }

  String _downloadDestination(Map<String, Object?> params) {
    final value = params['on'];
    if (value != null && value is! String) {
      throw const RpcException(
        RpcException.badArgs,
        'Invalid download device.',
      );
    }
    return (value as String?)?.trim() ?? '';
  }

  Future<Map<String, Object?>> _addressDownload({
    required String target,
    required String source,
    required String tier,
    required List<SearchResult> items,
  }) async {
    final picker = destinations;
    if (picker == null) {
      throw const RpcException(
        RpcException.unavailable,
        'Download device unavailable.',
      );
    }
    final id = await picker.submit(
      uid: target,
      source: source,
      tier: tier,
      items: items,
    );
    return {'jobId': id, 'queued': items.length, 'qualityTier': tier};
  }

  Future<Map<String, Object?>> enqueueDownloads(
    Map<String, Object?> params,
  ) async {
    final target = _downloadDestination(params);
    if (target.isEmpty) await requireVpn();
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
    final addressed = <SearchResult>[];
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
      if (target.isNotEmpty) {
        addressed.add(readResult({...m, 'source': source}));
      }
    }
    if (target.isNotEmpty) {
      final source = addressed.first.source;
      if (addressed.any((item) => item.source != source)) {
        throw const RpcException(
          RpcException.badArgs,
          'Choose one source for each delegated job.',
        );
      }
      return _addressDownload(
        target: target,
        source: source,
        tier: tier,
        items: addressed,
      );
    }
    final jobs = downloads.enqueueMany(
      items,
      qualityTier: tier,
      userInitiated: false,
    );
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
        final retried = downloads.retry(id, userInitiated: false);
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
      'enabled': s.isIPhone ? s.iphoneMode != null : cfg.enabled,
      if (s.isIPhone) ...{
        'platform': 'iphone',
        'route': s.iphoneMode?.name,
        'canSearch': s.connectedRoute != null,
        'publicNetwork':
            s.iphoneMode == IPhoneSoulseekMode.direct || s.publicCompanion,
      },
      'phase': s.phase.name,
      'connected': s.isConnected,
      'note': s.note,
      'endedUnseen': s.endedUnseen,
      if (!s.isIPhone) 'vpnUp': s.lastNetwork.isVpnUp,
      if (!s.isIPhone) 'stayOnline': s.stayOnline,
      if (!s.isIPhone)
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
      if (!s.isIPhone) 'wishlistCount': s.chat.store.wishlist.length,
      if (!s.isIPhone) 'wishlistNewHits': s.chat.newHitCount,
    };
  }

  Future<Map<String, Object?>> soulseekConnect({bool takeOver = false}) async {
    final s = _requireSoulseek();
    try {
      await s.goOnline(resume: true, takeOver: takeOver);
      return soulseekState();
    } on SoulseekBlockedException catch (e) {
      throw RpcException(
        RpcException.denied,
        e.message,
        details: {'block': e.block.name},
      );
    }
  }

  /// The computer takes over Soulseek (D22): log out here, pausing what
  /// was running; the user resumes it.
  Future<Map<String, Object?>> soulseekRelease(String by) async {
    final s = _requireSoulseek();
    await s.goOffline(
      OfflineReason.tookOver,
      detail: by.trim().isEmpty ? 'Your computer' : by.trim(),
    );
    return soulseekState();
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

    if (s.isIPhone && s.connectedRoute == null) {
      throw const RpcException(
        RpcException.denied,
        'Start a session and keep Mai-An open on the iPhone.',
      );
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

    // A page that asks for rows gets them ranked here, at most twice a
    // second; an older page still gets each raw answer.
    final answers = ranked.putSoulseek(ctx.id);
    final ownershipReady = ownedTracks
        ?.call()
        .then(answers.markOwned)
        .catchError((Object _) {});
    final wantRows = params['rows'] == true;
    final refine = refineFromWire(params['refine'], source: 'soulseek');
    final view = '${params['view'] ?? 'files'}';
    Timer? rowsTimer;
    void emitRows() {
      rowsTimer = null;
      if (ctx.cancelled) return;
      ctx.emit({
        'kind': 'rows',
        ...?ranked.rows(ctx.id, refine, view: view, tier: _searchTier(params)),
      });
    }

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
        answers.add(resp);
        if (wantRows) {
          rowsTimer ??= Timer(const Duration(milliseconds: 500), emitRows);
        } else {
          ctx.emit({'kind': 'peer', 'response': _slskResponseJson(resp)});
        }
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
    rowsTimer?.cancel();
    await ownershipReady;
    if (ctx.cancelled) {
      throw const RpcException(RpcException.cancelled, 'Search cancelled');
    }
    if (wantRows) emitRows();
    return {
      'query': query,
      'responses': responseCount,
      'files': fileCount,
      'soulseek': soulseekState(),
      'searchId': ctx.id,
    };
  }

  Future<Map<String, Object?>> soulseekDownload(
    Map<String, Object?> params,
  ) async {
    final target = _downloadDestination(params);
    final s = target.isEmpty ? _requireSoulseek() : null;
    final username = '${params['username'] ?? ''}'.trim();
    if (username.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing username');
    }
    final rawFiles = params['files'];
    if (rawFiles is! List || rawFiles.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing files list');
    }
    if (target.isNotEmpty && rawFiles.length > 100) {
      throw const RpcException(
        RpcException.badArgs,
        'At most 100 files can be queued at once.',
      );
    }
    var queued = 0;
    var skipped = 0;
    final addressed = <SearchResult>[];
    final searchId = params['searchId'] is String
        ? params['searchId'] as String
        : null;
    final groupId = params['groupId'] is String
        ? params['groupId'] as String
        : null;
    final tier = _searchTier({'tier': params['qualityTier']});
    final alternatives = searchId == null
        ? const <String, List<SoulseekPeerFile>>{}
        : ranked.peerFiles(searchId, tier: tier);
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
        if (target.isNotEmpty) {
          addressed.add(
            SearchResult(
              source: 'soulseek',
              kind: SearchKind.track,
              id: '$username|$filename',
              title: filename.split(RegExp(r'[/\\]')).last,
              filename: filename,
              peer: PeerOffer(username: username),
              size: file.size,
              quality: qualityOfFile(file),
              peerFiles: otherPeerOffers(
                alternatives['$username|$filename'] ?? const [],
                username,
              ),
            ),
          );
          continue;
        }
        final added = await s!.download(
          username,
          file,
          requestedTier: FormatProfile.tryParseTier(tier),
          searchId: searchId,
          groupId: groupId,
          alternatives: alternatives['$username|$filename'],
        );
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
    if (target.isNotEmpty) {
      if (addressed.length != rawFiles.length ||
          addressed.any((file) => file.size <= 0)) {
        throw const RpcException(
          RpcException.badArgs,
          'The job needs the exact name and size of each file.',
        );
      }
      return _addressDownload(
        target: target,
        source: 'soulseek',
        items: addressed,
        tier: _normalizeTier(
          '${params['qualityTier'] ?? config.config.sources.defaultQuality}',
        ),
      );
    }
    return {'queued': queued, 'skipped': skipped, 'soulseek': soulseekState()};
  }

  Future<Map<String, Object?>> soulseekTryElse(
    Map<String, Object?> params,
  ) async {
    final session = _requireSoulseek();
    final transfer = session.transfers
        .where((t) => t.id == params['transferId'])
        .firstOrNull;
    if (transfer == null) {
      throw const RpcException(
        RpcException.notFound,
        'That transfer is no longer in Downloads.',
      );
    }
    try {
      final from = await session.retryAlternative(transfer);
      if (from == null) {
        throw const RpcException(
          RpcException.notFound,
          'No other source for this file. Search again to find more people.',
        );
      }
      return {'from': from, 'soulseek': soulseekState()};
    } on SoulseekBlockedException catch (e) {
      throw RpcException(
        RpcException.denied,
        e.message,
        details: {'block': e.block.name},
      );
    }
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
        // Saved with an album track, so the phone says where the stop came
        // from instead of "You cancelled this track".
        s.cancel(match.first, by: 'remote', detail: 'your paired computer');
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
    // The phone's words for it, so the page never writes its own (M4).
    'say': jobMessage(j).toJson(),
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
    'searchId': ?t.searchId,
    'groupId': ?t.groupId,
    'say': transferMessage(
      t,
      now: DateTime.now(),
      lastBytesAt: t.lastBytesAt,
    ).toJson(),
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
