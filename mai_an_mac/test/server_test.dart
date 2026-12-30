import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:mai_an_core/catalogue.dart'
    show DeviceRole, FileFacts, OpusMp4, StreamQuality, sayWhoIAm;
import 'package:mai_an_core/household_logins.dart';
import 'package:test/test.dart';
import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart' as aead;

import 'seed_library.dart';

import '../src/ffmpeg.dart';
import '../src/device_keys.dart';
import '../src/download_credentials.dart';
import '../src/addressed_download_runner.dart' show ActiveDownload;
import '../src/home.dart';
import '../src/pin_guard.dart';
import '../src/server.dart';
import '../src/ui_server.dart';

/// The Companion endpoints, driven over real HTTP against a real server and
/// real ffmpeg. (The phone's own client is exercised against the same
/// server in mai_an_flutter/test/mac_companion_interop_test.dart.)

late Directory tmp;
late CompanionServer srv;
late UiServer ui;
late String base;
Ffmpeg? ffmpeg;

/// A mono 22.05 kHz WAV: a tone with a click every half second, [secs] long.
Uint8List wav(int secs) {
  const sr = 22050;
  final n = sr * secs;
  final b = ByteData(44 + n * 2);
  void tag(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  b.setUint32(4, 36 + n * 2, Endian.little);
  tag(8, 'WAVEfmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, sr, Endian.little);
  b.setUint32(28, sr * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  b.setUint32(40, n * 2, Endian.little);
  for (var i = 0; i < n; i++) {
    final t = i / sr;
    var v = 0.3 * _sin(2 * 3.14159265 * 220 * t);
    if (i % (sr ~/ 2) < 200) v += 0.6 * (1 - (i % (sr ~/ 2)) / 200);
    b.setInt16(44 + i * 2, (v.clamp(-1.0, 1.0) * 32000).round(), Endian.little);
  }
  return b.buffer.asUint8List();
}

double _sin(double x) {
  // dart:math without the import noise
  x = x % (2 * 3.14159265358979);
  var term = x, sum = x;
  for (var k = 1; k < 12; k++) {
    term *= -x * x / ((2 * k) * (2 * k + 1));
    sum += term;
  }
  return sum;
}

class Resp {
  Resp(this.status, this.bytes, this.headers);
  final int status;
  final List<int> bytes;
  final HttpHeaders headers;
  String get text => utf8.decode(bytes);
  Map<String, Object?> get json => jsonDecode(text) as Map<String, Object?>;
}

// A cold cache whose directory listing fails, including on CI running as root.
class _CacheDirectory implements Directory {
  bool readable = false;
  final listing = Completer<void>();
  final resume = Completer<void>();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  @override
  Future<bool> exists() async => true;

  @override
  Stream<FileSystemEntity> list({
    bool recursive = false,
    bool followLinks = true,
  }) async* {
    if (!readable) {
      throw const FileSystemException('Cache offline');
    }
    if (!listing.isCompleted) listing.complete();
    await resume.future;
  }
}

Future<Resp> call(
  String method,
  String path, {
  Object? json,
  String? token,
  List<int>? body,
  String? contentType,
  Map<String, String> headers = const {},
  String? baseUrl,
}) async {
  final c = HttpClient();
  try {
    final r = await c.openUrl(method, Uri.parse('${baseUrl ?? base}$path'));
    if (token != null) r.headers.set('authorization', 'Bearer $token');
    r.headers.set('x-link-protocol', '$linkProtocol');
    headers.forEach(r.headers.set);
    List<int>? data = body;
    if (json != null) {
      data = utf8.encode(jsonEncode(json));
      r.headers.contentType = ContentType.json;
    }
    if (contentType != null) r.headers.set('content-type', contentType);
    if (data != null) {
      r.contentLength = data.length;
      r.add(data);
    }
    final resp = await r.close();
    final bytes = await resp.fold<List<int>>([], (a, b) => a..addAll(b));
    return Resp(resp.statusCode, bytes, resp.headers);
  } finally {
    c.close(force: true);
  }
}

/// multipart/form-data with RFC 5987 file names, as the phone writes them.
({List<int> body, String type}) multipart(
  List<({String name, String? file, List<int> data, String? type})> parts,
) {
  const b = '----maiantest';
  final out = BytesBuilder();
  for (final p in parts) {
    out.add(utf8.encode('--$b\r\n'));
    final disp = p.file == null
        ? 'form-data; name="${p.name}"'
        : "form-data; name=\"${p.name}\"; filename*=UTF-8''${Uri.encodeComponent(p.file!)}";
    out.add(utf8.encode('Content-Disposition: $disp\r\n'));
    if (p.type != null) out.add(utf8.encode('Content-Type: ${p.type}\r\n'));
    out.add(utf8.encode('\r\n'));
    out.add(p.data);
    out.add(utf8.encode('\r\n'));
  }
  out.add(utf8.encode('--$b--\r\n'));
  return (body: out.toBytes(), type: 'multipart/form-data; boundary=$b');
}

Future<String> pair() async {
  final r = await call(
    'POST',
    '/api/v1/pair',
    json: {'pin': srv.pin, 'device_name': 'Pixel 8'},
  );
  expect(r.status, 200);
  return r.json['token']! as String;
}

Future<Resp> push(
  String file,
  Map<String, Object?> meta,
  List<int> data,
  String token,
) {
  final mp = multipart([
    (
      name: 'meta',
      file: null,
      data: utf8.encode(jsonEncode(meta)),
      type: 'application/json',
    ),
    (name: 'file', file: file, data: data, type: null),
  ]);
  return call(
    'POST',
    '/api/v1/tracks/receive',
    token: token,
    body: mp.body,
    contentType: mp.type,
    headers: {'x-device-name': 'Pixel%208', 'x-link-protocol': '3'},
  );
}

void main() {
  setUpAll(() async => ffmpeg = await Ffmpeg.find());

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('maian_test_');
    final home = MaiAnHome('${tmp.path}/home');
    final settings = Settings.load(home)
      ..set('receive_dir', '${tmp.path}/recv');
    srv = CompanionServer(
      home: home,
      settings: settings,
      ffmpeg: ffmpeg,
      port: 0,
      pin: '4821',
      deviceName: 'Chris’s Mac Ω',
      downloadCredentialVault: _MemoryVault(),
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
    );
    srv.notifier = (_, _) {};
    await srv.start();
    ui = UiServer(srv, port: 0);
    await ui.start();
    base = 'http://127.0.0.1:${srv.port}';
  });

  tearDown(() async {
    await ui.stop();
    await srv.stop();
    tmp.deleteSync(recursive: true);
  });

  group('background uploads', () {
    const prepare = '/api/v1/background/prepare',
        upload = '/api/v1/background/upload';
    const track = '/Music/Isobel.m4a';
    final bytes = Uint8List.fromList(List.generate(262151, (i) => i % 239));
    Future<Resp> reserve(String? token, {bool cacheOnly = false}) => call(
      'POST',
      prepare,
      token: token,
      json: {'path': track, 'size': bytes.length, 'cacheOnly': cacheOnly},
    );

    Future<Resp> send(String token, String id, {bool corrupt = false}) async {
      final mac = crypto.Hmac(crypto.sha256, utf8.encode(token));
      final key = aead.SecretKey(
        mac.convert(utf8.encode('mai-an-upload-v1:$id')).bytes,
      );
      final cipher = aead.Chacha20.poly1305Aead();
      final wire = <int>[];
      var i = 0;
      for (final block in [bytes.sublist(0, 262144), bytes.sublist(262144)]) {
        final nonce = (ByteData(12)..setUint64(4, i++)).buffer.asUint8List();
        final box = await cipher.encrypt(block, secretKey: key, nonce: nonce);
        wire
          ..addAll(box.cipherText)
          ..addAll(box.mac.bytes);
      }
      if (corrupt) wire.last ^= 1;
      final r = await call(
        'POST',
        upload,
        headers: {'x-maian-ticket': id},
        body: wire,
      );
      expect(
        r.headers.value('x-maian-receipt'),
        r.status == 200
            ? mac.convert(utf8.encode('mai-an-received-v1:$id')).toString()
            : null,
      );
      return r;
    }

    test(
      'server requires a phone, explicit library copy and single use',
      () async {
        srv.role = DeviceRole.server;
        final token = srv.keys.issue(name: 'Phone', uid: 'pixel');
        expect((await reserve(null)).status, 401);
        expect(
          (await reserve(srv.keys.issue(name: 'Mac', kind: 'computer'))).status,
          401,
        );
        expect((await reserve(token, cacheOnly: true)).status, 409);
        expect(
          (await call(
            'GET',
            '/api/v1/ping',
            token: token,
          )).json['background_upload'],
          1,
        );
        final id = (await reserve(token)).json['id']! as String;
        expect((await send(token, id)).status, 200);
        expect((await send(token, id)).status, 403);
        final second = (await reserve(token)).json['id']! as String;
        expect(
          (await send(token, second)).headers.value('x-maian-duplicate'),
          'true',
        );
        expect(srv.received, hasLength(1));
        expect(
          File(srv.received.single['path'] as String).readAsBytesSync(),
          bytes,
        );
      },
    );

    test('tampered and revoked uploads cannot publish a track', () async {
      final token = srv.keys.issue(name: 'Phone', uid: 'pixel');
      final id = (await reserve(token)).json['id']! as String;
      expect((await send(token, id, corrupt: true)).status, 400);
      final other = (await reserve(token)).json['id']! as String;
      srv.keys.issue(name: 'New phone', uid: 'pixel');
      expect((await send(token, other)).status, 403);
      expect(srv.received, isEmpty);
      expect(
        Directory(srv.receiveDir).listSync(recursive: true).whereType<File>(),
        isEmpty,
      );
    });

    test('temporary upload is only for a known track on this phone', () async {
      final token = srv.keys.issue(name: 'Phone', uid: 'pixel');
      expect((await reserve(token, cacheOnly: true)).json['skip'], true);
      seedPhone(srv.home, {
        'tracks': [
          {'p': track, 't': 'Isobel', 'u': 's2'},
        ],
      });
      final id = (await reserve(token, cacheOnly: true)).json['id']! as String;
      expect((await send(token, id)).status, 200);
      expect((await srv.playback.sourceOf(track))!.readAsBytesSync(), bytes);
      expect(srv.received, isEmpty);
      expect((await reserve(token, cacheOnly: true)).json['skip'], true);
    });
  });

  group('pairing', () {
    test('ping is open and says whether the token works', () async {
      var r = await call('GET', '/api/v1/ping');
      expect(r.status, 200);
      expect(r.json['status'], 'ok');
      expect(r.json['device'], Platform.isLinux ? 'Linux' : 'macOS');
      expect(r.json['name'], 'Chris’s Mac Ω');
      expect(r.json['features_version'], 5);
      expect(r.json['authorized'], false);
      final token = await pair();
      r = await call(
        'GET',
        '/api/v1/ping',
        token: token,
        headers: {'x-device-name': 'Pixel%208', 'x-link-protocol': '3'},
      );
      expect(r.json['authorized'], true);
      expect((await srv.snapshot())['clients'], isNotEmpty);
    });

    test(
      'a cache read failure leaves the paired heartbeat and Network available',
      () async {
        final token = await pair();
        final dir = _CacheDirectory();
        final playback = srv.playback;
        IOOverrides.runZoned(
          () => playback.streamCache,
          createDirectory: (_) => dir,
        );

        for (var i = 0; i < 2; i++) {
          final ping = await call('GET', '/api/v1/ping', token: token);
          expect(ping.status, 200);
          expect(ping.json['authorized'], true);
          expect(ping.json, isNot(contains('stream_cache')));
        }
        final network = await call('GET', '/api/v1/network', token: token);
        expect(network.status, 200);
        expect((network.json['me'] as Map)['cache'], isNull);
        final graph = network.json['graph'] as Map;
        expect(graph['v'], 3);
        expect(graph['motion'], isA<Map>());
        final nodes = (graph['nodes'] as List).cast<Map>();
        expect(nodes.first['here'], true);
        expect(nodes.first['uid'], graph['here']);
        expect((await srv.snapshot())['stream_cache'], {
          'used': null,
          'limit': 5 << 30,
        });

        dir.readable = true;
        // Even a listing which has not returned yet must not hold up the
        // heartbeat. The phone's ping deadline is three seconds.
        try {
          final pending = await call(
            'GET',
            '/api/v1/ping',
            token: token,
          ).timeout(const Duration(seconds: 3));
          expect(pending.status, 200);
          expect(pending.json['authorized'], true);
        } finally {
          dir.resume.complete();
        }
        final ready = await call('GET', '/api/v1/network', token: token);
        expect((ready.json['me'] as Map)['cache'], 0);
        final recovered = await call('GET', '/api/v1/ping', token: token);
        expect(recovered.json['authorized'], true);
        expect(recovered.json['stream_cache'], 0);
      },
    );

    test(
      'one phone over two paths is one client, at its last address',
      () async {
        final token = await pair();
        const name = {'x-device-name': 'Pixel%208', 'x-link-protocol': '3'};
        await call('GET', '/api/v1/ping', token: token, headers: name);
        // A second path: this Mac's own LAN address stands in for Wi-Fi.
        final lan = [
          for (final i in await NetworkInterface.list(
            type: InternetAddressType.IPv4,
          ))
            for (final a in i.addresses)
              if (!a.isLoopback) a.address,
        ];
        if (lan.isEmpty) return markTestSkipped('no LAN address');
        await call(
          'GET',
          '/api/v1/ping',
          token: token,
          headers: name,
          baseUrl: 'http://${lan.first}:${srv.port}',
        );
        final phones = [
          for (final c in srv.clients.values)
            if (c.name == 'Pixel 8') c,
        ];
        expect(phones, hasLength(1));
        expect(phones.single.ip, lan.first);
      },
    );

    test('a converted copy for a thin link (5.3 R7)', () async {
      if (ffmpeg == null) return markTestSkipped('no ffmpeg');
      final token = await pair();
      final cat = srv.home.catalogue;
      final loc = cat.ensureLocation(
        uid: 'music',
        kind: 'folder',
        name: 'Music',
        root: tmp.path,
      );
      final flac = '${tmp.path}/noise.flac';
      final gen = await Process.run(ffmpeg!.path, [
        '-hide_banner', '-loglevel', 'error', '-y', '-f', 'lavfi', //
        '-i', 'anoisesrc=d=3:c=pink:r=96000:a=0.25', '-ac', '2', flac,
      ]);
      expect(gen.exitCode, 0, reason: '${gen.stderr}');
      final size = File(flac).lengthSync();
      cat.addFile(
        loc,
        'noise.flac',
        tags: {'title': 'Noise'},
        facts: FileFacts(codec: 'flac', size: size),
      );
      final whole = await call(
        'GET',
        '/api/v1/file?loc=music&path=noise.flac&as=aac256',
        token: token,
        headers: {'range': 'bytes=0-15'},
      );
      expect(whole.status, 206);
      expect(whole.headers.value('x-converted'), 'aac256');
      expect(whole.headers.value('x-sha256'), isNull);
      final total = int.parse(
        whole.headers.value('content-range')!.split('/').last,
      );
      expect(total, lessThan(size));
      // MP4: "ftyp" at byte 4.
      expect(String.fromCharCodes(whole.bytes.sublist(4, 8)), 'ftyp');
      final plain = await call(
        'GET',
        '/api/v1/file?loc=music&path=noise.flac',
        token: token,
        headers: {'range': 'bytes=0-3'},
      );
      expect(String.fromCharCodes(plain.bytes), 'fLaC');
      // Every tier the player can pick, each its own copy (5.3 Q2.1).
      Future<(String?, String, int)> asked(String as) async {
        final r = await call(
          'GET',
          '/api/v1/file?loc=music&path=noise.flac&as=$as',
          token: token,
          headers: {'range': 'bytes=0-15'},
        );
        expect(r.status, 206, reason: as);
        return (
          r.headers.value('x-converted'),
          String.fromCharCodes(r.bytes.sublist(0, 8)),
          int.parse(r.headers.value('content-range')!.split('/').last),
        );
      }

      final (c320, h320, n320) = await asked('aac_320k');
      final (c192, h192, n192) = await asked('aac_192k');
      final (cCd, hCd, nCd) = await asked('flac_16');
      expect((c320, h320.substring(4)), ('aac_320k', 'ftyp'));
      expect((c192, h192.substring(4)), ('aac_192k', 'ftyp'));
      expect(n192, lessThan(n320));
      expect((cCd, hCd.substring(0, 4)), ('flac_16', 'fLaC'));
      expect(nCd, lessThan(size));
      // Optimised (5.3): its whole size from the first part, which comes
      // while the rest is made; the last part once it is there.
      if (ffmpeg!.makes(FormatProfile.opus192)) {
        final (cO, hO, nO) = await asked('opus_192k');
        expect((cO, hO.substring(4)), ('opus_192k', 'ftyp'));
        expect(nO, OpusMp4.of(3)!.size);
        final end = await call(
          'GET',
          '/api/v1/file?loc=music&path=noise.flac&as=opus_192k',
          token: token,
          headers: {'range': 'bytes=${nO - 480}-${nO - 1}'},
        );
        expect((end.status, end.bytes.length), (206, 480));
        expect(end.bytes.any((b) => b != 0), isTrue);
        final all = await call(
          'GET',
          '/api/v1/file?loc=music&path=noise.flac&as=opus_192k',
          token: token,
        );
        expect(all.bytes.length, nO);
        final f = File('${tmp.path}/got.m4a')..writeAsBytesSync(all.bytes);
        final p = await ffmpeg!.probeAudio(f.path);
        expect((p?.codec, p?.durationSeconds?.round()), ('opus', 3));
        f.deleteSync();
      }
      // A quality it doesn't know: refused, never the original instead.
      final bogus = await call(
        'GET',
        '/api/v1/file?loc=music&path=noise.flac&as=opus_96k',
        token: token,
        headers: {'range': 'bytes=0-3'},
      );
      expect(bogus.status, 400);
    });

    test('a stream to a phone is in the link journal (5.3)', () async {
      final token = await pair();
      const name = {'x-device-name': 'Pixel%208'};
      final cat = srv.home.catalogue;
      final loc = cat.ensureLocation(
        uid: 'music',
        kind: 'folder',
        name: 'Music',
        root: tmp.path,
      );
      File('${tmp.path}/track.flac').writeAsBytesSync([1, 2, 3]);
      cat.addFile(
        loc,
        'track.flac',
        tags: {'title': 'Track'},
        facts: const FileFacts(codec: 'flac', size: 3),
      );
      for (final r in ['bytes=0-1', 'bytes=2-2']) {
        await call(
          'GET',
          '/api/v1/file?loc=music&path=track.flac',
          token: token,
          headers: {...name, 'range': r},
        );
      }
      await call(
        'GET',
        '/api/v1/file?loc=music&path=gone.flac',
        token: token,
        headers: {...name, 'range': 'bytes=0-1'},
      );
      final said = {
        for (final e in srv.linkWatch.journal.events)
          if (e.kind.startsWith('stream.')) e.kind: e.data,
      };
      expect(said['stream.start']?['song'], 'Track');
      expect(said['stream.start']?['to'], 'Pixel 8');
      expect(said['stream.first']?['bytes'], 2);
      expect(said['stream.done']?['bytes'], 3);
      expect(said['stream.fail']?['why'], 'no such file on this computer');
      expect(said['stream.fail']?['song'], 'gone.flac');
    });

    test('same-name phones keep separate cache counts and streams', () async {
      final a = await pair(), b = await pair();
      const name = {'x-device-name': 'Pixel%208'};
      final cat = srv.home.catalogue;
      final loc = cat.ensureLocation(
        uid: 'music',
        kind: 'folder',
        name: 'Music',
        root: tmp.path,
      );
      File('${tmp.path}/track.flac').writeAsBytesSync([1, 2, 3]);
      cat.addFile(
        loc,
        'track.flac',
        tags: {'title': 'Track'},
        facts: const FileFacts(codec: 'flac', size: 3),
      );
      final destinations = <Object?>[];
      for (final (token, bytes) in [(a, 11), (b, 22)]) {
        final ping = await call(
          'GET',
          '/api/v1/ping',
          token: token,
          headers: {...name, 'x-stream-cache': '$bytes'},
        );
        destinations.add(ping.json['stream_destination']);
        final range = await call(
          'GET',
          '/api/v1/file?loc=music&path=track.flac',
          token: token,
          headers: {...name, 'range': 'bytes=0-1'},
        );
        expect(range.bytes, [1, 2]);
      }
      Future<Map<String, Object?>> network() async =>
          (await call('GET', '/api/v1/network', token: a)).json;
      final net = await network();
      final phones = (net['phones'] as List).cast<Map>();
      expect(phones.map((p) => p['cache']), unorderedEquals([11, 22]));
      expect(phones.singleWhere((p) => p['self'] == true)['cache'], 11);
      final streams = (net['streams'] as List).cast<Map>();
      expect(streams.map((s) => s['bytes']), unorderedEquals([2, 2]));
      expect(streams.map((s) => s['id']).toSet(), hasLength(2));
      for (final destination in destinations) {
        expect(
          streams.where((s) => '${s['id']}'.endsWith(':$destination')),
          hasLength(1),
        );
      }
      expect((await srv.snapshot())['clients'], hasLength(2));
      await call('GET', '/api/v1/ping', token: a, headers: name);
      final after = (await network())['phones'] as List;
      expect(after.map((p) => p['cache']), unorderedEquals([null, 22]));
      final socket = await WebSocket.connect(
        '${base.replaceFirst('http', 'ws')}/api/v1/live',
        headers: {
          ...name,
          'authorization': 'Bearer $b',
          'x-link-protocol': '3',
        },
      );
      addTearDown(socket.close);
      final removed = await call(
        'POST',
        '/api/household/remove',
        baseUrl: 'http://127.0.0.1:${ui.port}',
        headers: {'x-maian': '1'},
        json: {'id': srv.keys.check(a)!['id']},
      );
      expect(removed.status, 200);
      expect(srv.live.up, isTrue);
      expect((await srv.snapshot())['clients'], hasLength(1));
    });

    test('five wrong PINs also pause pairing, longer each time; a new PIN '
        'asked for here opens it', () async {
      var now = DateTime(2027);
      srv.pinGuard = PinGuard(clock: () => now);
      Future<({int status, dynamic json})> pair(String pin) async {
        final r = await call('POST', '/api/v1/pair', json: {'pin': pin});
        return (status: r.status, json: r.json);
      }

      Future<void> guess() async {
        for (var i = 0; i < PinGuard.tries; i++) {
          final wrong = srv.pin == '0000' ? '1111' : '0000';
          expect((await pair(wrong)).status, 403);
        }
      }

      await guess();
      final no = await pair(srv.pin);
      expect(no.status, 429, reason: 'the right one too');
      expect(no.json['error'], contains('in 1 minute,'));
      expect((await srv.snapshot())['pin_paused'], contains('1 minute'));
      now = now.add(const Duration(minutes: 1));
      await guess();
      expect((await pair(srv.pin)).json['error'], contains('4 minutes'));
      now = now.add(const Duration(minutes: 3));
      expect((await pair(srv.pin)).status, 429);
      srv.rotatePin();
      expect((await srv.snapshot())['pin_paused'], isNull);
      expect((await pair(srv.pin)).status, 200);
      await guess();
      expect(srv.pinGuard.paused, const Duration(minutes: 1));
    });

    test('a year of guessing gets a few hundred tries; a quiet day is '
        'forgiven', () {
      var now = DateTime(2027);
      final g = PinGuard(clock: () => now);
      var tried = 0;
      while (now.isBefore(DateTime(2028))) {
        if (g.paused case final p?) now = now.add(p);
        g.wrong();
        tried++;
      }
      expect(tried, lessThan(2000));
      expect(g.paused ?? Duration.zero, lessThanOrEqualTo(PinGuard.longest));
      now = now.add(const Duration(days: 3));
      while (!g.wrong()) {}
      expect(g.paused, const Duration(minutes: 1));
    });

    test('wrong PIN is 403, and five of them rotate the PIN', () async {
      for (var i = 0; i < 4; i++) {
        final r = await call('POST', '/api/v1/pair', json: {'pin': '0000'});
        expect(r.status, 403);
      }
      expect(srv.pin, '4821');
      await call('POST', '/api/v1/pair', json: {'pin': '0000'});
      expect(srv.pin, isNot('4821'));
    });

    test('every other endpoint is 401 without the token', () async {
      for (final (m, p) in [
        ('POST', '/api/v1/dsp/match'),
        ('POST', '/api/v1/dsp/extract'),
        ('GET', '/api/v1/tracks/stream'),
        ('POST', '/api/v1/bundle/upload'),
        ('POST', '/api/v1/tracks/receive'),
        ('GET', '/api/v1/transfers/pending'),
        ('POST', '/api/v1/transfers/queue'),
        ('POST', '/api/v1/transfers/ack'),
      ]) {
        expect((await call(m, p, json: {})).status, 401, reason: '$m $p');
      }
      expect(
        (await call('GET', '/api/v1/ping', token: 'nope')).json['authorized'],
        false,
      );
    });

    test('each device its own key; one can be removed (5.0 C.1)', () async {
      Future<String> pairAs(String name, {String? uid, String? kind}) async {
        final r = await call(
          'POST',
          '/api/v1/pair',
          json: {
            'pin': srv.pin,
            'device_name': name,
            'device': ?uid,
            'kind': ?kind,
          },
        );
        expect(r.status, 200);
        expect(r.json['device'], srv.home.sync.deviceUid);
        return r.json['token']! as String;
      }

      Future<bool> works(String t) async =>
          (await call('GET', '/api/v1/transfers/pending', token: t)).status ==
          200;

      final pixel = await pairAs('Pixel 8', uid: 'p1');
      final tab = await pairAs('Tablet', uid: 't1');
      final box = await pairAs('Server', uid: 's1', kind: 'computer');
      expect(pixel, isNot(tab));
      expect(await works(pixel), isTrue);
      expect(await works(tab), isTrue);
      // The shared key from before 5.0 still works.
      expect(await works(srv.token), isTrue);

      final list = srv.keys.list();
      expect(list.map((d) => d['name']), containsAll(['Pixel 8', 'Server']));
      expect(list.firstWhere((d) => d['name'] == 'Server')['kind'], 'computer');

      // Pairing again with the same id replaces the old key.
      final pixel2 = await pairAs('Pixel 8', uid: 'p1');
      expect(await works(pixel), isFalse);
      expect(await works(pixel2), isTrue);
      expect(srv.keys.list().where((d) => d['uid'] == 'p1'), hasLength(1));

      // The page can say what is only on it.
      final cat = srv.home.sync.cat;
      cat.addFile(
        cat.ensureLocation(uid: 'l1', kind: 'phone', name: 'T', device: 't1'),
        '/sdcard/only.flac',
        tags: {'title': 'Only', 'artist': 'Ann'},
      );
      final page = await call(
        'GET',
        '/api/household',
        headers: {'x-maian': '1'},
        baseUrl: 'http://127.0.0.1:${ui.port}',
      );
      expect((page.json['only_here'] as Map)['t1'], 1);

      // Removed from the page: only that one stops.
      final id = srv.keys.list().firstWhere((d) => d['uid'] == 't1')['id'];
      final rm = await call(
        'POST',
        '/api/household/remove',
        json: {'id': id},
        headers: {'x-maian': '1'},
        baseUrl: 'http://127.0.0.1:${ui.port}',
      );
      expect(rm.status, 200, reason: rm.text);
      expect(await works(tab), isFalse);
      expect(await works(pixel2), isTrue);
      expect(await works(box), isTrue);

      srv.resetPairing();
      expect(await works(pixel2), isFalse);
      expect(await works(box), isFalse);
      expect(srv.keys.list(), isEmpty);
    });

    test('the key survives a restart, so phones stay paired', () async {
      final token = await pair();
      final again = Settings.load(MaiAnHome('${tmp.path}/home'));
      // Each device its own key since 5.0 (C.1); kept as a hash.
      expect(DeviceKeys(again).check(token), isNotNull);
      expect(jsonEncode(again.get('device_keys')), isNot(contains(token)));
    });

    test('loopback (adb reverse) needs no PIN when trusted', () async {
      final home = MaiAnHome('${tmp.path}/home2');
      final s = CompanionServer(
        home: home,
        settings: Settings.load(home),
        port: 0,
        beaconUdpPort: 0,
        beaconTargets: const [],
      );
      await s.start();
      final r = await call(
        'GET',
        '/api/v1/ping',
        baseUrl: 'http://127.0.0.1:${s.port}',
      );
      expect(r.json['authorized'], true);
      await s.stop();
    });

    test('headless: no notifications, and the page is told', () async {
      final home = MaiAnHome('${tmp.path}/home3');
      final s = CompanionServer(
        home: home,
        settings: Settings.load(home),
        port: 0,
        beaconUdpPort: 0,
        beaconTargets: const [],
        headless: true,
        downloadCredentialVault: _MemoryVault(),
      );
      // A server sends no notifications at all (PLAN_NOTIFICATIONS.md).
      final shown = <String>[];
      s.notifier = (t, _) => shown.add(t);
      s.notify('Phone paired', 'Pixel');
      expect(shown, isEmpty);
      // Made a Companion, it does.
      s.role = DeviceRole.companion;
      s.notify('Phone paired', 'Pixel');
      expect(shown, ['Phone paired']);
      s.role = DeviceRole.server;
      s.notify('Phone paired', 'Pixel');
      expect(shown, hasLength(1));
      final st = await s.snapshot();
      expect(st['headless'], true);
      expect((st['install'] as Map)['ffmpeg'], contains('ffmpeg'));
    });

    test(
      'a download job keeps the Mac awake until it ends (5.2 gap 2)',
      () async {
        srv.settings.set('svc_awake', false); // no real caffeinate in tests
        final release = Completer<void>();
        final work = srv.gatedWork((_) => release.future);
        expect(srv.awakeHolders, 0);
        final running = work(_noJob);
        await Future<void>.delayed(Duration.zero);
        expect(srv.awakeHolders, 1);
        release.complete();
        await running;
        expect(srv.awakeHolders, 0);
        final failing = srv.gatedWork((_) async => throw StateError('cut'));
        await expectLater(failing(_noJob), throwsStateError);
        expect(srv.awakeHolders, 0);
      },
    );

    test('the VPN check decides, not the role (5.3); a computer with no '
        'desktop is locked to the server (5.2 F1)', () async {
      final home = MaiAnHome('${tmp.path}/home-f1');
      final vault = _MemoryVault();
      final locked = CompanionServer(
        home: home,
        settings: Settings.load(home),
        port: 0,
        beaconUdpPort: 0,
        beaconTargets: const [],
        serverOnly: true,
        downloadCredentialVault: vault,
      );
      expect(locked.role, DeviceRole.server);
      expect(locked.providersAllowed, isTrue);
      expect(
        () => locked.role = DeviceRole.companion,
        throwsA(isA<StateError>()),
      );
      locked.settings.set('role', 'companion');
      expect(locked.role, DeviceRole.server);
      final st = await locked.snapshot();
      expect(st['server_only'], true);
      expect(st['providers'], true);

      final home2 = MaiAnHome('${tmp.path}/home-f1b');
      final noVpn = CompanionServer(
        home: home2,
        settings: Settings.load(home2),
        port: 0,
        beaconUdpPort: 0,
        beaconTargets: const [],
        vpnCheck: false,
        downloadCredentialVault: vault,
      );
      expect(noVpn.role, DeviceRole.companion);
      expect(noVpn.providersAllowed, isFalse);
      expect(noVpn.soulseekUnavailable, CompanionServer.noVpnCheck);

      final home3 = MaiAnHome('${tmp.path}/home-f1c');
      final mac = CompanionServer(
        home: home3,
        settings: Settings.load(home3),
        port: 0,
        beaconUdpPort: 0,
        beaconTargets: const [],
        downloadCredentialVault: vault,
      );
      mac.notifier = (_, _) {};
      expect(mac.providersAllowed, isTrue);
      // No ffmpeg and no engine in a test: it still says why, never blank.
      expect(mac.soulseekUnavailable, isNotNull);
      mac.downloadCredentials.meet(HouseholdKey.generate());
      expect(vault.stored, contains(householdKeyName));
      // As a server it keeps the logins and still downloads.
      mac.role = DeviceRole.server;
      expect(mac.providersAllowed, isTrue);
      expect(vault.stored, contains(householdKeyName));
      home3.catalogue; // opens it: the logins live there
      expect(mac.loginStatus(), isNotNull);
    });

    test('unpair revokes the old token', () async {
      final token = await pair();
      srv.resetPairing();
      expect(
        (await call('GET', '/api/v1/transfers/pending', token: token)).status,
        401,
      );
    });
  });

  group('offload', () {
    test(
      'extracts, then answers from the cache without the audio',
      skip: Ffmpeg.which('ffmpeg') == null ? 'ffmpeg missing' : null,
      () async {
        final token = await pair();
        const phonePath = '/storage/emulated/0/Music/Ωmega/tone.wav';
        var m = await call(
          'POST',
          '/api/v1/dsp/match',
          token: token,
          json: {
            'tracks': [
              {'path': phonePath},
            ],
          },
        );
        expect(m.json['cached'], isEmpty);
        expect(m.json['missing'], [phonePath]);

        final mp = multipart([
          (name: 'path', file: null, data: utf8.encode(phonePath), type: null),
          (
            name: 'file',
            file: 'tone.wav',
            data: wav(25),
            type: 'application/octet-stream',
          ),
        ]);
        final e = await call(
          'POST',
          '/api/v1/dsp/extract',
          token: token,
          body: mp.body,
          contentType: mp.type,
        );
        expect(e.status, 200, reason: e.text);
        final f = e.json;
        expect(f['status'], 'ok');
        expect(f['path'], phonePath);
        expect(f['features_version'], 5);
        for (final k in [
          'bpm',
          'energy',
          'brightness',
          'rolloff',
          'beat_strength',
          'spectral_flatness',
          'spectral_contrast',
        ]) {
          expect(f[k], isA<num>(), reason: k);
        }
        expect(f['key_index'], inInclusiveRange(0, 23));
        expect(base64.decode(f['timbre_b64']! as String).length, 272);
        expect(srv.offload.extracted, 1);
        expect(
          srv.offload.done,
          srv.offload.total,
          reason: 'the one-track run is finished',
        );

        m = await call(
          'POST',
          '/api/v1/dsp/match',
          token: token,
          json: {
            'tracks': [
              {'path': phonePath},
            ],
          },
        );
        expect(m.json['missing'], isEmpty);
        final cached = (m.json['cached']! as List).single as Map;
        expect(cached['path'], phonePath);
        expect(cached['bpm'], f['bpm']);
        expect(cached['timbre_b64'], f['timbre_b64']);
        // A new run that the cache answered entirely.
        expect(srv.offload.cached, 1);
        expect(srv.offload.extracted, 0);
      },
    );

    test(
      'the cache survives a restart',
      skip: Ffmpeg.which('ffmpeg') == null ? 'ffmpeg missing' : null,
      () async {
        final token = await pair();
        final mp = multipart([
          (name: 'path', file: null, data: utf8.encode('/p/a.wav'), type: null),
          (name: 'file', file: 'a.wav', data: wav(25), type: null),
        ]);
        await call(
          'POST',
          '/api/v1/dsp/extract',
          token: token,
          body: mp.body,
          contentType: mp.type,
        );
        await srv.cache.close();
        final reloaded = CompanionServer(
          home: MaiAnHome('${tmp.path}/home'),
          settings: Settings.load(MaiAnHome('${tmp.path}/home')),
          port: 0,
          beaconUdpPort: 0,
        );
        reloaded.cache.load();
        expect(reloaded.cache.get('/p/a.wav'), isNotNull);
      },
    );

    test(
      'garbage audio is a 500 and counted as failed',
      skip: Ffmpeg.which('ffmpeg') == null ? 'ffmpeg missing' : null,
      () async {
        final token = await pair();
        final mp = multipart([
          (
            name: 'path',
            file: null,
            data: utf8.encode('/p/bad.flac'),
            type: null,
          ),
          (
            name: 'file',
            file: 'bad.flac',
            data: utf8.encode('not audio at all'),
            type: null,
          ),
        ]);
        final e = await call(
          'POST',
          '/api/v1/dsp/extract',
          token: token,
          body: mp.body,
          contentType: mp.type,
        );
        expect(e.status, 500);
        expect(srv.offload.failed, 1);
      },
    );
  });

  group('files from the phone', () {
    test(
      'lands under Artist/Album, Greek names intact, duplicates noticed',
      () async {
        final token = await pair();
        final data = List<int>.generate(5000, (i) => i % 251);
        var r = await push(
          'Ο Δρόμος.flac',
          {'artist': 'Σωκράτης', 'album': 'Άλμπουμ', 'remaining': 0},
          data,
          token,
        );
        expect(r.status, 200, reason: r.text);
        final dest = r.json['path']! as String;
        expect(dest, '${tmp.path}/recv/Σωκράτης/Άλμπουμ/Ο Δρόμος.flac');
        expect(File(dest).readAsBytesSync(), data);
        expect(r.json['duplicate'], false);

        r = await push(
          'Ο Δρόμος.flac',
          {'artist': 'Σωκράτης', 'album': 'Άλμπουμ'},
          data,
          token,
        );
        expect(r.json['duplicate'], true);

        // Same name, different bytes: never overwritten.
        r = await push(
          'Ο Δρόμος.flac',
          {'artist': 'Σωκράτης', 'album': 'Άλμπουμ'},
          [...data, 1],
          token,
        );
        expect(r.json['path'], endsWith('Ο Δρόμος (2).flac'));
        expect(
          Directory(
            '${tmp.path}/recv/Σωκράτης/Άλμπουμ',
          ).listSync().whereType<File>().length,
          2,
        );
        expect((await srv.snapshot())['received'], hasLength(2));
      },
    );

    test(
      'a song the Mac asked the phone for joins that song, whatever its tags',
      () async {
        final token = await pair();
        final cat = srv.home.catalogue;
        // A song only the phone holds, named nothing like the file's tags.
        final r0 = cat.addFile(
          cat.ensureLocation(uid: 'pixel', kind: 'phone', name: 'Pixel'),
          '/storage/Music/hb.flac',
          tags: {'title': 'Phone name', 'artist': 'Phone artist'},
          facts: const FileFacts(codec: 'FLAC', duration: 0.4),
        );
        final uid = cat.song(r0.songId)!['uid'] as String;
        final bytes = File(
          '../mai_an_core/test/fixtures/tagged.flac',
        ).readAsBytesSync();

        final r = await push(
          'hb.flac',
          {'phone_path': '/storage/Music/hb.flac', 'remaining': 0},
          bytes,
          token,
        );
        expect(r.status, 200, reason: r.text);
        final dest = r.json['path']! as String;
        expect(File(dest).readAsBytesSync(), bytes); // as it came

        // The folder it landed in is part of the library, and its scan
        // attaches the file to the song the Mac asked for.
        Future<int> held() async =>
            cat.db.select(
                  'SELECT COUNT(*) AS n FROM files f JOIN locations l ON '
                  "l.id = f.location_id WHERE f.song_id = ? AND l.kind <> 'phone'",
                  [r0.songId],
                ).first['n']!
                as int;
        final sw = Stopwatch()..start();
        while (await held() == 0) {
          if (sw.elapsed > const Duration(seconds: 20)) {
            fail('the received file never joined its song');
          }
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect(cat.db.select('SELECT COUNT(*) AS n FROM songs').first['n'], 1);
        expect(cat.song(r0.songId)!['uid'], uid);
        expect(
          [
            for (final l in cat.locations())
              if (l['kind'] != 'phone') l['root'],
          ],
          ['${tmp.path}/recv'],
        );
      },
    );

    test('refuses non-audio, and cannot climb out of the folder', () async {
      final token = await pair();
      var r = await push('evil.sh', {}, [1, 2, 3], token);
      expect(r.status, 415);
      r = await push(
        'x.flac',
        {'artist': '..', 'album': '..'},
        [1, 2, 3],
        token,
      );
      expect(r.status, 200);
      expect(r.json['path'], '${tmp.path}/recv/x.flac');
      r = await push('../../etc/x.flac', {}, [1, 2, 3], token);
      expect((r.json['path']! as String).startsWith('${tmp.path}/recv/'), true);
      expect(File('${tmp.path}/recv/x.flac').existsSync(), true);
      r = await push('empty.flac', {}, [], token);
      expect(r.status, 400);
    });

    test('state bundles are saved to the backups folder', () async {
      final token = await pair();
      final mp = multipart([
        (
          name: 'file',
          file: 'b.zip',
          data: [80, 75, 3, 4, 9, 9],
          type: 'application/zip',
        ),
      ]);
      final legacy = await call(
        'POST',
        '/api/v1/bundle/upload',
        token: token,
        body: mp.body,
        contentType: mp.type,
      );
      expect(legacy.status, 426);
      final r = await call(
        'POST',
        '/api/v1/bundle/upload',
        token: token,
        body: mp.body,
        contentType: mp.type,
        headers: {'X-MaiAn-Portable-Bundle': '1'},
      );
      expect(r.status, 200);
      final saved = File(r.json['saved_path']! as String);
      expect(saved.path, contains('state_backups/mai_an_lab_state_'));
      expect(saved.path, endsWith('_portable.zip'));
      expect(saved.readAsBytesSync(), [80, 75, 3, 4, 9, 9]);
    });

    test('a phone on the shared key from before 5.0 trades household keys '
        'too', () async {
      final shared = srv.token;
      final phoneKey = HouseholdKey.generate(
        now: DateTime.fromMillisecondsSinceEpoch(1000),
      );
      final reply = await call(
        'POST',
        '/api/v1/household-key',
        token: shared,
        json: {'key': phoneKey.wrapFor(shared)},
      );
      expect(reply.status, 200, reason: reply.text);
      expect(HouseholdKey.unwrap(reply.json['key'], shared)!.id, phoneKey.id);
      expect(srv.downloadCredentials.key!.id, phoneKey.id);
    });

    test(
      'a paired device trades household keys; the older wins (F11)',
      () async {
        final token = await pair();
        for (final key in ['unpaired', null]) {
          final refused = await call(
            'POST',
            '/api/v1/household-key',
            token: key,
            json: const {},
          );
          expect(refused.status, 401);
        }
        // Neither has one yet: nothing to trade.
        var reply = await call(
          'POST',
          '/api/v1/household-key',
          token: token,
          json: const {},
        );
        expect(reply.status, 200, reason: reply.text);
        expect(reply.json['key'], isNull);

        final phoneKey = HouseholdKey.generate(
          now: DateTime.fromMillisecondsSinceEpoch(1000),
        );
        reply = await call(
          'POST',
          '/api/v1/household-key',
          token: token,
          json: {'key': phoneKey.wrapFor(token)},
        );
        expect(reply.status, 200, reason: reply.text);
        expect(HouseholdKey.unwrap(reply.json['key'], token)!.id, phoneKey.id);
        expect(srv.downloadCredentials.key!.id, phoneKey.id);

        // A newer key loses; the answer carries the kept one.
        final newer = HouseholdKey.generate();
        reply = await call(
          'POST',
          '/api/v1/household-key',
          token: token,
          json: {'key': newer.wrapFor(token)},
        );
        expect(HouseholdKey.unwrap(reply.json['key'], token)!.id, phoneKey.id);
        // Wrapped for another token: refused, nothing changes.
        reply = await call(
          'POST',
          '/api/v1/household-key',
          token: token,
          json: {'key': newer.wrapFor('someone else')},
        );
        expect(reply.status, 400);
        expect(srv.downloadCredentials.key!.id, phoneKey.id);
        // The page shows the household's logins, never the secrets.
        srv.downloadCredentials.save('soulseek', const {
          'username': 'fixture-user',
          'password': 'fixture-secret',
          'listen_port': 50300,
          'upload_slots_wifi': 3,
          'upload_slots_cellular': 1,
        });
        final status = srv.loginStatus()!;
        expect((status['soulseek'] as Map)['set'], isTrue);
        expect(status.containsKey('deezer'), isFalse, reason: 'removed in 5.3');
        expect(jsonEncode(status), isNot(contains('fixture-secret')));
      },
    );
  });

  group('files to the phone', () {
    late File track;
    setUp(() {
      track = File('${tmp.path}/Song Ω.flac')
        ..writeAsBytesSync(List.generate(3000, (i) => i % 200));
    });

    test(
      'manual Send keeps its explicit quality within the paired phone ceiling',
      skip: Ffmpeg.which('ffprobe') == null || Ffmpeg.which('ffmpeg') == null,
      () async {
        await pair();
        final cat = srv.home.catalogue;
        void keep(FormatProfile format) => sayWhoIAm(
          cat,
          uid: 'phone-copy',
          name: 'Pixel 8',
          kind: 'phone',
          role: DeviceRole.phone,
          keepFormat: format,
        );
        final source = File('${tmp.path}/picked.wav')..writeAsBytesSync(wav(1));
        keep(FormatProfile.original);
        final explicit = await srv.queueTracks(
          [
            {'path': source.path},
          ],
          quality: 'aac_192k',
          precomputeDsp: false,
        );
        expect(explicit.single['quality'], 'aac_192k');
        keep(FormatProfile.aac192);
        final capped = await srv.queueTracks(
          [
            {'path': source.path},
          ],
          quality: 'aac_256k',
          precomputeDsp: false,
        );
        expect(capped.single['quality'], 'aac_192k');
      },
    );

    test(
      'queued CD and AAC agree with the response and support byte-range retry',
      skip: Ffmpeg.which('ffprobe') == null || Ffmpeg.which('ffmpeg') == null,
      () async {
        final source = File('${tmp.path}/Suite.wav')..writeAsBytesSync(wav(2));
        final before = source.readAsBytesSync();
        final token = await pair();
        for (final (format, suffix, mime, codec) in [
          ('flac_16', 'flac', 'audio/flac', 'flac'),
          ('aac_256k', 'm4a', 'audio/mp4', 'aac'),
        ]) {
          final q = await call(
            'POST',
            '/api/v1/transfers/queue',
            token: token,
            json: {
              'tracks': [
                {'path': source.path},
              ],
              'quality': format,
              'precompute_dsp': false,
            },
          );
          expect(q.json['queued'], 1);
          final row = srv.queue.items.singleWhere(
            (t) => t['requested_quality'] == format,
          );
          expect(row['quality'], format);
          expect(row['extension'], suffix);
          final url = '${row['stream_path']}&token=$token';
          final full = await call('GET', url);
          expect(full.headers.contentType?.mimeType, mime);
          expect(full.headers.value('x-file-name'), 'Suite.$suffix');
          expect(full.bytes.length, row['size']);
          expect(
            (await ffmpeg!.probeAudio(row['path'] as String))?.codec,
            codec,
          );
          final piece = await call(
            'GET',
            url,
            headers: {
              'Range': 'bytes=50-',
              'If-Range': full.headers.value('etag')!,
            },
          );
          expect(piece.status, 206);
          expect(piece.bytes, full.bytes.skip(50).toList());
        }
        expect(source.readAsBytesSync(), before);
      },
    );

    test(
      'failed sender conversion advertises and delivers the intact original',
      skip: Ffmpeg.which('ffprobe') == null,
      () async {
        final home = MaiAnHome('${tmp.path}/broken');
        final broken = CompanionServer(
          home: home,
          settings: Settings.load(home),
          ffmpeg: Ffmpeg.forExecutable(
            '/usr/bin/false',
            probe: Ffmpeg.which('ffprobe'),
          ),
          port: 0,
          pin: '4821',
          trustLoopback: false,
          beaconUdpPort: 0,
          beaconTargets: const [],
        );
        await broken.start();
        addTearDown(broken.stop);
        final root = 'http://127.0.0.1:${broken.port}';
        final paired = await call(
          'POST',
          '/api/v1/pair',
          baseUrl: root,
          json: {'pin': '4821'},
        );
        expect(paired.status, 200);
        final token = paired.json['token']! as String;
        final audio = File('${tmp.path}/Original.wav')
          ..writeAsBytesSync(wav(1));
        await call(
          'POST',
          '/api/v1/transfers/queue',
          baseUrl: root,
          token: token,
          json: {
            'tracks': [
              {'path': audio.path},
            ],
            'quality': 'aac_256k',
            'precompute_dsp': false,
          },
        );
        final row = broken.queue.items.single;
        expect(row, containsPair('quality', 'original'));
        expect(row, containsPair('requested_quality', 'aac_256k'));
        expect(row, containsPair('extension', 'wav'));
        expect(row['conversion_note'], contains('Could not convert'));
        final downloaded = await call(
          'GET',
          '${row['stream_path']}&token=$token',
          baseUrl: root,
        );
        expect(downloaded.headers.contentType?.mimeType, 'audio/wav');
        expect(downloaded.bytes, audio.readAsBytesSync());
      },
    );

    test(
      'phone uploads follow the host format and keep lower-quality bytes intact',
      skip: Ffmpeg.which('ffprobe') == null || Ffmpeg.which('ffmpeg') == null,
      () async {
        final token = await pair();
        final bytes = wav(1);
        srv.layout.setChoice('mirror', quality: FormatProfile.cd);
        final cd = await push(
          'Suite.wav',
          {'size': bytes.length},
          bytes,
          token,
        );
        expect(cd.status, 200);
        final cdPath = cd.json['path']! as String;
        expect(cdPath, endsWith('Suite.flac'));
        final cdProbe = await ffmpeg!.probeAudio(cdPath);
        expect(cdProbe?.sampleRate, 44100);
        expect(cdProbe?.bitDepth, 16);
        srv.layout.setChoice('mirror', quality: FormatProfile.aac256);
        final aac = await push(
          'Suite.wav',
          {'size': bytes.length},
          bytes,
          token,
        );
        expect(aac.status, 200);
        expect(aac.json['path'], endsWith('Suite.m4a'));
        final source = File('${tmp.path}/input.wav')..writeAsBytesSync(bytes);
        final low = '${tmp.path}/low.mp3';
        final make = await Process.run(ffmpeg!.path, [
          '-v',
          'error',
          '-i',
          source.path,
          '-b:a',
          '96k',
          low,
        ]);
        expect(make.exitCode, 0, reason: '${make.stderr}');
        final original = File(low).readAsBytesSync();
        final kept = await push(
          'Low.mp3',
          {'size': original.length},
          original,
          token,
        );
        expect(kept.status, 200);
        expect(kept.json['path'], endsWith('Low.mp3'));
        expect(File(kept.json['path']! as String).readAsBytesSync(), original);
      },
    );

    test('queue, list, download, ack', () async {
      final token = await pair();
      final q = await call(
        'POST',
        '/api/v1/transfers/queue',
        token: token,
        json: {
          'tracks': [
            {'path': track.path, 'title': 'Song', 'artist': 'A', 'album': 'B'},
          ],
          'quality': 'original',
          'precompute_dsp': false,
        },
      );
      expect(q.json['queued'], 1);

      final p = await call('GET', '/api/v1/transfers/pending', token: token);
      final t = (p.json['transfers']! as List).single as Map;
      expect(p.json['count'], 1);
      expect(t['title'], 'Song');
      expect(t['artist'], 'A');
      expect(t['extension'], 'flac');
      expect(t['size'], 3000);
      expect(t['stream_path'], startsWith('/api/v1/tracks/stream?path='));

      final d = await call('GET', '${t['stream_path']}&token=$token');
      expect(d.status, 200);
      expect(d.bytes, track.readAsBytesSync());
      expect(
        d.headers.value('content-disposition'),
        "attachment; filename*=UTF-8''Song%20%CE%A9.flac",
      );

      expect((await call('GET', '${t['stream_path']}')).status, 401);
      final other = File('${tmp.path}/secret.flac')..writeAsBytesSync([1]);
      expect(
        (await call(
          'GET',
          '/api/v1/tracks/stream?path=${Uri.encodeQueryComponent(other.path)}&quality=original&token=$token',
        )).status,
        404,
        reason: 'only queued files are served',
      );

      final a = await call(
        'POST',
        '/api/v1/transfers/ack',
        token: token,
        json: {
          'ids': [t['id']],
        },
      );
      expect(a.json['remaining'], 0);
      expect(
        (await call('GET', '${t['stream_path']}&token=$token')).status,
        404,
      );
    });

    test(
      'Send to the computer from the phone marks songs by uid (5.3 H4)',
      () async {
        final token = await pair();
        final cat = srv.home.catalogue;
        final r = cat.addFile(
          cat.ensureLocation(uid: 'pixel', kind: 'phone', name: 'Pixel'),
          '/storage/Music/x.flac',
          tags: {'title': 'Phone only', 'artist': 'Someone'},
        );
        final uid = cat.song(r.songId)!['uid'] as String;
        final ping = await call('GET', '/api/v1/ping', token: token);
        expect(ping.json['keeps'], srv.layout.choice);

        final k = await call(
          'POST',
          '/api/v1/library/keep',
          token: token,
          json: {
            'songs': [uid, 'nonesuch'],
          },
        );
        expect(k.status, 200);
        expect(k.json['changed'], 1);
        expect(k.json['unknown'], ['nonesuch']);
        expect(k.json['choice'], srv.layout.choice);
        expect(srv.layout.keep, {uid});
        // Nothing is sent: this computer gets it itself on the stream path.
        expect(srv.queue.items, isEmpty);

        final off = await call(
          'POST',
          '/api/v1/library/keep',
          token: token,
          json: {
            'songs': [uid],
            'on': false,
          },
        );
        expect(off.json['changed'], 1);
        expect(srv.layout.keep, isEmpty);

        // Cancel, over the list: the marks of what hasn't come go, or the
        // next round would bring it again. A mirror has nothing to cancel.
        srv.layout.mark([uid], on: true);
        expect(srv.layout.cancelComing(), 1);
        expect(srv.layout.keep, isEmpty);
        expect(srv.layout.cancelComing(), 0);

        final anon = await call(
          'POST',
          '/api/v1/library/keep',
          json: {
            'songs': [uid],
          },
        );
        expect(anon.status, 401);
      },
    );

    test('a dropped download resumes with Range (A5)', () async {
      final token = await pair();
      await srv.queueTracks(
        [
          {'path': track.path},
        ],
        quality: 'original',
        precomputeDsp: false,
      );
      final sp = srv.queue.items.single['stream_path'];
      final url = '$sp&token=$token';
      final whole = await call('GET', url);
      expect(whole.headers.value('accept-ranges'), 'bytes');
      final tag = whole.headers.value('etag')!;

      final rest = await call(
        'GET',
        url,
        headers: {'range': 'bytes=1000-', 'if-range': tag},
      );
      expect(rest.status, 206);
      expect(rest.headers.value('content-range'), 'bytes 1000-2999/3000');
      expect(rest.bytes, track.readAsBytesSync().sublist(1000));

      // The file changed since the first piece: start over, whole.
      final stale = await call(
        'GET',
        url,
        headers: {'range': 'bytes=1000-', 'if-range': '"1-2"'},
      );
      expect(stale.status, 200);
      expect(stale.bytes, hasLength(3000));

      final past = await call('GET', url, headers: {'range': 'bytes=3000-'});
      expect(past.status, 416);
      expect(past.headers.value('content-range'), 'bytes */3000');
    });

    test(
      'concurrent sends and retries reuse the advertised original',
      () async {
        final token = await pair();
        final original = track.readAsBytesSync();
        Future<List<Map<String, Object?>>> send() => srv.queueTracks(
          [
            {'path': track.path},
          ],
          quality: 'original',
          precomputeDsp: false,
        );
        final [first, second] = await Future.wait([send(), send()]);
        expect(first.single['stream_path'], second.single['stream_path']);
        expect(srv.queue.items, hasLength(1));
        final files = srv.home.outbox
            .listSync(recursive: true)
            .whereType<File>();
        expect(files, hasLength(1));

        final url = '${first.single['stream_path']}&token=$token';
        final whole = await call('GET', url);
        expect(whole.bytes, original);
        track.writeAsBytesSync([7, 8, 9]);
        final retried = await send();
        expect(retried.single['stream_path'], first.single['stream_path']);
        final rest = await call(
          'GET',
          url,
          headers: {
            'range': 'bytes=1000-',
            'if-range': whole.headers.value('etag')!,
          },
        );
        expect(rest.status, 206);
        expect(rest.bytes, original.sublist(1000));
        expect(track.readAsBytesSync(), [7, 8, 9]);
      },
    );

    test('the queue survives a restart', () async {
      await srv.queueTracks(
        [
          {'path': track.path},
        ],
        quality: 'original',
        precomputeDsp: false,
      );
      final again = CompanionServer(
        home: MaiAnHome('${tmp.path}/home'),
        settings: Settings.load(MaiAnHome('${tmp.path}/home')),
        port: 0,
        beaconUdpPort: 0,
      );
      again.queue.load();
      expect(again.queue.items, hasLength(1));
    });

    test(
      'AAC profile is converted and served as m4a',
      skip: Ffmpeg.which('ffmpeg') == null ? 'ffmpeg missing' : null,
      () async {
        final w = File('${tmp.path}/tone.wav')..writeAsBytesSync(wav(8));
        final token = await pair();
        final q = await srv.queueTracks(
          [
            {'path': w.path},
          ],
          quality: 'aac_256k',
          precomputeDsp: false,
        );
        expect(q.single['extension'], 'm4a');
        final path = q.single['stream_path']! as String;
        final d = await call('GET', '$path&token=$token');
        expect(d.status, 200);
        // MP4 container: "ftyp" at byte 4.
        expect(utf8.decode(d.bytes.sublist(4, 8)), 'ftyp');
        expect(d.bytes.length, lessThan(w.lengthSync()));
      },
    );

    test(
      'tracks sent with analysis carry their features',
      skip: Ffmpeg.which('ffmpeg') == null ? 'ffmpeg missing' : null,
      () async {
        final w = File('${tmp.path}/tone2.wav')..writeAsBytesSync(wav(25));
        final q = await srv.queueTracks(
          [
            {'path': w.path},
          ],
          quality: 'original',
          precomputeDsp: true,
        );
        final f = q.single['dsp_features']! as Map;
        expect(f['features_version'], 5);
        expect(base64.decode(f['timbre_b64']! as String).length, 272);
      },
    );
  });

  group('friends', () {
    // The built link library, so the friend runtime really runs here.
    final dylib = File(
      '../maian_p2p/target/release/libmaian_p2p.${Platform.isMacOS ? 'dylib' : 'so'}',
    );
    setUp(() async {
      if (!dylib.existsSync()) return;
      await ui.stop();
      await srv.stop();
      final home = MaiAnHome('${tmp.path}/home2');
      srv = CompanionServer(
        home: home,
        settings: Settings.load(home),
        port: 0,
        pin: '4821',
        deviceName: 'Friends Mac',
        trustLoopback: false,
        beaconUdpPort: 0,
        beaconTargets: const [],
        p2pLibraries: [dylib.absolute.path],
      );
      srv.notifier = (_, _) {};
      await srv.start();
      ui = UiServer(srv, port: 0);
      await ui.start();
      base = 'http://127.0.0.1:${srv.port}';
      srv.home.catalogue; // friends wait for the catalogue to open
    });

    Future<Resp> fri(String action, [Object? json]) => call(
      action.isEmpty ? 'GET' : 'POST',
      '/api/friends${action.isEmpty ? '' : '/$action'}',
      json: json,
      headers: {'x-maian': '1'},
      baseUrl: 'http://127.0.0.1:${ui.port}',
    );

    test('naming the household, then a bad link is refused in words', () async {
      await srv.friends.tick();
      var r = await fri('');
      expect(r.status, 200, reason: r.text);
      expect(r.json['name'], isNull);
      if (!dylib.existsSync()) return; // no link library built
      expect(r.json['available'], isNot(false), reason: r.text);
      expect(r.json['can_sign'], isTrue);
      expect(r.json['friends'], isEmpty);
      // The page never sees the endpoint's secret.
      expect(r.text, isNot(contains('${srv.settings.get('friend_secret')}')));

      r = await fri('name', {'name': '  The Mitsas  '});
      expect(r.status, 200, reason: r.text);
      expect(r.json['name'], 'The Mitsas');
      r = await fri('add', {'link': 'maian://friend?nonsense'});
      expect(r.status, 409);
      expect(r.text, isNot(contains('Exception')));
      // No friends, no invite showing: the endpoint stays off.
      expect((await fri('')).json['running'], isFalse);
    });

    test(
      'P1 persistent invites: create, list, regenerate, revoke, and diagnostics',
      () async {
        await srv.friends.tick();
        if (!dylib.existsSync()) return; // no link library built
        var r = await fri('name', {'name': 'The Mitsas'});
        expect(r.status, 200, reason: r.text);

        // Create a labelled 7-day invite via /api/friends/invite.
        r = await fri('invite', {'ttl_days': 7, 'label': 'For Chris'});
        expect(r.status, 200, reason: r.text);
        expect(r.json['link'], isA<String>());
        expect(r.json['svg'], isA<String>());
        final inv = r.json['invite'] as Map;
        final id1 = inv['id'] as String;
        expect(inv['label'], 'For Chris');
        expect(inv['never_expires'], isFalse);
        expect(r.json['running'], isTrue);
        expect(r.json['endpoint'], isA<Map>());

        // /api/friends/invite/list shows the active invite with reconstructed link.
        r = await fri('invite/list', {});
        expect(r.status, 200, reason: r.text);
        final list = r.json['invites'] as List;
        expect(list.where((e) => (e as Map)['active'] == true), hasLength(1));
        expect((list.first as Map)['link'], isA<String>());

        // Regenerate revokes id1 and creates id2 preserving label.
        r = await fri('invite/regenerate', {'id': id1});
        expect(r.status, 200, reason: r.text);
        final id2 = (r.json['invite'] as Map)['id'] as String;
        expect(id2, isNot(id1));
        expect((r.json['invite'] as Map)['label'], 'For Chris');

        // Revoking id2 closes the invite gate and stops the idle endpoint.
        r = await fri('invite/revoke', {'id': id2});
        expect(r.status, 200, reason: r.text);
        expect((await fri('')).json['running'], isFalse);

        // P2 retry & cancel endpoints respond cleanly even with no pending requests.
        r = await fri('retry', {});
        expect(r.status, 200, reason: r.text);
        r = await fri('cancel', {'identity': 'a' * 64});
        expect(r.status, 200, reason: r.text);
        await srv.friends.syncArrived();
      },
    );

    test('unpairing a device takes it off the friend roster', () async {
      await srv.friends.tick();
      final rt = srv.friends.runtime;
      if (!dylib.existsSync()) return; // no link library built
      expect(rt, isNotNull);
      rt!;
      rt.store.registerDevice('p1', key: 'ab' * 32, role: DeviceRole.phone);
      rt.store.registerDevice('p2', key: 'cd' * 32, role: DeviceRole.phone);
      srv.friends.forgetDevice('p1');
      expect(rt.store.deviceUids, isNot(contains('p1')));
      expect(rt.store.deviceUids, contains('p2'));
      srv.friends.forgetDevice(rt.store.deviceUid);
      expect(rt.store.deviceUids, contains(rt.store.deviceUid));
      srv.resetPairing();
      expect(rt.store.deviceUids, [rt.store.deviceUid]);
    });

    test('song cards: inbox is empty, sending refuses in words', () async {
      await srv.friends.tick();
      if (!dylib.existsSync()) return;
      var r = await fri('inbox', {});
      expect(r.status, 200, reason: r.text);
      expect(r.json['inbox'], isEmpty);
      expect(r.json['sent'], isEmpty);
      expect((await fri('')).json['unread'], 0);
      // A reference the catalogue doesn't know.
      r = await fri('send', {
        'to': ['x'],
        'ref': 'song:999999',
      });
      expect(r.status, 409);
      expect(r.text, contains('no longer in the library'));
      r = await fri('inbox/delete', {'key': 'nope'});
      expect(r.status, lessThan(500), reason: r.text);
    });

    test('shared playlists: empty lists, refusals in words', () async {
      await srv.friends.tick();
      if (!dylib.existsSync()) return;
      var r = await fri('shared', {});
      expect(r.status, 200, reason: r.text);
      expect(r.json['incoming'], isEmpty);
      expect(r.json['outgoing'], isEmpty);
      final st = await srv.snapshot();
      expect((st['friends'] as Map)['shared_new'], 0);
      expect((st['friends'] as Map)['can_add_shared'], isFalse);
      r = await fri('share/get', {'playlist': 999999});
      expect(r.status, 404, reason: r.text);
      // A library song that isn't there, added to a copy that isn't either.
      r = await fri('shared/edit', {
        'key': 'nope',
        'change': {'op': 'add', 'ref': 'song:999999'},
      });
      expect(r.status, 409);
      expect(r.text, contains('no longer in the library'));
      r = await fri('shared/open', {'key': 'nope'});
      expect(r.status, inInclusiveRange(400, 499), reason: r.text);
      expect(r.text, isNot(contains('Exception')));
    });

    test(
      'listening along: the page player reports, refusals in words',
      () async {
        await srv.friends.tick();
        if (!dylib.existsSync()) return;
        var r = await fri('player', {
          'ref': 'song:999999',
          'pos': 1000,
          'playing': true,
        });
        expect(r.status, 200, reason: r.text);
        expect(r.json['order'], isNull);
        expect(r.json['every_ms'], isNull);
        final st = await srv.snapshot();
        expect((st['friends'] as Map)['listen_on'], isFalse);
        expect((st['friends'] as Map)['listen_wake'], isA<int>());
        r = await fri('listen/join', {'friend': 'nobody'});
        expect(r.status, 409);
        expect(r.text, contains('Not a friend'));
        r = await fri('listen/handover', {'device': 'x'});
        expect(r.text, contains('no longer listening along'));
        r = await fri('listen/leave', {});
        expect(r.status, 200);
        expect(r.json['now'], isEmpty);
        expect((r.json['listen'] as Map)['leading'], isEmpty);
      },
    );

    test('party: start, a guest adds, the page player gets it', () async {
      Future<Resp> party(String action, [Object? json]) => call(
        'POST',
        '/api/party/$action',
        json: json ?? {},
        headers: {'x-maian': '1'},
        baseUrl: 'http://127.0.0.1:${ui.port}',
      );
      final cat = srv.home.catalogue;
      final loc = cat.ensureLocation(
        uid: 'music',
        kind: 'folder',
        name: 'Music',
        root: tmp.path,
      );
      final sid = cat
          .addFile(
            loc,
            'party.flac',
            tags: {'title': 'Party Song', 'artist': 'Band'},
            facts: const FileFacts(codec: 'flac', size: 3, duration: 180),
          )
          .songId;
      var r = await party('state');
      expect(r.json['on'], isFalse);
      expect(((await srv.snapshot())['party'] as Map)['can'], isTrue);
      r = await party('start', {'hours': 2, 'skip': false});
      expect(r.status, 200, reason: r.text);
      final url = r.json['url'] as String;
      expect(url, contains(':${srv.port}/party/'));
      expect((r.json['rules'] as Map)['skip'], isFalse);
      final path = Uri.parse(url).path;
      final guest = 'http://127.0.0.1:${srv.port}$path';
      const g = 'test-guest-0123456789';
      var q = await call('GET', '', baseUrl: guest);
      expect(q.status, 200);
      expect(q.text, contains('<title>Party</title>'));
      q = await call('GET', '/api/search?g=$g&q=party', baseUrl: guest);
      final song = (q.json['songs'] as List).single as Map;
      expect(song['title'], 'Party Song');
      expect(q.text, isNot(contains('party.flac')));
      q = await call(
        'POST',
        '/api/add',
        json: {'g': g, 'id': song['id']},
        baseUrl: guest,
      );
      expect(q.status, 200, reason: q.text);
      r = await party('player', {'ref': null, 'next': []});
      expect(r.json['add'], [
        {'ref': 'song:$sid', 'uid': cat.song(sid)!['uid'], 'by': 'Guest 1'},
      ]);
      expect(r.json['skip'], isFalse);
      r = await party('state');
      expect(
        (r.json['guests'] as List).single,
        containsPair('name', 'Guest 1'),
      );
      r = await party('stop');
      expect(r.json['on'], isFalse);
      q = await call('GET', '', baseUrl: guest);
      expect(q.status, 404);
    });

    test('friends\' keys are denied on the household tunnel', () async {
      await srv.friends.tick();
      final rt = srv.friends.runtime;
      if (!dylib.existsSync()) return;
      expect(rt, isNotNull);
      rt!;
      expect(srv.friends.deniedTunnelKeys, contains(rt.deviceKey));
    });
  });

  group('beacon', () {
    test('answers a phone\'s query by unicast with where we are', () async {
      final sock = await RawDatagramSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      sock.send(
        utf8.encode(
          jsonEncode({'service': 'mai_an_sync', 'version': 1, 'type': 'query'}),
        ),
        InternetAddress.loopbackIPv4,
        srv.beaconPort,
      );
      final reply = await sock
          .where((e) => e == RawSocketEvent.read)
          .map((_) => sock.receive())
          .where((d) => d != null)
          .first
          .timeout(const Duration(seconds: 3));
      final j = jsonDecode(utf8.decode(reply!.data)) as Map;
      expect(j['service'], 'mai_an_sync');
      expect(j['type'], 'beacon');
      expect(j['name'], 'Chris’s Mac Ω');
      expect(j['port'], srv.port);
      expect(j['role'], 'companion');
      sock.close();
    });
  });

  group('control page', () {
    String ubase() => 'http://127.0.0.1:${ui.port}';

    test('the phone\'s link journal lands beside the computer\'s', () async {
      final token = await pair();
      final batch = {
        'events': [
          {
            'seq': 1,
            'at': 100,
            'kind': 'screen',
            'data': {'on': false},
          },
          {
            'seq': 2,
            'at': 200,
            'kind': 'link.down',
            'data': {'why': 'x'},
          },
        ],
      };
      var r = await call(
        'POST',
        '/api/v1/link/journal',
        token: token,
        json: batch,
      );
      expect(r.status, 200);
      expect(r.json['cursor'], 2);
      // Sent again (the reply was lost): taken once.
      r = await call('POST', '/api/v1/link/journal', token: token, json: batch);
      expect(r.json['cursor'], 2);
      r = await call('POST', '/api/v1/link/journal', json: batch);
      expect(r.status, 401);
      r = await call('GET', '/api/link/journal', baseUrl: ubase());
      final events = (r.json['events']! as List).cast<Map>();
      final phone = events.where((e) => e['dev'] == 'Pixel 8').toList();
      expect(phone.map((e) => e['kind']), ['screen', 'link.down']);
      // The computer's own start is there too.
      expect(events.any((e) => e['kind'] == 'app.start'), isTrue);
      final last = r.json['last']! as int;
      r = await call('GET', '/api/link/journal?since=$last', baseUrl: ubase());
      expect(r.json['events'], isEmpty);
    });

    test('serves the page and state, to localhost only', () async {
      var r = await call('GET', '/', baseUrl: ubase());
      expect(r.status, 200);
      expect(r.text, contains('Mai An Companion'));
      r = await call('GET', '/api/state', baseUrl: ubase());
      expect(r.json['pin'], '4821');
      expect(r.json['port'], srv.port);
      // DNS rebinding: a foreign Host header is refused.
      r = await call(
        'GET',
        '/api/state',
        baseUrl: ubase(),
        headers: {'host': 'evil.example:${ui.port}'},
      );
      expect(r.status, 403);
    });

    test('an asynchronous page handler failure gets an HTTP response', () async {
      final previous = srv.settings.get('page_remote');
      addTearDown(() => srv.settings.set('page_remote', previous));
      // Simulate an unreadable saved setting after the handler reads the body.
      srv.settings.set('page_remote', 'invalid');
      final r = await call(
        'POST',
        '/api/page/code',
        baseUrl: ubase(),
        headers: {'x-maian': '1'},
        json: {},
      ).timeout(const Duration(seconds: 5));
      expect(r.status, HttpStatus.internalServerError);
      expect(r.json['error'], isA<String>());
    });

    test('a computer is a Companion or the server (5.0 D2.1)', () async {
      final h = {'x-maian': '1'};
      var r = await call('GET', '/api/state', baseUrl: ubase());
      expect(r.json['role'], 'companion');
      expect((await call('GET', '/api/v1/ping')).json['role'], 'companion');
      r = await call(
        'POST',
        '/api/role',
        baseUrl: ubase(),
        headers: h,
        json: {'role': 'hub'},
      );
      expect(r.status, 400);
      r = await call(
        'POST',
        '/api/role',
        baseUrl: ubase(),
        headers: h,
        json: {'role': 'server'},
      );
      expect(r.status, 200);
      expect(srv.role, DeviceRole.server);
      expect(srv.settings.get('role'), 'server');
      expect((await call('GET', '/api/v1/ping')).json['role'], 'server');
      // Nothing plays here now, whatever asks.
      r = await call(
        'POST',
        '/api/play/resolve',
        baseUrl: ubase(),
        headers: h,
        json: {'refs': <String>[], 'can': <String>[]},
      );
      expect(r.status, 409);
      expect(r.json['error'], startsWith('Nothing plays on the server'));
      r = await call('GET', '/api/play/file?id=1', baseUrl: ubase());
      expect(r.status, 409);
      r = await call(
        'POST',
        '/api/role',
        baseUrl: ubase(),
        headers: h,
        json: {'role': 'companion'},
      );
      expect(r.status, 200);
      r = await call(
        'POST',
        '/api/play/resolve',
        baseUrl: ubase(),
        headers: h,
        json: {'refs': <String>[], 'can': <String>[]},
      );
      expect(r.status, 200);
    });

    test('state-changing requests need the custom header', () async {
      var r = await call('POST', '/api/rotate-pin', baseUrl: ubase());
      expect(r.status, 403);
      expect(srv.pin, '4821');
      r = await call(
        'POST',
        '/api/rotate-pin',
        baseUrl: ubase(),
        headers: {'x-maian': '1'},
      );
      expect(r.status, 200);
      expect(srv.pin, isNot('4821'));
      r = await call(
        'POST',
        '/api/rotate-pin',
        baseUrl: ubase(),
        headers: {'x-maian': '1', 'origin': 'https://evil.example'},
      );
      expect(r.status, 403);
    });

    test(
      'the folder chooser lists names, hides dotfiles, filters files',
      () async {
        final h = {'x-maian': '1'};
        final d = Directory('${tmp.path}/browse')..createSync();
        Directory('${d.path}/Albums').createSync();
        Directory('${d.path}/.hidden').createSync();
        File('${d.path}/a.flac').writeAsStringSync('x');
        File('${d.path}/notes.txt').writeAsStringSync('x');
        File('${d.path}/.secret.flac').writeAsStringSync('x');
        var r = await call(
          'POST',
          '/api/fs/list',
          baseUrl: ubase(),
          headers: h,
          json: {'path': d.path},
        );
        expect(r.json['dirs'], ['Albums']);
        expect(r.json['files'], isEmpty, reason: 'folders only by default');
        r = await call(
          'POST',
          '/api/fs/list',
          baseUrl: ubase(),
          headers: h,
          json: {
            'path': '${d.path}/Albums/gone',
            'files': true,
            'ext': ['flac'],
          },
        );
        // A missing folder opens the nearest one above it.
        expect(r.json['path'], '${d.path}/Albums');
        r = await call(
          'POST',
          '/api/fs/list',
          baseUrl: ubase(),
          headers: h,
          json: {
            'path': d.path,
            'files': true,
            'ext': ['flac'],
          },
        );
        expect(
          [for (final f in r.json['files'] as List) f['name']],
          ['a.flac'],
        );
        // Without the header nothing is listed.
        r = await call(
          'POST',
          '/api/fs/list',
          baseUrl: ubase(),
          json: {'path': d.path},
        );
        expect(r.status, 403);
      },
    );

    test('stream cache usage, limit and Clear on the control page', () async {
      final cache = srv.playback.streamCache;
      for (final key in ['playing', 'older']) {
        final entry = await cache.open(key, total: 3);
        await entry.write(0, [1, 2, 3]);
      }
      cache.busy.add('playing');
      Future<Resp> post(String op, [Object? data]) => call(
        'POST',
        '/api/stream-cache/$op',
        baseUrl: ubase(),
        headers: {'x-maian': '1'},
        json: data,
      );
      expect((await srv.snapshot())['stream_cache'], {
        'used': 6,
        'limit': 5 << 30,
      });
      expect((await post('limit', {'bytes': 'bad'})).status, 400);
      expect((await post('limit', {'bytes': 1})).status, 400);
      expect((await post('limit', {'bytes': 1 << 30})).json['limit'], 1 << 30);
      expect(Settings.load(srv.home).get('stream_cache_limit'), 1 << 30);
      final cleared = await post('clear');
      expect(cleared.json['freed'], 3);
      expect(cleared.json['used'], 3);
      expect(await cache.find('playing'), isNotNull);
      final token = await pair();
      final ping = await call(
        'GET',
        '/api/v1/ping',
        token: token,
        headers: {'x-device-name': 'Pixel%208', 'x-stream-cache': '4096'},
      );
      expect(ping.json['stream_cache'], 3);
      final n = (await call('GET', '/api/v1/network', token: token)).json;
      expect((n['phones'] as List).single['cache'], 4096);
      expect((n['me'] as Map)['cache_limit'], 1 << 30);
    });

    test('chosen paths must exist; sending takes audio only', () async {
      final h = {'x-maian': '1'};
      var r = await call(
        'POST',
        '/api/locations/add',
        baseUrl: ubase(),
        headers: h,
        json: {},
      );
      expect(r.status, 400);
      r = await call(
        'POST',
        '/api/choose-receive-dir',
        baseUrl: ubase(),
        headers: h,
        json: {'path': '${tmp.path}/not-there'},
      );
      expect(r.status, 400);
      File('${tmp.path}/doc.txt').writeAsStringSync('x');
      r = await call(
        'POST',
        '/api/choose-send',
        baseUrl: ubase(),
        headers: h,
        json: {
          'paths': ['${tmp.path}/doc.txt', '${tmp.path}/none.flac', 'rel.flac'],
        },
      );
      expect(r.json['queued'], 0);
    });

    test(
      'a dropped file is kept in the outbox, queued, and removed once fetched',
      () async {
        final h = {'x-maian': '1'};
        final up = await call(
          'POST',
          '/api/upload?name=${Uri.encodeQueryComponent('Δοκιμή.flac')}',
          baseUrl: ubase(),
          headers: h,
          body: List.generate(2000, (i) => i % 100),
        );
        expect(up.status, 200);
        final path = up.json['path']! as String;
        expect(path, startsWith(srv.home.outbox.path));
        expect(path, endsWith('Δοκιμή.flac'));
        final s = await call(
          'POST',
          '/api/send',
          baseUrl: ubase(),
          headers: h,
          json: {
            'paths': [path],
            'quality': 'original',
            'dsp': false,
            'wait': true,
          },
        );
        expect(s.json['queued'], 1);
        expect(srv.queue.items, hasLength(1));
        final id = '${srv.queue.items.single['id']}';
        srv.removeTransfers([id]);
        expect(File(path).existsSync(), false, reason: 'outbox copy removed');
      },
    );

    test('uploads cannot escape the outbox', () async {
      final up = await call(
        'POST',
        '/api/upload?name=${Uri.encodeQueryComponent('../../evil.flac')}',
        baseUrl: ubase(),
        headers: {'x-maian': '1'},
        body: [1, 2, 3],
      );
      expect(
        (up.json['path']! as String).startsWith(srv.home.outbox.path),
        true,
      );
    });

    test('"show in Finder" only opens files Mac handed out', () async {
      final r = await call(
        'POST',
        '/api/reveal',
        baseUrl: ubase(),
        headers: {'x-maian': '1'},
        json: {'path': '/etc/hosts'},
      );
      expect(r.status, 404);
      // Not by climbing out of the backups folder either.
      final climb = await call(
        'POST',
        '/api/reveal',
        baseUrl: ubase(),
        headers: {'x-maian': '1'},
        json: {'path': '${srv.home.backups.path}/../../../../../../etc/hosts'},
      );
      expect(climb.status, 404);
    });

    test('event stream pushes state when something changes', () async {
      final c = HttpClient();
      final req = await c.getUrl(Uri.parse('${ubase()}/api/events'));
      final resp = await req.close();
      final lines = resp
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      final it = StreamIterator(lines.where((l) => l.startsWith('data: ')));
      expect(await it.moveNext().timeout(const Duration(seconds: 3)), true);
      expect((jsonDecode(it.current.substring(6)) as Map)['pin'], '4821');
      srv.rotatePin();
      expect(await it.moveNext().timeout(const Duration(seconds: 3)), true);
      expect((jsonDecode(it.current.substring(6)) as Map)['pin'], srv.pin);
      await it.cancel();
      c.close(force: true);
    });

    test('player commands pass a pending state refresh in order', () async {
      final dir = _CacheDirectory();
      final playback = srv.playback;
      IOOverrides.runZoned(
        () => playback.streamCache,
        createDirectory: (_) => dir,
      );
      final c = HttpClient();
      final req = await c.getUrl(Uri.parse('${ubase()}/api/events'));
      final resp = await req.close();
      final it = StreamIterator(
        resp.transform(utf8.decoder).transform(const LineSplitter()),
      );
      try {
        // First state has an unavailable cache. The next cache lookup stalls.
        expect(await it.moveNext(), true);
        expect(it.current, startsWith('data: {'));
        dir.readable = true;
        srv.changed();
        await dir.listing.future.timeout(const Duration(seconds: 3));
        srv.pagePlayer.send({'op': 'next'});
        srv.pagePlayer.send({'op': 'previous'});
        for (final op in ['next', 'previous']) {
          do {
            expect(
              await it.moveNext().timeout(const Duration(seconds: 2)),
              true,
            );
          } while (it.current.isEmpty);
          expect(it.current, 'event: player');
          expect(await it.moveNext(), true);
          expect(jsonDecode(it.current.substring(6)), {'op': op});
        }
        dir.resume.complete();
        do {
          expect(await it.moveNext().timeout(const Duration(seconds: 2)), true);
        } while (it.current.isEmpty);
        expect(it.current, startsWith('data: {'));
      } finally {
        if (!dir.resume.isCompleted) dir.resume.complete();
        c.close(force: true);
        await it.cancel();
      }
    });

    test('the phone plays here through the open page (D2.9)', () async {
      final token = await pair();
      var r = await call('GET', '/api/v1/player', token: token);
      expect(r.json['open'], false);
      expect(r.json['role'], 'companion');
      r = await call(
        'POST',
        '/api/v1/player',
        token: token,
        json: {'op': 'toggle'},
      );
      expect(r.status, 409);
      expect(r.json['error'], 'Open Mai An on Chris’s Mac Ω to play there');
      expect(
        (await call('POST', '/api/v1/player', json: {'op': 'toggle'})).status,
        401,
      );

      final c = HttpClient();
      final req = await c.getUrl(Uri.parse('${ubase()}/api/events'));
      final resp = await req.close();
      final it = StreamIterator(
        resp.transform(utf8.decoder).transform(const LineSplitter()),
      );
      // The first snapshot says the page is open.
      while (await it.moveNext().timeout(const Duration(seconds: 3))) {
        if (it.current.startsWith('data: ')) break;
      }
      expect(srv.pagePlayer.open, true);
      r = await call(
        'POST',
        '/api/v1/player',
        token: token,
        json: {
          'op': 'play_paths',
          'paths': ['song:u1'],
          'at': 4,
        },
      );
      expect(r.status, 200);
      while (await it.moveNext().timeout(const Duration(seconds: 3))) {
        if (it.current == 'event: player') break;
      }
      expect(await it.moveNext(), true);
      expect(jsonDecode(it.current.substring(6)), {
        'op': 'play_paths',
        'paths': ['song:u1'],
        'at': 4.0,
      });
      expect(
        (await call(
          'POST',
          '/api/v1/player',
          token: token,
          json: {'op': 'seek'},
        )).status,
        400,
      );

      // The page says what plays; the phone reads it.
      r = await call(
        'POST',
        '/api/play/now',
        baseUrl: ubase(),
        headers: {'x-maian': '1'},
        json: {
          'now': {'title': 'Jóga', 'pos': 4000, 'playing': false, 'i': 0},
        },
      );
      expect(r.status, 200);
      r = await call('GET', '/api/v1/player', token: token);
      expect(r.json['open'], true);
      expect((r.json['now']! as Map)['title'], 'Jóga');

      // The page closes: nothing to play on.
      await it.cancel();
      c.close(force: true);
      for (var k = 0; k < 50 && srv.pagePlayer.open; k++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      r = await call('GET', '/api/v1/player', token: token);
      expect(r.json, containsPair('open', false));
      expect(r.json['now'], isNull);

      // A server takes no commands.
      srv.role = DeviceRole.server;
      r = await call(
        'POST',
        '/api/v1/player',
        token: token,
        json: {'op': 'toggle'},
      );
      expect(r.status, 409);
      expect(r.json['error'], CompanionServer.serverNoPlay);
    });

    test('the phone picks what the song here plays in (5.3)', () async {
      final token = await pair();
      seedPhone(srv.home, {
        'tracks': [
          {
            'p': '/sdcard/Joga.flac',
            't': 'Jóga',
            'f': 'flac',
            'd': 200,
            'u': 'u1',
          },
        ],
      });
      srv.phoneNetForTests = (relayed: false, metered: false);
      Future<Resp> ask(Map<String, Object?> cmd) =>
          call('POST', '/api/v1/player', token: token, json: cmd);
      Future<Map<String, Object?>> choices() async =>
          (await call('GET', '/api/v1/player/choices', token: token)).json;

      // Nothing to play on: nothing is kept either.
      expect(
        (await ask({'op': 'quality', 'quality': 'opus_192k'})).status,
        409,
      );
      expect(srv.streamQuality.pick, isNull);
      expect(await choices(), isEmpty);
      expect((await call('GET', '/api/v1/player/choices')).status, 401);

      final got = <Map<String, Object?>>[];
      final leave = srv.pagePlayer.attach(got.add);
      addTearDown(leave);
      srv.pagePlayer.report({
        'path': 'song:u1',
        'from': 'phone',
        'can': ['flac', 'opus'],
        'playing': true,
      });
      var state = await call('GET', '/api/v1/player', token: token);
      expect(state.json['choices'], {'yours': false});
      expect((state.json['now']! as Map).containsKey('can'), isFalse);

      var c = await choices();
      expect(c['path'], 'song:u1');
      final copy = (c['copies']! as List).single as Map;
      expect((copy['kind'], copy['path']), ('phone', '/sdcard/Joga.flac'));
      List<Object?> ticked(Map<String, Object?> c) => [
        for (final e in (c['quality']! as Map)['picks'] as List)
          if ((e as Map)['chosen'] == true) e['title'],
      ];
      expect(ticked(c), ['Original']);

      // Optimised: kept for the songs that follow, and done by the page.
      expect(
        (await ask({'op': 'quality', 'quality': 'opus_192k'})).status,
        200,
      );
      expect(got, [
        {'op': 'quality'},
      ]);
      expect(srv.streamQuality.pick, StreamQuality.optimised);
      state = await call('GET', '/api/v1/player', token: token);
      expect(state.json['choices'], {'yours': true});
      c = await choices();
      expect(ticked(c), ['Optimised']);
      expect((await ask({'op': 'quality', 'quality': 'opus_96k'})).status, 400);
      expect(got, hasLength(1));
      expect((await ask({'op': 'quality', 'quality': null})).status, 200);
      expect(srv.streamQuality.pick, isNull);

      // A copy: only one this song has, and that can play now.
      final no = await ask({
        'op': 'copy',
        'loc': 'pixel',
        'path': '/etc/hosts',
      });
      expect((no.status, no.json['error']), (400, 'That copy can\'t play now'));
      final off = await ask({
        'op': 'copy',
        'loc': copy['loc'],
        'path': copy['path'],
      });
      expect(copy['why'], isNotNull, reason: 'the phone isn\'t linked here');
      expect(off.status, 400);
      expect(got, hasLength(2));

      // The computer's own file: nothing streams, so no quality to pick.
      srv.pagePlayer.report({'path': 'song:u1', 'from': 'mac'});
      expect((await choices())['quality'], isNull);
    });
  });
}

class _MemoryVault implements DownloadCredentialVault {
  final stored = <String, String>{};
  @override
  String? read(String source) => stored[source];
  @override
  void write(String source, String value) => stored[source] = value;
  @override
  void delete(String source) => stored.remove(source);
}

/// A job nobody looks at: the gate and the sleep lock never read it.
class _NoJob implements ActiveDownload {
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

final _noJob = _NoJob();
