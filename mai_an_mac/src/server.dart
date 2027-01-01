import 'package:mai_an_core/soulseek.dart'
    show SoulseekBlock, SoulseekBlockedException;
import 'package:mai_an_core/search_result.dart' show SearchResult;
import 'package:mai_an_core/link_journal.dart';
import 'package:crypto/crypto.dart' show sha256;
import 'package:mai_an_core/host_vpn.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:mai_an_core/shared_settings.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_core/download_jobs.dart';
import 'package:mai_an_core/formats.dart' show effectiveDownloadFormat;
import 'package:mai_an_core/party.dart';
import 'package:mai_an_core/hub_lines.dart';
import 'package:mai_an_core/song_match.dart'
    show artThumb, coverOfSong, kArtChosen, pictureOfArtist;
import 'package:mai_an_core/catalogue.dart'
    show
        Catalogue,
        SongCopy,
        StreamSmaller,
        copyAbove,
        kFileAway,
        DeviceCan,
        clearlyAbove,
        copiesOf,
        copyTier,
        DeviceRecord,
        DeviceRole,
        EngineStore,
        Flow,
        GraphTimeline,
        KeepFixed,
        KeptArea,
        LinkFact,
        LinkPath,
        LyricsLookupError,
        MusicSpread,
        NetworkGraph,
        StreamActivity,
        StreamDevice,
        StreamPlan,
        QualityMenuJson,
        StreamQuality,
        StreamStatus,
        StreamWatch,
        SyncReport,
        SyncResponder,
        SyncStep,
        buildGraph,
        canFor,
        changesNotSeen,
        deviceRecord,
        householdDevices,
        isInside,
        isPlainName,
        kSyncProtocol,
        keepFormatFor,
        maxRangeBytes,
        mayDropReplaced,
        musicSpread,
        ownFile,
        parseByteRange,
        renameFileRetrying,
        safePathAt,
        sayWhoIAm,
        streamKey,
        unsatisfiable,
        variantFormat,
        withLayout,
        worthConverting;
import 'song_page.dart';
import 'library_where.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'beacon.dart';
import 'friends_host.dart';
import 'covers.dart';
import 'facts.dart';
import 'features.dart';
import 'ffmpeg.dart';
import 'lite_copies.dart';
import 'copy_format.dart';
import 'addressed_download_runner.dart';
import 'host_download_completion.dart';
import 'host_engine_package.dart';
import 'library_conversion.dart';
import 'mac_soulseek.dart';
import 'release_covers.dart';
import 'search_covers.dart';
import 'mac_soulseek_rpc.dart';
import 'soulseek_download_runner.dart';
import 'pin_guard.dart';
import 'playback.dart';
import 'disk_room.dart';
import 'file_check.dart';
import 'hasher.dart';
import 'health.dart';
import 'layout_here.dart';
import 'db_check.dart';
import 'device_keys.dart';
import 'download_credentials.dart';
import 'download_jobs_page.dart';
import 'wake.dart';
import 'home.dart';
import 'joining.dart';
import 'music_apps.dart';
import 'subsonic.dart';
import 'subsonic_library.dart';
import 'page_access.dart';
import 'own_songs.dart';
import 'peer_fetch.dart';
import 'peer_link.dart';
import 'regions.dart';
import 'peers.dart';
import 'drive_looks.dart';
import 'places.dart';
import 'drive_control.dart';
import 'drive_copies.dart';
import 'drive_rules.dart';
import 'quick_copies.dart';
import 'quick_move.dart';
import 'self_update.dart';
import 'songs_first.dart';
import 'library_link.dart';
import 'link_watch.dart';
import 'live_link.dart';
import 'locations.dart';
import 'os/os.dart';
import 'os/net_watch.dart';
import 'os/power_watch.dart';
import 'p2p_host.dart';
import 'page_player.dart';
import 'phone_away.dart';
import 'background_upload.dart';
import 'multipart.dart';
import 'notices.dart';
import 'net.dart';
import 'reports.dart';
import 'rpc.dart';
import 'shared.dart';
import 'sync_rounds.dart';
import 'transfers.dart';
import 'builder.dart';
import 'updates.dart';
import 'usb_link.dart';
import 'waiting_songs.dart';
import 'backup.dart';
import 'library_edit.dart';
import 'lyrics_service.dart';
import 'matching.dart';
import 'mcp.dart';
import 'server_setup.dart';

const appVersion = '5.3.0';

/// The phone ↔ Mac link protocol (the phone's lib/sync/link_protocol.dart
/// has the mirror pair). Bump [linkProtocol] when a change to the endpoints
/// or the live link would confuse an older phone build; raise [minPhoneLink]
/// when this Mac can no longer serve an older phone at all. Phones before
/// the check (3.0.0) send no X-Link-Protocol and count as 1.
///
/// 3 (4.5): the library is one catalogue synced both ways
/// (`/api/v1/sync/…`); the Mac no longer takes the phone's snapshots and
/// deltas, so an older phone is asked to update.
const linkProtocol = 3;
const minPhoneLink = 3;

/// What an outdated phone may still do: find and pair with this Mac, and
/// fetch the update that fixes the mismatch.
const _linkAlwaysOpen = {
  '/api/v1/ping',
  '/api/v1/pair',
  '/api/v1/app/apk',
  '/api/v1/app/engine.apk',
  '/api/v1/app/status',
  '/api/v1/report',
};

int _linkOf(HttpRequest req) =>
    int.tryParse(req.headers.value('x-link-protocol') ?? '') ?? 1;

const defaultPort = 8945;

/// Tracks the phone may push to us; anything else is refused, so a token
/// never becomes write access for arbitrary files.
const _receivable = {
  '.flac',
  '.mp3',
  '.m4a',
  '.aac',
  '.alac',
  '.ogg',
  '.opus',
  '.wav',
  '.aif',
  '.aiff',
  '.wv',
  '.ape',
};

/// A phone that has talked to us.
class ClientInfo {
  ClientInfo(this.id, this.name, this.ip) : lastSeen = DateTime.now();
  final String id;
  String name;
  String ip;
  DateTime lastSeen;

  /// The phone app's own build, from its X-App-Version / X-App-Package
  /// headers ("0.3.0+4"); empty for phones too old to send them.
  String appVersion = '';
  String appPackage = '';

  /// The Soulseek engine on the phone (X-Engine-Version, "1.0.0+3"):
  /// empty when it isn't installed or the app is too old to say.
  String engineVersion = '';

  /// The phone's link protocol (X-Link-Protocol; 1 when it doesn't say).
  int link = 1;

  /// How long its last heartbeat took, as it timed it (X-Link-Rtt, ms).
  int? rtt;

  /// Bytes held in the phone's stream cache (X-Stream-Cache, 5.0 D2.10).
  int? streamCache;
}

/// What the current (or last) offload from a phone looks like from here.
class OffloadStats {
  int total = 0, cached = 0, extracted = 0, failed = 0;
  String current = '';
  DateTime? started, last;

  int get done => cached + extracted + failed;
  bool get active =>
      last != null &&
      done < total &&
      DateTime.now().difference(last!).inSeconds < 45;
  double get rate {
    final s = started, l = last;
    if (s == null || l == null || extracted == 0) return 0;
    final secs = l.difference(s).inMilliseconds / 1000;
    return secs <= 0 ? 0 : extracted / secs;
  }

  Map<String, Object?> toJson() => {
    'total': total,
    'done': done,
    'cached': cached,
    'extracted': extracted,
    'failed': failed,
    'current': current,
    'active': active,
    'rate': rate,
    'ago': last == null ? null : DateTime.now().difference(last!).inSeconds,
  };
}

/// The Mac's half of the Companion protocol: byte-for-byte the endpoints of
/// StreamripApp/utils/sync/server.py, so the phone's client (and the Flet
/// app's) talk to it unchanged.
class CompanionServer {
  CompanionServer({
    required this.home,
    required this.settings,
    this.ffmpeg,
    this.port = defaultPort,
    String? pin,
    String? deviceName,
    this.trustLoopback = true,
    this.beaconUdpPort = udpPort,
    this.beaconAnnouncePort,
    this.beaconTargets,
    this.beaconInterval = const Duration(seconds: 2),
    this.dspJobs,
    this.usb = false,
    this.p2p = false,
    this.headless = false,
    this.p2pLibraries,
    this.downloadCredentialVault,
    this.log,
    // The real `serve` passes the platform's answers (cli/maian.dart);
    // tests choose.
    bool? serverOnly,
    bool? vpnCheck,
  }) : serverOnly = serverOnly ?? false,
       vpnCheck = vpnCheck ?? true,
       deviceName = deviceName ?? Platform.localHostname,
       pin = pin ?? _newPin(),
       token = settings.token ?? _newToken(),
       cache = FeatureCache(home),
       queue = TransferQueue(home) {
    if (settings.token == null) settings.set('token', token);
    pool = Pool(_workers);
    updates = AppUpdates(
      home,
      settings,
      log: _note,
      onChange: _changed,
      onPublish: () {
        live.poke('update');
        // A phone not linked right now hears of the build at once.
        if (live.peers.isEmpty) unawaited(waker.wakePhones(why: 'update'));
      },
    );
    builder = AppBuilder(settings, updates, log: _note, onChange: _changed);
    reports = ProblemReports(home, settings);
    health = PhoneHealth(home);
    library = LibraryLink(home, where: () => where)
      ..onQueued = (() => live.poke('library'));
    away = PhoneAway(settings);
    live =
        LiveLink(
            onChange: _changed,
            log: _note,
            onFrame: _liveFrame,
            onNet: (_) => meteredChanged(),
          )
          ..onUp = ((p, {required bool replaced}) {
            linkWatch.liveUp(p.device, p.ip, replaced: replaced);
            phoneReturned(p.device);
          })
          ..onDown = (p) {
            linkWatch.liveDown(p.device, p.ip, p.closeCode, p.closeReason);
            phoneWentAway(p.device);
            away.left(p.device, p.ip, code: p.closeCode, reason: p.closeReason);
            if (nowPlaying?['device'] == p.device) nowPlaying = null;
            if (nowQueue?['device'] == p.device) nowQueue = null;
            nowCan = const [];
          };
  }

  /// What the phone is playing (v3), from its last `now` frame: null when
  /// nothing is loaded or the link is down.
  Map<String, Object?>? nowPlaying;

  /// The commands beyond the basic transport that the live phone takes
  /// (`shuffle`, `repeat`, `play_paths`), from its `now` frames, even with
  /// nothing loaded. Older phones send none.
  List<String> nowCan = const [];
  DateTime _nowAt = DateTime.now();

  void _liveFrame(LivePeer peer, Map<String, Object?> f) {
    switch (f['t']) {
      // The user asked for a sync on that phone: the other devices too.
      case 'sync':
        unawaited(syncEverything(from: peer.device));
      case 'now':
        nowCan = [
          for (final c in (f['can'] is List ? f['can'] as List : const []))
            if (c is String && nowOps.contains(c)) c,
        ];
        final path = f['path'];
        if (path is! String || path.isEmpty) {
          nowPlaying = null;
        } else {
          String str(Object? v) {
            final t = v is String ? v : '';
            return t.length > 300 ? t.substring(0, 300) : t;
          }

          int ms(Object? v) => v is num && v >= 0 ? v.toInt() : 0;
          final art = f['art'];
          nowPlaying = {
            'device': peer.device,
            'path': str(path),
            'title': str(f['title']),
            'artist': str(f['artist']),
            'album': str(f['album']),
            'dur': ms(f['dur']),
            'pos': ms(f['pos']),
            'playing': f['playing'] == true,
            'shuffle': f['shuffle'] == true,
            'repeat': const {'one', 'all'}.contains(f['repeat'])
                ? f['repeat']
                : 'none',
            'autoplay': f['autoplay'] == true,
            if (f['autoplayGenre'] is String &&
                (f['autoplayGenre']! as String).isNotEmpty)
              'autoplayGenre': str(f['autoplayGenre']),
            if (f['onRoute'] == true) 'onRoute': true,
            // How a streamed song does (5.3).
            if (f['loading'] == true) 'loading': true,
            if (f['optimised'] == true) 'optimised': true,
            if (f['label'] is String) 'label': str(f['label']),
            if (f['format'] is String) 'format': str(f['format']),
            if (StreamStatus.read(f['stream']) case final s?) 'stream': s,
            'art': art is String && _artKey.hasMatch(art) ? art : null,
          };
        }
        _nowAt = DateTime.now();
        _changed();
      case 'queue':
        final rev = f['rev'];
        if (rev is! num) return;
        String str(Object? v) {
          final t = v is String ? v : '';
          return t.length > 300 ? t.substring(0, 300) : t;
        }

        int count(Object? v) => v is num && v >= 0 ? v.toInt() : 0;
        final rows = [
          for (final r
              in (f['rows'] is List ? f['rows'] as List : const []).take(
                maxQueueRows,
              ))
            if (r is Map && r['i'] is num && r['path'] is String)
              {
                'i': count(r['i']),
                'path': str(r['path']),
                'title': str(r['title']),
                'artist': str(r['artist']),
                'dur': count(r['dur']),
                'q': r['q'] == true,
                'ap': r['ap'] == true,
              },
        ];
        final cur = f['current'];
        nowQueue = {
          'device': peer.device,
          'rev': rev.toInt(),
          'current': cur is num ? cur.toInt() : null,
          'shuffle': f['shuffle'] == true,
          'total': count(f['total']),
          // Goes up with every turn of its road (/js/road.js).
          if (f['turns'] is num) 'turns': count(f['turns']),
          'rows': rows,
        };
        _changed();
    }
  }

  /// The phone's play queue (v3 step 4), from its last `queue` frame: the
  /// playing row and what comes next, in play order. Null when the link is
  /// down or the phone doesn't share it.
  Map<String, Object?>? nowQueue;

  /// Rows kept from one `queue` frame (the phone sends at most 201).
  static const maxQueueRows = 400;

  static final _artKey = RegExp(r'^[0-9a-f]{8,40}$');
  Directory get _artDir => Directory('${home.cache.path}/art');

  /// A cover the phone sent, or one of the library's (5.3), by key; null if
  /// we don't have it.
  File? nowArt(String key) {
    if (!_artKey.hasMatch(key)) return null;
    final f = File('${_artDir.path}/$key.jpg');
    if (f.existsSync()) return f;
    final kept = artThumb(home.catalogue.db, key);
    if (kept == null) return null;
    _artDir.createSync(recursive: true);
    return f..writeAsBytesSync(kept);
  }

  /// Covers for the page by ref: a phone's path, or `song:<id or uid>`. What the
  /// library keeps (5.3) spares asking the phone, and is there without it.
  Future<Map<String, String?>> coversFor(List<String> refs) async {
    final db = home.catalogue.db;
    final out = <String, String?>{}, ask = <String>[];
    for (final ref in refs) {
      final song = ref.startsWith('song:')
          ? db.select('SELECT uid FROM songs WHERE id = ? OR uid = ?', [
              int.tryParse(ref.substring(5)),
              ref.substring(5),
            ])
          : db.select(
              'SELECT s.uid FROM files f JOIN songs s ON s.id = f.song_id '
              'JOIN locations l ON l.id = f.location_id '
              "WHERE f.path = ? AND l.kind = 'phone' LIMIT 1",
              [ref],
            );
      final kept = song.isEmpty
          ? null
          : coverOfSong(db, song.first['uid'] as String);
      // One chosen by hand goes before what the phone once said.
      final key = kept?.origin == kArtChosen
          ? kept!.hash
          : covers.known(ref) ?? kept?.hash;
      if (key == null) {
        ask.add(ref);
      } else {
        out[ref] = key;
      }
    }
    if (ask.isNotEmpty) out.addAll(await covers.lookup(ask));
    return out;
  }

  /// The library's pictures of artists (5.3), for the page by name.
  Map<String, String> picturesFor(List<String> names) {
    final db = home.catalogue.db;
    return {for (final n in names) n: ?pictureOfArtist(db, n)?.hash};
  }

  /// Whether the page shows artists' pictures: the library has some.
  bool get showsArtists => home.catalogue.db
      .select('SELECT 1 FROM artists WHERE picture IS NOT NULL LIMIT 1')
      .isNotEmpty;

  /// Album covers by track path (step 1e); see [CoverIndex].
  late final CoverIndex covers = CoverIndex(
    File('${home.cache.path}/covers.json'),
    hasArt: (k) => nowArt(k) != null,
    ask: (paths) async {
      final d = _activeDevice();
      if (d == null || !live.supports(d, 'art.covers')) {
        return const RpcResult.err('unavailable', 'No phone sends covers');
      }
      return live.call(d, 'art.covers', {
        'paths': paths,
      }, const Duration(seconds: 60));
    },
  );

  /// Covers kept on disk: about 30 kB each at 320 px, so ~60 MB.
  static const maxArt = 2000;
  int _artUploads = 0;

  static const nowOps = {
    'play',
    'pause',
    'toggle',
    'next',
    'previous',
    'seek',
    // Step 4: the queue.
    'queue_next',
    'queue_last',
    'move',
    'remove',
    'play_at',
    'clear_upcoming',
    // Shuffle, repeat and playing a list (phones that say `can`).
    'shuffle',
    'repeat',
    'play_paths',
  };

  static const _opToRpc = {
    'play': 'player.play',
    'pause': 'player.pause',
    'toggle': 'player.toggle',
    'next': 'player.next',
    'previous': 'player.previous',
    'seek': 'player.seek',
    'shuffle': 'player.shuffle',
    'repeat': 'player.repeat',
    'queue_next': 'queue.next',
    'queue_last': 'queue.last',
    'play_paths': 'queue.play_paths',
    'play_at': 'queue.play_at',
    'remove': 'queue.remove',
    'move': 'queue.move',
    'clear_upcoming': 'queue.clear_upcoming',
  };

  /// Large RPC payloads staged by handle for REST transfer (link protocol 2).
  final blobs = RpcBlobStore();

  /// Streamed RPC `event {sub, data}` frames from the live phone.
  /// The phone's streamed RPC events and this Mac's own (5.2 F9: its
  /// Soulseek searches), as one stream for the page.
  Stream<Map<String, Object?>> get rpcEvents => _rpcEvents;
  final _localRpcEvents = StreamController<Map<String, Object?>>.broadcast();
  late final Stream<Map<String, Object?>> _rpcEvents = () {
    final out = StreamController<Map<String, Object?>>.broadcast();
    live.events.listen(out.add);
    _localRpcEvents.stream.listen(out.add);
    return out.stream;
  }();

  String? _activeDevice([String? preferred]) {
    if (preferred != null && preferred.isNotEmpty) return preferred;
    return nowQueue?['device'] as String? ??
        nowPlaying?['device'] as String? ??
        (live.peers.isEmpty ? null : live.peers.first.device);
  }

  /// Invoke an RPC method on the live phone (link protocol 2).
  Future<RpcResult> rpcCall(
    String method, [
    Map<String, Object?> params = const {},
    Duration timeout = const Duration(seconds: 15),
    String? device,
    String? id,
    Future<void>? cancel,
  ]) async {
    if (method.isEmpty) {
      return const RpcResult.err('bad_args', 'Missing method name');
    }
    // 5.2 F9: this Mac's own Soulseek, and the rows of searches it ran.
    if (device == hereDevice && MacSoulseekRpc.methods.contains(method)) {
      return _soulseekRpc.call(method, params, id: id);
    }
    if (method == 'search.rows' &&
        _soulseekRpcMade &&
        _soulseekRpc.owns('${params['searchId'] ?? ''}')) {
      return _soulseekRpc.call(method, params);
    }
    var target = _activeDevice(device);
    if (target == null && wakesPhone(method)) {
      target = await phoneBack(method);
    }
    if (target == null) {
      return const RpcResult.err('offline', 'The phone is not live');
    }
    return live.call(target, method, params, timeout, id, cancel);
  }

  /// New-release covers, fetched here or by the phone so the page never
  /// loads them from Deezer's CDN or Cover Art Archive itself. Kept in memory (newest
  /// 300 small ones; a full-size cover picked for a tag edit isn't kept).
  final _releaseCovers = <String, ({String type, List<int> bytes})>{};

  Future<({String type, List<int> bytes})?> releaseCover(String url) async {
    if (url.isEmpty || url.length > 2048) return null;
    final hit = _releaseCovers.remove(url);
    if (hit != null) return _releaseCovers[url] = hit;
    // This Mac fetches it itself (public CDNs, no login), else the phone.
    var got = await fetchReleaseCover(url);
    if (got != null) return _keepCover(url, got);
    final r = await rpcCall('search.image', {'url': url});
    final d = r.data;
    if (r.ok && d is Map && d['data'] is String) {
      final type = '${d['type'] ?? ''}';
      if (type.startsWith('image/')) {
        try {
          got = (type: type, bytes: base64Decode(d['data'] as String));
        } on FormatException {
          got = null;
        }
      }
    }
    if (got == null) return null;
    return _keepCover(url, got);
  }

  ({String type, List<int> bytes}) _keepCover(
    String url,
    ({String type, List<int> bytes}) got,
  ) {
    if (got.bytes.length > 600000) return got;
    while (_releaseCovers.length >= 300) {
      _releaseCovers.remove(_releaseCovers.keys.first);
    }
    return _releaseCovers[url] = got;
  }

  /// Cancel an in-flight RPC call or subscription on the live phone.
  bool rpcCancel(String id, {String? device}) {
    if (_soulseekRpcMade && _soulseekRpc.cancel(id)) return true;
    final target = _activeDevice(device);
    if (target == null) return false;
    return live.cancel(target, id);
  }

  /// Remote control from the page: sent to the phone that is playing,
  /// answered with its RPC result (protocol 2) or legacy ack (protocol 1).
  /// Throws [FormatException] for a bad command.
  Future<Map<String, Object?>> nowCommand(Map<String, Object?> body) async {
    final op = '${body['op'] ?? ''}';
    if (!nowOps.contains(op)) throw FormatException('Unknown command $op');
    final cmd = <String, Object?>{'op': op};
    if (op == 'seek') {
      final ms = body['ms'];
      if (ms is! num || ms < 0) throw const FormatException('Where to?');
      cmd['ms'] = ms.toInt();
    }
    int index(String key) {
      final v = body[key];
      if (v is! num || v < 0) throw const FormatException('Which row?');
      return v.toInt();
    }

    switch (op) {
      case 'shuffle':
        if (body['on'] is bool) cmd['on'] = body['on'];
      case 'repeat':
        final m = body['mode'];
        if (m != null) {
          if (!const {'none', 'one', 'all'}.contains(m)) {
            throw const FormatException('Repeat how?');
          }
          cmd['mode'] = m;
        }
      case 'queue_next' || 'queue_last' || 'play_paths':
        final want = body['paths'];
        final paths = [
          for (final p in (want is List ? want : const []))
            if (p is String && p.isNotEmpty) p,
        ];
        if (paths.isEmpty) throw const FormatException('Which tracks?');
        if (paths.length > 500) {
          throw const FormatException('Too many tracks at once');
        }
        // What the phone shared, when it did: the phone checks again.
        final cat = library.catalogue;
        if (cat.isNotEmpty && !paths.any(cat.containsKey)) {
          throw const FormatException('Those tracks are not on the phone');
        }
        cmd['paths'] = paths;
        if (op == 'play_paths' && body['start'] is num) {
          cmd['start'] = (body['start'] as num).toInt();
        }
      case 'move':
        cmd['from'] = index('from');
        cmd['to'] = index('to');
      case 'remove' || 'play_at':
        cmd['index'] = index('index');
    }
    if (const {'move', 'remove', 'play_at'}.contains(op)) {
      final rev = body['rev'];
      if (rev is! num) throw const FormatException('Which queue?');
      cmd['rev'] = rev.toInt();
      final path = body['path'];
      if (path is String && path.isNotEmpty) cmd['path'] = path;
    }
    final device = _activeDevice() ?? await phoneBack('playback control');
    if (device == null) return {'ok': false, 'error': 'The phone is not live'};
    final rpcMethod = _opToRpc[op];
    if (rpcMethod != null && live.supports(device, rpcMethod)) {
      final params = Map<String, Object?>.of(cmd)..remove('op');
      final r = await live.call(
        device,
        rpcMethod,
        params,
        const Duration(seconds: 5),
      );
      return r.ok
          ? {'ok': true, if (r.data != null) 'data': r.data}
          : {'ok': false, 'error': r.error, 'code': r.code};
    }
    return live.command(device, cmd);
  }

  /// The phone's live link (v3): pokes it the moment something is waiting.
  late final LiveLink live;

  int _pages = 0;
  Timer? _unwatch;

  /// A Companion page opened its event stream ([pageClosed] when it ends).
  /// The phone is told whether any page is open; closing waits a few
  /// seconds, so a reload doesn't flap.
  /// The page's player, for the phone's Plays on (5.0 D2.9).
  final PagePlayer pagePlayer = PagePlayer();

  /// Opened from its app icon (5.3, `maian open`): [quit] runs once the last
  /// page is closed, after [pagesGrace] so a reload doesn't end it, or when
  /// no page opens at all within [firstPageGrace].
  void endWithPages(void Function() quit) {
    _endWithPages = quit;
    if (_pages == 0) _pagesEnd = Timer(firstPageGrace, _endIfNoPages);
  }

  /// The app icon was clicked while this runs and a page is on its way: a
  /// browser that starts slowly gets [firstPageGrace], not what was left of
  /// [pagesGrace].
  void pageExpected() {
    if (_endWithPages == null || _pages > 0) return;
    _pagesEnd?.cancel();
    _pagesEnd = Timer(firstPageGrace, _endIfNoPages);
  }

  void Function()? _endWithPages;
  Timer? _pagesEnd;
  Duration pagesGrace = const Duration(seconds: 10);
  Duration firstPageGrace = const Duration(minutes: 2);

  void _endIfNoPages() {
    if (_pages > 0) return;
    _note('The last page was closed: stopping');
    _endWithPages?.call();
  }

  void pageOpened() {
    _pages++;
    _pagesEnd?.cancel();
    _windowGone?.cancel();
    _windowGone = null;
    _unwatch?.cancel();
    _unwatch = null;
    live.watched = true;
    // Someone opened the Companion: have the phone here for them (5.1 N3).
    if (!live.up) unawaited(phoneBack('the Companion was opened'));
  }

  void pageClosed() {
    if (_pages > 0) _pages--;
    if (_pages > 0) return;
    if (_endWithPages != null) {
      _pagesEnd?.cancel();
      _pagesEnd = Timer(pagesGrace, _endIfNoPages);
    }
    _unwatch?.cancel();
    _unwatch = Timer(unwatchDelay, () {
      _unwatch = null;
      if (_pages == 0) live.watched = false;
    });
    if (!_soulseekMade) return;
    _windowGone?.cancel();
    _windowGone = Timer(soulseekWindowGrace, () {
      _windowGone = null;
      if (_pages == 0) unawaited(_soulseek.windowClosed());
    });
  }

  /// How long after the last page closes the phone is told.
  Duration unwatchDelay = const Duration(seconds: 10);

  /// The phone's health reports, their history and the connection sessions.
  late final PhoneHealth health;

  /// The phone's playlists and the edits made here for it to apply.
  late final LibraryLink library;

  /// The Mac's own folders and drives in the 4.0 catalogue (step 2.6).
  late final MacLocations locations = MacLocations(home, onChange: _changed);

  /// 5.0 D.3: what this computer keeps of the library.
  late final LibraryLayout layout =
      LibraryLayout(
          settings: settings,
          cat: home.catalogue,
          device: () => home.sync.deviceUid,
          fetches: fetches,
          kept: _keptArea,
          onChange: _changed,
          onFormatChange: (_) => unawaited(sayRecord(force: true)),
        )
        ..folders = ((of) => drives.foldersOf(of, drives.list()))
        ..fixed = () => drives.receivingFixed;

  /// The last-copy rule (5.0 D.4): the phone hashes its files only when a
  /// hash is needed, so before this computer lets go of songs, the live
  /// phone is asked for the hashes of its files of them that have none yet
  /// (`library.hash`). By song id, then the phone's catalogue id; empty
  /// when no phone is live, it is before 5.0, or it doesn't answer.
  Future<Map<int, Map<String, Set<String>>>> phoneHashesFor(
    Set<int> songIds,
  ) async {
    if (!live.up || songIds.isEmpty) return const {};
    final cat = home.catalogue;
    final uidOf = <String, int>{};
    final ids = songIds.toList();
    for (var i = 0; i < ids.length; i += 500) {
      final part = ids.sublist(i, (i + 500).clamp(0, ids.length));
      for (final r in cat.db.select(
        'SELECT DISTINCT s.id, s.uid FROM songs s '
        'JOIN files f ON f.song_id = s.id '
        'JOIN locations l ON l.id = f.location_id '
        "WHERE l.kind = 'phone' AND f.sha256 IS NULL "
        'AND s.id IN (${List.filled(part.length, '?').join(',')})',
        part,
      )) {
        uidOf[r['uid'] as String] = r['id'] as int;
      }
    }
    final paths = where.phonePathsOf(uidOf.keys);
    if (paths.isEmpty) return const {};
    final r = await rpcCall('library.hash', {
      'paths': paths.values.toList(),
    }, Duration(seconds: 20 + paths.length));
    final d = r.data;
    if (!r.ok || d is! Map || d['device'] is! String) return const {};
    final hashes = d['hashes'];
    if (hashes is! Map) return const {};
    final dev = d['device'] as String;
    return {
      for (final MapEntry(key: uid, value: path) in paths.entries)
        if (hashes[path] case final String sha)
          uidOf[uid]!: {
            dev: {sha},
          },
    };
  }

  /// 5.0 D.2: songs being fetched from the other computers.
  late final PeerFetch fetches = PeerFetch(
    cat: home.catalogue,
    peers: peers,
    destFor: _fetchDir,
    landed: _fetched,
    onChange: _changed,
    log: _note,
    onFailed: (title, error) => post(
      Notice(
        'Library',
        "Couldn't get $title: $error",
        kind: NoticeKind.problem,
        route: '#library',
      ),
    ),
    // 5.0 D2.8: a song streamed here already is kept from the cache.
    cached: playback.cachedSong,
    fromCache: (uid, dir) => playback.keepCached(
      uid,
      dir,
      locations.placeOf,
      format: _fetchFormat(uid),
      ffmpeg: ffmpeg,
      onNote: _copyNote,
    ),
    format: () => layout.format,
    encoder: ffmpeg,
    onNote: _copyNote,
    // 5.3 H3: one fill on the stream path, from the phone too.
    streamIn: (uid, {again = false}) =>
        playback.fillSong(uid, again: again, target: _fetchFormat(uid)),
    phoneHas: (uid) => live.up && where.phonePathsOf([uid]).isNotEmpty,
    drop: (uid, fileIds) {
      final bad = fileCheck.damaged;
      final may = fileIds.where((id) => _replacedWell(uid, id, fileIds));
      final n =
          locations.dropReplaced(
            may.where((id) => !bad.contains(id)),
            (old) => mayDropReplaced(old, layout.format),
          ) +
          // A damaged one has nothing to keep.
          locations.dropReplaced(may.where(bad.contains), (_) => true);
      if (n > 0) _changed();
    },
    blocked: _cantKeep,
    onBlocked: (why) => post(
      Notice(
        'Library',
        '$why. Songs wait until that changes.',
        kind: NoticeKind.problem,
        key: 'cant_keep',
        route: '#library',
      ),
    ),
  );

  /// The quality song [uid] is fetched in: that of the drive that asked.
  FormatProfile _fetchFormat(String uid) =>
      copies.fetchTo[uid]?.format ?? layout.format;

  /// Whether file [id] of song [uid] may give way to the one that came. On
  /// an Immutable drive only a lossless file takes its place there.
  bool _replacedWell(String uid, int id, Iterable<int> gone) {
    final cat = home.catalogue;
    final on = cat.db.select(
      'SELECT location_id AS l FROM files WHERE id = ?',
      [id],
    );
    final d = on.isEmpty ? null : drives.fixedAt(on.first['l'] as int);
    final song = cat.songIdByUid(uid);
    return d == null ||
        song == null ||
        drives.fixedOf(d) == KeepFixed.quality ||
        copiesOf(cat, song, here: home.sync.deviceUid).any(
          (c) =>
              c.lossless &&
              d.uids.contains(c.locationUid) &&
              !gone.contains(c.fileId),
        );
  }

