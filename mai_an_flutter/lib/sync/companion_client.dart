import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show LyricsLookupError, SongLyrics;

import '../core/py_text.dart';
import 'link_protocol.dart';
import 'multipart.dart';
import 'server_setup.dart';

/// utils/sync/client.py: the phone's half of the Companion protocol, spoken
/// to the Mac's CompanionServer (Flet, on the Mac until phase 8).
///
/// Every call is one short-lived HttpClient, as each Python call is one
/// aiohttp session. Errors keep Python's split: [CompanionAuthError] is its
/// PermissionError (HTTP 401 / wrong PIN), [CompanionHttpError] its
/// RuntimeError, and network failures stay dart:io's own exceptions
/// ([isNetworkError]).

const defaultCompanionPort = 8945;

/// "Not paired" (401) or a wrong PIN (403): Python's PermissionError.
class CompanionAuthError implements Exception {
  const CompanionAuthError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The server answered, but not with what was asked for: Python's
/// RuntimeError.
class CompanionHttpError implements Exception {
  const CompanionHttpError(this.message, {this.status});
  final String message;
  final int? status;
  @override
  String toString() => message;
}

/// aiohttp.ClientConnectionError or asyncio.TimeoutError: the network, not
/// the server, failed.
bool isNetworkError(Object e) =>
    e is SocketException ||
    e is TimeoutException ||
    e is HttpException ||
    e is HandshakeException;

/// Uploads of whole FLACs over Wi-Fi plus a server-side decode can take well
/// over a minute; a total cap would kill exactly the big files. Bound the
/// connect and each read stall instead (client.py `_TRANSFER_TIMEOUT`).
const _transferConnect = Duration(seconds: 10);
const _transferRead = Duration(seconds: 180);

/// Consecutive per-track network failures before an offload gives up: the
/// Mac went away, and pushing on would just fail the rest one by one.
const maxConsecutiveNetFailures = 3;

/// One `play_counts` feature row, in `update_tracks_features_batch` order.
class FeatureRow {
  const FeatureRow({
    required this.path,
    required this.bpm,
    required this.energy,
    required this.brightness,
    required this.rolloff,
    required this.beatStrength,
    required this.spectralFlatness,
    required this.spectralContrast,
    required this.keyIndex,
    required this.timbre,
    required this.featuresVersion,
  });

  final String path;
  final num? bpm, energy, brightness, rolloff, beatStrength;
  final num? spectralFlatness, spectralContrast;
  final num? keyIndex;
  final Uint8List timbre;
  final int featuresVersion;

  /// client.py `_row`: the wire form (timbre base64) of one track. A missing
  /// key raises, as `r["bpm"]` does. The Mac's features_version, not ours:
  /// stamping a newer version on older features would hide them from every
  /// future re-analysis.
  factory FeatureRow.fromWire(
    String path,
    Map<String, Object?> r,
    int fallbackVersion,
  ) {
    num? need(String k) {
      if (!r.containsKey(k)) throw FormatException('missing $k');
      return r[k] as num?;
    }

    final b64 = r['timbre_b64'];
    final v = r['features_version'];
    return FeatureRow(
      path: path,
      bpm: need('bpm'),
      energy: need('energy'),
      brightness: need('brightness'),
      rolloff: need('rolloff'),
      beatStrength: need('beat_strength'),
      spectralFlatness: need('spectral_flatness'),
      spectralContrast: need('spectral_contrast'),
      keyIndex: need('key_index'),
      timbre: b64 is String && b64.isNotEmpty
          ? base64.decode(b64)
          : Uint8List(0),
      featuresVersion: v is num && v != 0 ? v.toInt() : fallbackVersion,
    );
  }
}

typedef OffloadResult = ({int analysed, int failed, int total});

class CompanionClient {
  CompanionClient(
    this.host, {
    this.port = defaultCompanionPort,
    this.authToken,
    String? deviceName,
  }) : deviceName = deviceName ?? defaultDeviceName;

  static String get defaultDeviceName => Platform.isIOS
      ? 'iPhone'
      : (Platform.isAndroid ? 'Android Phone' : 'Phone');

  final String host;
  final int port;
  String? authToken;
  final String deviceName;

  String get baseUrl => 'http://$host:$port';

  /// This app's own build, sent with every request so the Mac shows which
  /// version the phone runs ("0.3.0+4", the package name, and the Soulseek
  /// engine's version). Set by the app and engine updaters.
  static Map<String, String> appHeaders = const {};

  /// Why this phone and the Mac can't work together (see
  /// link_protocol.dart), from the last ping; null when they can. While it
  /// is set only [kLinkAlwaysOpen] requests go out.
  String? linkBlocked;

  void _gate(String path) {
    final m = linkBlocked;
    if (m != null && !kLinkAlwaysOpen.contains(path)) {
      throw CompanionLinkMismatch(m);
    }
  }

  /// How long the last heartbeat took (ms): the computer shows it as this
  /// link's delay (5.0 C2.1).
  int? rttMs;
  int? streamCacheBytes;
  String? streamDestination;
  bool backgroundUpload = false;

  Map<String, String> headers() => {
    'X-Device-Name': pyQuote(deviceName),
    'X-Link-Protocol': '$kLinkProtocol',
    if (streamCacheBytes case final bytes?) 'X-Stream-Cache': '$bytes',
    if (rttMs case final r?) 'X-Link-Rtt': '$r',
    ...appHeaders,
    if (authToken case final t? when t.isNotEmpty) 'Authorization': 'Bearer $t',
  };

