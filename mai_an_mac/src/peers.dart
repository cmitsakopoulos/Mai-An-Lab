import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart';

import 'device_keys.dart';
import 'copy_format.dart';
import 'ffmpeg.dart';
import 'home.dart';
import 'shared.dart' show cleanFilename;

/// Another computer in the household (5.0 C.2): its catalogue id, name,
/// where it was last reached, and the key it gave this one.
class Peer {
  Peer({
    required this.uid,
    required this.name,
    required this.host,
    required this.port,
    required this.key,
    this.role = DeviceRole.companion,
  });

  factory Peer.fromJson(Map<String, Object?> j) =>
      Peer(
          uid: '${j['uid']}',
          name: '${j['name'] ?? 'Computer'}',
          host: '${j['host']}',
          port: (j['port'] as num?)?.toInt() ?? 8945,
          key: '${j['key']}',
          role: DeviceRole.parse(j['role']),
        )
        ..linkAddrs = [
          if (j['link_addrs'] case final List<Object?> l)
            for (final a in l)
              if (a is String) a,
        ];

  final String uid;
  String name, host;
  int port;
  final String key;

  /// Companion or server (5.0 D2.1): said at pairing and by every ping, and
  /// kept, so it is known while the other is away.
  DeviceRole role;

  /// What its last ping said (not saved): the delay, and its music, room
  /// and stream cache use.
  int? rtt, songs, free, cache;
  String? os;

  /// How the last round went (not saved).
  DateTime? lastSync;
  String? lastError;

  /// The local port of the remote link to it (5.3), while it is reached that
  /// way and not on this network (not saved).
  int? via;

  /// Where requests to it go now.
  (String, int) get at => via == null ? (host, port) : ('127.0.0.1', via!);

  /// Its addresses for the remote link, as it last said them: a dial can go
  /// straight there.
  List<String> linkAddrs = const [];

  /// When it last reached this computer. It may be away, where this one
  /// can't start a round with it; its own rounds go both ways.
  DateTime? heard;
  bool get heardNow =>
      heard != null && DateTime.now().difference(heard!) < Peers.every + _grace;
  static const _grace = Duration(minutes: 2);

  /// It answered that this computer's key is no good there (any more).
  bool refused = false;
  SyncReport? last;
  Future<SyncReport?>? round;
  bool get running => round != null;

  Map<String, Object?> toJson() => {
    'uid': uid,
    'name': name,
    'host': host,
    'port': port,
    'key': key,
    'role': role.name,
    if (linkAddrs.isNotEmpty) 'link_addrs': linkAddrs,
  };

  /// What the page shows: never the key.
  Map<String, Object?> toPage() => {
    'uid': uid,
    'name': name,
    'address': '$host:$port',
    'role': role.name,
    'synced':
        (heardNow && (lastSync == null || heard!.isAfter(lastSync!))
                ? heard
                : lastSync)
            ?.millisecondsSinceEpoch,
    // Its own rounds reach here: that this computer can't call it is no
    // trouble.
    'error': heardNow ? null : lastError,
    if (refused && !heardNow) 'refused': true,
    if (via != null || (heardNow && lastError != null)) 'away': true,
    'running': running,
    'rtt': rtt,
    'songs': songs,
    'free': free,
    'cache': cache,
    'os': os,
    if (last != null) 'in': last!.pulled,
    if (last != null) 'out': last!.pushed,
  };
}

/// The other computers this one syncs its catalogue with (5.0 C.2–C.3).
///
/// Pairing is both ways: this computer pairs with the other's PIN and
/// gets a key; it then gives the other a key of its own (one of its
/// [DeviceKeys]) and its port, so either can start a round. A round is
/// [syncWith] over the other's `/api/v1/sync/*`, the phone's own endpoints:
/// it pulls, then pushes. [onPulled] runs after a round that brought
/// something, with the peer's id.
class Peers {
  Peers({
    required this.settings,
    required this.keys,
    required this.engine,
    required this.myName,
    required this.myPort,
    required this.linkProtocol,
    this.myRole,
    this.addrsOf,
    this.linkTo,
    this.onPulled,
    this.onAdded,
    this.onRefused,
    this.onRound,
    this.onStep,
    this.onChange,
    this.log,
  });

