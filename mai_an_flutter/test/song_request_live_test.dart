// 4.5 D2, 5.3 H4: a song the phone lacks, kept from the real Mac program by
// its uid. The Mac holds one FLAC in a folder; the phone syncs the catalogue
// (so it knows the song and what the Mac holds), marks it kept, and the fill
// streams it and joins the file to the song it already has. The Mac's own
// file stays; nothing is analysed on the phone.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show KeepMode, FormatProfile, StreamCache;
import 'package:mai_an_lab/data/library_repository.dart';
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

typedef _Paired = ({
  CompanionSyncManager m,
  _Host host,
  LibraryRepository repo,
  String uid,
  File onMac,
  Directory kept,
  StringBuffer out,
});

/// The real Mac program holding [song], and a phone paired with it that has
/// its catalogue and no file.
Future<_Paired> _paired(File song) async {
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
  final onMac = song.copySync('${music.path}/tagged.flac');
  proc = await Process.start('dart', [
    'run',
    'cli/maian.dart',
    'serve',
    '--no-open',
    '--no-notify',
    '--no-announce',
    '--no-usb',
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
  final uiPort = int.parse(File('${dir.path}/mac/ui.port').readAsStringSync());
  final state = await _get(uiPort, '/api/state');
  final port = state['port']! as int;
  final added = await _post(uiPort, '/api/locations/add', {'path': music.path});
  await _post(uiPort, '/api/locations/scan', {'id': added['id']});

  // The phone: an empty library, paired, syncing.
  repo = await LibraryRepository.open('${dir.path}/library.db', writable: true);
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
  expect(await count("SELECT COUNT(*) FROM files WHERE origin = 'mirror'"), 1);

  return (
    m: m,
    host: host,
    repo: repo,
    uid: uid,
    onMac: onMac,
    kept: kept,
    out: out,
  );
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
        final (:m, :host, :repo, :uid, :onMac, :kept, :out) = await _paired(
          fixture,
        );
        final macBytes = onMac.readAsBytesSync();
        Future<int> count(String sql) async =>
            (await repo.debugSelect(sql)).first.first! as int;

        // 5.0 D.3: what this phone keeps. Its own (the default) and What I
        // mark with nothing marked ask for nothing; a mark brings it on its
        // own, once.
        expect(await m.fillKeep(), 0);
        await m.keepHere.setMode(KeepMode.picked);
        expect(await m.fillKeep(), 0);
        expect(await m.keepHere.mark([uid], on: true), 1);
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
        // Gone again, for Keep on this phone below.
        await repo.deleteTracksByPaths([keptFiles.single.path]);
        keptFiles.single.deleteSync();
        await m.keepHere.setMode(KeepMode.picked);
        await m.keepHere.mark([uid], on: false);
        expect(await m.fillKeep(), 0, reason: 'not marked');

        // Cancel before it came: its mark goes, so it doesn't start again.
        await m.keepHere.mark([uid], on: true);
        expect(await m.stopComing(), [uid]);
        expect(await m.fillKeep(), 0, reason: 'cancelled');

        // 5.3 H4: Keep on this phone marks it, and the fill brings it on the
        // stream path, now (the cable counts as free).
        expect(await m.keepSongs([uid]), KeepWhen.now);
        expect(m.keepHere.isKept(uid), isTrue);
        await _until(
          () =>
              kept.existsSync() &&
              kept.listSync(recursive: true).whereType<File>().isNotEmpty,
          reason: 'Keep on this phone brought nothing:\n$out',
        );
        await m.fillKeep();
        // The file is there a moment before the round that brought it is over.
        await _until(() => !m.coming.running, reason: 'still coming:\n$out');
        expect(m.coming.failed, isEmpty);
        expect(host.q.items, isEmpty, reason: 'still no transfer');
        expect(
          await count(
            'SELECT COUNT(*) FROM files f JOIN songs s ON s.id = f.song_id '
            "WHERE s.uid = '$uid' AND COALESCE(f.origin, '') != 'mirror'",
          ),
          1,
        );
        // No analysis ran on the phone for it, and the Mac's own is untouched.
        expect(await count('SELECT COUNT(*) FROM song_features'), 0);
        expect(onMac.readAsBytesSync(), macBytes);
        expect(onMac.existsSync(), isTrue);
      },
      skip: canRun && (format == FormatProfile.original || hasFfmpeg)
          ? false
          : 'needs the repo fixtures and the host encoder for High',
      timeout: const Timeout(Duration(minutes: 3)),
    );
  }

  // 5.3: the lossless files on the phone give way to copies the computer
  // makes from its own.
  test(
    'a FLAC here gives way to an Opus 192 copy once that is asked for',
    () async {
      final made = Directory.systemTemp.createTempSync('swap_song');
      addTearDown(() => made.deleteSync(recursive: true));
      final song = File('${made.path}/noise.flac');
      final ran = await Process.run('ffmpeg', [
        ...['-v', 'error', '-f', 'lavfi', '-i'],
        'anoisesrc=d=4:c=pink:r=44100:a=0.4',
        ...['-ac', '2', '-sample_fmt', 's16', '-metadata', 'title=Noise'],
        ...['-metadata', 'artist=Nobody', song.path],
      ]);
      expect(ran.exitCode, 0, reason: '${ran.stderr}');
      final (:m, :host, :repo, :uid, :onMac, :kept, :out) = await _paired(song);
      List<File> files() => [
        ...kept.listSync(recursive: true).whereType<File>(),
      ];
      Future<List<List<Object?>>> rows() => repo.debugSelect(
        'SELECT f.path, f.codec, f.bitrate, f.size FROM files f JOIN songs s '
        "ON s.id = f.song_id WHERE s.uid = '$uid' "
        "AND COALESCE(f.origin, '') != 'mirror'",
      );

      await m.keepHere.setFormat(FormatProfile.original);
      await m.keepHere.setMode(KeepMode.all);
      expect(await m.fillKeep(), 1, reason: '$out');
      expect(files().single.path, endsWith('.flac'));
      final macBytes = onMac.readAsBytesSync();

      // Another quality alone changes nothing here.
      await m.keepHere.setFormat(FormatProfile.opus192);
      await m.fillKeep();
      expect(files().single.path, endsWith('.flac'));
      await m.lookAgain();
      expect((m.keepLook!.swap.length, m.keepLook!.done), (1, 0));

      // Asked for, but the player has it in the queue, then a low battery.
      await m.keepHere.setSwap(true);
      m.streamer!.inUse = (path, {required moves}) => moves;
      await m.fillKeep();
      m.streamer!.inUse = null;
      m.swapMay = () async => false;
      await m.fillKeep();
      expect(files().single.path, endsWith('.flac'));

      m.swapMay = () async => true;
      await m.fillKeep();
      final now = files().single;
      expect(now.path, endsWith('.m4a'), reason: '$out');
      expect(now.lengthSync(), lessThan(macBytes.length / 2));
      final row = (await rows()).single;
      expect(row[0], now.path);
      expect(row[1], 'OPUS');
      expect(row[2], closeTo(192, 12));
      expect(row[3], now.lengthSync());
      expect((m.keepLook!.swap.length, m.keepLook!.done), (0, 1));
      // The computer keeps its own, and nothing is swapped twice.
      expect(onMac.readAsBytesSync(), macBytes);
      final at = now.lastModifiedSync();
      await m.fillKeep();
      expect(files().single.lastModifiedSync(), at);
      expect(await m.streamer!.cache.usage(), 0);
    },
    skip: canRun && hasFfmpeg ? false : 'needs ffmpeg',
    timeout: const Timeout(Duration(minutes: 3)),
  );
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