  /// The Mac's owner switched analysis off on the control page: stop the
  /// whole run rather than failing every track.
  static void _stopIfOffloadOff(_Reply r) {
    if (r.status != 503) return;
    var msg = 'Analysis is turned off on the computer';
    try {
      final j = r.json();
      if (j['error'] case final String e) msg = e;
    } catch (_) {}
    throw CompanionHttpError(msg, status: 503);
  }

  static void _check(_Reply r, String what) {
    if (r.status == 401) {
      throw CompanionAuthError('$what: not paired (HTTP 401)');
    }
    if (r.status == 426) {
      // The Mac refuses this app's link protocol (link_protocol.dart).
      var msg = 'This app is too old for the Mai An Companion';
      try {
        if (r.json()['error'] case final String e) msg = e;
      } catch (_) {}
      throw CompanionLinkMismatch(msg);
    }
    if (r.status != 200) {
      throw CompanionHttpError('$what: HTTP ${r.status}', status: r.status);
    }
  }

  /// Download URL for a pending transfer, addressed the way WE reach the
  /// Mac. The server's own stream_url names its LAN IP, which a phone on the
  /// USB tunnel (127.0.0.1) or another subnet cannot route to.
  String streamUrl(Map<String, Object?> transfer) {
    var path = transfer['stream_path'] as String? ?? '';
    if (path.isEmpty) {
      final url = transfer['stream_url'] as String? ?? '';
      final i = url.indexOf('/api/v1/');
      path = i >= 0 ? url.substring(i) : '';
    }
    var url = '$baseUrl$path';
    if (authToken case final t? when t.isNotEmpty) {
      url += '${url.contains('?') ? '&' : '?'}token=${pyQuote(t)}';
    }
    return url;
  }

  /// Fast HTTP handshake probe. The reply's `authorized` field says whether
  /// our token is still accepted.
  Future<Map<String, Object?>> ping({
    Duration timeout = const Duration(milliseconds: 1500),
  }) async {
    final r = await _request(
      'GET',
      '/api/v1/ping',
      total: timeout,
      redirects: false,
    );
    if (r.status == 200) {
      final info = r.json();
      linkBlocked = linkMismatch(info);
      streamDestination = info['stream_destination'] as String?;
      backgroundUpload =
          info['authorized'] == true && info['background_upload'] == 1;
      return info;
    }
    throw CompanionHttpError(
      'Server returned status ${r.status}',
      status: r.status,
    );
  }

  /// Remote link: hand the Mac this phone's iroh key; the reply carries
  /// the Mac's (`id`). Needs the token.
  Future<Map<String, Object?>> p2pEnroll(String id) async {
    final r = await _request(
      'POST',
      '/api/v1/p2p/enroll',
      total: const Duration(seconds: 10),
      json: {'id': id},
    );
    _check(r, 'Remote link');
    return r.json();
  }

  /// Marks the computer's current router as private ([trusted] = true) or
  /// public ([trusted] = false). Returns `{ok, lan_trusted, lan_can_trust, lan}`.
  Future<Map<String, Object?>> setNetworkTrusted(bool trusted) async {
    final r = await _request(
      'POST',
      '/api/v1/network/trust',
      total: const Duration(seconds: 10),
      json: {'trusted': trusted},
    );
    _check(r, 'Network trust');
    return r.json();
  }

  /// Trades household keys with this Companion (5.2 F11): sends this
  /// phone's ([wrapped] under the token, or none) and returns the one both
  /// keep, wrapped the same way. Null when it has none, is the server, or
  /// is older than 5.2 F11.
  Future<String?> householdKey(String? wrapped) async {
    if (authToken?.isEmpty ?? true) return null;
    final r = await _request(
      'POST',
      '/api/v1/household-key',
      total: const Duration(seconds: 10),
      json: {'key': ?wrapped},
      redirects: false,
    );
    if (r.status == 403 || r.status == 404) return null;
    _check(r, 'Household key');
    final key = r.json()['key'];
    return key is String ? key : null;
  }

  /// Pair with the Mac's 4-digit PIN for a persistent token.
  /// [device]: this phone's catalogue id (5.0 C.1), so pairing again
  /// replaces its key on the computer instead of adding one.
  Future<String?> pair(String pin, {String? deviceName, String? device}) async {
    final r = await _request(
      'POST',
      '/api/v1/pair',
      total: const Duration(seconds: 5),
      json: {
        'pin': pin,
        'device_name': deviceName ?? this.deviceName,
        'kind': 'phone',
        'device': ?device,
      },
      auth: false,
    );
    if (r.status == 200) {
      authToken = r.json()['token'] as String?;
      return authToken;
    }
    if (r.status == 403) throw const CompanionAuthError('Incorrect PIN');
    // Paused after too many wrong ones: it says for how long.
    if (r.status == 429) {
      throw CompanionHttpError('${r.json()['error']}', status: 429);
    }
    throw CompanionHttpError(
      'Pairing failed: HTTP ${r.status}',
      status: r.status,
    );
  }

  /// This phone unpairs itself: its key ends on the computer too. [leave]:
  /// it was the phone's only computer, so the household forgets the phone.
  /// A computer from before this says 404, which is as good as told.
  Future<void> unpair({required bool leave, String? device}) async {
    final r = await _request(
      'POST',
      '/api/v1/unpair',
      total: const Duration(seconds: 4),
      json: {'leave': leave, 'device': ?device},
      redirects: false,
    );
    if (r.status != 404) _check(r, 'Unpair');
  }