  final Settings settings;
  final DeviceKeys keys;
  final SyncEngine Function() engine;
  final String Function() myName;
  final int Function() myPort;
  final int linkProtocol;

  /// This computer's role, told to the other at pairing (5.0 D2.1).
  final String Function()? myRole;

  /// Where a computer last said it can be reached (`host:port`, its record
  /// in the catalogue, 5.0 D2.2): tried when its last address doesn't
  /// answer.
  final List<String> Function(String uid)? addrsOf;

  /// Opens the remote link to computer [uid] (5.3): the local port that leads
  /// there, or null when it has none or can't be reached.
  Future<int?> Function(String uid, List<String> addrs)? linkTo;

  final Future<void> Function(String uid)? onPulled;

  /// A computer was paired from here, before the first round with it.
  final void Function(String uid)? onAdded;

  /// A computer doesn't take this one's key any more (`Joining` asks anew).
  final void Function(String uid)? onRefused;

  /// After each good round with a computer (5.2 F11: the household key).
  final Future<void> Function(Peer p)? onRound;

  /// What the round with [p] does now; null when it is over.
  final void Function(Peer p, SyncStep? step)? onStep;
  final void Function()? onChange;
  final void Function(String)? log;

  static const _key = 'peers';
  static const _refused = 'Not paired any more: pair again';

  /// Rounds also run this often with nothing new here, to pick up the
  /// other's changes if its own round to here failed.
  static const every = Duration(minutes: 5);

  late final List<Peer> _all = [
    for (final p in (settings.get(_key) as List?) ?? const [])
      if (p is Map) Peer.fromJson(p.cast<String, Object?>()),
  ];

  List<Peer> get all => List.unmodifiable(_all);

  /// Goes up when one is added or removed.
  int rev = 0;

  void _save() {
    settings.set(_key, [for (final p in _all) p.toJson()]);
    rev++;
    onChange?.call();
  }

  Peer? byUid(String uid) {
    for (final p in _all) {
      if (p.uid == uid) return p;
    }
    return null;
  }

  // ── pairing ──

  /// Pairs with the computer at [address] (`host` or `host:port`) using
  /// its PIN. Throws with a message for the page when it can't.
  Future<Peer> add(String address, String pin) async {
    final (host, port) = parseAddress(address);
    final me = engine().deviceUid;
    final paired = await _post(host, port, '/api/v1/pair', null, {
      'pin': pin.trim(),
      'device_name': myName(),
      'kind': 'computer',
      'device': me,
      'role': ?myRole?.call(),
    });
    final status = paired.$1;
    if (status == 403) throw const PeerError('Wrong PIN');
    if (paired case (429, {'error': final String why})) throw PeerError(why);
    if (status == 404) {
      throw const PeerError('That address is not a Mai An Companion');
    }
    if (status != 200) throw PeerError('Pairing failed (HTTP $status)');
    final theirKey = paired.$2['token'];
    final uid = paired.$2['device'];
    if (theirKey is! String || uid is! String || uid.isEmpty) {
      throw const PeerError(
        'That computer is too old to pair with: update its Companion to 5.0',
      );
    }
    if (uid == me) throw const PeerError('That is this computer');
    final name = '${paired.$2['server_name'] ?? 'Computer'}';
    // Our key for them, and how to reach us: they may start rounds too.
    final ours = keys.issue(name: name, kind: 'computer', uid: uid);
    final back = await _post(host, port, '/api/v1/peer/add', theirKey, {
      'key': ours,
      'port': myPort(),
      'name': myName(),
      'device': me,
      'role': ?myRole?.call(),
    });
    if (back.$1 != 200) {
      keys.removeUid(uid);
      throw PeerError(
        'The other computer did not take this one (HTTP ${back.$1})',
      );
    }
    final p = _put(
      uid: uid,
      name: name,
      host: host,
      port: port,
      key: theirKey,
      role: DeviceRole.parse(paired.$2['role']),
    );
    log?.call('Household: paired with $name');
    onAdded?.call(uid);
    unawaited(syncOne(p));
    return p;
  }