  /// Where the song file just saved at [path] is now: see
  /// [DriveRules.settle].
  String settle(String path) => drives.settle(path, log: _note);

  /// Song [uid] came from another device, to [path].
  void _fetched(String path, String uid) {
    path = settle(path);
    locations.fileLanded(path, songUid: uid);
    final to = copies.fetchTo.remove(uid), at = locations.placeOf(path);
    if (at == null) return;
    // One chosen by hand is its chooser's; what a rule brought goes with its
    // song.
    if (to == null && (layout.rule.idle || layout.keep.contains(uid))) return;
    final loc = home.catalogue.db.select(
      'SELECT uid FROM locations WHERE id = ?',
      [at.id],
    );
    copies.note(
      loc.single['uid'] as String,
      at.rel,
      to?.format ?? layout.format,
      once: to?.once ?? false,
    );
  }

  int _ticks = 0;
  late final DiskRoom room = DiskRoom(HostOs.current.diskSpace);

  /// Why song [uid] can't be kept here now, or null.
  Future<String?> _cantKeep(String uid) {
    final r = home.catalogue.db.select(
      'SELECT MAX(f.size) AS n FROM files f JOIN songs s ON s.id = f.song_id '
      'WHERE s.uid = ?',
      [uid],
    );
    // What another device holds can wait there until the drive is back.
    final to = copies.fetchTo[uid]?.root;
    if (locations.awayAt(to ?? receiveDir)) return Future.value(_driveAway);
    return _cantReceive(r.first['n'] as int? ?? 0, to);
  }

  static const _driveAway = "The drive with the music folder isn't connected";

  /// Songs that came while the music folder's drive was away.
  late final WaitingSongs waiting = WaitingSongs(
    Directory('${home.root.path}/waiting'),
    away: () => locations.awayAt(receiveDir),
    to: () => receiveDir,
    landed: (path, uid) {
      locations.ensureFolder(receiveDir);
      locations.fileLanded(settle(path), songUid: uid);
      _changed();
    },
    load: () => (settings.get('waiting_songs') as List?) ?? const [],
    save: (all) => settings.set('waiting_songs', all.isEmpty ? null : all),
    log: _note,
  );

  /// Why [bytes] more can't be saved here now, or null: a disk would be too
  /// full (the one it goes to, or the one a song is streamed to first).
  Future<String?> _cantReceive(int bytes, [String? to]) async {
    final dir = to ?? waiting.root;
    final free =
        await room.lacks(dir, bytes) ??
        await room.lacks(home.cache.path, bytes);
    return free == null
        ? null
        : 'The disk is nearly full (${DiskRoom.say(free)} free)';
  }

  /// A server's files, a few read again each night.
  late final FileCheck fileCheck = FileCheck(
    home.catalogue,
    get: settings.get,
    set: settings.set,
    on: () => role == DeviceRole.server,
    paused: () => songs.busy || locations.busy,
    away: locations.away,
    scan: () async {
      _pruneSetAside();
      await locations.scanAll();
    },
    mend: _mendFile,
    onChange: _changed,
    onNews: (n, {required bad}) {
      final files = n == 1 ? 'A song file' : '$n song files';
      final what = bad
          ? '$files on this computer ${n == 1 ? 'is' : 'are'} damaged, and no '
                'other device has a good copy'
          : '$files had been damaged on this computer. A good copy from '
                'another device has replaced ${n == 1 ? 'it' : 'them'}';
      _note(what);
      post(
        Notice(
          'Library',
          what,
          kind: bad ? NoticeKind.problem : NoticeKind.done,
          route: '#library',
        ),
      );
    },
  );

  /// The damaged files the right bytes took the place of, kept a month: a
  /// program that writes tags and puts the old time back looks the same.
  Directory get _setAside => Directory('${home.root.path}/set_aside');

  void _pruneSetAside() {
    if (!_setAside.existsSync()) return;
    final old = DateTime.now().subtract(const Duration(days: 30));
    for (final f in _setAside.listSync(followLinks: false)) {
      if (f is File && f.statSync().changed.isBefore(old)) f.deleteSync();
    }
  }

  /// Puts the damaged file [fileId] at [path] right: with its very bytes
  /// ([sha]) from a device that holds them; else, where this computer keeps
  /// the songs it got, with a new copy no worse than it.
  Future<Mend> _mendFile(
    int fileId,
    String uid,
    String path,
    String sha,
  ) async {
    final cat = home.catalogue;
    final sid = cat.songIdByUid(uid);
    if (sid == null) return Mend.none;
    final all = copiesOf(cat, sid, here: home.sync.deviceUid);
    // Another drive of this computer, when it is here, needs no link.
    final near = [
      for (final c in all)
        if (c.here && c.sha == sha && c.fileId != fileId && c.root != null)
          ?safePathAt(c.root!, c.path),
    ].where((f) => File(f).existsSync()).firstOrNull;
    if (near != null || all.any((c) => !c.here && c.sha == sha)) {
      if (near == null && await _cantKeep(uid) != null) return Mend.later;
      final dest = File('${File(path).parent.path}/.maian-mend-$fileId');
      try {
        if (dest.existsSync()) dest.deleteSync();
        final good = near == null
            ? await playback.fetchExact(uid, sha, dest.path)
            : await File(near).copy(dest.path);
        if (good == null || await hashFile(good) != sha) return Mend.later;
        await _putAside(fileId, path);
        renameFileRetrying(good, path);
        cat.setFileRepaired(
          fileId,
          sha,
          File(path).statSync().modified.millisecondsSinceEpoch / 1000,
        );
        return Mend.done;
      } finally {
        if (dest.existsSync()) dest.deleteSync();
      }
    }
    final area = _keptArea();
    final at = locations.placeOf(path);
    final mine = all.where((c) => c.fileId == fileId).firstOrNull;
    if (area == null ||
        at == null ||
        mine == null ||
        at.id != area.location ||
        !at.rel.startsWith(area.prefix) ||
        !all.any(
          (c) => !c.here && !clearlyAbove(copyTier(mine), copyTier(c)),
        )) {
      return mine == null ? Mend.none : await _copyAgain(mine, uid, path, all);
    }
    fetches
      ..forget(uid, path)
      ..add(
        [uid],
        replaces: {
          uid: [fileId],
        },
      );
    return Mend.coming;
  }

  Future<void> _putAside(int fileId, String path) async {
    try {
      _setAside.createSync(recursive: true);
      await File(path).copy('${_setAside.path}/$fileId ${_baseName(path)}');
    } on FileSystemException {
      // The disk can't read it any more: nothing to set aside.
    }
  }

  /// The damaged file [mine] at [path] goes, and its drive gets the song
  /// again from a copy no worse, or from the lossless one it was made from.
  Future<Mend> _copyAgain(
    SongCopy mine,
    String uid,
    String path,
    List<SongCopy> all,
  ) async {
    final drive = drives.list().where((d) => d.holds(path)).firstOrNull;
    if (drive == null) return Mend.none;
    final made = copies.madeAt(mine.locationUid, mine.path)?.format;
    if (!all.any(
      (c) =>
          c.fileId != mine.fileId &&
          !(c.here && drive.uids.contains(c.locationUid)) &&
          copies.takes(drive, c) &&
          (made != null && made.transcodes
              ? c.lossless
              : !clearlyAbove(copyTier(mine), copyTier(c))),
    )) {
      return Mend.none;
    }
    await _putAside(mine.fileId, path);
    if (locations.dropReplaced([mine.fileId], (_) => true) == 0) {
      return Mend.later;
    }
    copies.once(
      drive,
      title: 'Damaged songs',
      songs: [uid],
      format: made ?? FormatProfile.original,
    );
    return Mend.coming;
  }

  /// 5.3 H3: where this Mac keeps the songs it got, for quality upgrades:
  /// the receive folder, only when it is a folder of its own (set as the
  /// receive folder below a library folder, or the default one). When the
  /// first library folder takes received songs, its files are the user's,
  /// and none is replaced.
  KeptArea? _keptArea() {
    // The files of an Immutable drive aren't swapped for others.
    if (drives.receivingFixed != null) return null;
    final dir = receiveDir;
    final own = settings.receiveDir != null || dir == home.defaultReceiveDir;
    if (!own) return null;
    final at = locations.placeOf('$dir/.probe');
    if (at == null) return null;
    final prefix = at.rel.substring(0, at.rel.length - '.probe'.length);
    if (prefix.isEmpty && dir != home.defaultReceiveDir) return null;
    return KeptArea(at.id, prefix);
  }

  void _copyNote(String message) {
    _note(message);
    post(
      Notice(
        'Library copy',
        message,
        kind: NoticeKind.problem,
        route: '#library',
      ),
    );
  }

  /// Where a song fetched from another computer lands: the receive folder,
  /// in its artist's and album's folders, as a song from the phone does.
  String _fetchDir(Map<String, Object?> song) {
    final root = copies.fetchTo['${song['uid']}']?.root ?? receiveDir;
    Directory(root).createSync(recursive: true);
    locations.ensureFolder(root);
    final artist = _safeName(
      '${_nonEmpty(song['album_artist']) ?? _nonEmpty(song['artist']) ?? ''}',
    );
    final album = _safeName('${song['album'] ?? ''}');
    return artist.isNotEmpty && album.isNotEmpty && artist != 'Unknown'
        ? '$root/$artist/$album'
        : root;
  }

  /// 5.0 D.1: hashes this computer's own files in the background.
  late final FileHasher hasher = FileHasher(
    home.catalogue,
    paused: () => songs.busy || locations.busy,
    skip: () => fileCheck.damaged,
  );

  /// A song's page (2.10b).
  late final SongPage songPage = SongPage(
    home.catalogue,
    playback,
    phoneLive: () => live.up,
    me: home.sync.deviceUid,
  );

  /// Where each song is, for the Library (2.10).
  late final LibraryWhere where = LibraryWhere(
    home.catalogue,
    phoneLive: () => live.up,
    peers: () => {
      for (final p in peers.all)
        p.uid: (name: p.name, on: p.lastSync != null && p.lastError == null),
    },
    kept: () => layout.keep,
    away: locations.away,
  );

  /// Whether the library's database is sound, for the health card.
  late final dbCheck = DbCheck(
    () => '${home.root.path}/catalogue.db',
    settings.get,
    settings.set,
    onChange: _changed,
    log: _note,
  );

  /// Backup in one step (4.1, step 3.2).
  late final Backups backups = Backups(
    home,
    settings.get,
    settings.set,
    log: _note,
    onChange: _changed,
    onAutoFailed: (e) => post(
      Notice(
        'Backup',
        'The scheduled backup failed: $e',
        kind: NoticeKind.problem,
        route: '#settings/mac',
      ),
    ),
  );

  /// Other apps (4.1, step 3.1): the MCP server and its key.
  late final McpKey mcpKey = McpKey(home.mcpKeyFile);

  /// The Edit in the page's right-click menus (5.3).
  LibraryEdit get edit => _edit ??= LibraryEdit(
    home.catalogue,
    songOf: playback.songOf,
    version: appVersion,
    onSaved: (refs) {
      covers.forget(refs);
      locations.changed(); // the files follow, where tags are written
    },
    onPictureOff: () {
      if (_factsHere) facts.pictureOff();
    },
  );
  LibraryEdit? _edit;

  /// Covers beside Soulseek's results on the page (5.3).
  SearchCovers get searchCovers => _searchCovers ??= SearchCovers(
    home.catalogue,
    mayAsk: () => _factsHere && facts.on,
    version: appVersion,
  );
  SearchCovers? _searchCovers;

  /// Lyrics (5.1): looked up here for every device, kept in the catalogue.
  late final LyricsService lyrics = LyricsService(
    home.catalogue,
    version: appVersion,
    onStored: _changed,
  );

  /// Regions on the Hub's map, looked up on this computer only.
  late final Regions regions = Regions(home.root, onChange: _changed);

  /// What songs lack, found out and filled in by itself (5.3).
  late final FactsService facts = FactsService(
    home,
    settings,
    version: appVersion,
    onChange: _changed,
    onSwitch: () => unawaited(sayRecord(force: true)),
    ffmpeg: () => ffmpeg,
    onMains: () => HostOs.current.onMains,
  );

  /// The analysis and lyrics of songs no phone has (5.3).
  late final OwnSongs ownSongs = OwnSongs(
    () => home.catalogue,
    self: () => home.sync.deviceUid,
    allowed: () => home.catalogueOpen && facts.on && HostOs.current.onMains,
    analyse: featuresFor,
    lyrics: (id) => lyrics.forSong(id, notify: false),
    onDone: (n) {
      _note('$n songs only here: analysed, lyrics looked up');
      _changed();
    },
  );
  late final McpEndpoint mcp = McpEndpoint(
    McpTools(
      cat: home.catalogue,
      songs: songPage,
      where: where,
      library: library,
      onChange: locations.changed,
    ),
    version: appVersion,
  );

  /// Live streams touching this computer (5.0 D2.10): inbound to this
  /// computer's player and outbound from `/api/v1/file`.
  final StreamActivity streamActivity = StreamActivity();

  /// This computer's stream cache limit in bytes (5.0 D2.10).
  int get streamCacheLimit =>
      (settings.get('stream_cache_limit') as num?)?.toInt() ?? (5 << 30);

  Future<int> setStreamCacheLimit(int bytes) async {
    settings.set('stream_cache_limit', bytes);
    playback.streamLimit = bytes;
    final freed = await playback.streamCache.trim(bytes);
    _changed();
    return freed;
  }

  Future<int> clearStreamCache() async {
    final freed = await playback.clearStreams();
    _changed();
    return freed;
  }

  DateTime? _lastStreamPush;

  void _streamChanged() {
    final now = DateTime.now();
    if (_lastStreamPush == null ||
        now.difference(_lastStreamPush!) >= const Duration(milliseconds: 500)) {
      _lastStreamPush = now;
      _changed();
    }
  }

  /// The smaller copy the phone linked now makes ([MacPlayback.phoneMakes]).
  FormatProfile? _phoneMakes() {
    final can = [for (final p in live.peers) p.can['file.range'] ?? 0];
    return can.any((v) => v >= 3)
        ? FormatProfile.opus192
        : can.any((v) => v >= 2)
        ? FormatProfile.aac256
        : null;
  }

  /// Playing songs on this Mac (step 2.9): which file, and serving it.
  late final MacPlayback playback =
      MacPlayback(
          home,
          ffmpeg: ffmpeg,
          askPhone: (m, p, t, {cancel}) => rpcCall(m, p, t, null, null, cancel),
          phoneLive: () =>
              live.up && live.peers.any((p) => p.can.containsKey('file.range')),
          phoneRemote: () => live.peers.any(
            (p) => p.ip == 'remote' && p.can.containsKey('file.range'),
          ),
          phoneDirect: () =>
              live.peers.any((p) => p.ip == 'remote') &&
              p2pRelayed(remote.status()) == false,
          phoneSleeps: () => live.peers.any((p) => p.sleeps),
          phoneCap: () {
            final n = phoneNet;
            if (!n.relayed) _relaySaid = false;
            return streamQuality.capFor(relayed: n.relayed, metered: n.metered);
          },
          onConverted: sayRelayOnly,
          picked: () => streamQuality.pick,
          phoneMakes: _phoneMakes,
          prefer: () => streamPreferred,
          phoneName: () => _activeDevice(),
          wakePhone: (why) async => await phoneBack(why) != null,
          takeBlob: (h) {
            final b = blobs.get(h);
            if (b != null) blobs.remove(h);
            return b;
          },
          computers: ({background = false}) => [
            for (final p in peers.all)
              StreamDevice(
                uid: p.uid,
                name: p.name,
                connected: p.rtt != null && p.lastError == null,
                optimised: smallerFormat,
                fetch: (c, start, length) async {
                  final r = await _peerRange(
                    p,
                    sha: c.sha,
                    loc: c.locationUid,
                    path: c.path,
                    start: start,
                    end: start + length - 1,
                    background: background,
                    onBytes: background || start != 0
                        ? null
                        : (got, of) => playback.arrives(c, got, of),
                  );
                  return (
                    bytes: r.bytes is Uint8List
                        ? r.bytes as Uint8List
                        : Uint8List.fromList(r.bytes),
                    total: r.total,
                  );
                },
                // 5.3 H3: a fill at a smaller quality asks it converted, of a computer
                // that can (one that said it can't isn't asked again).
                fetchConverted: _noConvert.contains(p.uid)
                    ? null
                    : (c, start, length, as) async {
                        final ({List<int> bytes, int total, String? sha}) r;
                        try {
                          r = await _peerRange(
                            p,
                            sha: c.sha,
                            loc: c.locationUid,
                            path: c.path,
                            start: start,
                            end: start + length - 1,
                            as: as,
                            background: background,
                            onBytes: background || start != 0
                                ? null
                                : (got, of) => playback.arrives(c, got, of),
                          );
                        } on PeerError catch (e) {
                          if (e.status == 409) _noConvert.add(p.uid);
                          rethrow;
                        }
                        return (
                          bytes: r.bytes is Uint8List
                              ? r.bytes as Uint8List
                              : Uint8List.fromList(r.bytes),
                          total: r.total,
                        );
                      },
              ),
          ],
          myName: () => deviceName,
          activity: streamActivity,
          onStreamChange: _streamChanged,
          log: _note,
          watch: streamWatch,
          phoneRoute: phoneRouteWords,
        )
        ..streamLimit = streamCacheLimit
        ..quick = _nearCopy;

  /// The other computers that said they can't convert songs (no ffmpeg),
  /// this session.
  final _noConvert = <String>{};

  /// Every stream to or from this computer, in the link journal and the
  /// log file (5.3: remote streams failed with no trace). The page's own
  /// log keeps only what [MacPlayback] says.
  late final StreamWatch streamWatch = StreamWatch((kind, data) {
    linkWatch.journal.add(kind, data);
    log?.call(StreamWatch.line(kind, data));
  });

  /// How the phone is reached now, in the stream log's words (5.3).
  String phoneRouteWords() {
    final ps = live.peers;
    if (ps.isEmpty) return 'not linked';
    final p = ps.firstWhere(
      (p) => p.can.containsKey('file.range'),
      orElse: () => ps.first,
    );
    return _routeWords(p.ip);
  }

  /// "remote, relayed · 180 ms" for the tunnel, "cable" for loopback, else
  /// "home Wi-Fi".
  String _routeWords(String? ip) {
    if (ip == 'remote') {
      return 'remote, ${p2pPathLabel(remote.status()) ?? 'no path'}';
    }
    if (ip == '127.0.0.1' || ip == '::1') return 'cable';
    return 'home Wi-Fi';
  }

  /// Tracks the phone is downloading from us right now, by transfer id:
  /// `{sent, total, at}`; `done` once the whole file went out.
  final streaming = <String, Map<String, Object?>>{};

  /// Tracks the phone confirmed it has (newest first), for the page.
  List<Map<String, Object?>> sent = [];

  /// A track the phone is sending us right now: `{name, from, bytes, at}`.
  Map<String, Object?>? incoming;

  /// Problem reports the phone sent (a described bug, or a caught error).
  late final ProblemReports reports;

  final MaiAnHome home;
  final Settings settings;
  final Ffmpeg? ffmpeg;

  /// Songs being sent go before this computer's own work (5.3).
  final songs = SongsFirst();

  /// Smaller copies made for thin links (5.3 R7), and for a device that
  /// keeps its songs smaller (H3).
  late final LiteCopies _lite = LiteCopies(
    Directory('${home.root.path}/cache/lite'),
  );

  /// An Opus copy of every song, on this computer's own disk (5.3).
  late final QuickCopies quick = QuickCopies(
    home.catalogue,
    dir: Directory('${home.root.path}/quick'),
    here: () => home.sync.deviceUid,
    on: () => settings.get(QuickCopies.setting) as bool?,
    turnOff: () => settings.set(QuickCopies.setting, null),
    otherDisk: () => locations.onOtherDisk(home.root.path),
    room: room,
    away: locations.away,
    format: () => smallerFormat,
    ffmpeg: ffmpeg,
    turn: songs.turn,
    onChange: _changed,
    log: _note,
  );

  /// The disks with music, and what each holds.
  late final DriveRules drives = DriveRules(
    home,
    settings,
    locations,
    layout: () => layout,
    receiveDir: () => receiveDir,
  );

  /// The copies that follow from it.
  late final DriveCopies copies = DriveCopies(
    home,
    locations,
    rules: drives,
    room: room,
    ffmpeg: ffmpeg,
    turn: songs.turn,
    fetch: fetches.add,
    unfetch: fetches.cancel,
    onChange: _changed,
    onJobDone: _copyDone,
    log: _note,
  );

  /// The copies kept out of sight before, becoming music files.
  late final QuickMove quickMove = QuickMove(
    home.catalogue,
    quick: quick,
    copies: copies,
    rules: drives,
    here: () => home.sync.deviceUid,
    asked: () => settings.get('quick_move') == true,
    setAsked: (on) => settings.set('quick_move', on ? true : null),
    turn: songs.turn,
    onDone: () {
      copies.soon();
      _changed();
    },
    log: _note,
  );