  /// The DSP offload: tracks the Mac's cache already knows come back at
  /// once (no audio sent); the rest are uploaded one by one and their
  /// features stored in batches of 10 through [persist]. Whatever was
  /// computed is stored even when the run aborts.
  Future<OffloadResult> offloadDsp(
    List<String> missingPaths, {
    required Future<void> Function(List<FeatureRow> rows) persist,
    void Function(int done, int total, String current, double rate)? progress,
    bool Function()? cancelled,
    int featuresVersion = 5,
  }) async {
    final total = missingPaths.length;
    if (total == 0) return (analysed: 0, failed: 0, total: 0);
    var analysed = 0, failed = 0;
    final clock = Stopwatch()..start();

    void notify(String current) {
      if (progress == null) return;
      final elapsed = clock.elapsedMicroseconds / 1e6;
      final rate = analysed / (elapsed < 0.001 ? 0.001 : elapsed);
      try {
        progress(analysed + failed, total, current, rate);
      } catch (_) {}
    }

    // 1. Cache probe.
    var uncached = List<String>.of(missingPaths);
    try {
      final r = await _request(
        'POST',
        '/api/v1/dsp/match',
        json: {
          'tracks': [
            for (final p in missingPaths) {'path': p},
          ],
        },
      );
      _stopIfOffloadOff(r);
      _check(r, 'Cache probe');
      final data = r.json();
      final cached = (data['cached'] as List?) ?? const [];
      if (data.containsKey('missing')) {
        uncached = [for (final p in data['missing']! as List) p as String];
      }
      if (cached.isNotEmpty) {
        final batch = [
          for (final c in cached.cast<Map<String, Object?>>())
            FeatureRow.fromWire(c['path']! as String, c, featuresVersion),
        ];
        await persist(batch);
        analysed += batch.length;
        notify("Loaded from the computer's cache");
      }
    } on CompanionAuthError {
      rethrow;
    } on CompanionHttpError catch (e) {
      if (e.status == 503) rethrow;
      debugPrint('Cache probe failed ($e), falling back to full extraction');
    } catch (e) {
      debugPrint('Cache probe failed ($e), falling back to full extraction');
    }

    // 2. Upload and extract the rest.
    final chunk = <FeatureRow>[];
    var netFailures = 0;
    try {
      for (final path in uncached) {
        if (cancelled?.call() ?? false) break;
        final name = _basename(path);
        if (!FileSystemEntity.isFileSync(path)) {
          failed++;
          notify(name);
          continue;
        }
        try {
          final r = await _upload(
            '/api/v1/dsp/extract',
            // The path as a form field, not a header: header values must be
            // latin-1, and Greek paths are not.
            MultipartBody([
              TextPart('path', path),
              FilePart('file', File(path), filename: name),
            ]),
          );
          if (r.status == 401) _check(r, 'Offload');
          _stopIfOffloadOff(r);
          if (r.status == 200) {
            chunk.add(FeatureRow.fromWire(path, r.json(), featuresVersion));
            analysed++;
          } else {
            failed++;
            debugPrint('Extract failed for $path: HTTP ${r.status}');
          }
          netFailures = 0;
        } on CompanionAuthError {
          rethrow;
        } on CompanionHttpError catch (e) {
          if (e.status == 503) rethrow;
          failed++;
        } catch (e) {
          failed++;
          debugPrint('Error offloading $path: $e');
          if (isNetworkError(e) && ++netFailures >= maxConsecutiveNetFailures) {
            throw const SocketException('Lost connection to the computer');
          }
        }
        if (chunk.length >= 10) {
          await persist(List.of(chunk));
          chunk.clear();
        }
        notify(name);
      }
    } finally {
      if (chunk.isNotEmpty) {
        await persist(List.of(chunk));
        chunk.clear();
      }
    }
    return (analysed: analysed, failed: failed, total: total);
  }

  /// Upload an exported state bundle (.zip) to the Mac.
  Future<Map<String, Object?>> uploadStateBundle(String bundlePath) async {
    final f = File(bundlePath);
    if (!f.existsSync()) {
      throw PathNotFoundException(
        bundlePath,
        const OSError('Bundle not found'),
      );
    }
    final r = await _upload(
      '/api/v1/bundle/upload',
      MultipartBody([
        // aiohttp guesses the type from the name when none is given.
        FilePart(
          'file',
          f,
          filename: _basename(bundlePath),
          contentType: 'application/zip',
        ),
      ]),
      extraHeaders: const {'X-MaiAn-Portable-Bundle': '1'},
    );
    _check(r, 'Upload');
    return r.json();
  }

  Future<Map<String, Object?>> reserveUpload(
    String path,
    int size,
    Map<String, Object?> meta, {
    required bool cacheOnly,
  }) async {
    final r = await _request(
      'POST',
      '/api/v1/background/prepare',
      total: const Duration(seconds: 8),
      redirects: false,
      json: {...meta, 'path': path, 'size': size, 'cacheOnly': cacheOnly},
    );
    _check(r, 'Prepare upload');
    return r.json();
  }