  /// The other half of [add], on the computer that was paired with:
  /// [host] is where the request came from.
  Peer accept({
    required String uid,
    required String name,
    required String host,
    required int port,
    required String key,
    DeviceRole role = DeviceRole.companion,
  }) {
    final p = _put(
      uid: uid,
      name: name,
      host: host,
      port: port,
      key: key,
      role: role,
    );
    log?.call('Household: $name paired with this computer');
    onAdded?.call(uid);
    return p;
  }

  /// [uid] let this computer in with [key], which it had not from pairing.
  Peer joined({
    required String uid,
    required String name,
    required String host,
    required int port,
    required String key,
    DeviceRole role = DeviceRole.companion,
    int? via,
  }) {
    log?.call('Household: connected to $name, no PIN needed');
    return _put(
      uid: uid,
      name: name,
      host: host,
      port: port,
      key: key,
      role: role,
    )..via = via;
  }

  /// What the computer at [host]:[port] says of itself to the holder of
  /// [key]. Throws [PeerError] when none answers.
  Future<Map<String, Object?>> ask(String host, int port, String key) async {
    final (status, json) = await _send(
      'GET',
      host,
      port,
      '/api/v1/ping',
      key,
      null,
    );
    if (status != 200) throw PeerError('HTTP $status');
    return json;
  }

  Peer _put({
    required String uid,
    required String name,
    required String host,
    required int port,
    required String key,
    DeviceRole role = DeviceRole.companion,
  }) {
    _all.removeWhere((p) => p.uid == uid);
    final p = Peer(
      uid: uid,
      name: name,
      host: host,
      port: port,
      key: key,
      role: role,
    );
    _all.add(p);
    _save();
    return p;
  }

  /// Forgets [uid] and ends its key here; whether it was a peer.
  bool remove(String uid) {
    final n = _all.length;
    _all.removeWhere((p) => p.uid == uid);
    keys.removeUid(uid);
    if (_all.length == n) return false;
    _save();
    return true;
  }

  void removeAll() {
    if (_all.isEmpty) return;
    _all.clear();
    _save();
  }

  /// A peer reached us from [host]: that is where it is now.
  void seenAt(String uid, String host) {
    final p = byUid(uid);
    if (p == null || p.host == host || host.isEmpty) return;
    if (InternetAddress.tryParse(host)?.isLoopback ?? false) return;
    p.host = host;
    _save();
  }

  /// Computer [uid] just reached this one, from wherever it is.
  void heardFrom(String uid) => byUid(uid)?.heard = DateTime.now();

  // ── rounds ──

  Timer? _soon;
  DateTime _lastAll = DateTime(0);