  void _copyDone(CopyJob job, int done, int failed) => post(
    Notice(
      'Copied once',
      '${done == 1 ? 'One song' : '$done songs'} copied: ${job.title}'
          '${failed == 0 ? '' : '. $failed couldn\'t be copied'}',
      kind: failed == 0 ? NoticeKind.done : NoticeKind.problem,
      route: '#household',
    ),
  );

  /// What plays in place of a file whose drive is asleep or away.
  ({File file, FormatProfile? as})? _nearCopy(SongCopy c) =>
      copies.near(c) ?? quick.of(c);

  /// Where the music of this computer is, disk by disk.
  late final MusicPlaces places = MusicPlaces(
    home,
    locations,
    quick: quick,
    drives: drives,
    more: (d, all) => driveControl.facts(d, all),
    streamed: () => playback.streamCache.knownUsage,
    onChange: _changed,
  );

  /// The page's switch for [quick].
  void setQuickCopies(bool on) {
    settings.set(QuickCopies.setting, on);
    quick.soon();
    _changed();
  }

  final String deviceName;
  final bool trustLoopback;

  /// Whether this server may drive the USB link (the real `serve` does;
  /// tests never touch the Mac's USB bus).
  final bool usb;
  UsbLink? _usb;

  /// Whether this server runs the remote link (the real `serve` does; tests
  /// that don't exercise it stay off the network).
  final bool p2p;

  /// Run as a server: nobody at this computer's screen, so no desktop
  /// notifications and no buttons that would open a window here.
  final bool headless;

  /// Locked to the server role whatever the setting says (5.2 D17: Linux
  /// without a desktop).
  final bool serverOnly;

  /// Whether this platform can check its VPN before a provider login (5.2
  /// D18: through `maian-vpn`, on macOS and, since 5.3, Linux).
  final bool vpnCheck;

  /// Told when the role is picked here: `maian serve` makes the computer
  /// itself a server, or undoes it (`ServerMode`). Null in tests.
  void Function(DeviceRole role)? onRole;

  static const serverLocked =
      'This computer has no desktop, so it can only be the server.';
  static const noVpnCheck =
      'This computer has no VPN check, so it never logs in to Soulseek.';

  /// Companion or the server (5.0 D2.1): Settings → Sync this computer.
  /// A headless install starts as the server. Nothing plays on a server.
  DeviceRole get role {
    if (serverOnly) return DeviceRole.server;
    final v = settings.get('role');
    return v == 'server' || v == 'companion'
        ? DeviceRole.parse(v)
        : headless
        ? DeviceRole.server
        : DeviceRole.companion;
  }

  /// Stream quality (5.3): the files as they are at home, the household's
  /// smaller copy on a metered network, or the player's pick.
  StreamQuality get streamQuality => StreamQuality.read(
    (key) => switch (key) {
      StreamQuality.smallerPref => smallerFormat.wire,
      StreamQuality.pickPref => settings.get(key),
      _ => null,
    },
  );

  /// The household's default for a smaller copy, where nobody picks another
  /// ([SharedSetting.smallerFormat]).
  FormatProfile get smallerFormat {
    if (!home.catalogueOpen || home.catalogue.sync == null) {
      return FormatProfile.suggested();
    }
    return FormatProfile.smaller(_sharedHere(SharedSetting.smallerFormat));
  }

  /// The player's pick, for the page.
  Map<String, Object?> streamQualityJson() {
    final q = streamQuality;
    return {
      'pick': q.pick?.wire,
      // The player's label while the pick holds.
      'pick_label': q.pick == null ? null : StreamQuality.words(q.pick),
    };
  }

  /// The path to the phone now (5.3): relayed when it is away and only
  /// the relay connects; metered when either end's network is.
  ({bool relayed, bool metered}) get phoneNet {
    if (phoneNetForTests case final n?) return n;
    final away = live.peers.any((p) => p.ip == 'remote');
    return (
      relayed: away && p2pRelayed(remote.status()) == true,
      metered: macMetered || live.peers.any((p) => p.metered),
    );
  }

  /// Tests set the path to the phone here.
  ({bool relayed, bool metered})? phoneNetForTests;

  /// This Mac's own network is metered (a Personal Hotspot, or marked
  /// expensive or Low Data), by the `MaiAnNet` helper; false without it
  /// and on Linux.
  bool macMetered = false;

  /// Metered or not, as it changes; null: the app bundle's `MaiAnNet`
  /// helper on a Mac (tests pass their own).
  Stream<bool> Function()? netEvents;
  NetWatch? _netWatch;
  StreamSubscription<bool>? _netSub;

  static const _pickMeteredPref = 'stream_quality_override_metered';

  bool _relaySaid = false;

  /// A song from the phone streams smaller because only the relay
  /// reaches it: said once each time the path falls back to the relay
  /// (5.3, the same as on the phone).
  void sayRelayOnly(StreamPlan p) {
    if (_relaySaid || p.copy?.locationKind != 'phone') return;
    final n = phoneNet;
    final q = streamQuality;
    if (!n.relayed || q.pick != null || q.setting(metered: n.metered) != null) {
      return;
    }
    _relaySaid = true;
    post(
      Notice(
        'Streaming',
        'Only the relay reaches the phone now, so its songs stream as '
            '${p.label}. They go back to your setting once a direct connection forms.',
        kind: NoticeKind.done,
        key: 'streaming:relay',
      ),
    );
  }

  void _watchNet() {
    if (_netSub != null) return;
    Stream<bool>? events = netEvents?.call();
    if (events == null && Platform.isMacOS) {
      final w = _netWatch = NetWatch.find();
      if (w != null) {
        unawaited(w.start());
        events = w.metered;
      }
    }
    _netSub = events?.listen((m) {
      macMetered = m;
      meteredChanged();
    });
  }

  /// Either end's network turned metered or unmetered: the player's pick
  /// ends when that differs from when it was made, with a notification
  /// (5.3, the same as on the phone).
  void meteredChanged() {
    final pick = '${settings.get(StreamQuality.pickPref) ?? ''}';
    if (pick.isEmpty) return;
    final metered = phoneNet.metered;
    final was = '${settings.get(_pickMeteredPref) ?? ''}';
    if (was.isEmpty || was == '$metered') return;
    settings.set(StreamQuality.pickPref, '');
    settings.set(_pickMeteredPref, '');
    final set = streamQuality.setting(metered: metered);
    _notify(
      'Streaming',
      metered
          ? 'Back to your streaming setting: a metered network is in the way '
                'now, songs from the phone stream as '
                '${StreamQuality.words(set)}.'
          : 'Back to your streaming setting: no metered network in the way '
                'now, songs from the phone stream as '
                '${set == null ? 'originals' : StreamQuality.words(set)}.',
    );
    _changed();
  }

  /// The page player's streaming quality list (5.3) for songs streamed
  /// from the phone; [pinned] while a copy is chosen for this play.
  /// [ref]: the song it is about.
  Map<String, Object?> streamQualityMenu({bool pinned = false, String? ref}) {
    final n = phoneNet, makes = _phoneMakes() ?? StreamQuality.optimised;
    return streamQuality
        .menu(
          relayed: n.relayed,
          metered: n.metered,
          pinned: pinned,
          copy: ref == null ? null : playback.phoneCopy(ref),
          offers: [makes],
          sends: makes,
        )
        .toJson();
  }

  /// What the page's player can play the song [ref] in: its copies, and the
  /// streaming qualities while it comes from the phone ([from]). [loc]
  /// and [path] name the copy playing, [chosen] when it was picked for this
  /// play (then no quality is ticked). [here]: this computer, to who asks.
  Map<String, Object?> playChoices(
    String ref,
    Set<String> can, {
    String? loc,
    String? path,
    Object? from,
    bool chosen = false,
    String here = 'This computer',
  }) => {
    'copies': [
      for (final c in playback.choices(
        ref,
        can,
        loc: loc,
        path: path,
        here: here,
      ))
        c.toJson(),
    ],
    'quality': from == 'phone'
        ? streamQualityMenu(pinned: chosen, ref: ref)
        : null,
  };

  /// [playChoices] of the song the page plays now, for the phone that works
  /// it. Null while it plays nothing.
  Map<String, Object?>? _playerChoices() {
    final n = pagePlayer.said, copy = n?['copy'];
    final ref = n?['path'];
    if (n == null || ref is! String) return null;
    return {
      'path': ref,
      ...playChoices(
        ref,
        {
          for (final f in n['can'] as List? ?? const [])
            if (f is String) f,
        },
        loc: copy is Map ? copy['loc'] as String? : null,
        path: copy is Map ? copy['path'] as String? : null,
        from: n['from'],
        chosen: n['chosen'] == true,
        here: deviceName,
      ),
    };
  }

  /// The page player's pick (5.3), kept for the songs that follow; null
  /// goes back to the setting.
  void setStreamPick(FormatProfile? f) {
    settings.set(StreamQuality.pickPref, f?.wire ?? '');
    settings.set(_pickMeteredPref, f == null ? '' : '${phoneNet.metered}');
  }

  /// The device songs stream from first: the household's server (not this
  /// computer); null for the best copy.
  String? get streamPreferred => [
    for (final p in peers.all)
      if (deviceRecord(home.catalogue, p.uid)?.role == DeviceRole.server) p.uid,
  ].firstOrNull;

  /// 5.2 D18, the one gate: Soulseek logins and downloads run only where
  /// the VPN can be checked. The role no longer matters (5.3): a server
  /// downloads for the household too.
  bool get providersAllowed => vpnCheck;

  /// Throws [StateError] with [serverLocked] when this computer can't leave
  /// the server role.
  set role(DeviceRole r) {
    if (r == DeviceRole.phone) return;
    if (r == role) {
      if (r == DeviceRole.server) onRole?.call(r);
      return;
    }
    if (serverOnly) throw StateError(serverLocked);
    settings.set('role', r.name);
    if (r == DeviceRole.server) {
      settings.set('svc_awake', true);
      _pagesEnd?.cancel();
      _endWithPages = null;
    }
    unawaited(keepStandby());
    onRole?.call(r);
    _note(
      r == DeviceRole.server
          ? 'This computer is now the server: nothing plays here'
          : 'This computer is now a Companion: songs can play here',
    );
    // The others learn it from the record and the ping; a round now.
    unawaited(sayRecord(force: true));
    peers.changed();
    _changed();
  }

  DateTime _saidAt = DateTime(0);

  AddressedDownloadRunner? _downloadRunner;
  late final _conversions = LibraryConversion(
    home.catalogue,
    locations,
    ffmpeg!.background,
    deviceName,
    turn: songs.turn,
    fixed: (id) => switch (drives.fixedAt(id)) {
      final d? => d.name ?? "This computer's own disk",
      null => null,
    },
    onSmaller: (location, path, format) => copies.note(
      '${home.catalogue.locations().firstWhere((l) => l['id'] == location)['uid']}',
      path,
      format,
    ),
  );

  /// What a drive of this computer can be asked, by its page or a phone.
  /// Clean up and Check this drive (5.3).
  late final DriveLooks driveLooks = DriveLooks(
    home,
    settings,
    locations,
    rules: drives,
    copies: copies,
    layout: () => layout,
    learn: phoneHashesFor,
    fileCheck: () => fileCheck,
    onChange: () {
      if (home.catalogueOpen) {
        unawaited(places.look().then((_) => _changed()).catchError((_) {}));
      }
    },
  );

  late final DriveControl driveControl = DriveControl(
    home,
    rules: drives,
    copies: copies,
    layout: () => layout,
    looks: driveLooks,
    hidden: quickMove,
    onChange: () async {
      await places.look();
      await sayRecord(force: true);
      _changed();
    },
  );

  Map<String, Object?> convertLibrary(
    Iterable<String> songs,
    Map<String, dynamic> options, {
    Set<int>? at,
  }) {
    if (ffmpeg?.probe == null || !home.catalogueOpen)
      throw StateError('Conversion needs ffmpeg and an open library.');
    final result = _conversions.request(
      songs,
      options['format'],
      confirm: options['confirm'] == true,
      at: at,
      allowLast: (options['allowLast'] is List
          ? (options['allowLast'] as List).whereType<String>().toSet()
          : const <String>{}),
    );
    if (!result.containsKey('jobId')) return result;
    _tickDownloads();
    return result;
  }

  /// A phone's view of, and say over, the drives here (5.3): the same as the
  /// page's. What deletes files is confirmed on the phone first.
  Future<void> _drivesRequest(HttpRequest req) async {
    if (_keyOf(req)?['kind'] != 'phone') {
      return _json(req, {'error': 'A paired phone is required.'}, 403);
    }
    final body = await _readJson(req);
    if (body == null || !home.catalogueOpen) {
      return _json(req, {'error': 'Say what to do.'}, 400);
    }
    try {
      return _json(req, {
        ...await driveControl.ask(body.cast()),
        'places': places.last,
      });
    } on StateError catch (e) {
      return _json(req, {'error': e.message}, 409);
    } on ArgumentError catch (e) {
      return _json(req, {'error': '${e.message}'}, 400);
    }
  }

  Future<void> _convertRequest(HttpRequest req) async {
    if (_keyOf(req)?['kind'] != 'phone')
      return _json(req, {'error': 'A paired phone is required.'}, 403);
    final body = await _readJson(req);
    if (body == null || body['songs'] is! List)
      return _json(req, {'error': 'Choose songs to convert.'}, 400);
    try {
      return _json(
        req,
        convertLibrary((body['songs'] as List).whereType<String>(), body),
      );
    } on StateError catch (e) {
      return _json(req, {'error': e.message}, 400);
    } on ArgumentError {
      return _json(req, {'error': 'Choose a format.'}, 400);
    }
  }

  late final _enginePackage = HostEnginePackage(
    Directory('${File(Platform.resolvedExecutable).parent.path}/soulseek'),
  );
  int get _minimumEngine => (settings.get('host_engine_version') as int?) ?? 1;
  bool _engineReady = false;
  bool _engineFound = false;
  Future<void> _checkHostEngine() async {
    _engineFound = await File(
      '${_enginePackage.directory.path}/manifest.json',
    ).exists();
    try {
      await _enginePackage.verify(minimumVersion: _minimumEngine);
      _engineReady = true;
    } on DownloadFailure {
      _engineReady = false;
    }
  }

  /// Why Soulseek isn't offered here, in plain words, or null when it is
  /// (5.2 F2: say why rather than drop it from the list).
  String? get soulseekUnavailable => !vpnCheck
      ? noVpnCheck
      : ffmpeg?.probe == null
      ? 'Downloads here need ffmpeg.'
      : !_engineFound
      ? 'The Soulseek engine is missing from this build.'
      : !_engineReady
      ? 'The Soulseek engine here is not signed for this build.'
      : null;

  /// 5.2 F8: the one Soulseek session this computer runs, the phone's own
  /// code over the signed host engine; online only while a job needs it.
  late final _soulseek = MacSoulseek(
    package: _enginePackage,
    minimumVersion: () => _minimumEngine,
    rememberVersion: (version) {
      if (version > _minimumEngine) {
        settings.set('host_engine_version', version);
      }
    },
    musicRoot: () => receiveDir,
    sharedFolder: () => settings.soulseekShareDir,
    storePath: '${home.root.path}/soulseek.json',
    onAlert: notify,
  )..session.beforeLogin = _beforeSoulseekLogin;
  bool _soulseekMade = false;

  /// Shares [path] on Soulseek and counts what is in it; false when the old
  /// folder stays shared until the files that are moving end.
  Future<bool> shareOnSoulseek(String path) async {
    settings.set('soulseek_share_dir', path);
    final now = await _soulseekLive.shareFolderChanged();
    await _soulseekRpc.rescanShare();
    _changed();
    return now;
  }

  /// Sleep, lock and user switch as they happen; null: what this system
  /// has ([PowerWatch.find]; tests pass their own).
  Stream<PowerEvent> Function()? powerEvents;
  PowerWatch? _power;
  StreamSubscription<PowerEvent>? _powerSub;

  /// Sleep, lock and user switch each log Soulseek out (D21); sleep is
  /// also said to the phones.
  void _watchPower() {
    if (_powerSub != null) return;
    Stream<PowerEvent>? events = powerEvents?.call();
    if (events == null) {
      final w = _power = PowerWatch.find();
      if (w != null) {
        unawaited(w.start());
        events = w.events;
      }
    }
    _powerSub = events?.listen((e) {
      final sleeping = e == PowerEvent.sleep;
      // First: the network may be gone a moment later.
      if (sleeping) _sayGoodnight();
      if (_soulseekMade) {
        // Nobody sits at a server: its screen locks and downloads go on.
        if (sleeping || role != DeviceRole.server) {
          unawaited(_soulseek.computerAway(sleeping: sleeping));
        }
      }
    });
  }

  /// This computer is about to sleep: the phones hear it as their live
  /// link's close reason, show it, and stop looking for this computer until
  /// it is back. An older phone just sees the link end.
  void _sayGoodnight() {
    linkWatch.journal.add('sleep.soon', {'phones': live.peers.length});
    unawaited(live.closeAll(LiveLink.sleeping).catchError((_) {}));
  }

  /// How long the Companion's window stays closed before Soulseek logs out
  /// (D21; a reload doesn't count).
  Duration soulseekWindowGrace = const Duration(seconds: 30);
  Timer? _windowGone;

  /// How long the other app gets to say whether it is on Soulseek (D22).
  Duration otherAppAnswer = const Duration(seconds: 2);

  /// D22: one account, one login. Before this Mac logs in it asks each
  /// live phone whether it is on Soulseek. Yes → refuse, unless the user
  /// chose to take over: then the phone logs out (pausing its transfers)
  /// and this Mac waits out the reconnect floor. No, or no answer → log in.
  Future<void> _beforeSoulseekLogin() {
    final s = _soulseek.session;
    return checkPhonesBeforeLogin(
      takeOver: s.takingOver,
      waitFloor: s.waitOutFloor,
    );
  }

  /// The check itself: throws when a phone is online and [takeOver] is
  /// false; with it, has that phone log out, then runs [waitFloor].
  Future<void> checkPhonesBeforeLogin({
    required bool takeOver,
    required Future<void> Function() waitFloor,
  }) async {
    for (final phone in [...live.peers]) {
      if (!phone.can.containsKey('soulseek.state')) continue;
      final RpcResult r;
      try {
        r = await live
            .call(phone.device, 'soulseek.state', const {}, otherAppAnswer)
            .timeout(otherAppAnswer);
      } on TimeoutException {
        continue;
      }
      if (!r.ok || (r.data as Map?)?['connected'] != true) continue;
      if (!takeOver) {
        throw SoulseekBlockedException(
          SoulseekBlock.inUseElsewhere,
          'Soulseek is online on ${phone.device}. Use it there, or take '
          'over: ${phone.device} logs out and this computer logs in.',
        );
      }
      if (!phone.can.containsKey('soulseek.release')) {
        throw SoulseekBlockedException(
          SoulseekBlock.inUseElsewhere,
          'Go offline on ${phone.device} first: its Mai An is too old to '
          'hand Soulseek over.',
        );
      }
      final gone = await live.call(phone.device, 'soulseek.release', {
        'by': deviceName,
      });
      if (!gone.ok) {
        throw SoulseekBlockedException(
          SoulseekBlock.loginFailed,
          '${phone.device} did not log out of Soulseek. Try again.',
        );
      }
      await waitFloor();
    }
  }

  /// The page's name for this Mac in an RPC call (`device: 'this'`).
  static const hereDevice = 'this';

  /// The page's Soulseek calls answered here (5.2 F9, D20).
  late final _soulseekRpc = () {
    _soulseekRpcMade = true;
    final rpc = MacSoulseekRpc(
      soulseek: _soulseekLive,
      blocked: () => soulseekUnavailable,
      vpnUp: () => hostVpnUp(),
      login: () => downloadCredentials.read('soulseek'),
      noLogin: _noSoulseekLogin,
      addressSelf: _addressSelf,
      // Nothing chosen, or "ask every time": the page asks with CD picked.
      defaultTier: () => switch (sharedSettings()?['default_quality']) {
        final String q when q.isNotEmpty => q,
        _ => 'cd',
      },
      emit: (sub, data) =>
          _localRpcEvents.add({'device': hereDevice, 'sub': sub, 'data': data}),
      requeue: _requeuePaused,
      changed: _changed,
      ownedTracks: () async => {
        for (final r in home.catalogue.db.select(
          'SELECT DISTINCT s.title, s.artist FROM songs s '
          'WHERE EXISTS (SELECT 1 FROM files f WHERE f.song_id = s.id)',
        ))
          (
            '${r['title'] ?? ''}'.trim().toLowerCase(),
            '${r['artist'] ?? ''}'.trim().toLowerCase(),
          ),
      },
    );
    Timer? pending;
    _soulseek.session.addListener(() {
      pending ??= Timer(const Duration(milliseconds: 500), () {
        pending = null;
        _changed();
      });
    });
    return rpc;
  }();
  bool _soulseekRpcMade = false;

  /// Whether this computer's VPN covers it now (the same check downloads
  /// make). Tests replace it.
  Future<bool> Function() hostVpnUp = () async {
    final guard = HostVpnGuard();
    try {
      return (await guard.check()).ok;
    } catch (_) {
      return false;
    } finally {
      await guard.close();
    }
  };

  /// The id a resumed job gets: one Resume, however often it is pressed.
  static String resumedUid(String uid) => '$uid-r';

  /// A job paused by a kick or a take-over, queued again here with the files
  /// it did not get (D24); null when [uid] is no such job.
  String? _requeuePaused(String uid) {
    if (!home.catalogueOpen) return null;
    final jobs = DownloadJobs(home.catalogue);
    final job = jobs.get(uid);
    if (job == null || !job.waitsForResume) return null;
    final again = jobs.enqueue(
      uid: resumedUid(uid),
      targetDevice: home.sync.deviceUid,
      source: 'soulseek',
      tier: job.tier,
      items: job.notDone(),
    );
    _tickDownloads();
    peers.changed();
    _changed();
    return again.uid;
  }

  /// A Soulseek job this Mac asked of itself, run by the job runner.
  String _addressSelf(List<SearchResult> items, String tier) {
    final job = DownloadJobs(home.catalogue).enqueue(
      targetDevice: home.sync.deviceUid,
      source: 'soulseek',
      tier: tier,
      items: items,
    );
    _tickDownloads();
    _changed();
    return job.uid;
  }

  /// This Mac's Soulseek for the page: its state, or why it can't be used.
  Map<String, Object?> get soulseekHere => vpnCheck && ffmpeg?.probe != null
      ? _soulseekRpc.state()
      : {'available': false, 'unavailable': soulseekUnavailable};
  MacSoulseek get _soulseekLive {
    _soulseekMade = true;
    return _soulseek;
  }

  /// Jobs holding the Mac awake right now (tests).
  int get awakeHolders => _sleepHolders;

  /// [_gated] for tests: the same gate and the same sleep lock.
  AddressedDownloadWork gatedWork(AddressedDownloadWork work) => _gated(work);

  /// A provider worker behind D18's gate, checked when the job starts. The
  /// Mac stays awake while it runs (5.2 gap 2): idle sleep would cut the
  /// download; a lid closed on battery still sleeps, and F10 pauses the job.
  AddressedDownloadWork _gated(AddressedDownloadWork work) => (job) {
    if (!providersAllowed) {
      throw const DownloadFailure('noVpnCheck', noVpnCheck);
    }
    return awake(() async {
      if (await _cantReceive(0) case final why?) {
        throw DownloadFailure('musicFolder', '$why.');
      }
      return work(job);
    });
  };

  Set<String> get _downloadCapabilities => {
    if (ffmpeg?.probe != null && providersAllowed) ...{
      if (_engineReady) 'download:soulseek',
    },
  };

  void _tickDownloads() {
    if (ffmpeg?.probe == null || !home.catalogueOpen) return;
    final completion = HostDownloadCompletion(
      root: () => waiting.root,
      encoder: ffmpeg!,
      deviceFormat: () => layout.format,
      catalogue: (path) {
        if (waiting.add(path)) return null;
        locations.ensureFolder(receiveDir);
        final at = settle(path);
        locations.fileLanded(at);
        return at;
      },
    );
    final peer = SoulseekDownloadRunner(
      credentials: downloadCredentials,
      completion: completion,
      deviceName: deviceName,
      soulseek: _soulseekLive,
      selfDevice: home.sync.deviceUid,
    );
    (_downloadRunner ??= AddressedDownloadRunner(
      jobs: DownloadJobs(home.catalogue),
      device: home.sync.deviceUid,
      workers: {'soulseek': _gated(peer.run), 'library': _conversions.run},
      onChange: (finished) {
        if (finished?.source == 'library') _conversions.clear(finished!.uid);
        if (finished != null &&
            finished.source != 'library' &&
            (finished.phase == DownloadJobPhase.done ||
                finished.phase == DownloadJobPhase.failed)) {
          final first = finished.items.isNotEmpty ? finished.items.first : null;
          final formats = {
            for (final it in finished.progress.items)
              if (it.resultFormat != null && it.resultFormat!.isNotEmpty)
                it.resultFormat!,
          };
          final isFolder =
              finished.source == 'soulseek' && finished.items.length > 1;
          final title = isFolder && (first?.album.isNotEmpty ?? false)
              ? first!.album
              : (first?.title.isNotEmpty == true
                    ? first!.title
                    : (first?.album.isNotEmpty == true
                          ? first!.album
                          : finished.source));
          DownloadHistory(home.catalogue).record(
            DownloadRecord(
              id: finished.uid,
              title: title,
              artist: first?.artist ?? '',
              kind: isFolder ? 'folder' : (first?.kind.wire ?? 'track'),
              source: finished.source,
              tier: finished.tier,
              format: formats.isEmpty ? null : formats.join(' / '),
              deviceUid: home.sync.deviceUid,
              deviceName: deviceName,
              startedAt: (finished.created * 1000).round(),
              finishedAt: DateTime.now().millisecondsSinceEpoch,
              outcome: finished.phase == DownloadJobPhase.done
                  ? DownloadOutcome.done
                  : DownloadOutcome.failed,
              reason: finished.phase == DownloadJobPhase.failed
                  ? finished.progress.message
                  : null,
              trackCount: finished.items.length,
              request: first == null
                  ? null
                  : {
                      'id': first.id,
                      'source': finished.source,
                      'media_type': first.kind.wire,
                      'name': title,
                      'artist': first.artist,
                    },
            ),
          );
        }
        if (finished?.phase == DownloadJobPhase.failed) {
          post(
            Notice(
              'Download failed',
              finished!.progress.message ??
                  'The download failed on $deviceName.',
              kind: NoticeKind.problem,
              route: '#downloads',
            ),
          );
        }
        _changed();
        if (live.up) live.poke('library');
        peers.changed();
      },
    )).tick();
  }

  /// The household's download records for the page, each under its device's
  /// name: a phone calls itself "This phone", which here is another one.
  Iterable<Map<String, Object?>> _downloadHistory() {
    final names = <String, String?>{};
    return DownloadHistory(home.catalogue).list().map((r) {
      final name = names.putIfAbsent(
        r.deviceUid,
        () => deviceRecord(home.catalogue, r.deviceUid)?.name,
      );
      return {
        ...r.toJson(),
        'device_name':
            name ?? (r.deviceName == 'This phone' ? 'A phone' : r.deviceName),
      };
    });
  }

  void removeDownloadHistory(String id) {
    if (!home.catalogueOpen || id.isEmpty) return;
    DownloadHistory(home.catalogue).remove(id);
    _changed();
    if (live.up) live.poke('library');
    peers.changed();
  }

  /// The Downloads page's Clear history: the household's records, and this
  /// computer's lists of what was sent and received. No file is touched.
  void clearDownloadHistory() {
    if (!home.catalogueOpen) return;
    home.store
      ..saveList('sent', sent = [])
      ..saveList('received', received = []);
    DownloadHistory(home.catalogue).clear();
    _changed();
    if (live.up) live.poke('library');
    peers.changed();
  }

  /// This computer's record in the household (5.0 D2.2): name, role, where
  /// it is reached, its remote-link id, what it can do. It syncs with the
  /// catalogue, so every device keeps every record; written only when
  /// something in it changed, and hourly so the others see it is alive.
  /// Looked at once a minute at most unless [force].
  Future<void> sayRecord({bool force = false}) async {
    final now = DateTime.now();
    if (!force && now.difference(_saidAt) < const Duration(minutes: 1)) {
      return;
    }
    _saidAt = now;
    final addrs = <String>[];
    try {
      for (final i in await localInterfaces()) {
        if (!i.vpn && i.ip.isNotEmpty) addrs.add('${i.ip}:$port');
      }
    } catch (_) {}
    // Stopped while the addresses were looked up: nothing is written then.
    if (changes.isClosed) return;
    final Catalogue cat;
    try {
      cat = home.catalogue; // opens it, once
    } catch (_) {
      return;
    }
    sayWhoIAm(
      cat,
      uid: home.sync.deviceUid,
      name: deviceName,
      kind: 'mac',
      role: role,
      can: {
        ...canFor(role),
        ..._downloadCapabilities,
        DeviceCan.joins,
        if (_factsHere) DeviceCan.factsAble,
        if (_factsHere && facts.on) DeviceCan.facts,
        if (_factsHere && facts.refused) DeviceCan.factsOff,
        // 5.3: how computers find the server from anywhere. Public keys.
        if (p2p && role == DeviceRole.server && remote.available) ...{
          DeviceCan.links,
          if (remote.relay != null) '${DeviceCan.relayAt}${remote.relay}',
        },
        if (p2p && role != DeviceRole.server)
          if (peerLink.id case final id?) '${DeviceCan.linkAs}$id',
      },
      addrs: addrs,
      remote: remote.available ? remote.id : null,
      keepFormat: layout.format,
    );
    tellStreams();
  }

  /// Why `/api/play/*` refuses on a server, in the page's words.
  static const serverNoPlay =
      'Nothing plays on the server. Play on your phone or a Companion; '
      'they can stream songs from here.';

  /// Where to find libmaian_p2p.dylib (tests); see [P2pHost].
  final List<String>? p2pLibraries;

  /// The link journal (5.1 N0): this computer's link events and the
  /// phones', on one time line.
  /// Wakes sleeping phones through their gateway (5.1 N3).
  late final PhoneWaker waker = PhoneWaker(keys, journal: linkWatch.journal);

  /// A phone gives its wake ticket (or none: forget it).
  Future<void> _phoneWake(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    final key = _keyOf(req);
    // A phone on the shared key from before 5.0 has no key of its own.
    final id = key == null ? DeviceKeys.sharedId : key['id'];
    if (id is! String || key?['kind'] == 'computer') {
      return _json(req, {'error': 'Pair this phone again to be woken'}, 409);
    }
    final ticket = body['ticket'], gateway = body['gateway'];
    final ok = ticket is String && gateway is String && ticket.isNotEmpty
        ? keys.setWake(id, ticket, gateway: gateway)
        : keys.setWake(id, null);
    await _json(req, {'status': ok ? 'ok' : 'unknown'});
  }

  /// Whether a phone is in touch now: its live socket, or a request in
  /// the last 90 s.
  bool get _phoneInTouch {
    if (live.peers.isNotEmpty) return true;
    final now = DateTime.now();
    return clients.values.any(
      (c) => now.difference(c.lastSeen) < const Duration(seconds: 90),
    );
  }

  /// Wakes the phone for [why] when it isn't live and waits for it, up to
  /// [max]; its name once it is there, else null (none can be woken, or
  /// it didn't come). It is there once its hello has come: before that,
  /// it would seem to be a phone that can't send a song. A phone whose
  /// hello stays out counts as there after [greeting].
  Future<String?> phoneBack(
    String why, {
    Duration max = const Duration(seconds: 25),
    Duration greeting = const Duration(seconds: 5),
  }) async {
    if (live.ready) return _activeDevice();
    if (!live.up) {
      if (!waker.anyWakeable) return null;
      unawaited(waker.wakePhones(why: why));
      _changed();
    }
    final end = DateTime.now().add(max);
    DateTime? opened;
    while (!live.ready) {
      final now = DateTime.now();
      var left = end.difference(now);
      if (live.up) {
        final hello = (opened ??= now).add(greeting).difference(now);
        if (hello <= Duration.zero) return _activeDevice();
        if (hello < left) left = hello;
      } else {
        opened = null;
      }
      if (left <= Duration.zero) return null;
      try {
        await changes.stream.first.timeout(left);
      } on TimeoutException {
        continue; // the top of the loop says which wait is over
      } on StateError {
        return null;
      }
    }
    return _activeDevice();
  }

  /// The phone methods the Companion asks for when someone acts (a play,
  /// a search, a download): those wake a sleeping phone. What a page only
  /// reads while open (states, subscriptions, previews) doesn't.
  static bool wakesPhone(String method) {
    const reads = {
      'search.landing',
      'search.vpn',
      'search.image',
      'search.refresh_releases',
      'soulseek.wishlist',
      'soulseek.wishlist_hits',
      'player.copies',
      'ui.confirms',
      'settings.manifest',
      'config.raw_read',
      'phone.maintenance_state',
      'library.status',
      'library.missing',
      'library.duplicates',
      'catalogue.inbox',
      'catalogue.review',
      'stations.roadmap',
      'player.routes',
    };
    if (reads.contains(method)) return false;
    return !(method.endsWith('.state') ||
        method.endsWith('.subscribe') ||
        method.endsWith('_sub'));
  }

  /// Something now waits for the phone ([why]): wake it when it is away.
  void _needPhone(String why) {
    if (_phoneInTouch) return;
    unawaited(
      waker.wakePhones(why: why).then((r) {
        if (r.values.contains('sent')) _note('Woke the phone ($why)');
      }),
    );
  }

  late final LinkWatch linkWatch = LinkWatch(
    LinkJournal(file: File('${home.root.path}/link_journal.jsonl')),
    tunnelStatus: () => remote.status(),
  );

  late final P2pHost remote = P2pHost(
    settings: settings,
    dispatch: _dispatch,
    log: _note,
    onChange: _changed,
    onPaired: (name, uid) {
      _notify('Phone paired', '$name (by QR code)');
      final key = keys.issue(name: name, uid: uid);
      _tookBack(uid, name);
      return {
        'token': key,
        'server_name': deviceName,
        if (home.catalogueOpen) 'device': home.sync.deviceUid,
      };
    },
    onRelayChanging: (relay) {
      for (final p in live.peers) {
        p.send({'t': 'p2p', 'relay': relay});
      }
    },
    libraryCandidates: p2pLibraries,
    deny: () => friends.deniedTunnelKeys,
    computers: _linkedComputers,
  );

  /// The household's computers this one lets in over the remote link (5.3):
  /// only as the server, and only those that hold a device key here.
  Set<String> _linkedComputers() {
    if (role != DeviceRole.server || !home.catalogueOpen) return const {};
    final paired = {
      for (final k in keys.list())
        if (k['kind'] == 'computer') k['uid'],
    };
    return {
      for (final d in householdDevices(home.catalogue))
        if (!d.isPhone && paired.contains(d.uid)) ?d.linkKey,
    };
  }

  /// A Companion's own way to the server when it isn't on this network.
  late final PeerLink peerLink = PeerLink(
    settings: settings,
    libraryCandidates: () => p2pLibraries ?? P2pHost.defaultCandidates(),
    log: _note,
  );

  Future<int?> _linkTo(String uid, List<String> addrs) async {
    if (!p2p || role == DeviceRole.server || !home.catalogueOpen) return null;
    final d = deviceRecord(home.catalogue, uid);
    if (d == null || !d.takesLinks) return null;
    return peerLink.open(d.remote!, relay: d.relay, addrs: addrs);
  }

  /// Friends (PLAN_FRIENDS F1): this computer's friend key and runtime.
  late final FriendsHost friends = FriendsHost(
    settings: settings,
    catalogue: _catalogueIfOpen,
    role: () => role,
    // A server signs nothing for friends, though it holds the key (5.3).
    householdKey: () =>
        role == DeviceRole.server ? null : downloadCredentials.key,
    libraryCandidates: () => p2pLibraries ?? P2pHost.defaultCandidates(),
    relay: () => remote.relay,
    log: log,
    onChange: () {
      _changed();
      // A message that came or went is on the phone now, not at the next
      // five-second look.
      _pokeOwnChanges();
      unawaited(remote.refreshGate());
    },
    // Friend notices (Together T5/T6): the phone tells first; this
    // Companion tells only while no phone is in touch, and a server never
    // does. The household's kinds switched off and muted friends stay quiet.
    onCard: (from, card) {
      final id = _friendNotice('song', from);
      if (id == null) return;
      _post(
        from,
        'Sent you ${card.song.artist.isEmpty ? card.song.title : '${card.song.title} · ${card.song.artist}'}',
        id,
      );
    },
    onText: (identity, from, text) {
      final id = _friendNotice('message', from, identity: identity);
      if (id == null) return;
      _post(from, text.text.split('\n').first, id);
    },
    onPreset: (from, p) {
      final id = _friendNotice('song', from);
      if (id == null) return;
      _post(
        from,
        'Sent you a preset: ${p.name} · ${p.kind == 'eq' ? 'EQ' : 'Punch'}',
        id,
      );
    },
    onShared: (from, title) {
      final id = _friendNotice('playlist', from);
      if (id == null) return;
      post(
        Notice(
          '$from shared a playlist',
          title,
          key: 'friend:shared',
          route: '#hub',
        ),
      );
    },
    onListenNote: (text) {
      if (role == DeviceRole.server) return;
      post(Notice('Listening along', text, route: '#hub'));
    },
  );

  /// The friend a notice from [name] is about, or null when it shouldn't
  /// be told here: a server, a phone in touch (it tells), [kind] switched
  /// off for the household, or the friend muted.
  String? _friendNotice(String kind, String name, {String? identity}) {
    if (role == DeviceRole.server || _phoneInTouch) return null;
    final store = friends.runtime?.store;
    if (store == null) return null;
    final id =
        identity ??
        store.friends
            .where((f) => f.isFriend && f.name == name)
            .map((f) => f.identity)
            .firstOrNull ??
        '';
    final n = store.notices;
    if (n.off.contains(kind) || n.muted.contains(id)) return null;
    return id;
  }

  /// One notification per friend chat: a newer one replaces it.
  void _post(String title, String body, String friend) => post(
    Notice(
      title,
      body,
      key: 'friend:$friend',
      route: friend.isEmpty ? '#hub' : '#hub/$friend',
    ),
  );

  /// The party queue's host (PLAN_FRIENDS F5); null on the server, which
  /// never plays. Its guest page is on the phone-facing port.
  PartyHost? get party => role == DeviceRole.server ? null : _party;
  late final PartyHost _party = PartyHost(
    CataloguePartyLibrary(_catalogueIfOpen),
    name: deviceName,
  )..onChange = _changed;

  /// The Hub's three tiles in the phone's words (core's hub lines).
  Map<String, Object?> _hubTiles() {
    final h = friends.hubFacts;
    final room = party?.room;
    return hubTilesJson(
      friends: h.friends,
      requests: friends.requests,
      unread: friends.chatUnread,
      lastName: h.lastName,
      last: h.last,
      jarvis: true,
      partyOn: room != null,
      guests: room == null
          ? 0
          : ((room.hostJson()['guests'] as List?) ?? const [])
                .where((g) => g is Map && g['here'] == true)
                .length,
    );
  }

  Map<String, Object?> _partyState() {
    final p = party;
    if (p == null) return {'can': false, 'on': false};
    return {'can': true, ...p.toJson()}..remove('svg');
  }

  final int beaconUdpPort;
  final int? beaconAnnouncePort;
  final List<String>? beaconTargets;
  final Duration beaconInterval;
  final int? dspJobs;
  final void Function(String)? log;

  int port;
  String pin;
  String token;
  final FeatureCache cache;
  final TransferQueue queue;
  late final Pool pool;
  late final AppUpdates updates;

  /// This Companion's own updates from GitHub (4.3); set by `maian serve`,
  /// which knows how it was started and how to quit.
  SelfUpdate? selfUpdate;
  late final AppBuilder builder;

  /// Why the phone isn't here (A7): what it said when it let go.
  late final PhoneAway away;
  late final _prepPool = Pool(3);

  /// The last lines logged, for the control page's Activity list.
  final logLines = <Map<String, Object?>>[];

  /// Log [m]: to [log] (the terminal / log file) and to the page.
  void note(String m) => _note(m);
  void _note(String m) {
    logLines.add({'at': DateTime.now().millisecondsSinceEpoch, 'text': m});
    if (logLines.length > 300) logLines.removeRange(0, logLines.length - 300);
    log?.call(m);
    _changed();
  }

  /// How long a phone is gone before that's said: a link that drops and
  /// comes back (Wi-Fi to remote, the screen going off) says nothing.
  Duration awayAfter = const Duration(minutes: 1);
  final _awayTimers = <String, Timer>{};
  final _saidAway = <String>{};

  void phoneWentAway(String device) {
    _awayTimers.remove(device)?.cancel();
    _awayTimers[device] = Timer(awayAfter, () {
      _awayTimers.remove(device);
      if (live.peers.any((p) => p.device == device)) return;
      _saidAway.add(device);
      post(
        Notice(
          'Phone',
          '$device went away',
          key: 'phone:$device',
          route: '#hub',
        ),
      );
    });
  }

  void phoneReturned(String device) {
    _awayTimers.remove(device)?.cancel();
    if (!_saidAway.remove(device)) return;
    post(
      Notice('Phone', '$device is back', key: 'phone:$device', route: '#hub'),
    );
  }

  /// A desktop notification ([notifier] in tests); off with the "notify"
  /// setting, and never on a server (PLAN_NOTIFICATIONS.md, server mode).
  void Function(String title, String body)? notifier;
  void notify(String title, String body) => _notify(title, body);

  void _notify(String title, String body) => post(Notice(title, body));

  /// The page's address, for a click on a notification ([UiServer] sets it).
  String? pageUrl;

  /// Whether this computer sends notifications at all.
  bool get notifies =>
      settings.notify &&
      role != DeviceRole.server &&
      (notifier != null || !headless);

  /// M6: notifications turned off for the Companion, as last heard; asked
  /// again at most every [_notifRecheck] while the page draws.
  DateTime _notifCheckedAt = DateTime(0);
  static const _notifRecheck = Duration(seconds: 30);
  static const _notifClosedKey = 'notifications_off_card_closed_for';

  /// Home's "Notifications are off" card: `{off, closed}`, or null where
  /// that can't be known (a server, tests, AppleScript's).
  Map<String, Object?>? notificationsState() {
    if (!notifies || notifier != null) return null;
    final os = HostOs.current;
    final now = DateTime.now();
    if (now.difference(_notifCheckedAt) >= _notifRecheck) {
      _notifCheckedAt = now;
      os.checkNotifications(_changed);
    }
    final allowed = os.notificationsAllowed;
    if (allowed == null) return null;
    return {
      'off': !allowed,
      'closed': settings.get(_notifClosedKey) == appVersion,
    };
  }

  /// The card's Close: kept until an update or the next missed message.
  void closeNotificationsCard() {
    settings.set(_notifClosedKey, appVersion);
    _changed();
  }

  /// The Companion's first run (PLAN_ONBOARDING C1): shown until this
  /// mark is saved, so installs from before 5.3.0 see it once too. A
  /// server has only its one question, how it syncs (5.3 H2), and only
  /// until that is answered: nobody sits at it.
  static const firstRunMark = '5.3';
  static const _firstRunKey = 'first_run_done';

  bool get firstRunDue =>
      settings.get(_firstRunKey) != firstRunMark &&
      (role != DeviceRole.server || !LibraryLayout.chosenIn(settings));

  /// Finished or skipped: the control page opens on Home from now on.
  void finishFirstRun() {
    settings.set(_firstRunKey, firstRunMark);
    _changed();
  }

  /// Buttons waiting to be pressed: their callbacks, until they lapse.
  final _buttons = <String, (void Function(), DateTime)>{};
  int _buttonSeq = 0;
  StreamSubscription<NoticeEvent>? _noticeEvents;

  /// Posts [n] ([NoticeKind]); [press] adds a button that runs a callback
  /// here, once, while the notification can still be showing.
  void post(Notice n, {(String, void Function())? press}) {
    if (!notifies || n.body.trim().isEmpty) return;
    if (press != null) {
      final now = DateTime.now();
      _buttons.removeWhere((_, b) => b.$2.isBefore(now));
      final id = 'srv:${++_buttonSeq}';
      final lasts = n.kind == NoticeKind.confirm
          ? n.timeout + const Duration(seconds: 30)
          : const Duration(minutes: 30);
      _buttons[id] = (press.$2, now.add(lasts));
      n = Notice(
        n.title,
        n.body,
        kind: n.kind,
        key: n.key,
        route: n.route,
        buttons: [...n.buttons, (id: id, label: press.$1)],
      );
    }
    if (notifier case final f?) return f(n.title, n.body);
    // Not seen: a closed "Notifications are off" card comes back.
    if (HostOs.current.notificationsAllowed == false &&
        settings.get(_notifClosedKey) != null) {
      settings.set(_notifClosedKey, null);
      _changed();
    }
    _noticeEvents ??= noticeEvents.stream.listen(_noticeEvent);
    HostOs.current.notify(n);
  }

  /// A click opens the page where the notice points; a button runs its
  /// callback.
  void _noticeEvent(NoticeEvent e) {
    final b = e.button;
    if (b == null) {
      if (pageUrl case final u?)
        unawaited(
          HostOs.current.openPage(
            '$u/${e.route}',
            bundle: SelfUpdate.bundleOf(Platform.resolvedExecutable),
            dataDir: '${home.root.path}/window',
          ),
        );
      return;
    }
    final f = _buttons.remove(b);
    if (f == null || f.$2.isBefore(DateTime.now())) return;
    try {
      f.$1();
    } catch (err) {
      _note('A notification button failed: $err');
    }
  }

  final clients = <String, ClientInfo>{};
  final offload = OffloadStats();
  List<Map<String, Object?>> received = [];
  int _prepDone = 0, _prepTotal = 0;
  String _prepTitle = '';
  final _prepCancels = <_Cancel>{};

  HttpServer? _http;
  Beacon? _beacon;

  /// Pauses pairing after wrong PINs. Swappable for tests.
  PinGuard pinGuard = PinGuard();
  int _batchReceived = 0;
  int _seq = 0;
  int _sleepHolders = 0;
  Process? _caffeinate;
  Timer? _tick;

  /// Fires when anything the UI shows has changed.
  final changes = StreamController<void>.broadcast();
  void changed() => _changed();

  void _changed() {
    if (live.up) waker.arrived();
    if (!changes.isClosed) changes.add(null);
  }

  /// Where tracks from the phone land (4.5): the folder marked "Downloads
  /// go here" (the receive-folder setting), else the first folder of this
  /// Mac, else `~/Music/MaiAn`. It is part of the library, so what lands
  /// there is scanned and joins its song.
  String get receiveDir =>
      settings.receiveDir ??
      locations.firstFolderRoot() ??
      home.defaultReceiveDir;

  /// The song of the phone's file at [phonePath], or null.
  String? _songOfPhonePath(String phonePath) {
    final r = home.catalogue.db.select(
      'SELECT s.uid FROM files f JOIN songs s ON s.id = f.song_id '
      "JOIN locations l ON l.id = f.location_id WHERE l.kind = 'phone' "
      'AND f.path = ? LIMIT 1',
      [phonePath],
    );
    return r.isEmpty ? null : r.first['uid'] as String;
  }

  // This Mac's own card on the Devices page: free space where received
  // tracks land, read at most once a minute.
  ({int free, int total})? _disk;
  DateTime _diskAt = DateTime(0);
  Future<Map<String, Object?>> _macInfo() async {
    final now = DateTime.now();
    if (now.difference(_diskAt) > const Duration(minutes: 1)) {
      _diskAt = now;
      final dir = Directory(receiveDir);
      _disk = await HostOs.current.diskSpace(
        dir.existsSync() ? dir.path : home.root.path,
      );
    }
    return {
      'os': HostOs.current.version(),
      'os_name': HostOs.current.name,
      'free': _disk?.free,
      'total': _disk?.total,
    };
  }

  /// Songs in the catalogue, counted at most once a minute.
  int _songCount() {
    final now = DateTime.now();
    if (now.difference(_songsAt) > const Duration(minutes: 1)) {
      _songsAt = now;
      _songs =
          home.catalogue.db.select('SELECT COUNT(*) AS n FROM songs').first['n']
              as int;
    }
    return _songs;
  }

  DateTime _songsAt = DateTime(0);
  int _songs = 0;

  /// The Devices page's refresh on this Mac's card: read the disk again now.
  void refreshMac() {
    _diskAt = DateTime(0);
    _changed();
  }

  /// The refresh on the phone's card: a live phone sends a fresh health
  /// report at once instead of at its next five-minute turn. Older phones
  /// ignore the poke.
  bool refreshPhone() {
    if (!live.up) return false;
    live.poke('health');
    return true;
  }

  bool get running => _http != null;

  /// The UDP port the discovery beacon is bound to (tests).
  int get beaconPort => _beacon?.boundPort ?? 0;

  static String _newPin() => '${Random.secure().nextInt(9000) + 1000}';
  static String _newToken() => List.generate(
    16,
    (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();

  // ── lifecycle ────────────────────────────────────────────────────────────

  Future<int> start() async {
    await _checkHostEngine();
    cache.load();
    queue.load();
    _loadReceived();
    _loadSent();
    if (phoneOn) await _listen();
    updates.start();
    // One-time migration on startup: turn any legacy hidden small copies into
    // real Opus 192 mirror files on the internal disk.
    if (home.catalogueOpen &&
        !quickMove.running &&
        (settings.get(QuickCopies.setting) == true ||
            (quick.dir.existsSync() &&
                quick.dir.listSync().any((e) => e is File)))) {
      quickMove.start();
    }
    // Keeps the UI's "seen 12 s ago" honest and ends a finished offload;
    // only while a control page is open.
    _tick = Timer.periodic(const Duration(seconds: 5), (_) {
      // An open socket is a phone that is here, heartbeat or not.
      for (final p in live.peers) {
        _seen(p.device, p.ip, deviceId: p.deviceId);
      }
      if (_ticks++ % 60 == 0 && home.catalogueOpen) locations.sawMounts();
      if (_ticks % 3 == 0) unawaited(_refreshGateway());
      _pokeOwnChanges();
      _peersWatch();
      _sayReach();
      _tickDownloads();
      final ended = health.tick();
      if (ended || changes.hasListener) _changed();
      unawaited(backups.tick());
      unawaited(hasher.tick().catchError((_) => false));
      unawaited(fileCheck.tick().catchError((_) {}));
      layout.tick();
      if (home.catalogueOpen) {
        if (!quickMove.running) quick.tick();
        copies.tick();
        quickMove.tick();
        unawaited(
          waiting.settle().catchError((Object e) {
            _note('Moving songs to the music drive: $e');
            return 0;
          }),
        );
      }
      unawaited(keepStandby());
      unawaited(sayRecord());
      if (++_friendTicks % 3 == 0) unawaited(friends.tick());
      if (party?.expired() == true) {
        _notify('The party is over', 'Its link no longer works');
      }
    });
    unawaited(sayRecord(force: true));
    downloadCredentials.onReseal = (from, to) =>
        unawaited(friends.reseal(from, to));
    unawaited(friends.tick());
    remote.onEvent = (e) {
      linkWatch.tunnelEvent(e);
      // 5.3 direct first: this computer's addresses changed (new public
      // address, other network): tell connected phones now, so a dial
      // after a drop goes straight to the new one. A type of its own, so
      // an older phone ignores it.
      if (e['kind'] == 'own.addrs') {
        unawaited(_refreshGateway(fresh: true));
        for (final p in live.peers) {
          p.send({
            't': 'p2p.addrs',
            'id': remote.id,
            'addrs': e['addrs'],
            'reach': ?p2pReach(remote.status()),
          });
        }
      }
    };
    linkWatch.onNetwork = ({required online}) {
      unawaited(friends.networkChanged(online: online));
      unawaited(_refreshGateway(fresh: true));
    };
    linkWatch.start();
    _watchNet();
    _watchPower();
    unawaited(keepStandby());
    return port;
  }

  // ── private vs public Wi-Fi (gateway MAC trust & auto-stealth) ───────────

  String? _gatewayMac;
  bool _lanExposed = false;
  Future<void>? _lanSync;

  /// Normalised hardware addresses of routers the user trusts as private LANs.
  Set<String> get trustedGateways {
    final raw = settings.get('trusted_gateways');
    return {
      if (raw is List)
        for (final x in raw)
          if (x is String && normalizeMac(x) != null) normalizeMac(x)!,
    };
  }

  bool get _hasPairedDevices => keys.list().isNotEmpty || remote.phone != null;

  bool get _captivePortal =>
      (remote.status()['net'] as Map?)?['captive_portal'] == true;

  /// Whether this computer is currently on a trusted private network (not a
  /// public/café Wi-Fi). Captive portals are never trusted.
  bool get lanTrusted {
    if (_captivePortal) return false;
    final mac = _gatewayMac;
    if (mac == null) return false;
    return trustedGateways.contains(mac);
  }

  /// Whether port [port] and discovery beacons should be open to the LAN.
  /// Unpaired machines stay discoverable for initial setup; paired machines
  /// open LAN HTTP and beacons only on trusted private routers.
  bool get _shouldExposeLan => !_hasPairedDevices || lanTrusted;

  Future<void> _refreshGateway({bool fresh = false}) async {
    final mac = await gatewayMac(fresh: fresh);
    if (mac != null &&
        settings.get('trusted_gateways') == null &&
        role == DeviceRole.server) {
      settings.set('trusted_gateways', [mac]);
    }
    final changed = mac != _gatewayMac;
    _gatewayMac = mac;
    await _syncLanExposure();
    if (changed) _changed();
  }

  Future<void> _syncLanExposure({bool rebind = true}) {
    final prev = _lanSync ?? Future<void>.value();
    final next = prev.then((_) => _doSyncLanExposure(rebind: rebind));
    _lanSync = next.catchError((_) {});
    return next;
  }

  Future<void> _doSyncLanExposure({required bool rebind}) async {
    final s = _http;
    if (s == null) return;
    final wantLan = _shouldExposeLan;
    if (rebind && wantLan != _lanExposed) {
      try {
        await s.close(force: true);
        final next = await HttpServer.bind(
          wantLan ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
          port,
        );
        next.autoCompress = false;
        _http = next;
        _lanExposed = wantLan;
        next.listen(_dispatch);
        _note(
          wantLan
              ? 'Network: private Wi-Fi (fast local link on)'
              : 'Network: public Wi-Fi (hidden on LAN, encrypted link only)',
        );
        _changed();
      } on SocketException catch (e) {
        _note('Could not update LAN exposure: $e');
      }
    }
    if (wantLan && beaconOn) {
      await _startBeacon();
    } else if (_beacon != null) {
      _beacon?.stop();
      _beacon = null;
    }
  }

  /// Marks the current router as private ([trusted] = true) or public
  /// ([trusted] = false), updates LAN exposure and tells connected phones.
  Future<bool> setNetworkTrusted(bool trusted, {bool rebind = true}) async {
    final mac = _gatewayMac ?? await gatewayMac(fresh: true);
    _gatewayMac = mac;
    if (mac == null) return false;
    final next = trustedGateways;
    trusted ? next.add(mac) : next.remove(mac);
    settings.set('trusted_gateways', next.toList()..sort());
    await _syncLanExposure(rebind: rebind);
    final lan = lanTrusted
        ? [
            for (final i in await localInterfaces(fresh: true))
              if (!i.vpn) i.ip,
          ]
        : const <String>[];
    for (final p in live.peers) {
      p.send({
        't': 'net.trust',
        'lan_trusted': lanTrusted,
        'lan_can_trust': _gatewayMac != null,
        'lan': lan,
      });
    }
    _changed();
    return true;
  }

  /// Open the phone-facing port (and the beacon, if on).
  Future<void> _listen() async {
    if (_http != null) return;
    _gatewayMac = await gatewayMac(fresh: true);
    if (_gatewayMac != null &&
        settings.get('trusted_gateways') == null &&
        role == DeviceRole.server) {
      settings.set('trusted_gateways', [_gatewayMac!]);
    }
    final expose = _shouldExposeLan;
    HttpServer? s;
    var p = port;
    for (var i = 0; i < 5 && s == null; i++, p++) {
      try {
        s = await HttpServer.bind(
          expose ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
          p,
        );
      } on SocketException {
        _note('Port $p is busy, trying ${p + 1}');
      }
    }
    if (s == null) throw StateError('No free port from $port to ${p - 1}');
    s.autoCompress = false;
    _http = s;
    _lanExposed = expose;
    port = s.port;
    s.listen(_dispatch);
    if (expose && beaconOn) await _startBeacon();
    if (usbOn) await _startUsb();
    if (p2p) unawaited(remote.start());
  }

  Future<void> _startUsb() async {
    if (!usb || _usb != null) return;
    final u = _usb = UsbLink(
      name: deviceName,
      port: () => port,
      onChange: _changed,
      log: _note,
    );
    await u.start();
  }

  Future<void> _stopUsb() async {
    final u = _usb;
    _usb = null;
    await u?.stop();
  }

  Future<void> _unlisten([String why = LiveLink.switchedOff]) async {
    await live.closeAll(why);
    await _stopUsb();
    if (p2p) await remote.stop();
    if (p2p) await peerLink.close();
    _beacon?.stop();
    _beacon = null;
    await _http?.close(force: true);
    _http = null;
    clients.clear();
  }

  Future<void> _startBeacon() async {
    if (_beacon != null) return;
    final b = Beacon(
      name: deviceName,
      port: port,
      udp: beaconUdpPort,
      announcePort: beaconAnnouncePort,
      interval: beaconInterval,
      targets: beaconTargets,
      role: () => role.name,
      log: log,
    );
    _beacon = b;
    await b.start();
  }

  int _friendTicks = 0;

  Future<void> stop() async {
    await friends.stop();
    for (final t in _awayTimers.values) {
      t.cancel();
    }
    _awayTimers.clear();
    unawaited(_noticeEvents?.cancel());
    _noticeEvents = null;
    selfUpdate?.stop();
    covers.flush();
    _tick?.cancel();
    _fillingEnd?.cancel();
    rounds.close();
    await _downloadRunner?.close();
    fetches.cancel();
    quick.stop();
    copies.stop();
    driveLooks.stopAll();
    quickMove.stop();
    _pagesEnd?.cancel();
    _endWithPages = null;
    _windowGone?.cancel();
    await _powerSub?.cancel();
    await _power?.close();
    await _netSub?.cancel();
    await _netWatch?.close();
    if (_soulseekMade) await _soulseek.close();
    if (_factsHere) {
      ownSongs.close();
      facts.close();
    }
    _edit?.close();
    _searchCovers?.close();
    linkWatch.stop();
    _unwatch?.cancel();
    updates.stop();
    locations.stop();
    await builder.close();
    await _unlisten(LiveLink.quit);
    _sleepHolders = 0;
    _caffeinate?.kill();
    _caffeinate = null;
    standby = false;
    _standby?.kill();
    _standby = null;
    await cache.close();
    await changes.close();
  }

  // ── background services, each switchable from the page ───────────────────

  /// The phone-facing server: off, the phone can't connect at all.
  bool get phoneOn => settings.get('svc_phone') != false;

  /// Whether the phone-facing port (where party guests come in) is open.
  bool get lanOpen => _http != null;

  /// The UDP beacon (every few seconds) that lets the phone find the Mac.
  bool get beaconOn => settings.get('svc_beacon') != false;

  /// The phone over a USB cable (Android Open Accessory, no USB debugging).
  bool get usbOn => settings.get('svc_usb') != false;

  /// Analysing tracks for the phone (ffmpeg, several cores).
  bool get offloadOn => settings.get('svc_offload') != false;

  /// Keeping the Mac awake while a job runs.
  bool get awakeOn => settings.get('svc_awake') != false;

  int get _workers => dspJobs ?? max(1, Platform.numberOfProcessors - 1);

  static const services = [
    'phone',
    'beacon',
    'usb',
    'offload',
    'awake',
    'watch',
    'stop_gradle',
  ];

  /// Turn a service on or off; throws [FormatException] for an unknown one.
  Future<void> setService(String name, bool on) async {
    String what;
    switch (name) {
      case 'phone':
        settings.set('svc_phone', on);
        on ? await _listen() : await _unlisten();
        what = on
            ? 'Phone connection on (port $port)'
            : 'Phone connection off: the phone can\'t reach this computer';
      case 'beacon':
        settings.set('svc_beacon', on);
        if (!on) {
          _beacon?.stop();
          _beacon = null;
        } else if (_http != null && _shouldExposeLan) {
          await _startBeacon();
        }
        what = on
            ? 'Discovery on'
            : 'Discovery off: a phone that knows this computer still connects';
      case 'usb':
        settings.set('svc_usb', on);
        if (!on) {
          await _stopUsb();
        } else if (_http != null) {
          await _startUsb();
        }
        what = on
            ? 'USB cable on: a phone plugged into this computer connects'
            : 'USB cable off: the phone is handed back as it was';
      case 'offload':
        settings.set('svc_offload', on);
        what = on ? 'Analysis for the phone on' : 'Analysis for the phone off';
      case 'awake':
        settings.set('svc_awake', on);
        if (!on) {
          _caffeinate?.kill();
          _caffeinate = null;
        }
        unawaited(keepStandby());
        what = on
            ? 'This computer is kept awake'
            : 'This computer may sleep, even during jobs';
      case 'watch':
        updates.setAuto(on);
        what = on ? 'Watching for new builds' : 'Not watching for new builds';
      case 'stop_gradle':
        builder.setOption('stop_gradle', on);
        what = on
            ? 'Gradle stops after each build'
            : 'Gradle stays running between builds (faster rebuilds)';
      default:
        throw FormatException('Unknown service $name');
    }
    _note(what);
  }

  /// One key per paired device (5.0 C.1).
  late final keys = DeviceKeys(settings);

  final DownloadCredentialVault? downloadCredentialVault;
  late final downloadCredentials = switch (downloadCredentialVault) {
    final vault? => DownloadCredentials(vault, catalogue: _catalogueIfOpen),
    null => DownloadCredentials.forHome(home.root, catalogue: _catalogueIfOpen),
  };

  Catalogue? _catalogueIfOpen() => home.catalogueOpen ? home.catalogue : null;

  /// The other computers in the household (5.0 C.2–C.3).
  late final Peers peers = Peers(
    settings: settings,
    keys: keys,
    engine: () => home.sync,
    myName: () => deviceName,
    myPort: () => port,
    linkProtocol: linkProtocol,
    myRole: () => role.name,
    // Where else a computer said it can be reached (5.0 D2.2).
    addrsOf: (uid) => home.catalogueOpen
        ? deviceRecord(home.catalogue, uid)?.addrs ?? const []
        : const [],
    linkTo: _linkTo,
    onPulled: (uid) => _syncAccepted(peers.byUid(uid)?.name ?? '', peer: uid),
    onAdded: (uid) {
      _tookBack(uid, '');
      joining.paired(uid);
    },
    onRefused: (_) => joining.meet(),
    onRound: _meetPeerKey,
    onStep: (p, s) =>
        s == null ? rounds.end(p.uid) : rounds.show(p.uid, s, hold: true),
    onChange: _changed,
    log: _note,
  );

  /// Paired once, known to all (5.3 H2).
  late final Joining joining = Joining(
    settings: settings,
    keys: keys,
    peers: peers,
    engine: () => home.catalogueOpen ? home.sync : null,
    onLetIn: (name, kind) {
      _notify(
        kind == 'phone' ? 'Phone added' : 'Computer added',
        '$name was paired with another of your computers',
      );
      _changed();
    },
    log: _note,
  );

  /// The device a request's key belongs to (5.0 C.1), if it has its own.
  Map<String, Object?>? _keyOf(HttpRequest req) {
    final auth = req.headers.value('authorization') ?? '';
    final k = auth.startsWith('Bearer ') ? auth.substring(7).trim() : '';
    return k.isEmpty ? null : keys.check(k);
  }

  /// This computer's best copy of a song, as it is on disk, for another
  /// computer getting it (5.0 D.2): `x-sha256` says the bytes when they are
  /// hashed, `x-file-name` its name.
  Future<void> _songFile(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final uid = req.uri.queryParameters['uid'] ?? '';
    final id = home.catalogue.songIdByUid(uid);
    final best = id == null ? null : playback.copies(id).firstOrNull;
    final path = best == null ? null : safePathAt(best.root!, best.path);
    if (path == null) {
      return _json(req, {'error': 'No file of that song here'}, 404);
    }
    final target =
        FormatProfile.tryParse(req.uri.queryParameters['format']) ??
        FormatProfile.original;
    final prepared = await _sendFormat(path, target, phone: false);
    final f = File(prepared.path);
    final int size;
    try {
      size = f.lengthSync();
    } on FileSystemException {
      return _json(req, {'error': 'No file of that song here'}, 404);
    }
    final r = req.response
      ..statusCode = 200
      ..headers.contentType = _audioType(f.path)
      ..headers.contentLength = size
      ..headers.set('x-file-name', Uri.encodeComponent(_copyName(path, f.path)))
      ..headers.set('x-copy-format', prepared.applied.wire);
    if (prepared.note case final note?) {
      r.headers.set('x-copy-note', Uri.encodeComponent(note));
    }
    final sha = best!.sha;
    // The hash is of the file as the last scan saw it: only said when the
    // size still agrees (the fetching side checks the bytes all the same).
    if (prepared.applied == FormatProfile.original &&
        sha != null &&
        best.size == size) {
      r.headers.set('x-sha256', sha);
    }
    try {
      await r.addStream(f.openRead());
    } catch (_) {
      // The other side went away.
    }
    await r.close();
  }

  /// Any part of one of this computer's files (5.0 D2.4), for a device that
  /// streams it: named by its hash (`sha=`) or by its location's id and
  /// its path there (`loc=&path=`, the name every device knows it by),
  /// with `Range` honoured, bytes as on disk; any paired key. Only files
  /// of this computer's own locations, inside their folder, are sent.
  Future<void> _fileRange(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    await _sendRange(
      req,
      req.uri.queryParameters,
      to: _keyOf(req)?['kind'] == 'computer'
          ? '${_keyOf(req)!['name'] ?? 'Computer'}'
          : _deviceOf(req),
    );
  }

  /// The answer to [_fileRange], for the device or app called [to]. An [app]
  /// of someone else's has no smaller copy to turn to and asks for a song in
  /// pieces: it waits for a drive that sleeps rather than get the start of
  /// one file and the end of another, and is sent the quick copy only while
  /// the drive is away.
  Future<void> _sendRange(
    HttpRequest req,
    Map<String, String> q, {
    required String to,
    bool app = false,
  }) async {
    // A quality this computer doesn't know is refused, not answered with
    // the original: the asker would take it for what it asked (5.3 Q2.1).
    final asked = q['as'], wants = variantFormat(asked);
    if (asked != null &&
        asked.isNotEmpty &&
        (wants == null || !(ffmpeg?.makes(wants) ?? true))) {
      return _json(req, {
        'error': "This computer doesn't know the quality \"$asked\"",
      }, 400);
    }
    final c = home.catalogueOpen
        ? ownFile(
            home.catalogue,
            here: home.sync.deviceUid,
            sha: q['sha'],
            loc: q['loc'],
            path: q['path'],
          )
        : null;
    final path = c?.root == null ? null : safePathAt(c!.root!, c.path);
    var f = path == null ? null : File(path);
    final wKey =
        'serve:${q['sha'] ?? '${q['loc']}/${q['path']}'}:${q['as'] ?? ''}:$to';
    final first = _rangeStart(req) == 0 && req.method != 'HEAD';
    // Its copy on this computer's own disk, for a listener: the music's drive
    // is left asleep, and may be unplugged (5.3).
    final near = c == null || q['bg'] == '1' ? null : _nearCopy(c);
    final asNear = near == null
        ? false
        : near.as == null
        ? wants == null || !_worth(c!, asked!, wants)
        : wants == near.as;
    // Else what is on the drive, when it answers: one that has to spin up
    // first takes many seconds, in which the smaller copy plays.
    if (!asNear && f != null && !await _answers(f, near != null && !app)) {
      f = null;
    }
    if (f == null && c != null && (near != null || _isAway(c))) {
      if (near == null || (wants == null && near.as != null && !app)) {
        return _json(req, {'error': _driveAway}, kFileAway);
      }
      f = near.file;
    }
    if (f == null) {
      final via = q['for'];
      if (via != null && via.isNotEmpty && via != home.sync.deviceUid) {
        return _fileRangeFor(req, via, q, wKey: wKey, to: to, first: first);
      }
      streamWatch.fail(wKey, 'no such file on this computer', {
        'song': (q['path'] ?? q['sha'] ?? '?').split('/').last,
        'from': deviceName,
        'to': to,
        'via': _routeWords(_from(req)),
      });
      return _json(req, {'error': 'No such file here'}, 404);
    }
    final conv = wants;
    final worth = conv != null && _worth(c!, asked!, conv);
    final songRow = home.catalogueOpen ? home.catalogue.song(c!.songId) : null;
    final rawTitle = (songRow?['title'] as String?)?.trim();
    final title = (rawTitle != null && rawTitle.isNotEmpty)
        ? rawTitle
        : _baseName(path!);
    final about = {
      'song': title,
      'from': deviceName,
      'to': to,
      'via': _routeWords(_from(req)),
      'quality': conv == null
          ? c!.label
          : '${conv.transferLabel} from ${c!.label}',
      if (q['bg'] == '1') 'for': 'fill',
    };
    if (first) streamWatch.start(wKey, about);
    // A smaller copy for a thin link (5.3 R7), or in the quality
    // a device keeps, for a fill (H3): converted once, served in parts like the file
    // itself, for a listener while it is being made. No hash: it isn't the
    // catalogue's file.
    LiteCopy? copy;
    var label = c.label;
    Future<void> cant(Object e) {
      _note('Couldn\'t convert "${_baseName(path!)}" for streaming: $e');
      streamWatch.fail(wKey, 'converting failed: $e');
      return _json(req, {
        'error': "This computer couldn't convert the song",
      }, 422);
    }

    if (conv != null) {
      final ff = ffmpeg;
      if (worth && asNear) {
        copy = LiteCopy.whole(near.file);
        label = conv.transferLabel;
      } else if (ff == null) {
        return _json(req, {
          'error': "This computer can't convert songs (ffmpeg isn't here)",
          'convert': false,
        }, 409);
      } else if (worth) {
        final from = f.path;
        // One made from the smaller copy isn't the one the file would give.
        final name = '${streamKey(c)}${f == near?.file ? '-away' : ''}';
        try {
          final sw = Stopwatch()..start();
          // A device filling itself can wait; a listener can't.
          if (q['bg'] == '1') {
            await songs.turn(atMost: const Duration(seconds: 10));
            copy = LiteCopy.whole(
              await _lite.get(name, from, ff.background, format: conv),
            );
          } else {
            final made = await songs.during(
              () => _lite.stream(name, from, ff, format: conv),
            );
            copy = made;
            // The part asked for; the rest comes as it is sent.
            final part = parseByteRange(
              req.headers.value(HttpHeaders.rangeHeader),
              made.size,
            );
            if (req.method != 'HEAD' && part != unsatisfiable) {
              await songs.during(
                () => made.upTo(part == null ? made.size : part.end + 1),
              );
            }
          }
          label = conv.transferLabel;
          if (sw.elapsedMilliseconds > 1000) {
            log?.call(
              'Made "$title" into $label for streaming: waited '
              '${(sw.elapsedMilliseconds / 1000).toStringAsFixed(1)} s',
            );
          }
        } catch (e) {
          return cant(e);
        }
      }
      req.response.headers.set('x-converted', q['as']!);
    }
    final served = copy?.file ?? (near != null && asNear ? near.file : f);
    final size = copy?.size ?? served.lengthSync();
    req.response.headers.set(
      'x-file-name',
      Uri.encodeComponent(_baseName(path!)),
    );
    if (copy == null && c.sha != null && c.size == size) {
      req.response.headers.set('x-sha256', c.sha!);
    }
    if (req.method == 'HEAD') {
      await MacPlayback.serve(req, served, size: size);
      return;
    }
    final key = _keyOf(req);
    final artist = songRow?['artist'] as String?;
    final id = StreamActivity.idFor(streamKey(c), _pairedId(key) ?? to);
    final sw = Stopwatch()..start();
    var sent = 0;
    Future<void> send() => MacPlayback.serve(
      req,
      served,
      size: size,
      onChunk: (bytes, durMs) {
        sent += bytes;
        streamActivity.record(
          id: id,
          song: title,
          artist: artist,
          from: deviceName,
          to: to,
          format: label,
          bytes: bytes,
          total: size,
          durationMs: durMs,
        );
        _streamChanged();
      },
    );
    q['bg'] == '1' ? await send() : await songs.during(send);
    if (sent > 0) streamWatch.part(wKey, sent, sw.elapsedMilliseconds);
    final r = _rangeEnd(req);
    if (r != null && r + 1 >= size) streamWatch.end(wKey);
  }

  /// [Peers.fetchRange], for the player and the fills: a computer whose
  /// music drive is away is asked for its smaller copies for a while.
  Future<({List<int> bytes, int total, String? sha})> _peerRange(
    Peer p, {
    String? sha,
    String? loc,
    String? path,
    required int start,
    required int end,
    String? as,
    bool background = false,
    void Function(int got, int of)? onBytes,
  }) async {
    try {
      return await peers.fetchRange(
        p,
        sha: sha,
        loc: loc,
        path: path,
        start: start,
        end: end,
        as: as,
        background: background,
        onBytes: onBytes,
      );
    } on PeerError catch (e) {
      if (e.status != kFileAway) rethrow;
      if (!background) playback.smaller.note(p.uid);
      throw StreamSmaller(e.message);
    }
  }

  /// Whether file [c] of this computer is worth making smaller as [as].
  static bool _worth(SongCopy c, String as, FormatProfile f) =>
      as == 'aac256' ? worthConverting(c) : copyAbove(c, f);

  /// Whether the drive with file [c] of this computer is away now.
  bool _isAway(SongCopy c) {
    final root = c.root;
    return root != null &&
        (locations.awayAt(root) || !Directory(root).existsSync());
  }

  /// Whether [f] is there and can be read. With [quick], a drive that
  /// doesn't answer at once counts as not yet: something else can play.
  Future<bool> _answers(File f, bool quick) async {
    if (!quick) return f.exists();
    Future<bool> read() async {
      try {
        final r = await f.open();
        try {
          await r.read(1);
        } finally {
          await r.close();
        }
        return true;
      } on FileSystemException {
        return false;
      }
    }

    return read().timeout(
      const Duration(milliseconds: 1500),
      onTimeout: () => false,
    );
  }

  /// Where a request's `Range: bytes=a-b` starts (0 without one).
  static int? _rangeStart(HttpRequest req) {
    final h = req.headers.value(HttpHeaders.rangeHeader);
    if (h == null) return 0;
    return int.tryParse(RegExp(r'bytes=(\d+)-').firstMatch(h)?[1] ?? '');
  }

  /// Where a request's `Range: bytes=a-b` ends, when it says.
  static int? _rangeEnd(HttpRequest req) {
    final h = req.headers.value(HttpHeaders.rangeHeader);
    if (h == null) return null;
    return int.tryParse(RegExp(r'bytes=\d+-(\d+)').firstMatch(h)?[1] ?? '');
  }

  /// A part of a file another household computer holds, fetched from it
  /// for a phone that reaches only this one (5.3 R6): away from home, one
  /// remote link reaches every computer's songs. [uid] is the holder.
  Future<void> _fileRangeFor(
    HttpRequest req,
    String uid,
    Map<String, String> q, {
    required String wKey,
    required String to,
    required bool first,
  }) async {
    if (_keyOf(req)?['kind'] != 'phone') {
      return _json(req, {'error': 'No such file here'}, 404);
    }
    Peer? p;
    for (final x in peers.all) {
      if (x.uid == uid) p = x;
    }
    if (p == null) {
      return _json(req, {'error': "This computer doesn't know that one"}, 404);
    }
    // Ranges as the phone asks them: start-end, both given.
    final m = RegExp(
      r'^bytes=(\d+)-(\d+)$',
    ).firstMatch(req.headers.value(HttpHeaders.rangeHeader)?.trim() ?? '');
    final start = m == null ? 0 : int.parse(m[1]!);
    var end = m == null ? maxRangeBytes - 1 : int.parse(m[2]!);
    if (end < start) return _json(req, {'error': 'Bad range'}, 416);
    if (end - start + 1 > maxRangeBytes) end = start + maxRangeBytes - 1;
    final as = variantFormat(q['as']) == null ? null : q['as'];
    if (first) {
      streamWatch.start(wKey, {
        'song': (q['path'] ?? q['sha'] ?? '?').split('/').last,
        'from': '${p.name} via $deviceName',
        'to': to,
        'via': _routeWords(_from(req)),
        'quality': ?as,
      });
    }
    final sw = Stopwatch()..start();
    try {
      final r = await peers.fetchRange(
        p,
        sha: q['sha'],
        loc: q['loc'],
        path: q['path'],
        start: start,
        end: end,
        as: as,
        background: q['bg'] == '1',
      );
      final res = req.response
        ..statusCode = HttpStatus.partialContent
        ..headers.contentType = ContentType.binary
        ..headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-${start + r.bytes.length - 1}/${r.total}',
        )
        ..headers.set('x-via', Uri.encodeComponent(p.name));
      if (as != null) res.headers.set('x-converted', as);
      if (as == null && r.sha != null) res.headers.set('x-sha256', r.sha!);
      res.contentLength = r.bytes.length;
      if (req.method != 'HEAD') res.add(r.bytes);
      await res.close();
      streamWatch.part(wKey, r.bytes.length, sw.elapsedMilliseconds);
      if (start + r.bytes.length >= r.total) streamWatch.end(wKey);
    } on PeerError catch (e) {
      streamWatch.fail(wKey, '${p.name}: ${e.message}');
      if (e.status == 409) {
        return _json(req, {'error': e.message, 'convert': false}, 409);
      }
      if (e.status case final int no when no == 422 || no == kFileAway) {
        return _json(req, {'error': e.message}, no);
      }
      return _json(req, {
        'error': e.linkLost ? "${p.name} isn't reachable from here" : '$e',
      }, e.linkLost ? 502 : 404);
    }
  }

  /// The household as this computer sees it, for a paired phone's Network
  /// screen (5.0 C2.3): itself, the other computers, and the phones.
  /// The phone searching and downloading through this Mac's Soulseek
  /// while this Mac is online on it (5.2 F9, D23): `{method, params}`.
  Future<void> _soulseekForPhone(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    if (_keyOf(req)?['kind'] != 'phone') {
      await req.drain<void>().timeout(const Duration(seconds: 5));
      return _json(req, {'error': 'A paired phone is required'}, 401);
    }
    final body = await _readJson(req).timeout(const Duration(seconds: 5));
    final method = body?['method'];
    final params = body?['params'];
    if (method is! String || (params != null && params is! Map)) {
      return _json(req, {'error': 'Bad request'}, 400);
    }
    final r = await _soulseekRpc.callForPhone(method, {
      for (final e in ((params as Map?) ?? const {}).entries)
        '${e.key}': e.value,
    });
    return _json(
      req,
      r.ok ? r.data ?? const {} : {'error': r.error, 'code': r.code},
      r.httpStatus,
    );
  }

  Future<void> _network(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final key = _keyOf(req);
    final requester = _pairedId(key) ?? 'name:${_deviceOf(req)}';
    if (req.headers.value('x-device-name') != null &&
        key?['kind'] != 'computer') {
      _seen(_deviceOf(req), _from(req), req: req);
    }
    final now = DateTime.now();
    final mac = await _macInfo();
    final phones = <String, Map<String, Object?>>{};
    for (final c in clients.values) {
      final ago = now.difference(c.lastSeen).inSeconds;
      phones[c.id] = {
        'name': c.name,
        'self': c.id == requester,
        'online': ago < 90,
        'ago': ago,
        'via': c.ip == 'remote'
            ? 'remote'
            : (c.ip == '127.0.0.1' || c.ip == '::1')
            ? 'cable'
            : 'wifi',
        'rtt': c.rtt,
        'cache': c.streamCache,
        'app_version': c.appVersion,
      };
    }
    for (final d in keys.list()) {
      if (d['kind'] == 'computer') continue;
      final name = '${d['name']}';
      final id = _pairedId(d)!;
      final phone = phones.putIfAbsent(
        id,
        () => {'name': name, 'online': false, 'self': id == requester},
      );
      phone['seen'] = d['seen'];
      if (home.catalogueOpen) {
        final uid = (d['uid'] as String?) ?? _phoneUid(name);
        if (uid != null && uid.isNotEmpty) {
          phone['keep_format'] = keepFormatFor(home.catalogue, uid).wire;
        }
      }
    }
    if (home.catalogueOpen) {
      for (final p in phones.values) {
        if (p['keep_format'] == null && p['name'] is String) {
          final uid = _phoneUid(p['name']! as String);
          if (uid != null) {
            p['keep_format'] = keepFormatFor(home.catalogue, uid).wire;
          }
        }
      }
    }
    final myCache = await playback.streamUsage();
    await _json(req, {
      'me': {
        'name': deviceName,
        'uid': ?(home.catalogueOpen ? home.sync.deviceUid : null),
        'os': HostOs.current.name,
        'role': role.name,
        'keep_format': layout.format.wire,
        'songs': home.catalogueOpen ? _songCount() : null,
        'free': mac['free'],
        'cache': myCache,
        'cache_limit': playback.streamLimit,
      },
      'computers': [
        for (final p in peers.all)
          {
            'name': p.name,
            'uid': p.uid,
            'role': p.role.name,
            if (home.catalogueOpen)
              'keep_format': keepFormatFor(home.catalogue, p.uid).wire,
            'online':
                p.lastError == null &&
                p.lastSync != null &&
                now.difference(p.lastSync!) < const Duration(minutes: 11),
            'error': p.lastError,
            'rtt': p.rtt,
            'songs': p.songs,
            'free': p.free,
            'cache': p.cache,
            'os': p.os,
          },
      ],
      'phones': phones.values.toList(),
      'streams': [for (final s in streamActivity.active()) s.toJson()],
      // Every device's record (5.0 D2.2): what the catalogue knows of the
      // household, keys never among it.
      if (home.catalogueOpen)
        'devices': [
          for (final d in householdDevices(home.catalogue))
            if (!_isHidden(d)) d.toJson(),
        ],
      // 5.1 N4: the same household as a graph.
      'graph': ?networkGraph(),
      if (key?['kind'] == 'phone') 'can_hide': true,
    });
  }

  // ── The household as a graph (5.1 N4) ──

  /// Each device's vector as it last pulled from here, by catalogue id.
  /// Kept over a restart, or the sync line forgets when anyone last synced.
  late final Map<String, (Map<String, int>, DateTime)> _pulled = _readPulled();
  File get _pulledFile => File('${home.root.path}/last_pulls.json');
  DateTime _pulledSaved = DateTime(0);

  Map<String, (Map<String, int>, DateTime)> _readPulled() {
    try {
      final raw = jsonDecode(_pulledFile.readAsStringSync()) as Map;
      return {
        for (final e in raw.entries)
          '${e.key}': (
            Map<String, int>.from((e.value as Map)['v'] as Map),
            DateTime.fromMillisecondsSinceEpoch(e.value['at'] as int),
          ),
      };
    } catch (_) {
      return {}; // none yet, or not readable: the next pull says it again
    }
  }

  void _savePulled() {
    _pulledSaved = DateTime.now();
    try {
      atomicWrite(
        _pulledFile,
        jsonEncode({
          for (final e in _pulled.entries)
            e.key: {'v': e.value.$1, 'at': e.value.$2.millisecondsSinceEpoch},
        }),
      );
    } catch (_) {} // only what the page says of the last sync
  }

  /// The sync rounds going on, as the graph shows them.
  late final rounds = SyncRounds(onChange: _changed);

  /// When a sync was last asked for: the devices that come for it are seen
  /// to compare, not only to bring or take something.
  DateTime _syncAsked = DateTime(0);
  bool get _justAsked =>
      DateTime.now().difference(_syncAsked) < const Duration(seconds: 12);

  /// The user asked for a sync ("Sync now" on the page, or on the phone
  /// [from]): this computer does a round with each of the others and tells
  /// the phones to come for theirs, a sleeping one woken for it. Says how it
  /// went, in words.
  Future<String> syncEverything({String? from}) async {
    _syncAsked = DateTime.now();
    rounds.ask();
    var got = 0, sent = 0, there = 0;
    final missed = <String>[];
    Future<void> phone(String name) async {
      final r = await rounds.settled(name, max: const Duration(seconds: 10));
      if (r == null) return missed.add(name);
      there++;
      got += r.sent;
      sent += r.got;
    }

    Future<void> phones() async {
      if (live.up) {
        live.poke('library', except: from);
      } else if (waker.anyWakeable) {
        const max = Duration(seconds: 12);
        // One that just woke comes by itself.
        if (await phoneBack('a sync was asked for', max: max) == null) {
          return missed.add('the phone');
        }
        _syncAsked = DateTime.now();
      }
      await Future.wait([
        for (final n in {for (final p in live.peers) p.device})
          if (n != from) phone(n),
      ]);
    }

    Future<void> computer(Peer p) async {
      final r = await peers.syncOne(p);
      if (r == null) return missed.add(p.name);
      there++;
      got += r.pulled;
      sent += r.pushed;
    }

    await Future.wait([
      phones(),
      for (final p in List.of(peers.all)) computer(p),
    ]);
    final gone = missed.isEmpty
        ? null
        : 'Couldn’t reach ${missed.join(' or ')}';
    if (there == 0) return gone ?? 'No other device is connected';
    final said = SyncReport(
      peer: '',
      peerName: '',
      pulled: got,
      pushed: sent,
      complete: true,
    ).said;
    return gone == null ? said : '$said. $gone';
  }

  void _notePull(String? uid, String name, Map vector) {
    uid ??= _phoneUid(name);
    if (uid == null) return;
    final seen = {
      for (final e in vector.entries)
        if (e.value is num) '${e.key}': (e.value as num).toInt(),
    };
    final was = _pulled[uid]?.$1;
    _pulled[uid] = (seen, DateTime.now());
    // Pulls come often and mostly say the same.
    final same =
        was != null &&
        was.length == seen.length &&
        seen.entries.every((e) => was[e.key] == e.value);
    if (!same ||
        DateTime.now().difference(_pulledSaved) > const Duration(minutes: 1)) {
      _savePulled();
    }
  }

  /// The catalogue id of the phone called [name], from its record.
  String? _phoneUid(String name) {
    if (!home.catalogueOpen) return null;
    return _phonesByName(householdDevices(home.catalogue))[name];
  }

  /// Phones by name, for what only knows a name (a QR pairing, a stream).
  /// Of several with one name the one seen last: a phone set up again
  /// leaves its old record behind.
  static Map<String, String> _phonesByName(List<DeviceRecord> devices) => {
    for (final d
        in devices.where((d) => d.isPhone).toList()..sort(
          (a, b) => (a.seen?.millisecondsSinceEpoch ?? 0).compareTo(
            b.seen?.millisecondsSinceEpoch ?? 0,
          ),
        ))
      d.name: d.uid,
  };

  MusicSpread? _music;
  DateTime _musicAt = DateTime(0);

  /// The graph's memory (PLAN_5.3_HUB_POLISH H2): looks, the way each
  /// down device was last up, and what just happened, for the page and
  /// the phone alike.
  final _graphTimeline = GraphTimeline();

  /// The household from this computer: [NetworkGraph]'s JSON, or null
  /// before the catalogue is open. [w] × [h]: the size it is drawn at.
  Map<String, Object?>? networkGraph({double? w, double? h}) {
    if (!home.catalogueOpen) return null;
    final cat = home.catalogue;
    final here = home.sync.deviceUid;
    final now = DateTime.now();
    final devices = householdDevices(cat);
    final byName = _phonesByName(devices);
    final links = <LinkFact>[];
    final extra = <DeviceRecord>[];
    final tunnel = remote.status();
    final sel = (tunnel['path'] is Map
        ? tunnel['path'] as Map
        : null)?['selected'];
    final phoneIds = {
      for (final d in devices)
        if (d.isPhone) 'uid:${d.uid}': d.uid,
    };
    // In use, so never hidden. A name alone means the phone seen last.
    final busy = <String>{};
    void protect(String? id, String name) {
      if (phoneIds[id] ?? byName[name] case final uid?) busy.add(uid);
    }

    for (final p in live.peers) {
      protect(p.deviceId, p.device);
    }
    for (final c in clients.values) {
      final bound = phoneIds[c.id];
      final uid = bound ?? byName[c.name] ?? 'phone:${c.name}';
      if (bound == null && !byName.containsKey(c.name)) {
        extra.add(
          DeviceRecord(
            uid: uid,
            name: c.name,
            kind: 'phone',
            role: DeviceRole.phone,
          ),
        );
      }
      final livePeer = live.peers
          .where(
            (p) =>
                p.deviceId == c.id ||
                (p.deviceId == null && p.device == c.name),
          )
          .firstOrNull;
      final ago = now.difference(c.lastSeen);
      final up = livePeer != null || ago < const Duration(seconds: 90);
      if (up || ago < _quiet) protect(c.id, c.name);
      final ip = livePeer?.ip ?? c.ip;
      final LinkPath path;
      if (!up) {
        path = LinkPath.none;
      } else if (ip == '127.0.0.1' || ip == '::1') {
        path = LinkPath.cable;
      } else if (ip == 'remote') {
        path = sel is Map && sel['kind'] != 'relay'
            ? LinkPath.direct
            : LinkPath.relay;
      } else {
        path = LinkPath.lan;
      }
      final tunnelRtt = sel is Map && sel['rtt_ms'] is num
          ? (sel['rtt_ms'] as num).toDouble()
          : null;
      links.add(
        LinkFact(
          uid,
          path: path,
          rttMs: ip == 'remote'
              ? tunnelRtt ?? c.rtt?.toDouble()
              : c.rtt?.toDouble(),
          relay: path == LinkPath.relay
              ? _relayHost(
                  sel is Map && sel['addr'] != null
                      ? '${sel['addr']}'
                      : tunnel['home_relay'] as String?,
                )
              : null,
          how: ip == 'remote' ? remoteDialLine : null,
          seen: c.lastSeen,
        ),
      );
    }
    for (final p in peers.all) {
      final on =
          p.lastError == null &&
          p.lastSync != null &&
          now.difference(p.lastSync!) < const Duration(minutes: 11);
      links.add(
        LinkFact(
          p.uid,
          path: on ? LinkPath.lan : LinkPath.none,
          rttMs: p.rtt?.toDouble(),
          seen: p.lastSync,
        ),
      );
    }
    // Who can be woken: phones whose key holds a ticket, and the phone on
    // the shared key (the last one that connected).
    final paired = keys.list();
    for (final key in paired) {
      final at = DateTime.tryParse('${key['seen']}');
      if (key['kind'] != 'phone' ||
          key['wakeable'] == true ||
          at == null ||
          now.difference(at) < _quiet) {
        protect(_pairedId(key), '${key['name']}');
      }
    }
    if (keys.wakeOf(DeviceKeys.sharedId) != null) {
      protect(null, settings.lastClient);
    }
    final wakeable = <String>{
      for (final d in paired)
        if (d['wakeable'] == true && d['uid'] is String) d['uid'] as String,
      if (keys.wakeOf(DeviceKeys.sharedId) != null)
        ?byName[settings.lastClient],
    };
    double? rateOf(Map<String, Object?> m, String bytes) {
      final at = m['at'], n = m[bytes];
      if (at is! int || n is! int) return null;
      final secs = (now.millisecondsSinceEpoch - at) / 1000;
      return secs > 0.5 ? n / secs : null;
    }

    final phoneUid = byName[_activeDevice() ?? settings.lastClient];
    final flows = <Flow>[
      for (final st in streamActivity.active())
        if ((st.to == deviceName
                ? _uidNamed(devices, st.from)
                : _uidNamed(devices, st.to))
            case final uid?)
          Flow(
            uid,
            what: 'stream',
            toThem: st.from == deviceName,
            bytesPerSecond: st.rate.toDouble(),
            label: st.song,
          ),
      if (phoneUid != null)
        for (final m in streaming.values)
          if (m['done'] != true)
            Flow(
              phoneUid,
              what: 'transfer',
              toThem: true,
              bytesPerSecond: rateOf(m, 'sent'),
            ),
      if (incoming case final m? when byName[m['from']] != null)
        Flow(
          byName[m['from']]!,
          what: 'transfer',
          toThem: false,
          bytesPerSecond: rateOf(m, 'bytes'),
          label: m['name'] as String?,
        ),
    ];
    if (_music == null ||
        now.difference(_musicAt) > const Duration(seconds: 30)) {
      _music = musicSpread(cat);
      _musicAt = now;
    }
    // Round 2 D4: a sync round shows as a sync flow, the way it goes.
    flows.addAll(rounds.flows());
    for (final flow in flows) {
      busy.add(flow.uid);
    }
    for (final e in _pulled.entries) {
      if (now.difference(e.value.$2) < _quiet) busy.add(e.key);
    }
    // Only this computer's graph changes. A fresh announcement has a new
    // seen time, so even a copy relayed by another computer brings it back.
    final offers = <String, int>{};
    final hidden = <String>{};
    for (final d in devices) {
      final uid = d.uid, seen = d.seen;
      if (!d.isPhone ||
          d.kind != 'phone' ||
          uid == here ||
          !_catalogueId.hasMatch(uid) ||
          d.name.trim().isEmpty ||
          seen == null ||
          seen.millisecondsSinceEpoch <= 0 ||
          now.difference(seen) < _quiet ||
          busy.contains(uid) ||
          peers.byUid(uid) != null) {
        continue;
      }
      final stamp = seen.millisecondsSinceEpoch;
      if (_isHidden(d)) {
        hidden.add(uid);
      } else {
        offers[uid] = stamp;
      }
    }
    final graph = buildGraph(
      here: here,
      devices: devices.where((d) => !hidden.contains(d.uid)).toList(),
      extra: extra,
      links: links,
      flows: flows,
      wakeable: wakeable,
      music: _music,
      sync: {
        for (final e in _pulled.entries)
          e.key: (behind: changesNotSeen(cat, e.value.$1), at: e.value.$2),
      },
    ).toJson();
    for (final node in graph['nodes'] as List) {
      if (offers[node['uid']] case final stamp?) node['hide_seen'] = stamp;
    }
    _placeNodes(graph, tunnel);
    return withLayout(_graphTimeline.feed(graph), w: w, h: h)
      ..['regions'] = regions.toJson();
  }

  /// Each device's region, from the internet address it is reached at. One
  /// on this network is where this computer is; one behind a relay is known
  /// only if it said its address.
  void _placeNodes(Map<String, Object?> graph, Map<String, Object?> tunnel) {
    if (!regions.ready) return;
    Region? at(Map<String, Object?> status) {
      final path = status['path'];
      final sel = path is Map ? path['selected'] : null;
      final said = status['peer_addrs'];
      for (final a in [
        if (sel is Map && sel['kind'] != 'relay') sel['addr'],
        if (said is List) ...said,
      ]) {
        if (regions.of(hostOf(a)) case final r?) return r;
      }
      return null;
    }

    Region? mine;
    for (final status in [tunnel, peerLink.status]) {
      final net = status['net'];
      if (net is! Map) continue;
      mine ??=
          regions.of(hostOf(net['global_v4'])) ??
          regions.of(hostOf(net['global_v6']));
    }
    final paths = {
      for (final e in graph['edges'] as List) e['b']: e['path'] as String,
    };
    for (final n in graph['nodes'] as List) {
      final uid = '${n['uid']}', path = paths[uid];
      final region = n['here'] == true || path == 'cable'
          ? mine
          : peers.byUid(uid)?.via != null
          ? at(peerLink.status)
          : path == 'lan'
          ? mine
          : path == 'direct' || path == 'relay'
          ? at(tunnel)
          : null;
      if (region != null) n['place'] = region.label;
    }
  }

  /// Hidden from the Hub here, and not heard of since.
  bool _isHidden(DeviceRecord d) =>
      d.seen != null &&
      settings.get('hub_hidden_${d.uid}') == d.seen!.millisecondsSinceEpoch;

  static const _quiet = Duration(days: 7);
  static final _catalogueId = RegExp(r'^[0-9a-f]{32}$');

  /// Both Hub menus submit the exact record they showed. Rebuild without
  /// the 30-second music cache and check again synchronously before saving.
  bool hideHubPhone(Map<String, Object?> body) {
    final uid = body['uid'], seen = body['seen'];
    if (!home.catalogueOpen ||
        body['here'] != home.sync.deviceUid ||
        uid is! String ||
        seen is! int) {
      return false;
    }
    _music = null;
    final nodes = networkGraph()!['nodes'] as List;
    if (!nodes.any(
      (n) =>
          n['uid'] == uid &&
          n['name'] == body['name'] &&
          n['songs'] == body['songs'] &&
          n['hide_seen'] == seen,
    )) {
      return false;
    }
    settings.set('hub_hidden_$uid', seen);
    _changed();
    return true;
  }

  Future<void> _hideHubPhone(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    final key = _keyOf(req);
    if (key?['kind'] != 'phone') {
      return _json(req, {'error': 'Pair this phone first'}, 403);
    }
    if (body == null ||
        body['uid'] == key?['uid'] ||
        body['self'] is! String ||
        !_catalogueId.hasMatch(body['self'] as String) ||
        body['uid'] == body['self'] ||
        !hideHubPhone(body)) {
      return _json(req, {'error': 'Device changed. Check the Hub again.'}, 409);
    }
    await _json(req, {'graph': networkGraph()});
  }

  /// `Relay(https://euc1-1.relay.n0.iroh.link./)` → `euc1-1.relay.n0.iroh.link`.
  static String? _relayHost(String? s) {
    if (s == null) return null;
    final m = RegExp(r'https?://([^/\s)]+)').firstMatch(s);
    final host = m?.group(1) ?? s;
    return host.endsWith('.') ? host.substring(0, host.length - 1) : host;
  }

  static String? _uidNamed(List<DeviceRecord> devices, String name) {
    final phone = _phonesByName(devices)[name];
    if (phone != null) return phone;
    for (final d in devices) {
      if (d.name == name) return d.uid;
    }
    return null;
  }

  /// A new server's two questions, answered on the phone ([ServerSetup]).
  late final setup = ServerSetup(this);

  Future<void> _setup(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    if (req.method == 'POST') {
      final body = await _readJson(req);
      if (body == null) return _json(req, {'error': 'Nothing chosen'}, 400);
      try {
        await setup.answer(body);
      } on ArgumentError catch (e) {
        return _json(req, {'error': '${e.message}'}, 400);
      } on StateError catch (e) {
        return _json(req, {'error': e.message}, 409);
      }
    }
    await _json(req, await setup.toJson());
  }

  /// Another computer sets this one's role (5.0 D2.2: the page's Network
  /// switches the role of any computer in the household).
  Future<void> _setRoleFromPeer(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final me = _keyOf(req);
    if (me == null || me['kind'] != 'computer') {
      return _json(req, {'error': 'Only a computer of the household'}, 403);
    }
    final r = (await _readJson(req))?['role'];
    if (r != 'companion' && r != 'server') {
      return _json(req, {'error': 'Pick a Companion or the server'}, 400);
    }
    try {
      role = DeviceRole.parse(r);
      // The server never plays, so it hosts no party.
      if (role == DeviceRole.server) _party.stop();
    } on StateError catch (e) {
      return _json(req, {'error': e.message}, 409);
    }
    await _json(req, {'role': role.name});
  }

  /// The phone plays on this computer, or controls what plays here (5.0
  /// D2.9): its command goes to the page's player in the tab opened last.
  Future<void> _playerCmd(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    if (role == DeviceRole.server) {
      return _json(req, {'error': serverNoPlay}, 409);
    }
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Nothing asked'}, 400);
    try {
      switch (body['op']) {
        case 'quality':
          // The pick is this computer's own, as if made on its page.
          final v = body['quality'];
          final f = v == null ? null : StreamQuality.pickOf(v);
          if (v != null && f == null) {
            throw const FormatException('That isn\'t a streaming quality');
          }
          if (pagePlayer.open) setStreamPick(f);
          pagePlayer.send({'op': 'quality'});
        case 'copy':
          final copies = _playerChoices()?['copies'] as List? ?? const [];
          pagePlayer.send({
            'op': 'copy',
            'ref': pagePlayer.said?['path'],
            'copy': copies.cast<Map<String, Object?>>().firstWhere(
              (c) =>
                  c['loc'] == body['loc'] &&
                  c['path'] == body['path'] &&
                  c['why'] == null,
              orElse: () =>
                  throw const FormatException('That copy can\'t play now'),
            ),
          });
        default:
          pagePlayer.send(body);
      }
    } on FormatException catch (e) {
      return _json(req, {'error': e.message}, 400);
    } on StateError {
      return _json(req, {
        'error': 'Open Mai An on $deviceName to play there',
      }, 409);
    }
    if (body['op'] == 'play_paths') _note('Playing here from the phone');
    await _json(req, {'ok': true});
  }

  /// The other computer's half of pairing (5.0 C.2): it gives its key and
  /// port; it is reached where this request came from.
  Future<void> _peerAdd(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final me = _keyOf(req);
    if (me == null || me['kind'] != 'computer') {
      return _json(req, {'error': 'Only a computer pairs as one'}, 403);
    }
    final body = await _readJson(req);
    final key = body?['key'], uid = body?['device'];
    if (key is! String || uid is! String || uid != me['uid']) {
      return _json(req, {'error': 'Not a pairing'}, 400);
    }
    peers.accept(
      uid: uid,
      name: '${body!['name'] ?? me['name']}',
      host: req.connectionInfo?.remoteAddress.address ?? '',
      port: (body['port'] as num?)?.toInt() ?? defaultPort,
      key: key,
      role: DeviceRole.parse(body['role']),
    );
    _notify('Computer paired', '${me['name']}');
    await _json(req, {'status': 'ok'});
  }

  /// Revoke every paired device: new shared token, no device keys, new PIN.
  void resetPairing() {
    token = _newToken();
    settings.set('token', token);
    keys.removeAll();
    peers.removeAll();
    joining.reset();
    friends.forgetOtherDevices();
    settings.set('last_client', null);
    away.back();
    clients.clear();
    unawaited(remote.forget());
    // The sockets were opened with the old token.
    unawaited(live.closeAll('Pairing reset'));
    rotatePin();
  }

  /// A new PIN, asked for here: pairing is open again too.
  void rotatePin() {
    pin = _newPin();
    pinGuard.reset();
    _changed();
  }

  // ── sleep lock ───────────────────────────────────────────────────────────

  /// Keeps the Mac awake while a job runs. Reference-counted: the first job
  /// to finish must not let the Mac sleep under the others.
  Future<T> awake<T>(Future<T> Function() job) async {
    _sleepHolders++;
    if (awakeOn && _caffeinate == null) {
      _caffeinate = await HostOs.current.stayAwake();
    }
    try {
      return await job();
    } finally {
      if (--_sleepHolders <= 0) {
        _sleepHolders = 0;
        _caffeinate?.kill();
        _caffeinate = null;
      }
    }
  }

  /// Whether this may hold the computer awake as a server (the real `serve`
  /// does; tests only when they say so).
  bool standby = false;
  Process? _standby;
  bool _standbyBusy = false;
  DateTime _standbyNext = DateTime(0);

  /// A server answers at any hour (5.3): the computer stays awake for as
  /// long as it is one and on mains power. Asked every few seconds; a
  /// refusal is asked again after five minutes.
  Future<void> keepStandby() async {
    if (_standbyBusy) return;
    final want =
        standby &&
        role == DeviceRole.server &&
        awakeOn &&
        HostOs.current.onMains;
    if (!want) {
      _standby?.kill();
      _standby = null;
      return;
    }
    if (_standby != null || DateTime.now().isBefore(_standbyNext)) return;
    _standbyBusy = true;
    try {
      final p = _standby = await HostOs.current.standAwake();
      if (p == null) {
        _standbyNext = DateTime.now().add(const Duration(minutes: 5));
      } else {
        unawaited(
          p.exitCode.then((_) {
            if (!identical(_standby, p)) return;
            _standby = null;
            _standbyNext = DateTime.now().add(const Duration(minutes: 5));
          }),
        );
      }
    } finally {
      _standbyBusy = false;
    }
    _changed();
  }

  // ── request plumbing ─────────────────────────────────────────────────────

  /// The control page for other devices (5.0 B2), set by the page server
  /// while that is on: everything on this port outside `/api/v1/` goes to
  /// it, behind its own sign-in.
  Future<void> Function(HttpRequest)? pageHandler;

  /// Who may open the page from another device (5.0 B2).
  late final pageAccess = PageAccess(home.pageSessionsFile);

  // ── other music apps (Subsonic) ──

  /// Whether other music apps may play the library: off until switched on.
  bool get musicAppsOn => settings.get('music_apps') == true;

  late final musicApps = MusicApps(home.musicAppsFile);

  late final subsonic = Subsonic(
    apps: musicApps,
    library: SubsonicLibrary(() => home.catalogue),
    catalogue: () => home.catalogue,
    version: appVersion,
    coverDir: Directory('${home.cache.path}/art-large'),
    ffmpeg: () => ffmpeg,
    // The file is chosen here, so nothing an app sends is ever a path.
    sendSong: (req, song, {as, required to}) => _sendRange(
      req,
      {'loc': '${song.file['loc']}', 'path': '${song.file['path']}', 'as': ?as},
      to: to,
      app: true,
    ),
    onHeard: _changed,
    log: _note,
  );

  Future<void> _musicApp(HttpRequest req) async {
    try {
      await subsonic.handle(req);
    } catch (e) {
      // Never the address: the password may be in it.
      _note('A music app\'s request ${req.uri.path} failed: $e');
      await _fail(req, 500, 'Something went wrong');
    }
  }

  Future<void> _dispatch(HttpRequest req) async {
    if (!req.uri.path.startsWith('/api/v1/')) {
      final party = this.party;
      if (party != null && PartyWeb.claims(req.uri.path)) {
        return party.web.handle(req);
      }
      if (Subsonic.claims(req.uri.path) && musicAppsOn) {
        return _musicApp(req);
      }
      final page = pageHandler;
      if (page != null) return page(req);
      // A browser here while the page is closed: say so plainly.
      final r = req.response
        ..statusCode = 404
        ..headers.contentType = ContentType.text;
      r.write(
        'The Mai An Companion page is not open to other devices. '
        'Switch it on in Settings → This computer on the computer.',
      );
      return r.close();
    }
    try {
      final key = '${req.method} ${req.uri.path}';
      if (!_linkAlwaysOpen.contains(req.uri.path) &&
          _linkOf(req) < minPhoneLink) {
        try {
          await req.drain<void>().timeout(const Duration(seconds: 5));
        } catch (_) {}
        return await _json(req, {
          'error':
              'This app is too old for the Mai An Companion. '
              'Install the update the computer offers',
          'min_phone_link': minPhoneLink,
        }, 426);
      }
      // Never serve non-loopback LAN requests when in stealth/public Wi-Fi mode.
      if (!_shouldExposeLan &&
          !remote.carried(req) &&
          !(req.connectionInfo?.remoteAddress.isLoopback ?? false)) {
        req.response.statusCode = 403;
        await req.response.close();
        return;
      }
      switch (key) {
        case 'GET /api/v1/ping':
          return await _ping(req);
        case 'GET /api/v1/live':
          return await _live(req);
        case 'POST /api/v1/rpc/blob':
          return await _rpcBlobUpload(req);
        case 'GET /api/v1/rpc/blob':
          return await _rpcBlobDownload(req);
        case 'POST /api/v1/now/art':
          return await _nowArtUpload(req);
        case 'POST /api/v1/pair':
          return await handlePair(req);
        case 'POST /api/v1/unpair':
          return await _unpairSelf(req);
        case 'POST /api/v1/p2p/enroll':
          return await _p2pEnroll(req);
        case 'POST /api/v1/library/convert':
          return await _convertRequest(req);
        case 'POST /api/v1/drives':
          return await _drivesRequest(req);
        case 'POST /api/v1/household-key':
          return await _householdKey(req);
        case 'POST /api/v1/dsp/match':
          return await _dspMatch(req);
        case 'POST /api/v1/dsp/extract':
          return await _dspExtract(req);
        case 'GET /api/v1/tracks/stream':
          return await _stream(req);
        case 'POST /api/v1/bundle/upload':
          return await _bundleUpload(req);
        case 'POST /api/v1/background/prepare':
          return await _prepareUpload(req);
        case 'POST /api/v1/background/upload':
          return await _backgroundUpload(req);
        case 'POST /api/v1/tracks/receive':
          return await _receive(req);
        case 'GET /api/v1/transfers/pending':
          return await _pending(req);
        case 'POST /api/v1/transfers/queue':
          return await _queueRequest(req);
        case 'POST /api/v1/library/keep':
          return await _keepRequest(req);
        case 'POST /api/v1/transfers/ack':
          return await _ack(req);
        case 'GET /api/v1/app/apk':
          return await _appApk(req, updates.app);
        case 'GET /api/v1/app/engine.apk':
          return await _appApk(req, updates.engine);
        case 'POST /api/v1/app/status':
          return await _appStatus(req);
        case 'POST /api/v1/report':
          return await _report(req);
        case 'POST /api/v1/link/journal':
          return await _linkJournal(req);
        case 'POST /api/v1/phone/wake':
          return await _phoneWake(req);
        case 'POST /api/v1/phone/health':
          return await _health(req);
        case 'POST /api/v1/sync/hello':
          return await _sync(req, 'hello');
        case 'POST /api/v1/sync/pull':
          return await _sync(req, 'pull');
        case 'POST /api/v1/sync/accept':
          return await _sync(req, 'accept');
        case 'GET /api/v1/network':
          return await _network(req);
        case 'POST /api/v1/network/hide':
          return await _hideHubPhone(req);
        case 'POST /api/v1/network/trust':
          return await _networkTrust(req);
        case 'GET /api/v1/lyrics':
          return await _lyricsForPhone(req);
        case 'GET /api/v1/facts':
        case 'POST /api/v1/facts':
          return await _factsForPhone(req);
        case 'POST /api/v1/soulseek':
          return await _soulseekForPhone(req);
        case 'GET /api/v1/song/file':
          return await _songFile(req);
        case 'GET /api/v1/file':
        case 'HEAD /api/v1/file':
          return await _fileRange(req);
        case 'POST /api/v1/peer/add':
          return await _peerAdd(req);
        case 'GET /api/v1/setup':
        case 'POST /api/v1/setup':
          return await _setup(req);
        case 'POST /api/v1/role':
          return await _setRoleFromPeer(req);
        case 'GET /api/v1/player':
          if (!await _requireAuth(req)) return;
          return await _json(req, {
            ...pagePlayer.toJson(have: req.uri.queryParameters['queue']),
            // The phone may pick what the song plays in, and whether the
            // streaming quality is a pick now.
            'choices': {'yours': streamQuality.pick != null},
            // Songs only the phone holds, fetched whole for the page's
            // queue: the phone holds on while they come.
            'keep': playback.keepStatus,
            'role': role.name,
            'name': deviceName,
          });
        case 'GET /api/v1/player/choices':
          if (!await _requireAuth(req)) return;
          return await _json(req, _playerChoices() ?? const {});
        case 'POST /api/v1/player':
          return await _playerCmd(req);
        case 'POST /api/v1/page/code':
          return await _pageCode(req);
        case 'GET /api/v1/library/ops':
          return await _libraryOps(req);
        case 'POST /api/v1/library/ops/ack':
          return await _libraryAck(req);
      }
      await _json(req, {'error': 'Not found'}, 404);
    } on FormatException catch (e) {
      await _fail(req, 400, e.message);
    } catch (e) {
      _note('Request ${req.method} ${req.uri.path} failed: $e');
      await _fail(req, 500, '$e');
    }
  }

  /// A sign-in code for the page, for a paired phone (5.0 B2.3): `on` says
  /// whether the page is open to other devices at all (`?ask=1`: only that).
  Future<void> _pageCode(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    if (pageHandler == null) return _json(req, {'on': false});
    await _json(req, {
      'on': true,
      // Only asking whether it is open makes no code.
      if (!req.uri.queryParameters.containsKey('ask'))
        'code': pageAccess.newCode(),
    });
  }

  Future<void> _fail(HttpRequest req, int status, String message) async {
    try {
      await _json(req, {'error': message}, status);
    } catch (_) {
      // Headers already sent (a failure mid-download): drop the connection.
      try {
        (await req.response.detachSocket(writeHeaders: false)).destroy();
      } catch (_) {}
    }
  }

  Future<void> _json(HttpRequest req, Object body, [int status = 200]) async {
    final r = req.response
      ..statusCode = status
      ..headers.contentType = ContentType.json;
    var bytes = utf8.encode(jsonEncode(body));
    // A page of a sync is up to megabytes of text. Both apps read this by
    // themselves, whatever their version.
    if (bytes.length > 1400 &&
        (req.headers.value('accept-encoding') ?? '').contains('gzip')) {
      bytes = _zip.encode(bytes) as Uint8List;
      r.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
    }
    r.contentLength = bytes.length;
    r.add(bytes);
    await r.close();
  }

  static final _zip = GZipCodec(level: 5);

  Future<Map<String, Object?>?> _readJson(HttpRequest req) async {
    try {
      final v = jsonDecode(await utf8.decodeStream(req));
      return v is Map<String, Object?> ? v : null;
    } catch (_) {
      return null;
    }
  }

  bool _authorized(HttpRequest req) {
    final auth = req.headers.value('authorization') ?? '';
    var presented = auth.startsWith('Bearer ') ? auth.substring(7).trim() : '';
    // Download URLs carry the token as a query parameter: the phone's
    // download pipeline issues plain GETs with no custom headers.
    if (presented.isEmpty) presented = req.uri.queryParameters['token'] ?? '';
    if (presented.isNotEmpty) {
      // The shared key from before 5.0, or this device's own (C.1).
      return _constEq(presented, token) || keys.check(presented) != null;
    }
    // USB: `adb reverse` lands phone traffic on loopback. Physical access to
    // the cable is the trust anchor there, so no PIN is needed. The remote
    // link also lands on loopback, but on its own listener, and is never
    // trusted for it: it comes from the internet.
    return trustLoopback &&
        !remote.carried(req) &&
        (req.connectionInfo?.remoteAddress.isLoopback ?? false);
  }

  bool _factsHere = false;

  /// Starts filling in what songs lack, and says so to the household.
  void startFacts() {
    _factsHere = true;
    facts.start();
    ownSongs.start();
    unawaited(sayRecord(force: true));
  }

  /// What was filled in here, for a phone's own page of it (5.3).
  Future<void> _factsForPhone(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final b = req.method == 'POST' ? await _readJson(req) : null;
    return _json(req, facts.act(b ?? const {}));
  }

  /// A song's lyrics for the phone (5.1): kept ones, else looked up here
  /// and kept, so the phone never asks LRCLIB while this computer is there.
  /// `?song=<uid>`; `force=1` asks again. `{lyrics}` (null: none known) or
  /// `{error}` when LRCLIB can't be reached.
  Future<void> _lyricsForPhone(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final uid = req.uri.queryParameters['song'] ?? '';
    final id = uid.isEmpty ? null : home.catalogue.songIdByUid(uid);
    if (id == null) return _json(req, {'error': 'No such song'}, 404);
    try {
      final l = await lyrics.forSong(
        id,
        force: req.uri.queryParameters['force'] == '1',
      );
      return _json(req, {'lyrics': l?.toJson()});
    } on LyricsLookupError catch (e) {
      return _json(req, {'lyrics': null, 'error': e.message});
    }
  }

  Future<bool> _requireAuth(HttpRequest req) async {
    if (_authorized(req)) return true;
    // Read what the phone is still sending before answering: closing a
    // connection with unread upload data resets it, and the phone would see
    // a network error instead of the 401.
    try {
      await req.drain<void>().timeout(const Duration(seconds: 5));
    } catch (_) {}
    await _json(req, {'error': 'Unauthorized'}, 401);
    return false;
  }

  /// The phone's address as the page shows it; the tunnel's listener only
  /// ever sees 127.0.0.1, so its requests say "remote".
  String? _from(HttpRequest req) => remote.carried(req)
      ? 'remote'
      : req.connectionInfo?.remoteAddress.address;

  String _deviceOf(HttpRequest req) {
    final header = req.headers.value('x-device-name');
    return header == null
        ? '${_keyOf(req)?['name'] ?? 'Phone'}'
        : _unquote(header);
  }

  // PIN pairs normally have a catalogue UID. QR and older per-device keys
  // still have their own public pairing ID. Shared-key phones use the name.
  String? _pairedId(Map<String, Object?>? key) {
    if (key == null) return null;
    return key['uid'] == null ? 'pair:${key['id']}' : 'uid:${key['uid']}';
  }

  /// Drop the removed pairing's telemetry and any sockets it still owns.
  Future<void> forgetClient(Map<String, Object?> key) async {
    final id = _pairedId(key)!;
    clients.remove(id);
    final sockets = live.peers.where((p) => p.deviceId == id).toList();
    await Future.wait([for (final p in sockets) live.closeDevice(p.device)]);
  }

  // ── Forgetting a device ──

  /// Forgets a device in the whole household: the one key [keyId] names
  /// (from [DeviceKeys.list]), or the one with catalogue id [uid]. It stops
  /// connecting here at once, and leaves every other device's lists as they
  /// sync ([SyncEngine.setDeviceGone]); the other computers end its keys
  /// then too. Its songs, plays and playlists stay. Whether there was one.
  Future<bool> forgetDevice({String? keyId, String? uid}) async {
    final key = keyId == null
        ? null
        : keys.list().where((d) => d['id'] == keyId).firstOrNull;
    if (keyId != null && key == null) return false;
    uid ??= key?['uid'] as String? ?? _onlyPhoneNamed(key);
    if (home.catalogueOpen && uid == home.sync.deviceUid) return false;
    var any = false;
    if (key != null) {
      any = keys.remove(keyId!);
      await forgetClient(key);
    }
    if (uid != null) {
      if (home.catalogueOpen) {
        final d = deviceRecord(home.catalogue, uid);
        any = home.sync.setDeviceGone(uid, gone: true) || any;
        any =
            await _letGo(
              uid,
              d?.name ?? '${key?['name'] ?? ''}',
              phone: (d?.kind ?? key?['kind']) == 'phone',
              ended: any,
            ) ||
            any;
      } else {
        any = keys.removeUid(uid) || any;
        any = peers.remove(uid) || any;
      }
    }
    if (!any) return false;
    _music = null;
    _note('Forgot ${key?['name'] ?? 'a device'}');
    // The others hear of it now, not at their next round.
    peers.changed();
    live.poke('library');
    _changed();
    return true;
  }

  /// Devices the household knows that have no key here and are no computer
  /// this one syncs with: paired with another of its computers, or gone
  /// quiet. For Settings → Devices, where each can be forgotten.
  List<Map<String, Object?>> knownElsewhere() {
    if (!home.catalogueOpen) return const [];
    final paired = keys.list();
    final uids = {
      home.sync.deviceUid,
      for (final p in peers.all) p.uid,
      // A computer that was let in here but hasn't let this one in yet is
      // no peer: it is listed, or it would show nowhere.
      for (final k in paired)
        if (k['kind'] != 'computer')
          ?(k['uid'] as String? ?? _onlyPhoneNamed(k)),
    };
    return [
      for (final d in householdDevices(home.catalogue))
        if (!uids.contains(d.uid))
          {...d.toJson(), if (joining.waitsFor(d.uid)) 'joining': true},
    ];
  }

  /// The catalogue id of the phone a key without one belongs to: by its
  /// name, and only when that can mean one phone.
  String? _onlyPhoneNamed(Map<String, Object?>? key) {
    if (key == null || key['kind'] == 'computer' || !home.catalogueOpen) {
      return null;
    }
    final name = key['name'];
    if (keys.list().where((d) => d['name'] == name).length != 1) return null;
    final found = [
      for (final d in householdDevices(home.catalogue))
        if (d.isPhone && d.name == name) d.uid,
    ];
    return found.length == 1 ? found.single : null;
  }

  /// Ends what device [uid], forgotten, still has here: its keys, its place
  /// among the other computers, its sockets and its way in from outside.
  /// [ended]: it had something here just before. Whether it had anything.
  Future<bool> _letGo(
    String uid,
    String name, {
    required bool phone,
    bool ended = false,
  }) async {
    var any = keys.removeUid(uid);
    any = peers.remove(uid) || any;
    friends.forgetDevice(uid);
    if (_pulled.remove(uid) != null) _savePulled();
    rounds.forget(uid);
    final ids = {'uid:$uid'};
    // A phone paired by QR code before its key said who it is: by its name,
    // unless another phone has that name too.
    if (phone &&
        name.isNotEmpty &&
        !householdDevices(home.catalogue).any((d) => d.name == name)) {
      for (final k in keys.list()) {
        if (k['kind'] != 'computer' && k['uid'] == null && k['name'] == name) {
          any = keys.remove('${k['id']}') || any;
          ids.add(_pairedId(k)!);
        }
      }
      ids.add('name:$name');
    }
    for (final id in ids) {
      clients.remove(id);
    }
    if (phone &&
        (any || ended) &&
        clients.isEmpty &&
        !keys.list().any((k) => k['kind'] != 'computer')) {
      // No phone is left that could use the way in from outside.
      unawaited(remote.forget());
    }
    final sockets = [
      for (final p in live.peers)
        if (ids.contains(p.deviceId) ||
            (p.deviceId == null && ids.contains('name:${p.device}')))
          p.device,
    ];
    await Future.wait([for (final d in sockets) live.closeDevice(d)]);
    if (any) _changed();
    return any;
  }

  /// Another device said some were forgotten: they lose their keys here too.
  Future<void> letGoneGo() async {
    if (!home.catalogueOpen) return;
    for (final d in home.sync.goneDevices()) {
      await _letGo(d.uid, d.name, phone: d.kind == 'phone');
    }
  }

  /// A device was paired: if it had been forgotten, it is back. One that
  /// doesn't say its id is known by its name, when that can mean only one.
  void _tookBack(String? uid, String name) {
    if (!home.catalogueOpen) return;
    if (uid == null || uid.isEmpty) {
      final same = [
        for (final d in home.sync.goneDevices())
          if (name.isNotEmpty && d.name == name) d.uid,
      ];
      if (same.length != 1) return;
      uid = same.single;
    }
    if (home.sync.setDeviceGone(uid, gone: false)) {
      _music = null;
      _changed();
    }
  }

  /// Whether the device that says it is [uid] may sync: a forgotten one only
  /// if it was paired again since, or is on the cable with no key at all.
  Future<bool> _welcome(HttpRequest req, String uid) async {
    if (!home.sync.isDeviceGone(uid)) return true;
    final key = _keyOf(req);
    if (key?['uid'] != null) return true; // A key says who it is, not a body.
    if (key == null) {
      // The shared key from before 5.0 can't be ended for one phone alone.
      if (req.headers.value('authorization') != null) return false;
      _tookBack(uid, '');
      return true;
    }
    final at = home.sync.goneDevices().firstWhere((d) => d.uid == uid).at;
    final paired = DateTime.tryParse('${key['paired']}');
    if (paired != null && paired.isAfter(at)) {
      _tookBack(uid, '');
      return true;
    }
    keys.remove('${key['id']}');
    await forgetClient(key);
    _changed();
    return false;
  }

  /// A device unpairs itself (`POST /api/v1/unpair`): its key ends here.
  /// `leave`: it has no other computer, so the household forgets it.
  Future<void> _unpairSelf(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    final key = _keyOf(req);
    final uid =
        key?['uid'] as String? ??
        (body?['device'] is String ? body!['device'] as String : null);
    final name = _deviceOf(req);
    await _json(req, {'status': 'ok'});
    _note('$name unpaired from this computer');
    if (body?['leave'] == true) {
      await forgetDevice(keyId: key?['id'] as String?, uid: uid);
    } else if (key != null) {
      keys.remove('${key['id']}');
      await forgetClient(key);
    }
    _changed();
  }

  void _seen(String name, String? ip, {HttpRequest? req, String? deviceId}) {
    // A request that names no device (no X-Device-Name, no named key) isn't
    // a phone: e.g. a local `curl` on the trusted loopback. It would show up
    // as a ghost "Phone" in the network.
    if (req != null &&
        deviceId == null &&
        req.headers.value('x-device-name') == null &&
        _keyOf(req)?['name'] == null) {
      return;
    }
    final id =
        deviceId ??
        (req == null ? null : _pairedId(_keyOf(req))) ??
        'name:$name';
    var c = clients[id];
    if (c == null) {
      c = clients[id] = ClientInfo(id, name, ip ?? '');
      _note('Phone connected: $name (${ip ?? '?'})');
    } else {
      c.name = name;
      c.lastSeen = DateTime.now();
      c.ip = ip ?? c.ip;
    }
    if (req != null) c.link = _linkOf(req);
    final rtt = int.tryParse(req?.headers.value('x-link-rtt') ?? '');
    if (rtt != null && rtt >= 0) c.rtt = rtt;
    final sc = int.tryParse(req?.headers.value('x-stream-cache') ?? '');
    if (sc != null && sc >= 0) {
      c.streamCache = sc;
    } else if (req?.uri.path == '/api/v1/ping' ||
        req?.uri.path == '/api/v1/network') {
      c.streamCache = null;
    }
    final v = req?.headers.value('x-app-version');
    if (v != null && v.isNotEmpty && v != c.appVersion) {
      final was = c.appVersion;
      c.appVersion = v;
      c.appPackage = req?.headers.value('x-app-package') ?? '';
      if (was.isNotEmpty) _note('$name now runs Mai An $v (was $was)');
      // Installed: the phone came back on the offered version after it had
      // started on it (a fresh Mac run only knows the phone's word).
      final offered = updates.current;
      final st = updates.phoneStatus?['state'];
      if (offered != null &&
          v == '${offered['version_name']}+${offered['version_code']}' &&
          (was.isNotEmpty || st == 'installing' || st == 'downloading')) {
        updates.setPhoneStatus({'state': 'installed', 'device': name});
        _notify('Phone app updated', '$name now runs Mai An $v');
      }
    }
    final ev = req?.headers.value('x-engine-version');
    if (ev != null && ev != c.engineVersion) {
      final was = c.engineVersion;
      c.engineVersion = ev;
      if (ev.isNotEmpty && was != ev) {
        _note(
          '$name has Soulseek engine $ev${was.isEmpty ? '' : ' (was $was)'}',
        );
      }
      final offered = updates.engine.current;
      final st = updates.engine.phoneStatus?['state'];
      if (offered != null &&
          ev == '${offered['version_name']}+${offered['version_code']}' &&
          (st == 'installing' || st == 'downloading' || st == 'downloaded')) {
        updates.setPhoneStatus({
          'state': 'installed',
          'device': name,
        }, target: 'engine');
        _notify('Soulseek engine updated', '$name now runs engine $ev');
      }
    }
    if (settings.lastClient != name) settings.set('last_client', name);
    health.seen(name);
    _changed();
  }

  // ── endpoints ────────────────────────────────────────────────────────────

  Future<void> _ping(HttpRequest req) async {
    final ok = _authorized(req);
    final key = ok ? _keyOf(req) : null;
    final peer = key?['kind'] == 'computer' ? key!['uid'] as String? : null;
    if (peer != null) {
      // Another computer timing its link here (5.0 C2.1): not a phone.
      peers
        ..seenAt(peer, req.connectionInfo?.remoteAddress.address ?? '')
        ..heardFrom(peer);
    } else if (ok) {
      _seen(_deviceOf(req), _from(req), req: req);
    }
    final offer = ok ? updates.offer : null;
    final engineOffer = ok ? updates.engine.offer : null;
    // Over the tunnel: this Mac's LAN addresses, only on a trusted private
    // network so a phone on public Wi-Fi never downgrades to plaintext HTTP.
    final lan = ok && remote.carried(req) && lanTrusted
        ? [
            for (final i in await localInterfaces())
              if (!i.vpn) i.ip,
          ]
        : null;
    // Unauthenticated callers on an untrusted/public network get minimal
    // info (no hostname, OS, or version) once this computer is paired.
    if (!ok && _hasPairedDevices && !lanTrusted) {
      return _json(req, {
        'status': 'ok',
        'requires_pairing': true,
        'authorized': false,
        'link': linkProtocol,
        'min_phone_link': minPhoneLink,
      });
    }
    await _json(req, {
      'status': 'ok',
      'name': deviceName,
      // The computer's OS ("macOS", "Linux"); every Companion sends it.
      'device': HostOs.current.name,
      // Companion or server (5.0 D2.1): a server is never a place to play.
      'role': role.name,
      // A server nobody has set up yet: the phone offers to (H2).
      if (setup.due) 'setup': true,
      'features_version': featuresVersion,
      'total_tracks': 0,
      'requires_pairing': true,
      // Ping itself is open (discovery needs it), so the client learns here
      // whether its token still works instead of on the next 401.
      'authorized': ok,
      'stream_destination': ?_pairedId(key),
      if (key?['kind'] == 'phone') 'background_upload': 1,
      'companion_version': appVersion,
      // The link protocol this Mac speaks and the oldest phone it serves.
      'link': linkProtocol,
      'min_phone_link': minPhoneLink,
      // The phone app build on offer (only to a paired phone).
      'app_update': ?offer,
      // The Soulseek engine build that goes with it (a separate APK).
      'engine_update': ?engineOffer,
      // How many playlist edits only the phone can make wait for it (a new
      // smart playlist, a refresh, an extended walk); how often to report
      // its health.
      if (ok) 'library': {'ops': library.pending.length},
      if (ok) 'health_every': 300,
      // Its catalogue id (5.0 C.4): a phone with several computers tells
      // them apart by it.
      if (ok && home.catalogueOpen) 'uid': home.sync.deviceUid,
      // For the Network page (5.0 C2, D2.10): how much music, how much room,
      // and stream cache use.
      if (ok && home.catalogueOpen) 'songs': _songCount(),
      if (ok) 'free': (await _macInfo())['free'],
      if (ok && home.catalogueOpen) 'places': places.now(),
      if (ok) 'stream_cache': ?playback.streamCache.knownUsage,
      // Link protocol 3: this Mac keeps the library and syncs it with the
      // phone (POST /api/v1/sync/hello, pull, accept).
      if (ok)
        'sync': {'protocol': kSyncProtocol, 'device': home.sync.deviceUid},
      // What it keeps (5.3 H4): mirror or independent. A phone
      // offers Send to (this computer) only when it is independent.
      if (ok) 'keeps': layout.choice,
      if (ok) 'lan_trusted': lanTrusted,
      if (ok) 'lan_can_trust': _gatewayMac != null,
      'lan': ?lan,
      // Companion v3: the phone may open the live link (GET /api/v1/live).
      if (ok) 'live': LiveLink.version,
      // Remote link: the phone may enroll its key (POST /api/v1/p2p/enroll)
      // and then reach this Mac from anywhere. `id` lets an enrolled phone
      // notice the Mac's key changed; `relay` is the Mac's self-hosted
      // relay (A6), null for n0's.
      if (ok && remote.available)
        'p2p': {
          'v': 1,
          'id': remote.id,
          'phone': remote.phone,
          'relay': remote.relay,
          // 5.3 direct first: where to dial this computer straight away.
          // Only ever answered to an authorised phone (see `ok`).
          'addrs': remote.shareAddrs,
          // What its network lets through, for the phone's status line:
          // facts, no address.
          'reach': ?p2pReach(remote.status()),
        },
    });
  }

  /// Marks this computer's current network as private or public (from a
  /// paired phone over the link).
  Future<void> _networkTrust(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    if (body == null || body['trusted'] is! bool) {
      return _json(req, {'error': 'Invalid JSON'}, 400);
    }
    final onTunnel = remote.carried(req);
    final ok = await setNetworkTrusted(
      body['trusted'] as bool,
      rebind: onTunnel,
    );
    final lan = lanTrusted
        ? [
            for (final i in await localInterfaces())
              if (!i.vpn) i.ip,
          ]
        : const <String>[];
    await _json(req, {
      'ok': ok,
      'lan_trusted': lanTrusted,
      'lan_can_trust': _gatewayMac != null,
      'lan': lan,
    });
    if (!onTunnel) unawaited(_syncLanExposure(rebind: true));
  }

  /// A paired phone hands over its iroh key and gets the Mac's: from then
  /// on it can reach this Mac from anywhere (see [P2pHost]).
  Future<void> _p2pEnroll(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    if (!remote.available) {
      return _json(req, {'error': 'Remote access is not available'}, 503);
    }
    final newId = '${body['id'] ?? ''}'.trim().toLowerCase();
    final key = _keyOf(req);
    final uid = key?['uid'] as String?;
    final prevUid = settings.get('p2p_phone_uid') as String?;
    final isLoopback =
        !remote.carried(req) &&
        (req.connectionInfo?.remoteAddress.isLoopback ?? false);
    // Do not let a plain LAN HTTP token silently replace a different
    // enrolled phone's remote key: require USB, the encrypted tunnel, or the
    // same paired device UID.
    if (remote.phone != null &&
        remote.phone != newId &&
        !isLoopback &&
        !remote.carried(req) &&
        (uid == null || prevUid == null || uid != prevUid)) {
      return _json(req, {
        'error': 'Re-enrolling a different phone requires USB or QR pairing',
      }, 403);
    }
    final r = await remote.enroll(newId);
    if (uid != null && uid.isNotEmpty) {
      settings.set('p2p_phone_uid', uid);
    }
    _note('Remote access enrolled for ${_deviceOf(req)}');
    await _json(req, {'status': 'ok', ...r});
  }

  /// Two devices meet their household keys (5.2 F11, D26): the caller
  /// sends its key, if it has one, wrapped under the token it paired with;
  /// both keep the older; the answer is the kept key, wrapped the same way.
  /// A computer with no VPN check holds no key: it relays sealed logins.
  Future<void> _householdKey(HttpRequest req) async {
    if (req.contentLength > 16 * 1024) {
      req.response.persistentConnection = false;
      return _json(req, {'error': 'Too large'}, 400);
    }
    // Any paired device's own key, or the shared key a phone paired before
    // 5.0 still uses: refusing that one left such a phone's household key
    // here forever, and the synced logins locked on this computer.
    final bearer = req.headers.value('authorization') ?? '';
    final presented = bearer.startsWith('Bearer ')
        ? bearer.substring(7).trim()
        : '';
    if (presented.isEmpty ||
        (!_constEq(presented, token) && keys.check(presented) == null)) {
      await req.drain<void>().timeout(const Duration(seconds: 5));
      return _json(req, {'error': 'A paired device is required'}, 401);
    }
    if (!providersAllowed) {
      await req.drain<void>().timeout(const Duration(seconds: 5));
      return _json(req, {'error': noVpnCheck}, 403);
    }
    final auth = presented;
    final body = await _readJson(req).timeout(const Duration(seconds: 5));
    final theirs = HouseholdKey.unwrap(body?['key'], auth);
    if (body?['key'] != null && theirs == null) {
      return _json(req, {'error': 'Not a household key'}, 400);
    }
    final HouseholdKey? kept;
    try {
      kept = downloadCredentials.meet(theirs);
    } catch (_) {
      return _json(req, {'error': 'Could not keep the household key'}, 503);
    }
    if (kept != null && kept.id != theirs?.id) {
      _note('Logins: the household key now matches ${_deviceOf(req)}');
    }
    return _json(req, {if (kept != null) 'key': kept.wrapFor(auth)});
  }

  /// The household's logins for the page (5.2 F11): set or not, by whom
  /// and when, never the secrets. Null on the server, which has none.
  Map<String, Object?>? loginStatus() {
    if (!providersAllowed || !home.catalogueOpen) return null;
    try {
      return downloadCredentials.status(
        nameOf: (uid) => uid == home.sync.deviceUid
            ? 'this computer'
            : deviceRecord(home.catalogue, uid)?.name ?? 'another device',
      );
    } catch (_) {
      return null;
    }
  }

  /// The settings the devices share (5.3), by key, as they are here: this
  /// computer's own, else the household's; null where nobody chose. Null
  /// while the library isn't open.
  Map<String, String?>? sharedSettings() {
    if (!home.catalogueOpen || home.catalogue.sync == null) return null;
    return {for (final s in SharedSetting.values) s.key: _sharedHere(s)};
  }

  String? _sharedHere(SharedSetting s) =>
      DeviceChoices(home.catalogue).own(s) ??
      SharedSettings(home.catalogue).read(s);

  /// Who uses what, for the page ([SettingsAcross]).
  Map<String, Object?>? acrossDevices() =>
      !home.catalogueOpen || home.catalogue.sync == null
      ? null
      : settingsAcross(home.catalogue).toJson();

  /// Chooses [value] for the household, for this computer alone, or, with
  /// no [household] said, wherever it was kept before. A null [value] lets
  /// go of this computer's own. Throws [FormatException] when it isn't one
  /// of the setting's choices.
  void shareSetting(SharedSetting s, String? value, {bool? household}) {
    final own = DeviceChoices(home.catalogue), was = _sharedHere(s);
    if (value == null) {
      own.keepOwn(s, null);
    } else if (household ?? !own.isOwn(s)) {
      SharedSettings(home.catalogue).write(s, value);
      own.keepOwn(s, null);
    } else {
      own.keepOwn(s, value);
    }
    if (s == SharedSetting.smallerFormat && was != _sharedHere(s)) {
      quick.soon();
    }
    tellStreams();
    _changed();
  }

  /// The icon of the device [uid], on every device; null for its usual one.
  void pickDeviceIcon(String uid, String? icon) {
    if (DeviceIcons(home.catalogue).pick(uid, icon)) _changed();
  }

  /// Tells the other devices what this computer streams in. A server has
  /// its songs itself.
  void tellStreams() {
    if (!home.catalogueOpen || home.catalogue.sync == null) return;
    final own = DeviceChoices(home.catalogue), q = streamQuality;
    String? as(bool metered) => role == DeviceRole.server
        ? null
        : (q.setting(metered: metered) ?? FormatProfile.original).wire;
    own.tell(DeviceChoices.wifi, as(false));
    own.tell(DeviceChoices.metered, as(true));
  }

  /// Why this computer has no Soulseek login it can open: none set for the
  /// household, or set but sealed with a household key not yet here.
  String _noSoulseekLogin() {
    final st = loginStatus()?['soulseek'];
    if (st is Map && st['locked'] == true) {
      return 'The household Soulseek login is synced here but still sealed: '
          'it opens as soon as your phone or another Companion links to '
          'this computer, or enter it again in Settings → Soulseek.';
    }
    return 'No Soulseek login yet: add one in Settings → Soulseek, here or '
        'on your phone.';
  }

  /// After a round with another computer, meet its household key too.
  Future<void> _meetPeerKey(Peer p) async {
    if (!providersAllowed) return;
    final mine = downloadCredentials.key;
    final reply = await peers.post(p, '/api/v1/household-key', {
      if (mine != null) 'key': mine.wrapFor(p.key),
    });
    final theirs = HouseholdKey.unwrap(reply?['key'], p.key);
    if (theirs != null) downloadCredentials.meet(theirs);
  }

  Future<String?> _writeArtFile(String key, List<int> data) async {
    if (!_artKey.hasMatch(key)) return 'Bad key';
    // JPEG or PNG only: this is shown in the page.
    final jpeg = data.length > 3 && data[0] == 0xFF && data[1] == 0xD8;
    final png = data.length > 8 && data[0] == 0x89 && data[1] == 0x50;
    if (!jpeg && !png) return 'Not an image';
    _artDir.createSync(recursive: true);
    final out = File('${_artDir.path}/$key.jpg');
    final tmp = File('${out.path}.${_seq++}.tmp')..writeAsBytesSync(data);
    // 320 px is plenty for a tile on a retina screen; PNGs become JPEGs here.
    final ff = ffmpeg;
    if (ff != null) {
      final small = '${tmp.path}.jpg';
      if (await ff.coverJpeg(tmp.path, small)) {
        File(small).renameSync(tmp.path);
      } else if (png) {
        tmp.deleteSync();
        return 'Unreadable image';
      }
    }
    renameFileRetrying(tmp, out.path);
    if (++_artUploads % 25 == 1) _pruneArt();
    return null;
  }

  /// The playing track's cover (v3): stored by key, shrunk for the page.
  Future<void> _nowArtUpload(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final key = req.uri.queryParameters['key'] ?? '';
    if (!_artKey.hasMatch(key)) {
      await req.drain<void>().catchError((_) {});
      return _json(req, {'error': 'Bad key'}, 400);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final c in req) {
      bytes.add(c);
      if (bytes.length > 4 << 20) {
        await req.drain<void>().catchError((_) {});
        return _json(req, {'error': 'Too large'}, 413);
      }
    }
    final err = await _writeArtFile(key, bytes.takeBytes());
    if (err != null) return _json(req, {'error': err}, 415);
    // Library covers arrive in bursts; only the playing one changes the page.
    if (nowPlaying?['art'] == key) _changed();
    await _json(req, {'status': 'ok'});
  }

  void _pruneArt() {
    try {
      final all = _artDir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.jpg'))
          .toList();
      if (all.length <= maxArt) return;
      final at = {for (final f in all) f.path: f.lastModifiedSync()};
      all.sort((a, b) => at[a.path]!.compareTo(at[b.path]!));
      // Down to 90%, so the next few uploads don't list the folder again.
      for (final f in all.take(all.length - maxArt * 9 ~/ 10)) {
        f.deleteSync();
      }
    } catch (_) {}
  }

  /// The live link: authorized before the upgrade, so a bad token never
  /// gets a socket.
  Future<void> _live(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    if (!WebSocketTransformer.isUpgradeRequest(req)) {
      return _json(req, {'error': 'Expected a WebSocket upgrade'}, 400);
    }
    final who = _deviceOf(req);
    _seen(who, _from(req), req: req);
    away.back();
    await live.accept(
      req,
      who,
      via: _from(req),
      deviceId: _pairedId(_keyOf(req)),
    );
  }

  /// Link protocol 2: phone uploads a large RPC payload over REST and gets a
  /// handle back to return in its `result` frame.
  Future<void> _rpcBlobUpload(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final handle = req.uri.queryParameters['handle'];
    final buf = BytesBuilder(copy: false);
    await for (final chunk in req) {
      buf.add(chunk);
      if (buf.length > blobs.maxBlobBytes) {
        await req.drain<void>().catchError((_) {});
        return _json(req, {'error': 'Payload too large'}, 413);
      }
    }
    final ct =
        req.headers.value(HttpHeaders.contentTypeHeader) ??
        'application/octet-stream';
    final RpcBlob blob;
    try {
      blob = blobs.put(buf.takeBytes(), contentType: ct, handle: handle);
    } on FormatException catch (e) {
      return _json(req, {'error': e.message}, 400);
    }
    await _json(req, {
      'handle': blob.handle,
      'bytes': blob.bytes.length,
      'content_type': blob.contentType,
    });
  }

  /// Link protocol 2: phone fetches a large RPC payload staged by the Mac.
  Future<void> _rpcBlobDownload(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final handle = req.uri.queryParameters['handle'] ?? '';
    final blob = blobs.get(handle);
    if (blob == null) return _json(req, {'error': 'Blob not found'}, 404);
    final r = req.response
      ..statusCode = 200
      ..headers.set(HttpHeaders.contentTypeHeader, blob.contentType)
      ..headers.set('cache-control', 'no-store')
      ..contentLength = blob.bytes.length;
    r.add(blob.bytes);
    await r.close();
  }

  Future<void> handlePair(HttpRequest req) async {
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    final attempt = '${body['pin'] ?? ''}'.trim();
    final name = '${body['device_name'] ?? 'Android Client'}';
    // 5.0 C: a computer pairs too; a device may say its catalogue id, so
    // pairing again replaces its key instead of adding one.
    final kind = body['kind'] == 'computer' ? 'computer' : 'phone';
    final uid = body['device'] is String ? body['device'] as String : null;
    // Paused, the right PIN is refused too: a yes or no would tell.
    if (pinGuard.said case final said?) {
      return _json(req, {'error': said}, 429);
    }
    if (_constEq(attempt, pin)) {
      pinGuard.reset();
      _note('Paired with $name');
      final token = keys.issue(name: name, kind: kind, uid: uid);
      _tookBack(uid, name);
      // Local PIN pairing on an unconfigured machine (or over LAN) remembers
      // this router as private so home Wi-Fi keeps its fast local link.
      final fromLan = !(req.connectionInfo?.remoteAddress.isLoopback ?? false);
      if (fromLan || settings.get('trusted_gateways') == null) {
        final mac = _gatewayMac ?? await gatewayMac(fresh: true);
        if (mac != null) {
          _gatewayMac = mac;
          final next = trustedGateways..add(mac);
          settings.set('trusted_gateways', next.toList()..sort());
        }
      }
      if (kind == 'phone') {
        _seen(
          name,
          _from(req),
          req: req,
          deviceId: _pairedId(keys.check(token)),
        );
      }
      _notify(kind == 'phone' ? 'Phone paired' : 'Computer paired', name);
      await _json(req, {
        'status': 'paired',
        'token': token,
        'server_name': deviceName,
        'device': home.sync.deviceUid,
        'role': role.name,
      });
      // Stop LAN beacons immediately if this was a loopback/USB pair on an
      // untrusted network; avoid tearing down the active loopback socket mid-session.
      await _syncLanExposure(rebind: false);
      return;
    }
    _note('Wrong PIN from ${_from(req)}');
    if (pinGuard.wrong()) {
      pin = _newPin();
      final wait = PinGuard.words(pinGuard.paused!);
      _note('Too many wrong PINs: new PIN, and no pairing for $wait');
      _changed();
    }
    await _json(req, {'error': 'Invalid PIN'}, 403);
  }

  Future<void> _offloadOff(HttpRequest req) async {
    // Unread upload bodies would keep the phone sending: drop them.
    await req.drain<void>().catchError((_) {});
    return _json(req, {
      'error': 'Analysis is turned off in Mai An Companion on the computer',
      'reason': 'offload_off',
    }, 503);
  }

  Future<void> _dspMatch(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    if (!offloadOn) return _offloadOff(req);
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    final cached = <Map<String, Object?>>[];
    final missing = <String>[];
    for (final t in (body['tracks'] as List? ?? const [])) {
      final path = t is Map ? t['path'] as String? : null;
      if (path == null || path.isEmpty) continue;
      final row = cache.get(path);
      if (row != null) {
        cached.add({'path': path, ...row});
      } else {
        missing.add(path);
      }
    }
    offload
      ..total = cached.length + missing.length
      ..cached = cached.length
      ..extracted = 0
      ..failed = 0
      ..current = ''
      ..started = DateTime.now()
      ..last = DateTime.now();
    if (offload.total > 0) {
      _note(
        'Offload: ${offload.total} tracks, ${cached.length} already cached, '
        '${missing.length} to analyse',
      );
    }
    _changed();
    await _json(req, {'cached': cached, 'missing': missing});
  }

  Future<void> _dspExtract(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    if (!offloadOn) return _offloadOff(req);
    final ff = ffmpeg;
    if (ff == null) {
      return _json(req, {
        'error':
            'ffmpeg not found on the computer '
            '(${HostOs.current.installHint('ffmpeg')})',
      }, 500);
    }
    await awake(() async {
      File? tmp;
      var trackPath = _unquote(req.headers.value('x-track-path') ?? '');
      try {
        String? uploadName;
        // The phone path comes as a form field ahead of the file: as a
        // header, a Greek/accented path is not valid latin-1 HTTP. The whole
        // body is read, even past the file: answering with upload data
        // still in flight would reset the connection.
        await for (final part in multipartParts(req)) {
          if (part.name == 'path') {
            final t = await part.text();
            if (t.isNotEmpty) trackPath = t;
          } else if (part.name == 'file' && tmp == null) {
            uploadName = part.filename ?? '';
            final ext = _extOf(uploadName);
            tmp = File(
              '${home.tmp.path}/up_${pid}_${_seq++}${ext.isEmpty ? '.tmp' : ext}',
            );
            await saveStream(part.body, tmp);
          } else {
            await part.body.drain<void>();
          }
        }
        if (tmp == null) {
          return await _fail(req, 400, 'No file uploaded');
        }
        if (trackPath.isEmpty) {
          trackPath = (uploadName?.isEmpty ?? true)
              ? 'unknown.audio'
              : uploadName!;
        }
        offload.current = _baseName(trackPath);
        offload.started ??= DateTime.now();
        _changed();
        final feats = await pool.run(() => _analyse(ff, tmp!.path));
        cache.put(trackPath, feats);
        _offloadStep(extracted: true);
        await _json(req, {'status': 'ok', 'path': trackPath, ...feats});
      } catch (e) {
        _offloadStep(extracted: false);
        _note('DSP failed for ${_baseName(trackPath)}: $e');
        await _json(req, {'error': '$e'}, 500);
      } finally {
        try {
          tmp?.deleteSync();
        } catch (_) {}
      }
    });
  }

  void _offloadStep({required bool extracted}) {
    if (offload.done >= offload.total) offload.total = offload.done + 1;
    if (extracted) {
      offload.extracted++;
    } else {
      offload.failed++;
    }
    offload.last = DateTime.now();
    if (offload.done >= offload.total) {
      _note(
        'Offload done: ${offload.cached + offload.extracted} ok, '
        '${offload.failed} failed',
      );
    }
    _changed();
  }

  Future<void> _stream(HttpRequest req) async {
    if (!_authorized(req)) {
      return _json(req, {'error': 'Unauthorized'}, 401);
    }
    final path = req.uri.queryParameters['path'];
    // Only files queued for transfer are served: a valid token must not
    // turn into read access to the whole disk.
    if (path == null || !queue.hasPath(path)) {
      return _json(req, {'error': 'Track is not queued for transfer'}, 404);
    }
    if (!File(path).existsSync()) {
      return _json(req, {'error': 'Audio file not found'}, 404);
    }
    final wire = req.uri.queryParameters['quality'];
    final queued = queue.items
        .where(
          (t) => t['path'] == path && (wire == null || t['quality'] == wire),
        )
        .firstOrNull;
    final q = Quality.parse(wire);
    if (queued == null &&
        queue.items.any((t) => t['path'] == path && t['prepared'] == true)) {
      return _json(req, {
        'error': 'That format is not queued for this track',
      }, 404);
    }
    var send = path;
    if (queued?['prepared'] != true &&
        q != Quality.original &&
        ffmpeg != null) {
      try {
        send = await awake(() => _transcode(path, q));
      } catch (e) {
        _note('Transcode failed for ${_baseName(path)} ($e): sending original');
      }
    }
    final f = File(send);
    final total = f.lengthSync();
    final id = queued?['id'] as String? ?? transferId(path, wire ?? '');
    final prog = streaming[id] = {
      'sent': 0,
      'total': total,
      'at': DateTime.now().millisecondsSinceEpoch,
    };
    final remote = _from(req);
    var lastPush = 0;
    final int from;
    try {
      from = await _sendFile(
        req,
        f,
        type: _audioType(send),
        etag: fileTag(f),
        headers: {
          'x-file-name': Uri.encodeComponent(_baseName(send)),
          'content-disposition':
              "attachment; filename*=UTF-8''${_rfc5987(_baseName(send))}",
        },
        sent: (at) {
          prog['sent'] = at;
          if (at >= total) prog['done'] = true;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastPush > 300) {
            lastPush = now;
            _changed();
          }
        },
      );
      prog['done'] = true;
    } catch (e) {
      streaming.remove(id);
      _changed();
      rethrow;
    }
    _changed();
    if (from < 0) return;
    _note(
      'Sent ${_baseName(path)} to $remote'
      '${from > 0 ? ' (resumed at ${_size(from)})' : ''}',
    );
  }

  /// Send [f] whole, or the piece a resuming phone asks for with `Range`
  /// (A5: a 40 MB FLAC that drops on a train picks up where it stopped).
  /// [sent] hears the absolute position after each chunk, so progress
  /// counts what the phone already had. Returns where it started, or -1
  /// when the range was past the end (416).
  Future<int> _sendFile(
    HttpRequest req,
    File f, {
    required ContentType type,
    required String etag,
    Map<String, String> headers = const {},
    void Function(int at)? sent,
  }) async {
    final total = f.lengthSync();
    final want = byteRange(
      req.headers.value('range'),
      req.headers.value('if-range'),
      etag,
      total,
    );
    final r = req.response
      ..headers.set('accept-ranges', 'bytes')
      ..headers.set('etag', etag);
    headers.forEach(r.headers.set);
    if (want != null && want.$2 < 0) {
      r
        ..statusCode = 416
        ..headers.set('content-range', 'bytes */$total');
      await r.close();
      return -1;
    }
    final (first, last) = want ?? (0, total - 1);
    r
      ..statusCode = want == null ? 200 : 206
      ..headers.contentType = type
      ..contentLength = last - first + 1;
    if (want != null) {
      r.headers.set('content-range', 'bytes $first-$last/$total');
    }
    var at = first;
    sent?.call(at);
    await r.addStream(
      f.openRead(first, last + 1).map((c) {
        at += c.length;
        sent?.call(at);
        return c;
      }),
    );
    await r.close();
    return first;
  }

  Future<String> _transcode(String path, Quality q) =>
      ffmpeg!.transcode(path, q, home.cache, pathDigest(path));

  Future<PreparedCopy> _sendFormat(
    String path,
    FormatProfile format, {
    bool phone = true,
  }) => prepareCopy(
    source: path,
    target: format,
    ffmpeg: ffmpeg,
    receiverIsPhone: phone,
    encode: (target) =>
        awake(() => _transcode(path, Quality.fromProfile(target))),
  );

  String _copyName(String original, String output) =>
      '${_stemOf(_baseName(original))}${_extOf(output)}';

  Future<void> _bundleUpload(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    // Older phone builds put provider secrets directly in config.toml.
    // Accept only uploads made by a client using the portable exporter.
    if (req.headers.value('x-maian-portable-bundle') != '1') {
      await req.drain<void>();
      return _json(req, {
        'error': 'Update the phone to upload a portable backup',
      }, 426);
    }
    final t = DateTime.now();
    String two(int n) => n.toString().padLeft(2, '0');
    final ts =
        '${t.year}${two(t.month)}${two(t.day)}_${two(t.hour)}${two(t.minute)}${two(t.second)}';
    final dest = File(
      '${home.backups.path}/mai_an_lab_state_${ts}_portable.zip',
    );
    int? n;
    await for (final p in multipartParts(req)) {
      if (n == null) {
        n = await saveStream(p.body, dest);
      } else {
        await p.body.drain<void>();
      }
    }
    if (n == null) {
      return _json(req, {'error': 'No bundle file provided'}, 400);
    }
    _note('Saved state bundle (${_size(n)}) to ${dest.path}');
    _changed();
    await _json(req, {'status': 'ok', 'saved_path': dest.path});
  }

  final _uploads = BackgroundUploads();

  Future<void> _prepareUpload(HttpRequest req) async {
    final owner = _keyOf(req);
    if (owner == null || owner['kind'] != 'phone') {
      return _fail(req, 401, 'Pair this phone first');
    }
    if (req.contentLength <= 0 || req.contentLength > 65536) {
      return _fail(req, 400, 'Invalid reservation size');
    }
    final info = await _readJson(req);
    final path = info?['path'],
        size = info?['size'],
        temporary = info?['cacheOnly'];
    if (info == null ||
        path is! String ||
        !path.startsWith('/') ||
        !_receivable.contains(_extOf(path).toLowerCase()) ||
        size is! int ||
        size <= 0 ||
        size > UploadTicket.limit ||
        temporary is! bool) {
      return _fail(req, 400, 'Invalid track reservation');
    }
    if (temporary) {
      if (role == DeviceRole.server)
        return _fail(req, 409, 'No player on a server');
      final uid = owner['uid'] as String? ?? '';
      if (playback.backgroundCopy(path, uid, size) == null) {
        return _json(req, {'skip': true});
      }
      owner['uid'] = uid;
    }
    final ticket = _uploads.issue(
      owner,
      req.headers.value('authorization')!.substring(7).trim(),
      size,
      path,
      {
        'phone_path': path,
        'size': size,
        for (final k in [
          'artist',
          'album',
          'title',
          'remaining',
          'dsp_features',
        ])
          if (info.containsKey(k)) k: info[k],
      },
      temporary,
    );
    if (ticket == null) return _fail(req, 429, 'Too many pending uploads');
    return _json(req, {'id': ticket.id});
  }

  bool _validTicket(UploadTicket ticket) => keys.list().any(
    (d) => d['id'] == ticket.owner['id'] && d['kind'] == 'phone',
  );

  Future<void> _backgroundUpload(HttpRequest req) async {
    final ticket = _uploads.take(req.headers.value('x-maian-ticket'));
    if (ticket == null || !_validTicket(ticket))
      return _fail(req, 403, 'Expired upload');
    if (req.contentLength != ticket.wireLength)
      return _fail(req, 400, 'Wrong upload size');
    try {
      if (!ticket.cacheOnly) return await _receive(req, ticket: ticket);
      bool allowed() => role != DeviceRole.server && _validTicket(ticket);
      final copy = playback.backgroundCopy(
        ticket.path,
        ticket.owner['uid']! as String,
        ticket.size,
      );
      if (!allowed() ||
          copy == null ||
          !await playback.acceptBackgroundCopy(
            copy,
            ticket.size,
            ticket.open(req),
            allowed,
          )) {
        return _fail(req, 409, 'Copy no longer needed or invalid');
      }
      req.response.headers.set('x-maian-receipt', ticket.receipt);
      await _json(req, {'status': 'ok'});
    } catch (_) {
      await _fail(req, 400, 'Upload could not be verified or saved');
    }
  }

  Stream<FormPart> _sealedParts(HttpRequest req, UploadTicket ticket) async* {
    yield FormPart(
      'meta',
      null,
      Stream.value(utf8.encode(jsonEncode(ticket.meta))),
    );
    yield FormPart('file', _baseName(ticket.path), ticket.open(req));
  }

  Future<void> _receive(HttpRequest req, {UploadTicket? ticket}) async {
    if (ticket == null && !await _requireAuth(req)) return;
    final sender = ticket?.owner['name'] as String? ?? _deviceOf(req);
    // Taken now: connectionInfo is gone once the request body is read.
    final remote = _from(req);
    var meta = <String, Object?>{};
    var name = '';
    var size = 0;
    String? dir;
    var root = receiveDir;
    File? part;
    String? conversionNote;
    int? rejectStatus;
    String? rejectMessage;
    void reject(int status, String message) {
      rejectStatus ??= status;
      rejectMessage ??= message;
    }

    try {
      // The whole body is read, accepted or not: answering with upload data
      // still in flight would reset the connection under the phone.
      final parts = ticket == null
          ? multipartParts(req)
          : _sealedParts(req, ticket);
      await for (final p in parts) {
        if (p.name == 'meta') {
          try {
            final v = jsonDecode(await p.text());
            if (v is Map<String, Object?>) meta = v;
          } catch (_) {}
        } else if (p.name == 'file' && part == null && rejectStatus == null) {
          // The name only, never a path: the phone doesn't choose where we write.
          name = _safeName(_baseName(p.filename ?? ''));
          if (!_receivable.contains(_extOf(name).toLowerCase())) {
            reject(415, 'Not an audio file');
            await p.body.drain<void>();
            continue;
          }
          final why = await _cantReceive(
            int.tryParse('${meta['size'] ?? ''}') ?? 0,
          );
          if (why != null) {
            reject(507, why);
            await p.body.drain<void>();
            continue;
          }
          dir = root = waiting.root;
          final artist = _safeName('${meta['artist'] ?? ''}');
          final album = _safeName('${meta['album'] ?? ''}');
          if (artist.isNotEmpty && album.isNotEmpty && artist != 'Unknown') {
            dir = '$dir/$artist/$album';
          }
          try {
            Directory(dir).createSync(recursive: true);
          } on FileSystemException catch (e) {
            reject(507, e.message);
            await p.body.drain<void>();
            continue;
          }
          if (root == receiveDir) locations.ensureFolder(root);
          part = File('$dir/.maian_${pid}_${_seq++}.part');
          final live = incoming = {
            'name': name,
            'from': sender,
            'bytes': 0,
            'total': int.tryParse('${meta['size'] ?? ''}'),
            'at': DateTime.now().millisecondsSinceEpoch,
          };
          var lastPush = 0;
          size = await saveStream(
            p.body,
            part,
            onBytes: (n) {
              live['bytes'] = n;
              final now = DateTime.now().millisecondsSinceEpoch;
              if (now - lastPush > 300) {
                lastPush = now;
                _changed();
              }
            },
          );
        } else {
          await p.body.drain<void>();
        }
      }
      if (rejectStatus != null) {
        return await _json(req, {'error': rejectMessage}, rejectStatus!);
      }
      if (part == null) {
        return await _json(req, {'error': 'No file uploaded'}, 400);
      }
      if (size == 0) return await _json(req, {'error': 'Empty file'}, 400);
      final expected = int.tryParse('${meta['size'] ?? ''}');
      if (expected != null && expected != size) {
        return await _json(req, {'error': 'The upload was cut short'}, 400);
      }

      final raw = part;
      final prepared = await prepareCopy(
        source: raw.path,
        sourceName: name,
        target: layout.format,
        ffmpeg: ffmpeg,
        sending: false,
        encode: (profile) => ffmpeg!.convert(
          raw.path,
          profile,
          '${raw.path}.${profile.extension}',
        ),
      );
      conversionNote = prepared.note;
      if (prepared.path != raw.path) {
        part = File(prepared.path);
        raw.deleteSync();
        name = _copyName(name, part.path);
        size = part.lengthSync();
      }

      var dest = normalizeNfc('$dir/$name');
      // Built from plain names only, so it is inside; checked all the same.
      if (!isInside(root, dest)) {
        return await _json(req, {'error': 'Bad file name'}, 400);
      }
      var duplicate = false;
      final ext = _extOf(dest);
      final stem = dest.substring(0, dest.length - ext.length);
      final candidateDigest = await sha256.bind(part.openRead()).first;
      for (
        var n = 2;
        FileSystemEntity.typeSync(dest, followLinks: false) !=
            FileSystemEntityType.notFound;
        n++
      ) {
        final existing = File(dest);
        if (!FileSystemEntity.isLinkSync(dest) &&
            existing.existsSync() &&
            existing.lengthSync() == size &&
            candidateDigest == await sha256.bind(existing.openRead()).first) {
          duplicate = true;
          break;
        }
        dest = '$stem ($n)$ext';
      }
      if (ticket != null && !_validTicket(ticket))
        return _fail(req, 403, 'Pairing revoked');
      if (!duplicate) {
        renameFileRetrying(part, dest);
        part = null;
        dest = settle(dest);
      }
      final dsp = meta['dsp_features'];
      if (dsp is Map<String, Object?> && !duplicate) cache.put(dest, dsp);
      // A song this Mac asked the phone for joins that song when the folder
      // is scanned, with no matching; any other file joins as it does now.
      final asked =
          meta['song_uid'] as String? ??
          switch (meta['phone_path']) {
            final String p when p.isNotEmpty => _songOfPhonePath(p),
            _ => null,
          };
      final waits = duplicate
          ? isInside(waiting.dir.path, dest)
          : waiting.add(dest, uid: asked);
      if (!waits) {
        locations.fileLanded(dest, songUid: asked);
      }
      if (ticket == null) _seen(sender, remote, req: req);
      if (!duplicate) {
        received.insert(0, {
          'name': _baseName(dest),
          'path': dest,
          'from': sender,
          'at': DateTime.now().millisecondsSinceEpoch,
          'size': size,
        });
        if (received.length > 200) received.removeRange(200, received.length);
        home.store.saveList('received', received);
      }
      final remaining = int.tryParse('${meta['remaining'] ?? 0}') ?? 0;
      _note(
        'Received ${_baseName(dest)} from $sender${duplicate ? ' (duplicate)' : ''}'
        '${remaining > 0 ? ' ($remaining to go)' : ''}',
      );
      if (!duplicate) _batchReceived++;
      if (remaining <= 0 && _batchReceived > 0) {
        _notify(
          'From $sender',
          _batchReceived == 1
              ? 'Received ${_baseName(dest)}'
              : 'Received $_batchReceived songs',
        );
        _batchReceived = 0;
      }
      _changed();
      if (conversionNote != null) _note('Received $name. $conversionNote');
      if (ticket != null) {
        req.response.headers.set('x-maian-receipt', ticket.receipt);
        req.response.headers.set('x-maian-duplicate', duplicate.toString());
        return _json(req, {'status': 'ok'});
      }
      await _json(req, {
        'status': 'ok',
        'path': dest,
        'duplicate': duplicate,
        'conversion_note': ?conversionNote,
      });
    } finally {
      if (incoming != null) {
        incoming = null;
        _changed();
      }
      try {
        part?.deleteSync();
      } catch (_) {}
    }
  }

  /// The phone confirmed [ids]: into the sent history.
  void _delivered(List<String> ids, String device) {
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final t in queue.items) {
      final id = '${t['id']}';
      if (!ids.contains(id)) continue;
      final p = streaming.remove(id);
      sent.insert(0, {
        'id': id,
        'title': t['title'],
        'artist': t['artist'],
        'album': t['album'],
        'quality': t['quality'],
        'size': (p?['total'] as int?) ?? _fileSize('${t['path']}'),
        'to': device,
        'at': now,
      });
    }
    if (sent.length > 200) sent.removeRange(200, sent.length);
    home.store.saveList('sent', sent);
  }

  void _loadSent() {
    _importList(home.sentFile, 'sent');
    sent = home.store.list('sent');
  }

  void _loadReceived() {
    _importList(home.receivedFile, 'received');
    received = [
      for (final r in home.store.list('received'))
        if (File((r['path'] as String?) ?? '').existsSync()) r,
    ];
  }

  void _importList(File legacy, String table) => home.store.importLegacy(
    legacy,
    (text) => home.store.saveList(table, [
      for (final r in jsonDecode(text) as List)
        if (r is Map<String, Object?>) r,
    ]),
  );

  /// The offered phone app (or engine) build. Served from the copy in
  /// updates/, so a rebuild mid-download can't change the bytes under the
  /// phone.
  Future<void> _appApk(HttpRequest req, OfferSlot slot) async {
    if (!_authorized(req)) {
      return _json(req, {'error': 'Unauthorized'}, 401);
    }
    final c = slot.current;
    final f = slot.apk;
    final isEngine = slot == updates.engine;
    if (c == null || !f.existsSync()) {
      return _json(req, {
        'error': isEngine
            ? 'No engine update on offer'
            : 'No app update on offer',
      }, 404);
    }
    final who = _deviceOf(req);
    _seen(who, _from(req), req: req);
    _note(
      '$who is downloading ${isEngine ? 'the Soulseek engine' : 'Mai An'} '
      '${c['version_name']} (${c['version_code']})',
    );
    slot.downloads++;
    updates.setPhoneStatus({
      'state': 'downloading',
      'device': who,
    }, target: isEngine ? 'engine' : 'app');
    final total = f.lengthSync();
    // A resumed download keeps what the phone said it had, so the bar
    // doesn't drop back while the next report is on its way.
    final had = slot.served;
    final kept = had != null && had['done'] == null && had['device'] == who
        ? had['got']
        : null;
    slot.served = {
      'sent': 0,
      'total': total,
      'at': DateTime.now().millisecondsSinceEpoch,
      'device': who,
      'got': ?kept,
    };
    var n = 0, lastPush = 0;
    try {
      await _sendFile(
        req,
        f,
        type: ContentType('application', 'vnd.android.package-archive'),
        etag: '"${c['sha256']}"',
        headers: {'x-sha256': '${c['sha256']}'},
        sent: (at) {
          n = at;
          slot.served?['sent'] = n;
          final now = DateTime.now().millisecondsSinceEpoch;
          if (now - lastPush > 300) {
            lastPush = now;
            _changed();
          }
        },
      );
      // Sent is not arrived: over the relay megabytes still sit in the
      // link. A phone that reports what it has is done when it says so
      // ([_appStatus]); an older one, when the last byte leaves here.
      final now = DateTime.now().millisecondsSinceEpoch;
      final sv = slot.served;
      if (sv != null) sv[sv['got'] == null ? 'done' : 'sent_all'] = now;
    } catch (e) {
      slot.served?['error'] = 'The download stopped at ${_size(n)}';
      _changed();
      rethrow;
    }
    _changed();
  }

  /// The phone's progress with the offered build, for the control page.
  Future<void> _appStatus(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req) ?? {};
    final state = '${body['state'] ?? ''}';
    const states = {
      'downloading',
      'downloaded',
      'installing',
      'installed',
      'failed',
      'declined',
    };
    if (!states.contains(state)) {
      return _json(req, {'error': 'Unknown state'}, 400);
    }
    final target = body['target'] == 'engine' ? 'engine' : 'app';
    final slot = updates.slot(target);
    final what = target == 'engine' ? 'Soulseek engine' : 'App';
    final who = _deviceOf(req);
    _seen(who, _from(req), req: req);
    final before = slot.phoneStatus?['state'];
    final sv = slot.served;
    if (state == 'downloading' && body['got'] is int) {
      // Progress from the phone: what has really arrived there.
      if (sv != null && sv['done'] == null) {
        sv['got'] = body['got'];
        if (body['total'] is int && (body['total'] as int) > 0) {
          sv['total'] = body['total'];
        }
        sv.remove('error');
        _changed();
      }
      // Never a change of state: a late one mustn't undo "downloaded".
      return _json(req, {'status': 'ok'});
    } else if (sv != null && sv['done'] == null && state != 'downloading') {
      sv['done'] = DateTime.now().millisecondsSinceEpoch;
    }
    updates.setPhoneStatus({
      'state': state,
      'device': who,
      if (body['error'] != null) 'error': '${body['error']}',
    }, target: target);
    if (state == 'failed') {
      _note('$what update on $who failed: ${body['error'] ?? 'unknown error'}');
    } else if (state == 'installing') {
      _note(
        '$who is installing the ${target == 'engine' ? 'engine ' : ''}update',
      );
    } else if (state == 'installed' && before != 'installed') {
      final c = slot.current;
      final name = target == 'engine' ? 'Soulseek engine' : 'Mai An';
      _note(
        '$who runs the offered ${target == 'engine' ? 'engine ' : ''}build',
      );
      _notify(
        target == 'engine' ? 'Soulseek engine updated' : 'Phone app updated',
        c == null
            ? who
            : '$who now runs $name ${c['version_name']} (${c['version_code']})',
      );
    }
    await _json(req, {'status': 'ok'});
  }

  /// The phone's link journal events (5.1 N0), sent whenever it is
  /// connected; the reply's `cursor` is the last one kept, so a batch sent
  /// again after a lost reply is taken once.
  Future<void> _linkJournal(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    final events = body?['events'];
    if (events is! List) return _json(req, {'error': 'Invalid JSON'}, 400);
    final who = _deviceOf(req);
    _seen(who, _from(req), req: req);
    final was = linkWatch.journal.lastSeq;
    final cursor = linkWatch.journal.addFrom(who, events);
    // The phone's own stream events, in this computer's log file too, so
    // one file tells both sides (5.3).
    for (final e in linkWatch.journal.since(was)) {
      if (e.dev == who && e.kind.startsWith('stream.')) {
        log?.call('[$who] ${StreamWatch.line(e.kind, e.data)}');
      }
    }
    await _json(req, {'status': 'ok', 'cursor': cursor});
  }

  /// A problem report from the phone: kept for the page, and a notification.
  Future<void> _report(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    final who = _deviceOf(req);
    _seen(who, _from(req), req: req);
    final r = reports.add(body, device: who);
    final bug = r['kind'] == 'bug';
    _note(
      '${bug ? 'Problem report' : 'Error report'} from $who: ${r['title']}',
    );
    _notify(
      bug ? 'Problem report from $who' : 'Error on $who',
      '${r['title']}',
    );
    _changed();
    await _json(req, {'status': 'ok', 'id': r['id']});
  }

  // ── companion v2: health and playlists ───────────────────────────────────

  /// A JSON body up to [max] bytes, gzip if the phone says so.
  Future<Map<String, Object?>?> _readBigJson(
    HttpRequest req, {
    int max = 64 << 20,
  }) async {
    Stream<List<int>> body = req.cast<List<int>>();
    if ((req.headers.value('content-encoding') ?? '').contains('gzip')) {
      body = gzip.decoder.bind(body);
    }
    final bytes = BytesBuilder(copy: false);
    await for (final c in body) {
      bytes.add(c);
      if (bytes.length > max) {
        throw const FormatException('Too large');
      }
    }
    try {
      final v = jsonDecode(utf8.decode(bytes.takeBytes()));
      return v is Map<String, Object?> ? v : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> _health(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    final who = _deviceOf(req);
    _seen(who, _from(req), req: req);
    health.record(body, who);
    _changed();
    await _json(req, {'status': 'ok'});
  }

  /// Link protocol 3: the phone syncs its catalogue with this one (core's
  /// `sync_link.dart`): `hello`, `pull` (what the phone lacks) and `accept`
  /// (what this Mac lacks), each one page.
  Future<void> _sync(HttpRequest req, String op) async {
    if (!await _requireAuth(req)) return;
    final who = _deviceOf(req);
    final remote = _from(req);
    final body = await _readBigJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    // Another computer (5.0 C.3) is not a phone on the page.
    final key = _keyOf(req);
    final peer = key?['kind'] == 'computer' ? key!['uid'] as String? : null;
    if (peer != null) {
      peers.seenAt(peer, req.connectionInfo?.remoteAddress.address ?? '');
    } else {
      _seen(who, remote, req: req);
    }
    if (op == 'hello' &&
        body['device'] is String &&
        !await _welcome(req, body['device']! as String)) {
      return _json(req, {'error': 'Unauthorized'}, 401);
    }
    if ((op == 'pull' || op == 'hello') && body['vector'] is Map) {
      _notePull(peer ?? key?['uid'] as String?, who, body['vector'] as Map);
    }
    final Map<String, Object?> out;
    try {
      out = await _syncAnswer.handle(op, body);
    } on FormatException catch (e) {
      return _json(req, {'error': e.message}, 400);
    } on TypeError {
      return _json(req, {'error': 'Not a sync request'}, 400);
    }
    {
      final rows = op == 'pull' ? out['rows'] : body['rows'];
      final uid = peer ?? key?['uid'] as String? ?? _phoneUid(who);
      final n = rows is List ? rows.length : 0;
      final pull = op == 'pull';
      if (uid != null && n > 0) {
        rounds.show(uid, SyncStep.moving(incoming: !pull, rows: n));
      } else if (uid != null && op == 'hello' && _justAsked) {
        rounds.show(uid, const SyncStep.comparing());
      }
      rounds.came(who, got: pull ? n : 0, sent: pull ? 0 : n);
    }
    if (peer == null) {
      // The phone taking rows in (pull) or handing them here (accept).
      final rows = op == 'pull' ? out['rows'] : body['rows'];
      final n = rows is List ? rows.length : 0;
      if (n > 0) _filling(who, n, toPhone: op == 'pull');
    }
    if (op == 'accept' && (body['rows'] as List? ?? const []).isNotEmpty) {
      // Answered once the matching is done, so the phone's next pull has
      // the joins; the matching itself runs off this isolate.
      await _syncAccepted(_deviceOf(req), peer: peer);
    }
    await _json(req, {'status': 'ok', ...out});
  }

  /// Catalogue changes moving between a phone and this computer right now,
  /// for the "filling up" animation: name → rows this burst, each way.
  final _fillingNow = <String, ({int toPhone, int toMac})>{};
  Timer? _fillingEnd;

  /// How long a card keeps filling after the last page went out.
  static const _fillLinger = Duration(milliseconds: 2500);

  void _filling(String phone, int rows, {required bool toPhone}) {
    final was = _fillingNow[phone] ?? (toPhone: 0, toMac: 0);
    _fillingNow[phone] = toPhone
        ? (toPhone: was.toPhone + rows, toMac: was.toMac)
        : (toPhone: was.toPhone, toMac: was.toMac + rows);
    _fillingEnd?.cancel();
    _fillingEnd = Timer(_fillLinger, () {
      _fillingNow.clear();
      _changed();
    });
    _changed();
  }

  Map<String, Map<String, int>> fillingNow() => {
    for (final e in _fillingNow.entries)
      e.key: {'to_phone': e.value.toPhone, 'to_mac': e.value.toMac},
  };

  late final _matcher = Matcher('${home.root.path}/catalogue.db');

  late final _syncAnswer = SyncResponder(
    EngineStore(home.sync, name: deviceName, kind: 'mac'),
  );

  /// [from]'s changes were applied to the catalogue: another phone that is
  /// live comes to get them, and the other computers ([peer]: the one they
  /// came from, when a computer).
  Future<void> _syncAccepted(String from, {String? peer}) async {
    peers.changed();
    library.synced();
    if (_factsHere) facts.settle();
    await letGoneGo();
    joining.meet();
    // A song the phone edited may need its tags rewritten on this Mac's
    // copies.
    locations.projectSoon();
    // Songs the two devices made on their own may be one recording: sure
    // ones are merged, unsure ones wait in To review. Decided here, once:
    // by the computer a phone synced with, and between two computers by
    // the one whose id sorts first, so two never merge the same songs.
    ({int merged, int reviews}) m;
    try {
      m = peer != null && home.sync.deviceUid.compareTo(peer) > 0
          ? (merged: 0, reviews: 0)
          : await _matcher.run();
    } catch (e) {
      _note('Library: songs on two devices could not be compared ($e)');
      m = (merged: 0, reviews: 0);
    }
    if (m.merged > 0) library.synced();
    if (m.merged + m.reviews > 0) {
      _note(
        'Library: ${m.merged} songs found on two devices and joined'
        '${m.reviews > 0 ? ', ${m.reviews} to look at in To review' : ''}',
      );
    }
    _syncSeq = _ownSeq();
    // The phone that sent them hears of the matches too.
    live.poke('library', except: m.merged + m.reviews > 0 ? null : from);
    _changed();
    // Synced invites or queued friend handshakes take effect at once (P2).
    unawaited(friends.syncArrived());
    // New songs may be ones this computer keeps (5.0 D.3).
    unawaited(layout.fill());
  }

  /// How far this Mac's own catalogue changes have got, as last looked at:
  /// without those of a pass that still fills in what songs lack.
  int? _syncSeq;

  int _ownSeq() =>
      (home.sync.vector()[home.sync.deviceUid] ?? 0) - facts.untold;

  /// What the catalogue had seen at the last look, for the other computers.
  String? _peersSeen;

  /// Any change in the catalogue (this computer's own, or a phone's that
  /// arrived) goes on to the other computers; and a round every few
  /// minutes regardless.
  /// What this computer's network lets through changed (the router
  /// opened the port, a new network check), or a phone came that hasn't
  /// heard it: told over the live link, for the phone's status line (5.3
  /// direct first). Facts only, no address.
  void _sayReach() {
    final r = p2pReach(remote.status());
    if (r == null) return;
    final k = jsonEncode(r);
    if (k != _reachSaid) {
      _reachSaid = k;
      _reachTold = Expando();
    }
    for (final p in live.peers) {
      if (_reachTold[p] == true) continue;
      _reachTold[p] = true;
      p.send({
        't': 'p2p.addrs',
        'id': remote.id,
        'addrs': remote.shareAddrs,
        'reach': r,
      });
    }
  }

  /// How the link reached the phone, in one plain line (5.3 direct
  /// first): direct or through the relay, and why, with both ends'
  /// network facts. Null while no phone is on the tunnel.
  String? get remoteDialLine {
    final phone = live.peers.where((p) => p.ip == 'remote').firstOrNull;
    if (phone == null) return null;
    return p2pDialLine(
      remote.status(),
      name: phone.device,
      peer: phone.reach,
      here: 'this computer',
      far: 'across the internet',
      weak: playback.phoneWeak,
    );
  }

  String? _reachSaid;
  Expando<bool> _reachTold = Expando();

  void _peersWatch() {
    joining.tick();
    if (p2p) unawaited(remote.refreshGate());
    // Home again: the link has nothing left to carry.
    if (peers.all.every((p) => p.via == null) && !joining.busy) {
      unawaited(peerLink.closeIfIdle());
    }
    if (peers.all.isEmpty) return;
    peers.tick();
    if (!home.catalogueOpen) return;
    final v = {...home.sync.vector(), home.sync.deviceUid: _ownSeq()};
    final now = (v.keys.toList()..sort()).map((k) => '$k=${v[k]}').join(',');
    final before = _peersSeen;
    _peersSeen = now;
    if (before != null && before != now) peers.changed();
  }

  /// What the Mac changed itself (a scan, a merge it decided) reaches a live
  /// phone: noticed here, not hooked, so any writer counts, the scan's own
  /// connection too. Only once the catalogue is open (a phone has synced).
  void _pokeOwnChanges() {
    if (!home.catalogueOpen) return;
    final seq = _ownSeq();
    final before = _syncSeq;
    _syncSeq = seq;
    if (before != null && seq != before && live.up) live.poke('library');
  }

  Future<void> _libraryOps(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    _seen(_deviceOf(req), _from(req), req: req);
    await _json(req, {'status': 'ok', 'ops': library.wire});
  }

  Future<void> _libraryAck(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    final who = _deviceOf(req);
    _seen(who, _from(req), req: req);
    final results = body['results'] as List? ?? const [];
    final failedBefore = library.failures.length;
    library.ack(results);
    final ok = results.whereType<Map>().where((r) => r['ok'] == true).length;
    final failed = library.failures.length - failedBefore;
    if (ok > 0) {
      _note(
        '$who applied $ok playlist edit${ok == 1 ? '' : 's'} from this computer',
      );
    }
    if (failed > 0) {
      _note(
        '$who refused $failed playlist edit${failed == 1 ? '' : 's'}: '
        '${library.failures.last['error']}',
      );
    }
    _changed();
    await _json(req, {'status': 'ok'});
  }

  Future<void> _pending(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    await _json(req, {
      'status': 'ok',
      'count': queue.items.length,
      'transfers': queue.items,
    });
  }

  Future<void> _queueRequest(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    final tracks = [
      for (final t in (body['tracks'] as List? ?? const []))
        if (t is Map) Map<String, Object?>.from(t),
    ];
    final queued = await queueTracks(
      tracks,
      quality: '${body['quality'] ?? 'aac_vbr_max'}',
      precomputeDsp: body['precompute_dsp'] != false,
    );
    await _json(req, {'status': 'ok', 'queued': queued.length});
  }

  /// Send to (computer) from a phone (5.3 H4): marks songs (by uid) to keep here, or unmarks them (`on`
  /// false). The fill gets them on the stream path, from whichever device
  /// has them. Songs the catalogue doesn't list yet come back in `unknown`;
  /// `choice` is what this computer keeps (mirror, independent).
  Future<void> _keepRequest(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req);
    if (body == null) return _json(req, {'error': 'Invalid JSON'}, 400);
    if (!home.catalogueOpen) {
      return _json(req, {'error': 'The library is not open yet'}, 503);
    }
    final known = <String>[], unknown = <String>[];
    for (final u in {
      for (final u in (body['songs'] as List? ?? const [])) '$u',
    }) {
      (home.catalogue.songIdByUid(u) == null ? unknown : known).add(u);
    }
    final changed = layout.mark(known, on: body['on'] != false);
    await _json(req, {
      'status': 'ok',
      'changed': changed,
      'unknown': unknown,
      'choice': layout.choice,
    });
  }

  Future<void> _ack(HttpRequest req) async {
    if (!await _requireAuth(req)) return;
    final body = await _readJson(req) ?? {};
    final who = _deviceOf(req);
    final ids = body['clear_all'] == true
        ? [for (final t in queue.items) '${t['id']}']
        : [for (final i in (body['ids'] as List? ?? const [])) '$i'];
    _delivered(ids, who);
    if (body['clear_all'] == true) {
      clearQueue();
    } else {
      removeTransfers(ids);
    }
    await _json(req, {'status': 'ok', 'remaining': queue.items.length});
  }

  /// Drop transfers by id (the phone fetched them, or the user removed
  /// them), and delete outbox copies nothing needs any more.
  void removeTransfers(List<String> ids) {
    final gone = [
      for (final t in queue.items)
        if (ids.contains('${t['id']}')) ..._transferPaths(t),
    ];
    queue.ack(ids);
    _cleanOutbox(gone);
    _changed();
  }

  void clearQueue() {
    final gone = [for (final t in queue.items) ..._transferPaths(t)];
    queue.clear();
    _cleanOutbox(gone);
    _changed();
  }

  Iterable<String> _transferPaths(Map<String, Object?> transfer) sync* {
    yield '${transfer['path']}';
    if (transfer['outbox_input'] case final String input) yield input;
  }

  List<Map<String, Object?>> _publishTransfers(
    List<Map<String, Object?>> prepared,
  ) {
    final unique = {
      for (final t in prepared)
        if (File('${t['path']}').existsSync()) t['id']: t,
    };
    if (unique.isEmpty) return const [];
    // A retry must keep the URL and the bytes already offered to the phone.
    for (final t in queue.items) {
      if (unique.containsKey(t['id']) &&
          t['prepared'] == true &&
          File('${t['path']}').existsSync()) {
        unique[t['id']] = t;
      }
    }
    final discarded = [
      for (final t in [...queue.items, ...prepared])
        if (unique[t['id']] case final next?)
          if (next['path'] != t['path']) '${t['path']}',
    ];
    final published = unique.values.toList();
    queue.addAll(published);
    _cleanOutbox(discarded);
    return published;
  }

  void _cleanOutbox(Iterable<String> paths) {
    final box = home.outbox.path;
    for (final p in paths) {
      // Only our own copies: a file sent by path belongs to the user.
      if (!isInside(box, p) ||
          queue.hasPath(p) ||
          queue.items.any((t) => t['outbox_input'] == p)) {
        continue;
      }
      try {
        File(p).deleteSync();
        // A song asked for has a folder of its own in the outbox.
        var dir = File(p).parent;
        while (dir.path != box &&
            isInside(box, dir.path) &&
            dir.listSync().isEmpty) {
          dir.deleteSync();
          dir = dir.parent;
        }
      } catch (_) {}
    }
  }

  // ── sending to the phone ─────────────────────────────────────────────────

  /// Analyses [path] in the background, letting songs go first: at most
  /// 10 s, as the phone that asked is waiting.
  Future<Map<String, Object?>> _analyse(Ffmpeg ff, String path) async {
    await songs.turn(atMost: const Duration(seconds: 10));
    return analyseFile(ff.background, path, home.tmp);
  }

  /// features for [path]: the cache, else computed here (needs ffmpeg).
  Future<Map<String, Object?>?> featuresFor(String path) async {
    if (!File(path).existsSync()) return null;
    final hit = cache.get(path);
    if (hit != null) return hit;
    final ff = ffmpeg;
    if (ff == null) return null;
    try {
      final f = await awake(() => pool.run(() => _analyse(ff, path)));
      cache.put(path, f);
      return f;
    } catch (e) {
      _note('Feature extraction failed for ${_baseName(path)}: $e');
      return null;
    }
  }

  /// `queue_tracks_for_transfer`: prepare (features, AAC encode) and enqueue
  /// [tracks] for the phone. The whole batch is published at once: the phone
  /// polls the pending list, and publishing track by track made it offer
  /// the first one alone and the rest in a second pop-up.
  Future<List<Map<String, Object?>>> queueTracks(
    List<Map<String, Object?>> tracks, {
    String quality = 'aac_vbr_max',
    bool precomputeDsp = true,
  }) async {
    final recipient = home.catalogueOpen
        ? _phoneUid(_activeDevice() ?? settings.lastClient)
        : null;
    final stored = recipient == null
        ? null
        : home.catalogue.db.select(
            'SELECT keep_format FROM devices WHERE uid = ?',
            [recipient],
          ).firstOrNull?['keep_format'];
    final profile = effectiveDownloadFormat(
      deviceFormat: FormatProfile.tryParse(stored) ?? FormatProfile.original,
      requestedTier: Quality.parse(quality).profile,
    );
    final q = Quality.fromProfile(profile);
    final ip = await lanIp();
    final todo = [
      for (final t in tracks)
        if (t['path'] is String && File(t['path']! as String).existsSync()) t,
    ];
    if (todo.isEmpty) return const [];
    final cancel = _Cancel();
    _prepCancels.add(cancel);
    _prepTotal += todo.length;
    _changed();
    try {
      final results = await Future.wait([
        for (final t in todo) _prepOne(t, q, q.wire, ip, precomputeDsp, cancel),
      ]);
      final queued = [
        for (final r in results)
          if (r != null) r,
      ];
      if (cancel.set) {
        _cleanOutbox(queued.map((t) => '${t['path']}'));
        _note('Send cancelled');
        return const [];
      }
      final published = _publishTransfers(queued);
      if (published.isNotEmpty) {
        live.poke('transfers');
        _needPhone('songs to send');
      }
      _note(
        'Queued ${published.length} track${published.length == 1 ? '' : 's'} for the phone '
        '(${queue.items.length} waiting)',
      );
      return published;
    } finally {
      _prepCancels.remove(cancel);
      _prepTotal -= todo.length;
      if (_prepCancels.isEmpty) _prepDone = 0;
      _changed();
    }
  }

  Future<Map<String, Object?>?> _prepOne(
    Map<String, Object?> t,
    Quality q,
    String qualityWire,
    String ip,
    bool precompute,
    _Cancel cancel,
  ) => _prepPool.run(() async {
    if (cancel.set) return null;
    final path = t['path']! as String;
    final tags = await ffmpeg?.tags(path) ?? const {};
    final title =
        _nonEmpty(t['title']) ?? tags['title'] ?? _stemOf(_baseName(path));
    _prepTitle = title;
    _changed();
    Map<String, Object?>? dsp;
    if (precompute) dsp = await featuresFor(path);
    // What the phone will fetch: the encode when there is one. Away from
    // home it says how much that is before it downloads (A5).
    final id = transferId(path, qualityWire);
    final existing = queue.items
        .where(
          (t) =>
              t['id'] == id &&
              t['prepared'] == true &&
              File('${t['path']}').existsSync(),
        )
        .firstOrNull;
    if (existing != null) return existing;
    final prepared = await _sendFormat(path, q.profile);
    final String send;
    Directory? staging;
    try {
      staging = home.outbox.createTempSync('transfer-');
      send = (await File(
        prepared.path,
      ).copy('${staging.path}/${_copyName(path, prepared.path)}')).path;
    } catch (e) {
      _note('Could not prepare ${_baseName(path)}: $e');
      try {
        staging?.deleteSync(recursive: true);
      } on FileSystemException catch (_) {}
      return null;
    }
    _prepDone++;
    _changed();
    final ext = _extOf(send).replaceFirst('.', '');
    // The phone rebuilds the host part from the address it actually reached
    // us on (USB tunnel vs LAN); stream_path is what it needs.
    final streamPath =
        '/api/v1/tracks/stream?path=${Uri.encodeQueryComponent(send).replaceAll('+', '%20')}'
        '&quality=${prepared.applied.wire}';
    return {
      'id': id,
      'title': title,
      'artist': _nonEmpty(t['artist']) ?? tags['artist'] ?? 'Unknown',
      'album': _nonEmpty(t['album']) ?? tags['album'] ?? 'Unknown Album',
      'path': send,
      if (isInside(home.outbox.path, path)) 'outbox_input': path,
      'quality': prepared.applied.wire,
      'requested_quality': q.wire,
      'prepared': true,
      if (prepared.note != null) 'conversion_note': prepared.note,
      'extension': ext,
      'stream_url': 'http://$ip:$port$streamPath',
      'stream_path': streamPath,
      'size': _fileSize(send),
      'dsp_features': dsp,
      'timestamp': DateTime.now().millisecondsSinceEpoch / 1000,
    };
  });

  void cancelPreparing() {
    for (final c in _prepCancels) {
      c.set = true;
    }
  }

  // ── what the UI shows ────────────────────────────────────────────────────

  /// Records the same sticky Stop request that the runner receives through
  /// household sync. A browser connected to this Companion can stop a job
  /// even while the phone that requested it is away.
  bool stopAddressedDownload(String id) {
    if (!home.catalogueOpen) return false;
    final jobs = DownloadJobs(home.catalogue);
    if (jobs.get(id) == null) return false;
    if (jobs.requestCancel(id)) {
      peers.changed();
      live.poke('library');
      _changed();
    }
    return true;
  }

  Future<Map<String, Object?>> snapshot() async {
    final ifaces = await localInterfaces();
    final now = DateTime.now();
    final backups = home.backups.existsSync()
        ? (home.backups.listSync().whereType<File>().toList()..sort(
            (a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()),
          ))
        : <File>[];
    final cl = clients.values.toList()
      ..sort((a, b) => b.lastSeen.compareTo(a.lastSeen));
    final devices = home.catalogueOpen
        ? householdDevices(home.catalogue)
        : const <DeviceRecord>[];
    final names = {for (final device in devices) device.uid: device.name};
    return {
      'version': appVersion,
      'notifications': ?notificationsState(),
      'facts': ?(_factsHere && home.catalogueOpen ? facts.card() : null),
      'name': deviceName,
      'ips': [
        for (final i in ifaces)
          if (!i.vpn) i.ip,
      ],
      'port': port,
      'pin': pin,
      'pin_paused': ?pinGuard.said,
      'remote': {
        ...remote.toJson(),
        'dial': ?remoteDialLine,
        if (playback.phoneWeak) 'weak': true,
      },
      'ffmpeg': ffmpeg?.path,
      'cached_tracks': cache.length,
      'receive_dir': receiveDir,
      'mac': await _macInfo(),
      'songs': home.catalogueOpen ? _songCount() : null,
      'last_client': settings.lastClient,
      'first_run': firstRunDue,
      'away': away.explain(),
      'clients': [
        for (final c in cl)
          {
            'name': c.name,
            'device_id': c.id,
            'ip': c.ip,
            'ago': now.difference(c.lastSeen).inSeconds,
            'app_version': c.appVersion,
            'app_package': c.appPackage,
            'engine_version': c.engineVersion,
            'link': c.link,
            'link_ok': c.link >= minPhoneLink,
            'rtt': c.rtt,
            'cache': c.streamCache,
          },
      ],
      'update': {
        'current': updates.current,
        'phone': updates.phoneStatus,
        'downloads': updates.downloads,
        'watch_dir': updates.watchDir,
        'watch_error': updates.watchError,
        'auto': updates.auto,
        'draft_notes': updates.draftNotes,
      },
      'engine_update': {
        ...updates.engine.toJson(),
        'watch_dir': updates.engineWatchDir,
        'watch_error': updates.engineWatchError,
        'app_signer': updates.appSigner,
      },
      'notify': settings.notify,
      'artist_art': showsArtists,
      'companion_update': ?selfUpdate?.toJson(),
      'catalogue': {
        'rev': locations.rev,
        'busy': locations.busy,
        'folders': locations.ownCount,
      },
      'mcp': {'on': mcpKey.on, 'rev': mcp.usedRev},
      'page': {'on': pageHandler != null, 'rev': pageAccess.rev},
      'music_apps': {'on': musicAppsOn, 'rev': musicApps.rev},
      'friends': {
        'rev': friends.rev,
        'unread': friends.unread,
        'can_send': friends.canSend,
        'shared_new': friends.shared.unseen,
        'can_add_shared': friends.shared.editable,
        'chat_unread': friends.chatUnread,
        'requests': friends.requests,
        'listen_on': friends.listenOn,
        'listen_wake': friends.listenWake,
      },
      'party': _partyState(),
      'hub': _hubTiles(),
      'household': {
        'rev': keys.rev + peers.rev,
        'busy': peers.all.any((p) => p.running),
        // The sync rounds going on, for the Hub's arrows.
        'syncing': [
          for (final f in rounds.flows()) {'uid': f.uid, ...f.toJson()},
        ],
        // For the Network page (5.0 C2.2): the other computers, and the
        // phones paired with a key of their own.
        'computers': [for (final p in peers.all) p.toPage()],
        // Every device's record (5.0 D2.2), including those paired only
        // with another member: the catalogue keeps them all.
        'devices': [
          for (final d in devices)
            if (!_isHidden(d)) d.toJson(),
        ],
        'me': home.catalogueOpen ? home.sync.deviceUid : null,
        'phones': [
          for (final d in keys.list())
            if (d['kind'] != 'computer')
              {
                'id': d['id'],
                'device_id': _pairedId(d),
                'name': d['name'],
                'seen': d['seen'],
              },
        ],
      },
      'download_jobs': [
        if (home.catalogueOpen)
          for (final jobs in [DownloadJobs(home.catalogue).list()])
            for (final job in jobs)
              downloadJobPage(
                job,
                names[job.targetDevice] ?? 'a household device',
                resumed: jobs.any((j) => j.uid == resumedUid(job.uid)),
              ),
      ],
      'download_history': [if (home.catalogueOpen) ..._downloadHistory()],
      // Songs being fetched from the other computers (5.0 D.2).
      'fetch': fetches.toPage(),
      // What this computer keeps (5.0 D.3).
      'layout': layout.toPage(),
      'quick': quick.toPage(),
      'waiting_songs': waiting.length,
      if (home.catalogueOpen) 'places': places.now(),
      // A server's files, read again a few each night.
      'check': ?fileCheck.toPage(),
      'backup': {'rev': this.backups.rev, 'running': this.backups.running},
      'services': {
        'phone': phoneOn,
        'listening': _http != null,
        'beacon': beaconOn,
        'beacon_live': _beacon != null,
        'usb': usbOn,
        'usb_link': _usb?.toJson() ?? {'state': usb ? 'off' : 'unavailable'},
        'offload': offloadOn,
        'awake': awakeOn,
        'awake_now': _caffeinate != null || _standby != null,
        'standby': _standby != null,
        'watch': updates.auto,
        'stop_gradle': builder.stopGradle,
      },
      'build': builder.toJson(),
      // Closing the last page ends the Companion, and a build with it.
      'ends_with_page': _endWithPages != null,
      'reports': {
        'items': reports.items.take(40).toList(),
        'total': reports.items.length,
        'unseen': reports.unseen,
        'seen_at': reports.seenAt,
      },
      'login_item': HostOs.current.loginItemEnabled(),
      'in_app': HostOs.current.inApp,
      'headless': headless,
      'role': role.name,
      'server_only': serverOnly,
      'providers': providersAllowed,
      'logins': loginStatus(),
      'shared': sharedSettings(),
      'across': acrossDevices(),
      'filling': fillingNow(),
      'soulseek_unavailable': soulseekUnavailable,
      'soulseek_here': soulseekHere,
      'self_uid': home.catalogueOpen ? home.sync.deviceUid : null,
      'container': Platform.environment.containsKey('MAIAN_CONTAINER'),
      'file_manager': HostOs.current.fileManager,
      'install': {
        for (final t in const ['ffmpeg', 'libusb', 'chromaprint'])
          t: HostOs.current.installHint(t),
      },
      'log': logLines.length > 120
          ? logLines.sublist(logLines.length - 120)
          : logLines,
      'offload': offload.toJson(),
      'prep': _prepTotal == 0
          ? null
          : {'done': _prepDone, 'total': _prepTotal, 'title': _prepTitle},
      'pending': [
        for (final t in queue.items)
          {
            'id': t['id'],
            'title': t['title'],
            'artist': t['artist'],
            'album': t['album'],
            'quality': t['quality'],
            'size': _fileSize('${t['path']}'),
            'at': t['timestamp'],
          },
      ],
      'received': received.take(30).toList(),
      'incoming': incoming,
      'streaming': streaming,
      'streams': [for (final s in streamActivity.active()) s.toJson()],
      'stream_cache': {
        'used': await playback.streamUsage(),
        'limit': playback.streamLimit,
      },
      'stream_prefs': streamQualityJson(),
      'sent': sent.take(30).toList(),
      'sent_total': sent.length,
      'health': health.toJson(),
      'library': library.toJson(),
      'live': live.toJson(),
      'wake': {'wakeable': waker.anyWakeable, 'waking': waker.waking},
      'now': nowPlaying == null
          ? null
          : {
              ...nowPlaying!,
              // Its row in the Library's lists.
              'row': where.rowPathOf('${nowPlaying!['path']}'),
              // Milliseconds since the frame: the page interpolates.
              'age': DateTime.now().difference(_nowAt).inMilliseconds,
            },
      'can': nowCan,
      // The rows themselves are fetched (GET /api/now/queue) when `rev`
      // moves, not pushed with every state.
      'queue': nowQueue == null
          ? null
          : {
              for (final k in ['device', 'rev', 'current', 'shuffle', 'total'])
                k: nowQueue![k],
              'count': (nowQueue!['rows'] as List).length,
            },
      'update_history': updates.history.reversed.take(20).toList(),
      'backups': [
        for (final f in backups.take(8))
          {
            'name': f.uri.pathSegments.last,
            'path': f.path,
            'size': f.lengthSync(),
            'at': f.lastModifiedSync().millisecondsSinceEpoch,
          },
      ],
    };
  }
}