  /// Push one library track to the Mac (the old Send to Mac; the app no
  /// longer calls it since 5.3 H5, the tests still do). [meta] carries
  /// artist/album (the Mac files it under them), optional `dsp_features`,
  /// and `remaining`: tracks still to come in this batch.
  Future<Map<String, Object?>> pushTrack(
    String path,
    Map<String, Object?> meta,
  ) async {
    if (!FileSystemEntity.isFileSync(path)) {
      throw PathNotFoundException(path, const OSError('No such file'));
    }
    final source = File(path);
    final r = await _upload(
      '/api/v1/tracks/receive',
      MultipartBody([
        TextPart(
          'meta',
          jsonEncode({...meta, 'size': source.lengthSync()}),
          contentType: 'application/json',
        ),
        FilePart('file', source, filename: _basename(path)),
      ]),
    );
    _check(r, 'Send to computer');
    return r.json();
  }

  /// Transfers queued on the Mac. Throws on failure: an empty list must mean
  /// "nothing queued", not "the Mac stopped answering" or "not paired".
  Future<List<Map<String, Object?>>> getPendingTransfers() async {
    final r = await _request(
      'GET',
      '/api/v1/transfers/pending',
      total: const Duration(seconds: 5),
    );
    _check(r, 'Pending transfers');
    final list = r.json()['transfers'] as List? ?? const [];
    return [for (final t in list) Map<String, Object?>.from(t as Map)];
  }

  /// Keep [uids] (songs) on the computer, or stop ([on] false) (5.3 H4):
  /// it marks them and gets them itself, by streaming them from a device
  /// that has them. Returns `changed`, `unknown` (songs it doesn't list
  /// yet) and `choice` (its sync choice: mirror, lower or independent).
  Future<Map<String, Object?>> keepSongs(
    List<String> uids, {
    bool on = true,
  }) async {
    final r = await _request(
      'POST',
      '/api/v1/library/keep',
      total: const Duration(seconds: 10),
      json: {'songs': uids, 'on': on},
    );
    _check(r, 'Keep songs');
    return r.json();
  }

  Future<Map<String, Object?>> convertLibrary(
    List<String> songs,
    String format, {
    bool confirm = false,
    List<String> allowLast = const [],
  }) async {
    final response = await _request(
      'POST',
      '/api/v1/library/convert',
      total: const Duration(seconds: 30),
      json: {
        'songs': songs,
        'format': format,
        'confirm': confirm,
        'allowLast': allowLast,
      },
    );
    if (response.status == 400) throw StateError('${response.json()['error']}');
    _check(response, 'Convert songs');
    return response.json();
  }

  /// Acknowledge received transfers so the Mac drops them from its queue.
  Future<bool> ackTransfers(List<String> ids) async {
    final r = await _request(
      'POST',
      '/api/v1/transfers/ack',
      total: const Duration(seconds: 5),
      json: {'ids': ids},
    );
    return r.status == 200;
  }

  /// Download the app build the Mac offers ([path] from the ping's
  /// `app_update`) to [dest]. Returns the bytes written. Stalls are bounded,
  /// not the total: 30-100 MB over a slow hotspot takes a while.
  ///
  /// The bytes go to `<dest>.part` first, which a dropped link leaves
  /// behind: the next try asks only for the rest (A5), as long as the Mac
  /// still offers the build whose `"sha256"` is [sha256].
  Future<int> downloadAppUpdate(
    String path,
    File dest, {
    String? sha256,
    void Function(int received, int total)? progress,
    bool Function()? cancelled,
    Future<void>? abort,
  }) async {
    final http = HttpClient()..connectionTimeout = _transferConnect;
    final part = File('${dest.path}.part');
    IOSink? out;
    // Ends it at once, also on a link that went silent.
    unawaited(abort?.then((_) => http.close(force: true)));
    try {
      final req = await http.getUrl(Uri.parse('$baseUrl$path'));
      headers().forEach(req.headers.set);
      final have = sha256 != null && part.existsSync() ? part.lengthSync() : 0;
      if (have > 0) {
        req.headers
          ..set(HttpHeaders.rangeHeader, 'bytes=$have-')
          ..set(HttpHeaders.ifRangeHeader, '"$sha256"');
      }
      final resp = await req.close().timeout(_transferRead);
      if (resp.statusCode == 416) {
        // Nothing left to ask for, or the piece is wrong: start over.
        await resp.drain<void>().catchError((_) {});
        if (part.existsSync()) part.deleteSync();
        throw const CompanionHttpError('The download restarted. Try again.');
      }
      if (resp.statusCode != 200 && resp.statusCode != 206) {
        await resp.drain<void>().catchError((_) {});
        _check(_Reply(resp.statusCode, const []), 'App download');
      }
      var got = 0, total = resp.contentLength;
      final resumed = resp.statusCode == 206;
      if (resumed) {
        final m = RegExp(
          r'^bytes (\d+)-\d+/(\d+)$',
        ).firstMatch(resp.headers.value('content-range')?.trim() ?? '');
        if (m == null || int.parse(m[1]!) != have) {
          await resp.drain<void>().catchError((_) {});
          if (part.existsSync()) part.deleteSync();
          throw const CompanionHttpError('The download restarted. Try again.');
        }
        got = have;
        total = int.parse(m[2]!);
      }
      out = part.openWrite(mode: resumed ? FileMode.append : FileMode.write);
      progress?.call(got, total);
      await for (final chunk in resp.timeout(_transferRead)) {
        if (cancelled?.call() ?? false) {
          throw const CompanionHttpError('Cancelled');
        }
        out.add(chunk);
        got += chunk.length;
        progress?.call(got, total);
      }
      await out.flush();
      await out.close();
      out = null;
      if (total > 0 && got != total) {
        throw CompanionHttpError(
          'The download stopped at $got of $total bytes',
        );
      }
      part.renameSync(dest.path);
      return got;
    } finally {
      await out?.close();
      http.close(force: true);
    }
  }

