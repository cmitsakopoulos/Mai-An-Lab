// 4.5 D2: a song the phone lacks, asked of the real Mac program by its uid.
// The Mac holds one FLAC in a folder; the phone syncs the catalogue (so it
// knows the song and what the Mac holds), asks for the song, downloads the
// tagged copy, and the scan joins the file to the song it already has. The
// Mac's own file stays; nothing is analysed on the phone.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show KeepMode, FormatProfile, StreamCache;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/downloads/companion_download.dart';
import 'package:mai_an_lab/scan/library_scanner.dart' show readTagsBatch;
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/companion_library.dart';
import 'package:mai_an_lab/sync/library_sync.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  final q = FakeTransferQueue();
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => q;
  @override
  Future<Map<String, Object?>?> storedFeatures(String path) async => null;
}

Future<void> _until(
  bool Function() cond, {
  Duration within = const Duration(seconds: 20),
  String? reason,
}) async {
  final sw = Stopwatch()..start();
  while (!cond()) {
    if (sw.elapsed > within) fail(reason ?? 'timed out after $within');
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

Future<Map<String, Object?>> _post(
  int uiPort,
  String path,
  Map<String, Object?> body,
) async {
  final http = HttpClient();
  try {
    final req = await http.postUrl(Uri.parse('http://127.0.0.1:$uiPort$path'));
    req.headers.set('x-maian', '1');
    req.headers.contentType = ContentType.json;
    req.write(jsonEncode(body));
    final r = await req.close();
    final text = await utf8.decodeStream(r);
    expect(r.statusCode, 200, reason: text);
    return jsonDecode(text) as Map<String, Object?>;
  } finally {
    http.close();
  }
}

void main() {
  final fixture = File('../mai_an_core/test/fixtures/tagged.flac');
  final canRun =
      Directory('../mai_an_mac').existsSync() && fixture.existsSync();

  final hasFfmpeg =
      Process.runSync('which', ['ffmpeg']).exitCode == 0 &&
      Process.runSync('which', ['ffprobe']).exitCode == 0;
  for (final format in [FormatProfile.original, FormatProfile.high]) {
    test(
      'a Mac-only FLAC with ${format.shortLabel} keep preference keeps the same song UID',
      () async {
        final dir = Directory.systemTemp.createTempSync('song_request');
        final out = StringBuffer();
        Process? proc;
        late LibraryRepository repo;
        var opened = false;
        addTearDown(() async {
          proc?.kill(ProcessSignal.sigint);
          await proc?.exitCode.timeout(
            const Duration(seconds: 10),
            onTimeout: () {
              proc?.kill(ProcessSignal.sigkill);
              return -1;
            },
          );
          if (opened) await repo.close();
          dir.deleteSync(recursive: true);
        });

        // The Mac, with one FLAC in a folder it scans.
        final music = Directory('${dir.path}/macmusic')..createSync();
        final onMac = fixture.copySync('${music.path}/tagged.flac');
        final macBytes = onMac.readAsBytesSync();
        proc = await Process.start('dart', [
          'run',
          'cli/maian.dart',
          'serve',
          '--no-open',
          '--no-notify',
          '--no-announce',
          '--no-trust-loopback',
          '--port',
          '0',
          '--ui-port',
          '0',
          '--udp-port',
          '0',
          '--pin',
          '4821',
          '--home',
          '${dir.path}/mac',
          '--receive-dir',
          '${dir.path}/recv',
        ], workingDirectory: '../mai_an_mac');
        proc.stdout.transform(utf8.decoder).listen(out.write);
        proc.stderr.transform(utf8.decoder).listen(out.write);
        await _until(
          () => out.toString().contains('Waiting for the phone'),
          within: const Duration(seconds: 60),
          reason: 'maian did not start:\n$out',
        );
        final uiPort = int.parse(
          File('${dir.path}/mac/ui.port').readAsStringSync(),
        );
        final state = await _get(uiPort, '/api/state');
        final port = state['port']! as int;
        final added = await _post(uiPort, '/api/locations/add', {
          'path': music.path,
        });
        await _post(uiPort, '/api/locations/scan', {'id': added['id']});

        // The phone: an empty library, paired, syncing.
        repo = await LibraryRepository.open(
          '${dir.path}/library.db',
          writable: true,
        );
        opened = true;
        final token = await CompanionClient(
          '127.0.0.1',
          port: port,
          deviceName: 'Pixel 8',
        ).pair('4821');
        final host = _Host()
          ..prefs['companion_sync_enabled'] = true
          ..prefs['companion_paired_token'] = token;
        final m = host.manager = CompanionSyncManager(
          host,
          listenerFactory: (f) => FakeListener(f, []),
          deviceName: () async => 'Pixel 8',
          usbPort: port,
        );
        m.librarySync = LibrarySyncer(
          repository: () => repo,
          deviceName: () async => 'Pixel 8',
          onChanged: () async {},
        );
        m.companionLibrary = RepoCompanionLibrary(
          repository: () => repo,
          onPlaylistsChanged: () {},
          device: () async => {'model': 'Pixel 8'},
        );
        // The fill streams in the background and keeps (5.3 H3).
        final kept = Directory('${dir.path}/phone_kept');
        m.streamer =
            SongStreamer(
                cache: StreamCache(Directory('${dir.path}/stream_cache')),
                copies: repo.songCopies,
                devices: m.streamDevices,
                metered: () async => false,
                pref: host.pref,
                savePref: host.savePref,
              )
              ..receiveDir = (() async => kept.path)
              ..folders = repo.songFolders
              ..join = (path, uid, copy, size, sha) async {
                await repo.keepJoin(path, uid, copy, size, sha);
              };
        addTearDown(() async {
          await m.stop();
          m.dispose();
        });
        await m.start();

        Future<int> count(String sql) async =>
            (await repo.debugSelect(sql)).first.first! as int;

        // The song arrives with what the Mac holds, and no file here.
        String? uid;
        final sw = Stopwatch()..start();
        while (uid == null) {
          final rows = await repo.debugSelect('SELECT uid FROM songs');
          if (rows.isNotEmpty) uid = rows.first.first! as String;
          if (uid == null) {
            if (sw.elapsed > const Duration(seconds: 20)) {
              fail('the song never reached the phone:\n$out');
            }
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        }
        expect(await count('SELECT COUNT(*) FROM tracks'), 0);
        expect(
          await count("SELECT COUNT(*) FROM files WHERE origin = 'mirror'"),
          1,
        );

        // 5.0 D.3: what this phone keeps. Its own (the default) and What I
        // mark with nothing marked ask for nothing; a mark brings it on its
        // own, once.
        expect(await m.fillKeep(), 0);
        await m.keepHere.setMode(KeepMode.picked);
        expect(await m.fillKeep(), 0);
        expect(await m.keepHere.mark([uid], on: true), 1);
        // The format applies under Mirror at lower res (5.3 H2); Original
        // is Mirror. Independent keeps originals.
        await m.keepHere.setMode(KeepMode.all);
        await m.keepHere.setFormat(format);
        expect(await m.fillKeep(), 1, reason: '$out');
        expect(await m.fillKeep(), 0, reason: 'kept once');
        expect(host.q.items, isEmpty, reason: 'no transfer: the stream path');
        final keptFiles = kept
            .listSync(recursive: true)
            .whereType<File>()
            .toList();
        expect(keptFiles, hasLength(1));
        expect(
          keptFiles.single.path,
          endsWith(format == FormatProfile.high ? '.m4a' : '.flac'),
        );
        if (format == FormatProfile.original) {
          expect(keptFiles.single.readAsBytesSync(), macBytes);
        }
        final keptRows = await repo.debugSelect(
          'SELECT f.codec FROM files f JOIN songs s ON s.id = f.song_id '
          "WHERE s.uid = '$uid' AND COALESCE(f.origin, '') != 'mirror'",
        );
        expect(keptRows, hasLength(1));
        expect(
          '${keptRows.single.first}'.toUpperCase(),
          format == FormatProfile.high ? 'AAC' : 'FLAC',
        );
        // Gone again, for the request below.
        await repo.deleteTracksByPaths([keptFiles.single.path]);
        keptFiles.single.deleteSync();

        // Ask for it.
        final got = await m.requestSongs([uid]);
        expect(got.error, isNull, reason: '$out');
        expect(got.queued, 1);
        expect(got.missing, 0);
        expect(got.bytes, greaterThan(0));
        final item = host.q.items.last;
        final phoneDir = Directory('${dir.path}/phone_music');
        final saved = await companionDownload(
          item['url']! as String,
          phoneDir.path,
        );
        expect(saved, hasLength(1));
        expect(
          saved.single,
          endsWith(format == FormatProfile.high ? '.m4a' : '.flac'),
        );
        // The copy is the song's file with its uid in it; the Mac's own is
        // untouched.
        expect(File(saved.single).lengthSync(), greaterThan(0));
        expect(onMac.readAsBytesSync(), macBytes);

        // The scan reads the tag and joins the file to the song the phone has.
        final read = readTagsBatch([(saved.single, 1.0)]);
        expect(read, hasLength(1));
        expect(read.single.songUid, uid);
        await repo.insertTracksBatch(read, const {});
        expect(await count('SELECT COUNT(*) FROM songs'), 1);
        expect(await count('SELECT COUNT(*) FROM tracks'), 1);
        expect(
          await count(
            'SELECT COUNT(*) FROM files f JOIN songs s ON s.id = f.song_id '
            "WHERE s.uid = '$uid' AND COALESCE(f.origin, '') != 'mirror'",
          ),
          1,
        );
        // No analysis ran on the phone for it.
        expect(await count('SELECT COUNT(*) FROM song_features'), 0);

        // Saved and acked: the Mac drops its temporary copy, keeps the original.
        m.onTransferFinished('${item['id']}', ok: true);
        final outbox = Directory('${dir.path}/mac/outbox');
        await _until(
          () => outbox.existsSync()
              ? outbox.listSync(recursive: true).whereType<File>().isEmpty
              : true,
          reason: 'the Mac kept its temporary copy:\n$out',
        );
        expect(onMac.existsSync(), isTrue);
      },
      skip: canRun && (format == FormatProfile.original || hasFfmpeg)
          ? false
          : 'needs the repo fixtures and the host encoder for High',
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }
}

Future<Map<String, Object?>> _get(int uiPort, String path) async {
  final http = HttpClient();
  try {
    final req = await http.getUrl(Uri.parse('http://127.0.0.1:$uiPort$path'));
    return jsonDecode(await utf8.decodeStream(await req.close()))
        as Map<String, Object?>;
  } finally {
    http.close();
  }
}
