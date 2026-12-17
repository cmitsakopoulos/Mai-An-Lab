import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:mai_an_lab/convert/convert.dart';
import 'package:mai_an_lab/downloads/completion_pipeline.dart';
import 'package:mai_an_lab/scan/tinytag.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/search/search_controller.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'support/fake_soulseek_platform.dart';

class Pair extends CompanionLabPairing {
  Pair(this.socket) : super('127.0.0.1', Uint8List.fromList([1]));
  final WebSocket socket;
  @override
  Future<WebSocket> open({bool live = false}) async => socket;
}

void main() {
  test(
    'a confirmed Companion album waits through appHidden and files both tracks on the same session',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'maian-check-mac-flac-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final source = File('${dir.path}/original.flac');
      final make = await Process.run('ffmpeg', [
        '-v',
        'error',
        '-f',
        'lavfi',
        '-i',
        'anoisesrc=color=pink:seed=75:sample_rate=44100:duration=12',
        '-ac',
        '2',
        '-sample_fmt',
        's16',
        '-metadata',
        'title=Mac lock trial',
        '-metadata',
        'artist=Fixture artist',
        '-metadata',
        'album=Trial recording',
        '-c:a',
        'flac',
        source.path,
      ]);
      expect(make.exitCode, 0, reason: make.stderr.toString());
      final bytes = source.readAsBytesSync();
      final listener = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final accepted = listener.first;
      final client = await Socket.connect(listener.address, listener.port);
      final server = await accepted;
      await listener.close();
      final peer = WebSocket.fromUpgradedSocket(server, serverSide: true);
      final pairing = Pair(
        WebSocket.fromUpgradedSocket(client, serverSide: false),
      );
      final engine = CompanionLabEngine(
        pairing,
        Directory('${dir.path}/music'),
        live: true,
      );
      final session = SoulseekSession(
        platform: FakePlatform(),
        config: () => throw StateError('unexpected direct login'),
        engineFor: (_) => null,
        initialIPhoneMode: IPhoneSoulseekMode.companion,
        keepMacSession: true,
        iphoneCompanion: IPhoneCompanionRoute(
          open: () async {},
          close: () async {},
        ),
      );
      final repo = await LibraryRepository.open(
        '${dir.path}/library.db',
        writable: true,
      );
      final lib = LibraryController(() async => repo);
      await lib.load();
      final indexed = Completer<void>();
      final backend = FakeTranscodeBackend(
        encoder:
            ({
              required jobId,
              required inputPath,
              required stagedPath,
              required kbps,
              required isCancelled,
              required emitProgress,
            }) async {
              final result = await Process.run('/usr/bin/afconvert', [
                '-f',
                'm4af',
                '-d',
                'aac@44100',
                '-b',
                '${kbps * 1000}',
                inputPath,
                stagedPath,
              ]);
              expect(result.exitCode, 0, reason: result.stderr.toString());
              return FakeEncodedFile(
                inputDurationMs: 12000,
                outputDurationMs:
                    ((TinyTag.get(stagedPath).duration ?? 0) * 1000).round(),
                decodable: true,
              );
            },
      );
      final pipeline = DownloadCompletionPipeline(
        transcoder: Transcoder(backend: backend),
        catalogueInsert: lib.catalogueTracks,
      );
      var n = 0;
      session.onCompleted = (t, progress) async {
        expect(t.requestedTier, FormatProfile.high);
        expect(File(t.localPath!).readAsBytesSync(), orderedEquals(bytes));
        final result = await pipeline.complete(
          DownloadCompletionRequest(
            sourcePath: t.localPath!,
            source: 'soulseek',
            targetDir: File(t.localPath!).parent.path,
            requestedTier: t.requestedTier,
            onProgress: progress,
          ),
        );
        expect(result.converted, isTrue, reason: result.conversionNote);
        if (++n == 1) indexed.complete();
        return result.finalPath;
      };
      final ctrl = SearchTabController(
        repository: () => null,
        soulseek: session,
      );
      addTearDown(() async {
        ctrl.dispose();
        await session.goOffline(OfflineReason.user);
        session.dispose();
        lib.dispose();
        // LibraryController starts closing the SQLite isolate asynchronously.
        // Wait for it to release its WAL before deleting the fixture folder.
        await repo.close();
        client.destroy();
        server.destroy();
        pairing.dispose();
      });
      bool hidden = false;
      const filename = r'@@music\Private\Trial.flac';
      var actual = 0;
      peer.listen((line) {
        final cmd = jsonDecode(line as String) as Map<String, Object?>;
        final id = cmd['id'];
        void send(Map<String, Object?> msg) => peer.add(jsonEncode({'id': id, ...msg}));
        if (cmd['method'] == 'search') {
          send({
            'kind': 'searchResponse',
            'json': {
              'username': 'fixture',
              'files': [
                for (final suffix in ['One', 'Two'])
                  {
                    'filename': filename.replaceFirst('Trial', suffix),
                    'size': bytes.length,
                  },
              ],
            },
          });
          send({'kind': 'searchDone'});
        } else if (cmd['method'] == 'download') {
          final off = cmd['received'] as int? ?? 0;
          if (off > 0 && !hidden) {
            session.appHidden();
            hidden = true;
          }
          if (off == bytes.length) {
            send({'kind': 'fileEnd', 'size': bytes.length});
            return;
          }
          actual += min(4096, bytes.length - off);
          send({
            'kind': 'fileChunk',
            'offset': off,
            'data': base64Encode(
              bytes.sublist(off, min(off + 4096, bytes.length)),
            ),
          });
        }
      });
      peer.add(
        jsonEncode({'kind': 'ready', 'apiVersion': 2, 'network': 'public'}),
      );
      await session.startCompanion(engine, publicNetwork: true);
      await ctrl.setSource('qobuz');
      await ctrl.search('Mac lock trial');
      for (var i = 0; i < 100 && ctrl.iphoneMatches.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(ctrl.iphoneMatches, hasLength(2));
      final dispatch = ctrl.downloadSoulseek(
        ctrl.iphoneMatches,
        confirmedFolder: true,
        tier: 'mp3',
      );
      await indexed.future.timeout(const Duration(seconds: 20));
      expect(hidden, isTrue);
      expect(session.isConnected, isTrue);
      expect(session.appVisible, isFalse);
      await session.appShown();
      expect(ctrl.iphoneMatches, hasLength(2));
      await dispatch.timeout(const Duration(seconds: 20));
      for (
        var i = 0;
        i < 500 && (n < 2 || session.transfers.any((t) => !t.state.isFinished));
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
      expect(n, 2, reason: session.transfers.map((t) => t.message).join(' '));
      expect(actual, bytes.length * 2);
      expect(session.transfers.fold<int>(0, (sum, t) => sum + t.bytes), actual);
      await session.goOffline(OfflineReason.user);
      for (final t in session.transfers) {
        final song = lib.allTracks.firstWhere(
          (song) => song.path == t.localPath,
        );
        expect(song.duration, closeTo(12, .3));
        expect(song.title, 'Mac lock trial');
        expect(song.artist, 'Fixture artist');
        expect(song.album, 'Trial recording');
        final stored = File(song.path).lengthSync();
        expect(stored, lessThan(bytes.length));
        final decoded = await Process.run('ffmpeg', [
          '-v',
          'error',
          '-ss',
          '7',
          '-i',
          song.path,
          '-t',
          '1',
          '-f',
          's16le',
          'pipe:1',
        ], stdoutEncoding: null);
        expect(decoded.exitCode, 0);
        final pcm = decoded.stdout as List<int>;
        expect(pcm.length, 176400);
        expect(pcm.any((b) => b != 0), isTrue);
        debugPrint(
          'Companion ${t.file.basename} · ${t.bytes} FLAC bytes transferred · $stored AAC bytes stored · ${pcm.length} decoded PCM bytes after disconnect',
        );
      }
    },
    skip:
        !Platform.isMacOS ||
        !File('/usr/bin/afconvert').existsSync() ||
        Process.runSync('/usr/bin/which', ['ffmpeg']).exitCode != 0,
  );
}