  /// Tell the Mac how the offered build is doing on this phone
  /// (downloading, installing, installed, failed, declined). [target] is
  /// `app` or `engine` (the Soulseek engine). Best effort.
  /// While downloading, [got] of [total] bytes is what has really
  /// arrived here: over the relay the Mac's own count runs ahead of it.
  Future<void> postAppStatus(
    String state, {
    String? error,
    String target = 'app',
    int? got,
    int? total,
  }) async {
    try {
      await _request(
        'POST',
        '/api/v1/app/status',
        total: const Duration(seconds: 4),
        json: {
          'state': state,
          'error': ?error,
          if (target != 'app') 'target': target,
          'got': ?got,
          'total': ?total,
        },
      );
    } catch (e) {
      debugPrint('app status report failed: $e');
    }
  }

  /// A link that signs this phone's browser in to the computer's page
  /// (5.0 B2.3): its code works once, for five minutes. Addressed the way
  /// this phone reaches the computer, so it also works over the remote
  /// link while the app keeps it up. Null when the computer keeps its page
  /// closed to other devices; a computer from before 5.0 answers 404.
  Future<Uri?> pageLink() async {
    final r = await _request(
      'POST',
      '/api/v1/page/code',
      total: const Duration(seconds: 6),
      json: const {},
    );
    if (r.status == 404) {
      throw const CompanionHttpError(
        'Update the Mai An Companion on the computer first',
        status: 404,
      );
    }
    _check(r, "The computer's page");
    final j = r.json();
    final code = j['code'];
    if (j['on'] != true || code is! String) return null;
    return Uri.parse(
      '$baseUrl/signin',
    ).replace(queryParameters: {'code': code});
  }

  /// Whether the computer's page is open to other devices, so a button for
  /// it leads somewhere.
  Future<bool> pageOpen() async {
    final r = await _request(
      'POST',
      '/api/v1/page/code?ask=1',
      total: const Duration(seconds: 6),
      json: const {},
    );
    return r.status == 200 && r.json()['on'] == true;
  }

  /// What a new server asks (H2); not [ServerSetup.due] once it was answered.
  Future<ServerSetup> serverSetup() async {
    final r = await _request(
      'GET',
      '/api/v1/setup',
      total: const Duration(seconds: 10),
    );
    _check(r, 'Server set-up');
    return ServerSetup.fromJson(r.json());
  }

  /// Answers it: how it syncs, and one of the places it offered.
  Future<void> setUpServer(Map<String, Object?> answer) async {
    final r = await _request(
      'POST',
      '/api/v1/setup',
      total: const Duration(seconds: 15),
      json: answer,
    );
    // It says why in words made for the user.
    if (r.status == 400 || r.status == 409) {
      if (r.json()['error'] case final String why) {
        throw CompanionHttpError(why, status: r.status);
      }
    }
    _check(r, 'Server set-up');
  }