class _Cancel {
  bool set = false;
}

// ── small helpers ──────────────────────────────────────────────────────────

/// Python's `unquote`: percent-decoding that never throws.
String _unquote(String s) {
  try {
    return Uri.decodeComponent(s);
  } catch (_) {
    return s;
  }
}

bool _constEq(String a, String b) {
  if (a.length != b.length) return false;
  var r = 0;
  for (var i = 0; i < a.length; i++) {
    r |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return r == 0;
}

String _baseName(String p) {
  final i = p.lastIndexOf('/');
  return i < 0 ? p : p.substring(i + 1);
}

String _extOf(String name) {
  final b = _baseName(name);
  final i = b.lastIndexOf('.');
  return i <= 0 ? '' : b.substring(i);
}

String _stemOf(String name) {
  final e = _extOf(name);
  return e.isEmpty ? name : name.substring(0, name.length - e.length);
}

String? _nonEmpty(Object? v) {
  final s = v == null ? '' : '$v'.trim();
  return s.isEmpty ? null : s;
}

/// A single path component: cleaned like the Flet server, and never `.` or
/// `..` (which would climb out of the receive folder).
String _safeName(String s) {
  final c = cleanFilename(s);
  return isPlainName(c) ? c : '';
}

int _fileSize(String path) {
  try {
    return File(path).lengthSync();
  } catch (_) {
    return 0;
  }
}

String _size(int n) => n >= 1 << 20
    ? '${(n / (1 << 20)).toStringAsFixed(1)} MB'
    : '${(n / 1024).toStringAsFixed(0)} kB';

ContentType _audioType(String path) => switch (_extOf(path).toLowerCase()) {
  '.m4a' || '.aac' => ContentType('audio', 'mp4'),
  '.flac' => ContentType('audio', 'flac'),
  '.mp3' => ContentType('audio', 'mpeg'),
  '.wav' => ContentType('audio', 'wav'),
  _ => ContentType.binary,
};

/// RFC 5987 value: percent-encode everything but the unreserved set.
String _rfc5987(String s) => Uri.encodeComponent(s).replaceAllMapped(
  RegExp(r"[!'()*]"),
  (m) => '%${m[0]!.codeUnitAt(0).toRadixString(16).toUpperCase()}',
);