  /// Something changed here: a round with every peer in a moment (changes
  /// often come in bursts).
  void changed() {
    if (_all.isEmpty) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 2), () => unawaited(syncAll()));
  }

  /// Called every few seconds: a round when [every] has passed.
  void tick() {
    if (_all.isEmpty) return;
    if (DateTime.now().difference(_lastAll) >= every) unawaited(syncAll());
  }

  Future<void> syncAll() async {
    _lastAll = DateTime.now();
    await Future.wait([for (final p in List.of(_all)) syncOne(p)]);
  }

  /// One round with [p], or the one that is running; null when it failed
  /// (see [Peer.lastError]).
  Future<SyncReport?> syncOne(Peer p) => p.round ??= _round(p).whenComplete(() {
    p.round = null;
    onChange?.call();
  });

  Future<SyncReport?> _round(Peer p) async {
    onChange?.call();
    try {
      await _pingAnywhere(p);
      final e = engine();
      final r = await syncWith(
        EngineStore(e, name: myName(), kind: 'computer'),
        RemoteStore((op, body) => _syncCall(p, op, body)),
        onStep: (s) => onStep?.call(p, s),
      );
      p
        ..last = r
        ..lastSync = DateTime.now()
        ..lastError = null
        ..refused = false;
      if (r.pulled > 0) await onPulled?.call(p.uid);
      try {
        await onRound?.call(p);
      } catch (_) {
        // Best effort: the next round tries again.
      }
      return r;
    } catch (e) {
      final was = p.lastError;
      p.lastError = e is PeerError ? e.message : '$e';
      p.refused = e is PeerError && e.message == _refused;
      if (was != p.lastError) log?.call('Household: ${p.name}: ${p.lastError}');
      if (p.refused) onRefused?.call(p.uid);
      return null;
    } finally {
      onStep?.call(p, null);
    }
  }

  /// Finds [p]: on this network, else over the remote link (5.3). At home
  /// again, requests go straight to it at once.
  Future<void> _pingAnywhere(Peer p) async {
    try {
      await _pingHere(p);
      p.via = null;
    } on PeerError {
      // Another network may have some other computer at that address, so a
      // refusal there counts only when the link says it too.
      final port = await linkTo?.call(p.uid, p.linkAddrs);
      if (port == null) {
        p.via = null;
        rethrow;
      }
      p.via = port;
      await _ping(p, '127.0.0.1', port);
    }
  }

  final Map<String, Future<bool>> _reaching = {};

  /// [p] stopped answering between two rounds: looks for it once, for
  /// everything that waits on it. Whether it is somewhere else now.
  Future<bool> _reach(Peer p) => _reaching[p.uid] ??=
      () async {
        final was = p.at;
        try {
          await _pingAnywhere(p);
          return p.at != was;
        } on PeerError {
          return false;
        }
      }().whenComplete(() {
        // Not returned: it would wait for itself.
        _reaching.remove(p.uid);
      });

  /// [_ping] at [p]'s last address, else at each other address its record
  /// says (5.0 D2.2): the one that answers becomes its address.
  Future<void> _pingHere(Peer p) async {
    try {
      return await _ping(p, p.host, p.port);
    } on PeerError catch (e) {
      if (e.message == _refused) rethrow;
      final (host, port) = (p.host, p.port);
      for (final a in addrsOf?.call(p.uid) ?? const <String>[]) {
        final (String, int) at;
        try {
          at = parseAddress(a);
        } on PeerError {
          continue;
        }
        if (at == (host, port)) continue;
        p
          ..host = at.$1
          ..port = at.$2;
        try {
          await _ping(p, p.host, p.port);
          log?.call('Household: ${p.name} is at ${at.$1}:${at.$2} now');
          _save();
          return;
        } on PeerError {
          continue;
        }
      }
      p
        ..host = host
        ..port = port;
      rethrow;
    }
  }

  /// Sets [p]'s role from here (5.0 D2.2). Throws [PeerError] when it
  /// can't be reached or refuses.
  Future<void> setRole(Peer p, DeviceRole role) async {
    final (status, json) = await _post(
      p.at.$1,
      p.at.$2,
      '/api/v1/role',
      p.key,
      {'role': role.name},
    );
    if (status == 401) {
      throw const PeerError(_refused);
    }
    if (status == 404) {
      throw PeerError('${p.name} is too old: update its Companion');
    }
    if (status != 200) throw PeerError('${json['error'] ?? 'HTTP $status'}');
    p.role = DeviceRole.parse(json['role']);
    _save();
  }

  /// Times a ping to [p] and keeps what it says (5.0 C2.1).
  Future<void> _ping(Peer p, String host, int port) async {
    final t = Stopwatch()..start();
    final json = await ask(host, port, p.key);
    if (json['authorized'] != true) {
      throw const PeerError(_refused);
    }
    p
      ..rtt = t.elapsedMilliseconds
      ..songs = (json['songs'] as num?)?.toInt()
      ..free = (json['free'] as num?)?.toInt()
      ..cache = (json['stream_cache'] as num?)?.toInt()
      ..os = json['device'] as String?;
    final name = json['name'];
    final role = DeviceRole.parse(json['role']);
    final links = [
      if (json['p2p'] case {'addrs': final List<Object?> l})
        for (final a in l)
          if (a is String) a,
    ];
    if ((name is String && name.isNotEmpty && name != p.name) ||
        role != p.role ||
        !_same(p.linkAddrs, links)) {
      if (name is String && name.isNotEmpty) p.name = name;
      p
        ..role = role
        ..linkAddrs = links;
      _save();
    }
  }

  static bool _same(List<String> a, List<String> b) =>
      a.length == b.length && a.toSet().containsAll(b);

  Future<Map<String, Object?>> _syncCall(
    Peer p,
    String op,
    Map<String, Object?> body,
  ) async {
    final (status, json) = await _post(
      p.at.$1,
      p.at.$2,
      '/api/v1/sync/$op',
      p.key,
      body,
      gzipped: true,
    );
    if (status == 401) {
      throw const PeerError(_refused);
    }
    if (status != 200) {
      throw PeerError('${json['error'] ?? 'HTTP $status'}');
    }
    return json;
  }

  // ── files (5.0 D.2) ──

  /// Bytes [start]..[end] (inclusive) of one of [p]'s files (5.0 D2.4),
  /// named by its hash [sha] or by location id [loc] and [path]. Returns
  /// the bytes, the file's whole size and its hash when [p] says it.
  /// Throws [PeerError] when it has no such file or can't be reached.
  /// [onBytes] hears how much is here, first with 0 when [p] starts to send.
  /// When [p] doesn't answer any more, it is looked for once ([_reach]): a
  /// laptop that left home goes on over the remote link.
  Future<({List<int> bytes, int total, String? sha})> fetchRange(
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
    Future<({List<int> bytes, int total, String? sha})> get() => _fetchRange(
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
    try {
      return await get();
    } on PeerError catch (e) {
      if (!e.linkLost || linkTo == null || !await _reach(p)) rethrow;
      return get();
    }
  }

  Future<({List<int> bytes, int total, String? sha})> _fetchRange(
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
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await c
          .getUrl(
            Uri(
              scheme: 'http',
              host: p.at.$1,
              port: p.at.$2,
              path: '/api/v1/file',
              queryParameters: {
                'sha': ?sha,
                'loc': ?loc,
                'path': ?path,
                'as': ?as,
                if (background) 'bg': '1',
              },
            ),
          )
          .timeout(const Duration(seconds: 8));
      req.headers
        ..set('x-link-protocol', '$linkProtocol')
        ..set('x-device-name', Uri.encodeComponent(myName()))
        ..set('x-device-kind', 'computer')
        ..set('authorization', 'Bearer ${p.key}')
        ..set(HttpHeaders.rangeHeader, 'bytes=$start-$end');
      // A converted copy's first part waits for the conversion (5.3 R7).
      final resp = await req.close().timeout(
        Duration(seconds: as != null && start == 0 ? 120 : 30),
      );
      final tell = resp.statusCode == 206 ? onBytes : null;
      tell?.call(0, resp.contentLength);
      final out = BytesBuilder(copy: false);
      await for (final chunk in resp.timeout(const Duration(minutes: 1))) {
        out.add(chunk);
        tell?.call(out.length, resp.contentLength);
      }
      if (resp.statusCode == 401) {
        throw const PeerError(_refused);
      }
      if (resp.statusCode == 404) {
        throw PeerError('${p.name} has no such file now');
      }
      if (resp.statusCode == 416) {
        throw PeerError('That part is past the end of the file');
      }
      if (resp.statusCode == 409) {
        throw PeerError("${p.name} can't convert songs", status: 409);
      }
      if (resp.statusCode == 422) {
        throw PeerError("${p.name} couldn't convert the song", status: 422);
      }
      if (resp.statusCode == kFileAway) {
        throw PeerError(
          "The drive with the music on ${p.name} isn't there now",
          status: kFileAway,
        );
      }
      if (resp.statusCode != 206 && resp.statusCode != 200) {
        throw PeerError('${p.name} answered HTTP ${resp.statusCode}');
      }
      final cr = resp.headers.value(HttpHeaders.contentRangeHeader);
      final total = cr == null
          ? out.length
          : int.tryParse(cr.substring(cr.lastIndexOf('/') + 1)) ?? -1;
      return (
        bytes: out.takeBytes(),
        total: total,
        sha: resp.headers.value('x-sha256'),
      );
    } on SocketException {
      throw PeerError(
        '${p.name} is not reachable at ${p.host}:${p.port}',
        linkLost: true,
      );
    } on TimeoutException {
      throw PeerError('No answer from ${p.name}', linkLost: true);
    } finally {
      c.close(force: true);
    }
  }

  /// Fetches [p]'s best copy of song [songUid] into folder [dir], under the
  /// name it gives (made unique here), checking the bytes against the hash
  /// it sends. Returns the file; throws [PeerError] when it has none, can't
  /// be reached, or the bytes are not what it said.
  Future<File> fetchSong(
    Peer p,
    String songUid,
    String dir, {
    FormatProfile format = FormatProfile.original,
    Ffmpeg? ffmpeg,
    void Function(String)? onNote,
  }) async {
    final c = HttpClient()..connectionTimeout = const Duration(seconds: 5);
    File? part;
    try {
      final req = await c
          .getUrl(
            Uri(
              scheme: 'http',
              host: p.at.$1,
              port: p.at.$2,
              path: '/api/v1/song/file',
              queryParameters: {
                'uid': songUid,
                if (format.transcodes) 'format': format.wire,
              },
            ),
          )
          .timeout(const Duration(seconds: 8));
      req.headers
        ..set('x-link-protocol', '$linkProtocol')
        ..set('x-device-name', Uri.encodeComponent(myName()))
        ..set('x-device-kind', 'computer')
        ..set('authorization', 'Bearer ${p.key}');
      final resp = await req.close().timeout(const Duration(seconds: 30));
      if (resp.statusCode == 401) {
        await resp.drain<void>();
        throw const PeerError(_refused);
      }
      if (resp.statusCode == 404) {
        await resp.drain<void>();
        throw PeerError('${p.name} has no file of it now');
      }
      if (resp.statusCode != 200) {
        await resp.drain<void>();
        throw PeerError('${p.name} answered HTTP ${resp.statusCode}');
      }
      final want = resp.headers.value('x-sha256')?.toLowerCase();
      var name = cleanFilename(
        Uri.decodeComponent(resp.headers.value('x-file-name') ?? ''),
      );
      if (!isPlainName(name)) name = '$songUid.audio';
      Directory(dir).createSync(recursive: true);
      part = File(
        '$dir/.maian_fetch_${DateTime.now().microsecondsSinceEpoch}.part',
      );
      final sink = part.openWrite();
      final digest = _DigestSink();
      final hasher = sha256.startChunkedConversion(digest);
      var n = 0;
      try {
        await for (final chunk in resp.timeout(const Duration(minutes: 1))) {
          hasher.add(chunk);
          sink.add(chunk);
          n += chunk.length;
        }
      } finally {
        await sink.close();
      }
      hasher.close();
      final got = digest.value.toString();
      if (n == 0 || (resp.contentLength >= 0 && n != resp.contentLength)) {
        throw PeerError(
          'The copy from ${p.name} was cut short',
          linkLost: true,
        );
      }
      if (want != null && want.isNotEmpty && want != got) {
        throw PeerError('The copy from ${p.name} was not what it said');
      }
      final senderFormat = FormatProfile.tryParse(
        resp.headers.value('x-copy-format'),
      );
      if (senderFormat != format && format.transcodes) {
        final raw = part;
        final prepared = await prepareCopy(
          source: raw.path,
          sourceName: name,
          target: format,
          ffmpeg: ffmpeg,
          sending: false,
          encode: (profile) => ffmpeg!.convert(
            raw.path,
            profile,
            '${raw.path}.${profile.extension}',
          ),
        );
        if (prepared.path != raw.path) {
          part = File(prepared.path);
          raw.deleteSync();
          final dot = name.lastIndexOf('.');
          name =
              '${dot > 0 ? name.substring(0, dot) : name}.${prepared.applied.extension}';
        } else if (prepared.note case final note?) {
          onNote?.call(note);
        }
      }
      final dot = name.lastIndexOf('.');
      final stem = dot > 0 ? name.substring(0, dot) : name;
      final ext = dot > 0 ? name.substring(dot) : '';
      var dest = '$dir/$name';
      for (
        var i = 2;
        FileSystemEntity.typeSync(dest, followLinks: false) !=
            FileSystemEntityType.notFound;
        i++
      ) {
        dest = '$dir/$stem ($i)$ext';
      }
      renameFileRetrying(part, dest);
      part = null;
      return File(dest);
    } on HttpException {
      throw PeerError(
        'The copy from ${p.name} was interrupted',
        linkLost: true,
      );
    } on SocketException {
      throw PeerError(
        '${p.name} is not reachable at ${p.host}:${p.port}',
        linkLost: true,
      );
    } on TimeoutException {
      throw PeerError('No answer from ${p.name}', linkLost: true);
    } finally {
      c.close(force: true);
      if (part != null && part.existsSync()) {
        try {
          part.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// [body] to [p]'s [path]; its answer when it says 200, else null.
  Future<Map<String, Object?>?> post(
    Peer p,
    String path,
    Map<String, Object?> body,
  ) async {
    final (status, json) = await _post(p.at.$1, p.at.$2, path, p.key, body);
    return status == 200 ? json : null;
  }

  Future<(int, Map<String, Object?>)> _post(
    String host,
    int port,
    String path,
    String? key,
    Map<String, Object?> body, {
    bool gzipped = false,
  }) => _send('POST', host, port, path, key, body, gzipped: gzipped);

  Future<(int, Map<String, Object?>)> _send(
    String method,
    String host,
    int port,
    String path,
    String? key,
    Map<String, Object?>? body, {
    bool gzipped = false,
  }) async {
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 5)
      ..idleTimeout = const Duration(seconds: 5);
    try {
      final req = await c
          .openUrl(
            method,
            Uri(scheme: 'http', host: host, port: port, path: path),
          )
          .timeout(const Duration(seconds: 8));
      req.headers
        ..set('x-link-protocol', '$linkProtocol')
        ..set('x-device-name', Uri.encodeComponent(myName()))
        ..set('x-device-kind', 'computer')
        ..contentType = ContentType.json;
      if (key != null) req.headers.set('authorization', 'Bearer $key');
      if (body != null) {
        List<int> bytes = utf8.encode(jsonEncode(body));
        if (gzipped) {
          bytes = gzip.encode(bytes);
          req.headers.set('content-encoding', 'gzip');
        }
        req.contentLength = bytes.length;
        req.add(bytes);
      }
      final resp = await req.close().timeout(const Duration(minutes: 2));
      final text = await utf8.decodeStream(resp);
      Map<String, Object?> json;
      try {
        final v = jsonDecode(text);
        json = v is Map ? v.cast<String, Object?>() : {};
      } catch (_) {
        json = {};
      }
      return (resp.statusCode, json);
    } on SocketException {
      throw PeerError('Not reachable at $host:$port');
    } on HttpException {
      throw PeerError('$host:$port hung up');
    } on TimeoutException {
      throw PeerError('No answer from $host:$port');
    } finally {
      c.close(force: true);
    }
  }
}

class _DigestSink implements Sink<Digest> {
  late Digest value;
  @override
  void add(Digest d) => value = d;
  @override
  void close() {}
}

/// `host`, `host:port` or `[v6]:port` → (host, port); 8945 by default.
(String, int) parseAddress(String address) {
  var a = address.trim();
  if (a.startsWith('http://')) a = a.substring(7);
  if (a.endsWith('/')) a = a.substring(0, a.length - 1);
  if (a.isEmpty) throw const PeerError('Which address?');
  if (a.startsWith('[')) {
    final end = a.indexOf(']');
    if (end < 0) throw const PeerError('That address is not complete');
    final host = a.substring(1, end);
    final rest = a.substring(end + 1);
    final port = rest.startsWith(':') ? int.tryParse(rest.substring(1)) : 8945;
    if (port == null) throw const PeerError('That port is not a number');
    return (host, port);
  }
  final i = a.lastIndexOf(':');
  if (i > 0 && a.indexOf(':') == i) {
    final port = int.tryParse(a.substring(i + 1));
    if (port == null || port <= 0 || port > 65535) {
      throw const PeerError('That port is not a number');
    }
    return (a.substring(0, i), port);
  }
  return (a, 8945);
}

class PeerError implements Exception {
  const PeerError(this.message, {this.linkLost = false, this.status});
  final String message;

  /// The HTTP status behind a "no", when it says more (409: can't convert).
  final int? status;

  /// The link went (no answer, cut short), not a "no" (5.1 N2).
  final bool linkLost;
  @override
  String toString() => message;
}