  /// The drives of the computer (5.3): reads what one offers, sets what it
  /// holds, copies to it or cleans it up, as its own page does. What the
  /// computer says no to is a [StateError] in its words.
  Future<Map<String, Object?>> drives(Map<String, Object?> body) async {
    final r = await _request(
      'POST',
      '/api/v1/drives',
      total: const Duration(seconds: 60),
      json: body,
    );
    if (r.status == 400 || r.status == 409) {
      throw StateError('${r.json()['error'] ?? "It can't do that"}');
    }
    _check(r, 'Drives');
    return r.json();
  }

  /// A problem report (the user's, or a caught error) for the Mac's page.
  Future<void> postReport(Map<String, Object?> report) async {
    final r = await _request(
      'POST',
      '/api/v1/report',
      total: const Duration(seconds: 15),
      json: report,
    );
    _check(r, 'Problem report');
  }

  /// Link journal events (5.1 N0) for the computer's page; the reply's
  /// cursor is the last one it kept.
  Future<int> postLinkJournal(List<Map<String, Object?>> events) async {
    final r = await _request(
      'POST',
      '/api/v1/link/journal',
      total: const Duration(seconds: 15),
      json: {'events': events},
    );
    _check(r, 'Link journal');
    final c = r.json()['cursor'];
    return c is int ? c : 0;
  }

  /// Gives the computer this phone's wake ticket and its gateway (5.1 N3),
  /// or none (forget it). False from a computer too old to wake phones.
  Future<bool> postWake(String? ticket, String? gateway) async {
    final r = await _request(
      'POST',
      '/api/v1/phone/wake',
      total: const Duration(seconds: 10),
      json: {'ticket': ticket, 'gateway': gateway},
    );
    if (r.status == 404) return false;
    _check(r, 'Wake ticket');
    return true;
  }

  // ── health, and what only the phone can do ──────────────────────────────────

  /// The phone's health report for the Mac's Health page.
  Future<void> postHealth(Map<String, Object?> report) async {
    final r = await _request(
      'POST',
      '/api/v1/phone/health',
      total: const Duration(seconds: 10),
      json: report,
    );
    _check(r, 'Health report');
  }

  /// Link protocol 3 (4.5): one call of the library sync, `hello`, `pull` or
  /// `accept` (core's `sync_link.dart`); the Mac answers with the JSON of
  /// the call. Gzipped: a page of changes is a few hundred kilobytes of text.
  Future<Map<String, Object?>> syncCall(String op, Map<String, Object?> body) =>
      _postGzip('/api/v1/sync/$op', body, 'Library sync');

  Future<Map<String, Object?>> _postGzip(
    String path,
    Map<String, Object?> json,
    String what,
  ) async {
    _gate(path);
    final body = gzip.encode(utf8.encode(jsonEncode(json)));
    final http = HttpClient()..connectionTimeout = _transferConnect;
    try {
      final req = await http.postUrl(Uri.parse('$baseUrl$path'));
      headers().forEach(req.headers.set);
      req.headers.contentType = ContentType.json;
      req.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      req.contentLength = body.length;
      req.add(body);
      final r = await _Reply.read(
        await req.close().timeout(_transferRead),
        _transferRead,
      );
      _check(r, what);
      return r.json();
    } finally {
      http.close(force: true);
    }
  }

  /// Companion v3: the playing track's cover, once per [key], for the
  /// Mac's mini-player. Small (the app's resolved cover is a downscaled
  /// JPEG); the Mac shrinks it further.
  Future<void> postNowArt(String key, List<int> bytes) async {
    _gate('/api/v1/now/art');
    final http = HttpClient()..connectionTimeout = _transferConnect;
    try {
      final req = await http.postUrl(
        Uri.parse(
          '$baseUrl/api/v1/now/art?key=${Uri.encodeQueryComponent(key)}',
        ),
      );
      headers().forEach(req.headers.set);
      req.headers.contentType = ContentType('image', 'jpeg');
      req.contentLength = bytes.length;
      req.add(bytes);
      final r = await _Reply.read(
        await req.close().timeout(const Duration(seconds: 20)),
        const Duration(seconds: 20),
      );
      _check(r, 'Cover art');
    } finally {
      http.close(force: true);
    }
  }

  /// Playlist edits made on the Mac, waiting for this phone.
  /// The household as the computer sees it (5.0 C2.3): `me`, `computers`,
  /// `phones`. A computer before 5.0 has none: null.
  Future<Map<String, Object?>?> network() async {
    final r = await _request(
      'GET',
      '/api/v1/network',
      total: const Duration(seconds: 6),
    );
    if (r.status == 404) return null;
    _check(r, 'The household');
    return r.json();
  }

  /// The updated Hub graph, so the phone remembers it even if the link
  /// goes down before the next poll.
  Future<Map<String, Object?>> hideHubPhone({
    required String here,
    required String self,
    required String uid,
    required String name,
    required int? songs,
    required int seen,
  }) async {
    final r = await _request(
      'POST',
      '/api/v1/network/hide',
      total: const Duration(seconds: 10),
      json: {
        'here': here,
        'self': self,
        'uid': uid,
        'name': name,
        'songs': songs,
        'seen': seen,
      },
    );
    _check(r, 'Hide from Hub');
    return r.json()['graph'] as Map<String, Object?>;
  }

  /// Song [uid]'s lyrics, as the computer keeps them or looks them up now
  /// (5.1; [force]: LRCLIB again). Null when it has none; throws
  /// [LyricsLookupError] with its words when the lookup failed.
  Future<SongLyrics?> lyrics(String uid, {bool force = false}) async {
    final r = await _request(
      'GET',
      '/api/v1/lyrics?song=${Uri.encodeQueryComponent(uid)}'
          '${force ? '&force=1' : ''}',
      total: const Duration(seconds: 40),
    );
    if (r.status == 404) return null;
    _check(r, 'Lyrics');
    final j = r.json();
    final l = SongLyrics.fromJson(j['lyrics']);
    if (l == null && j['error'] is String) {
      throw LyricsLookupError(j['error'] as String);
    }
    return l;
  }

  /// How filling in missing details goes on the computer (5.3), after doing
  /// what [body] says: `{on}`, or what to undo (core `undoAsked`). Null when
  /// it is older than that.
  Future<Map<String, Object?>?> facts([
    Map<String, Object?> body = const {},
  ]) async {
    final r = await _request(
      body.isEmpty ? 'GET' : 'POST',
      '/api/v1/facts',
      total: const Duration(seconds: 15),
      json: body.isEmpty ? null : body,
    );
    if (r.status == 404) return null;
    _check(r, 'Missing details');
    return r.json();
  }

  /// The computer's player (5.0 D2.9): `open` (its page is, so it can
  /// play), `now` (what it plays), `role`, `name`.
  /// [queue]: the `rev` of its queue known here; another comes along whole.
  Future<Map<String, Object?>> getPlayer({String queue = ''}) async {
    final r = await _request(
      'GET',
      '/api/v1/player?queue=${Uri.encodeQueryComponent(queue)}',
      total: const Duration(seconds: 5),
    );
    _check(r, 'The computer\'s player');
    return r.json();
  }

  /// What the computer can play its song in (5.3): `copies`, and `quality`
  /// while the song streams from a phone. Only asked of a computer whose
  /// [getPlayer] says `choices`.
  Future<Map<String, Object?>> getPlayerChoices() async {
    final r = await _request(
      'GET',
      '/api/v1/player/choices',
      total: const Duration(seconds: 8),
    );
    _check(r, 'The computer\'s player');
    return r.json();
  }

  /// Plays on the computer, or works what plays there (5.0 D2.9).
  /// Throws [ComputerPlayerRefused] with the computer's words when it
  /// can't (its page is closed, it's the server).
  Future<void> sendPlayer(Map<String, Object?> cmd) async {
    final r = await _request(
      'POST',
      '/api/v1/player',
      total: const Duration(seconds: 8),
      json: cmd,
    );
    if (r.status == 400 || r.status == 409) {
      var why = 'The computer can\'t play that';
      try {
        if (r.json()['error'] case final String e) why = e;
      } catch (_) {}
      throw ComputerPlayerRefused(why);
    }
    _check(r, 'The computer\'s player');
  }

  Future<List<Map<String, Object?>>> libraryOps() async {
    final r = await _request(
      'GET',
      '/api/v1/library/ops',
      total: const Duration(seconds: 10),
    );
    _check(r, 'Playlist edits');
    return [
      for (final o in (r.json()['ops'] as List? ?? const []))
        if (o is Map) o.cast<String, Object?>(),
    ];
  }

  /// What became of each edit: `{id, ok, error?}`.
  Future<void> ackLibraryOps(List<Map<String, Object?>> results) async {
    final r = await _request(
      'POST',
      '/api/v1/library/ops/ack',
      total: const Duration(seconds: 10),
      json: {'results': results},
    );
    _check(r, 'Playlist edits');
  }

  /// Link protocol 2: upload a large RPC payload to the Mac and receive its
  /// `{handle, bytes, content_type}` so the WebSocket stays small. Once
  /// [cancel] completes the upload is dropped where it is and this throws.
  Future<Map<String, Object?>> uploadRpcBlob(
    List<int> bytes, {
    String contentType = 'application/octet-stream',
    String? handle,
    Future<void>? cancel,
  }) async {
    _gate('/api/v1/rpc/blob');
    final q = handle == null || handle.isEmpty
        ? ''
        : '?handle=${Uri.encodeQueryComponent(handle)}';
    Socket? socket;
    var over = false;
    final http = HttpClient()
      ..connectionTimeout = _transferConnect
      ..connectionFactory = (url, _, _) async {
        final task = await Socket.startConnect(url.host, url.port);
        return ConnectionTask.fromSocket(
          task.socket.then((s) {
            if (over) _dropOnClose(s);
            return socket = s;
          }),
          task.cancel,
        );
      };
    Future<_Reply> send() async {
      final req = await http.postUrl(Uri.parse('$baseUrl/api/v1/rpc/blob$q'));
      headers().forEach(req.headers.set);
      req.headers.set(HttpHeaders.contentTypeHeader, contentType);
      req.contentLength = bytes.length;
      req.add(bytes);
      return _Reply.read(
        await req.close().timeout(_transferRead),
        _transferRead,
      );
    }

    var answered = false;
    try {
      final r = await Future.any([
        send(),
        if (cancel != null)
          cancel.then<_Reply>(
            (_) => throw const HttpException('The upload was called off'),
          ),
      ]);
      answered = true;
      _check(r, 'RPC payload upload');
      return r.json();
    } finally {
      over = true;
      // Closed as usual, the tunnel would still send all it was given.
      if (!answered && socket != null) _dropOnClose(socket!);
      http.close(force: true);
    }
  }

  /// Makes closing [s] a reset (`SO_LINGER` 0) rather than an end: what is
  /// still on its way is dropped, by the remote link's tunnel too
  /// (maian_p2p `pipe`).
  static void _dropOnClose(Socket s) {
    final apple = Platform.isIOS || Platform.isMacOS;
    final linger = ByteData(8)..setInt32(0, 1, Endian.host);
    try {
      s.setRawOption(
        RawSocketOption(
          apple ? 0xffff : 1, // SOL_SOCKET
          apple ? 0x80 : 13, // SO_LINGER
          linger.buffer.asUint8List(),
        ),
      );
    } catch (_) {
      // Closed already.
    }
  }

  /// A part of one of the computer's own files (5.0 D2.4's
  /// `GET /api/v1/file`), named by hash [sha] or by location id [loc] and
  /// [path]: `[start, start + length)`, cut at the end of the file, with
  /// the file's size. Throws [CompanionHttpError] (404: it has no such
  /// file). [as]: `aac256` for a copy the computer converts first (5.3
  /// R7); 409 when it can't. [onBytes] hears how much of the part is here,
  /// first with 0 when the computer starts to send it.
  Future<({Uint8List bytes, int total})> fileRange({
    String? sha,
    String? loc,
    String? path,
    required int start,
    required int length,
    String? as,
    String? holder,
    bool fill = false,
    void Function(int got, int of)? onBytes,
    Duration timeout = const Duration(seconds: 20),
  }) async {
    const at = '/api/v1/file';
    _gate(at);
    final q = {
      if (sha != null && sha.isNotEmpty)
        'sha': sha
      else ...{
        'loc': ?loc,
        'path': ?path,
      },
      'as': ?as,
      // Held by another computer: this one fetches it (5.3 R6).
      'for': ?holder,
      // To keep, not to hear: a converted copy comes with its tags.
      if (fill) 'bg': '1',
    };
    // One client for all parts, so a stream's parts share a connection
    // (5.3 R4); dropped on any failure so the next part starts clean.
    final http = _parts ??= HttpClient()
      ..connectionTimeout = _transferConnect
      ..idleTimeout = const Duration(seconds: 15);
    try {
      Future<({Uint8List bytes, int total})> run() async {
        final req = await http.getUrl(
          Uri.parse('$baseUrl$at').replace(queryParameters: q),
        );
        headers().forEach(req.headers.set);
        req.headers.set(
          HttpHeaders.rangeHeader,
          'bytes=$start-${start + length - 1}',
        );
        final resp = await req.close();
        final r = await _Reply.read(
          resp,
          null,
          onBytes: resp.statusCode == 206 ? onBytes : null,
        );
        if (r.status == 206 || r.status == 200) {
          final range = resp.headers.value(HttpHeaders.contentRangeHeader);
          final total = range == null
              ? r.body.length
              : int.tryParse(range.split('/').last) ?? r.body.length;
          var bytes = Uint8List.fromList(r.body);
          if (r.status == 200 && start > 0) {
            // A server that ignored Range sent the whole file.
            bytes = Uint8List.sublistView(
              bytes,
              start.clamp(0, bytes.length),
              (start + length).clamp(0, bytes.length),
            );
          }
          return (bytes: bytes, total: total);
        }
        _check(r, 'File part');
        throw CompanionHttpError('File part: HTTP ${r.status}');
      }

      return await run().timeout(timeout);
    } catch (_) {
      if (identical(_parts, http)) _parts = null;
      http.close(force: true);
      rethrow;
    }
  }

  HttpClient? _parts;

  /// One call to the computer's Soulseek (5.2 F9, D23): `state`, `search`,
  /// `poll`, `stop` or `download`. Used only while the computer is already
  /// online on Soulseek; it never logs the computer in.
  Future<Map<String, Object?>> soulseek(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final r = await _request(
      'POST',
      '/api/v1/soulseek',
      total: const Duration(seconds: 10),
      json: {'method': method, 'params': params},
    );
    if (r.status == 404 && method == 'state') return const {};
    if (r.status != 200 && r.status != 401 && r.status != 426) {
      var msg = 'Soulseek on the computer: HTTP ${r.status}';
      try {
        if (r.json()['error'] case final String e) msg = e;
      } catch (_) {}
      throw CompanionHttpError(msg, status: r.status);
    }
    _check(r, 'Soulseek on the computer');
    return r.json();
  }

  // ── transport ─────────────────────────────────────────────────────────────

  /// A JSON (or empty) request. [total] bounds the whole exchange, as an
  /// aiohttp `ClientTimeout(total=…)`; without it, the transfer timeouts.
  Future<_Reply> _request(
    String method,
    String path, {
    Duration? total,
    Object? json,
    bool auth = true,
    bool redirects = true,
  }) {
    try {
      _gate(path);
    } on CompanionLinkMismatch catch (e) {
      return Future.error(e);
    }
    final http = HttpClient()..connectionTimeout = total ?? _transferConnect;
    Future<_Reply> run() async {
      final req = await http.openUrl(method, Uri.parse('$baseUrl$path'));
      req.followRedirects = redirects;
      if (auth) headers().forEach(req.headers.set);
      if (json != null) {
        final body = utf8.encode(jsonEncode(json));
        req.headers.contentType = ContentType.json;
        req.contentLength = body.length;
        req.add(body);
      }
      return _Reply.read(
        await req.close(),
        total == null ? _transferRead : null,
      );
    }

    final f = total == null ? run() : run().timeout(total);
    return f.whenComplete(() => http.close(force: true));
  }

  Future<_Reply> _upload(
    String path,
    MultipartBody body, {
    Map<String, String> extraHeaders = const {},
  }) async {
    _gate(path);
    final http = HttpClient()..connectionTimeout = _transferConnect;
    try {
      final req = await http.postUrl(Uri.parse('$baseUrl$path'));
      headers().forEach(req.headers.set);
      extraHeaders.forEach(req.headers.set);
      req.headers.set(HttpHeaders.contentTypeHeader, body.contentType);
      req.contentLength = await body.length();
      await req.addStream(body.stream());
      final resp = await req.close().timeout(_transferRead);
      return await _Reply.read(resp, _transferRead);
    } finally {
      http.close(force: true);
    }
  }
}

class _Reply {
  _Reply(this.status, this.body);
  final int status;
  final List<int> body;

  /// [stall] bounds each wait for the next chunk (aiohttp `sock_read`).
  static Future<_Reply> read(
    HttpClientResponse resp,
    Duration? stall, {
    void Function(int got, int of)? onBytes,
  }) async {
    final chunks = stall == null ? resp : resp.timeout(stall);
    final bytes = BytesBuilder(copy: false);
    onBytes?.call(0, resp.contentLength);
    await for (final c in chunks) {
      bytes.add(c);
      onBytes?.call(bytes.length, resp.contentLength);
    }
    return _Reply(resp.statusCode, bytes.takeBytes());
  }

  Map<String, Object?> json() {
    final v = jsonDecode(utf8.decode(body));
    if (v is Map<String, Object?>) return v;
    throw const FormatException('expected a JSON object');
  }
}

String _basename(String path) {
  final i = path.lastIndexOf('/');
  return i < 0 ? path : path.substring(i + 1);
}

/// The computer said no to a player command (5.0 D2.9), in its words.
class ComputerPlayerRefused implements Exception {
  const ComputerPlayerRefused(this.message);
  final String message;

  @override
  String toString() => message;
}
