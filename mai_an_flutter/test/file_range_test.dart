// Any part of the phone's files, for a device that streams them (5.0 D2.4).
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, LinkPace, StreamWatch;
import 'package:mai_an_lab/convert/transcoder.dart';
import 'package:mai_an_lab/core/db_worker.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/stream/stream_converter.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/file_range_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';

Future<String> _lookup(DbWorker db, String path) => db.run(
  (sql) => sql.select('SELECT ? AS path', [path]).single['path'] as String,
);

// Observe the actual handles without relying on /dev/fd or deletion semantics.
class _TrackedFile extends Fake implements File {
  _TrackedFile(this.file, this.handles);
  final File file;
  final List<RandomAccessFile> handles;

  @override
  RandomAccessFile openSync({FileMode mode = FileMode.read}) {
    final handle = file.openSync(mode: mode);
    handles.add(handle);
    return handle;
  }
}

class _Call extends Fake implements RpcContext {
  @override
  bool cancelled = false;

  @override
  Future<void> get onCancel => Completer<void>().future;
}

void main() {
  late Directory dir;
  late String path;
  late File song;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_file_range');
    path = '${dir.path}/library.db';
    song = File('${dir.path}/1.flac')..writeAsStringSync('0123456789');
    final db = sqlite3.open(path);
    createLibrarySchema(db, credits: false);
    db.execute('''
      INSERT INTO artists (id, name, album_count, track_count) VALUES
        (1, 'Artist', 1, 1);
      INSERT INTO albums (id, artist_id, title, genre_bucket, track_count)
        VALUES (1, 1, 'Album', 'Electronic', 1);
    ''');
    db.execute(
      'INSERT INTO tracks (id, album_id, title, track_num, path, added_date, '
      'duration) VALUES (1, 1, ?, 1, ?, 100, 200)',
      ['First', song.path],
    );
    db.close();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  test(
    'each validated upload releases its hold and ignores late bytes',
    () async {
      var fail = true, current = true, finishes = 0, progress = 0;
      final svc = FileRangeService(
        find: ({sha, loc, path}) async => {'path': song.path},
        beforeKeep: (_) => () {
          finishes++;
          return current;
        },
        onKeep: (_, _, _, _, _) => progress++,
        upload: () => (_, _) async {
          if (fail) throw const SocketException('disconnected');
          return 'handle';
        },
      );
      final req = {
        'sha': 'abc',
        'start': 1,
        'length': 2,
        'keep': {'i': 0, 'n': 1},
      };
      await expectLater(svc.range(req), throwsA(isA<SocketException>()));
      expect((finishes, progress), (1, 0));
      fail = false;
      current = false;
      await svc.range(req);
      expect((finishes, progress), (2, 0));
      current = true;
      await svc.range(req);
      expect((finishes, progress), (3, 1));
    },
  );

  test('5.3: a part the computer stopped waiting for is not sent on, and '
      'the next one is', () async {
    LinkPace.forget();
    final said = <String, Map<String, Object?>>{};
    var hangs = true, dropped = 0;
    final started = Completer<void>();
    final rpc = RpcRegistry();
    FileRangeService(
      find: ({sha, loc, path}) async => {'path': song.path},
      watch: StreamWatch((k, d) => said[k] = d),
      upload: () => (bytes, cancel) async {
        if (!hangs) return 'handle';
        started.complete();
        await cancel;
        dropped++;
        throw const HttpException('called off');
      },
    ).registerRpc(rpc);
    final sent = <Map<String, Object?>>[];
    Map<String, Object?> call(String id) => {
      'id': id,
      'm': 'file.range',
      'p': {'sha': 'abc', 'start': 0, 'length': 4},
    };
    rpc.handleCall(call('r1'), sent.add);
    await started.future;
    rpc.handleCancel({'id': 'r1'}, sent.add);
    await pumpEventQueue();
    expect(dropped, 1);
    expect(rpc.inFlightCount, 0);
    expect(sent, hasLength(1), reason: 'answered once: cancelled');
    expect(said['stream.fail']?['why'], contains('stopped waiting'));
    expect(FileRangeService.pace.weak, isTrue);
    hangs = false;
    rpc.handleCall(call('r2'), sent.add);
    for (var i = 0; i < 50 && sent.length < 2; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(sent.last['ok'], isTrue);
    LinkPace.forget();
  });

  test('5.3: an upload called off drops what was still on its way', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final got = Completer<void>(), ended = Completer<Object?>();
    server.listen(
      (s) => s.listen(
        (_) => got.isCompleted ? null : got.complete(),
        onError: ended.complete,
        onDone: () => ended.isCompleted ? null : ended.complete(null),
      ),
    );
    final cancel = Completer<void>();
    final up = CompanionClient(
      '127.0.0.1',
      port: server.port,
    ).uploadRpcBlob(List.filled(200000, 7), cancel: cancel.future);
    final failed = expectLater(up, throwsA(isA<HttpException>()));
    await got.future;
    cancel.complete();
    await failed;
    // A reset, not an end: the tunnel tells the two apart.
    expect(
      await ended.future.timeout(const Duration(seconds: 5)),
      isA<SocketException>(),
    );
    await server.close();
  });

  test('a part of its own files, by hash or by name; nothing else', () async {
    final lib = LibraryController(
      () => LibraryRepository.open(path, writable: true),
    );
    await lib.load();
    final repo = lib.repository!;
    final sha = (await LibraryController.hashOf(song.path))!;
    await repo.keepFileHashes({song.path: sha});

    // Another device's file, known to the catalogue.
    final db = sqlite3.open(path);
    final songId =
        db.select('SELECT song_id FROM files').single['song_id'] as int;
    final loc =
        db
                .select("SELECT uid FROM locations WHERE kind = 'phone'")
                .single['uid']
            as String;
    db.execute(
      "INSERT INTO locations (uid, kind, name, device) "
      "VALUES ('box-loc', 'folder', 'The Box', 'dev-box')",
    );
    db.execute(
      'INSERT INTO files (song_id, location_id, path, added, sha256) '
      "VALUES (?, ?, '/box/1.flac', 0, 'beef')",
      [songId, db.lastInsertRowId],
    );
    db.execute('UPDATE files SET size = 10 WHERE path = ?', [song.path]);
    db.close();

    final staged = <String, List<int>>{};
    var connected = true;
    final kept = <(Map<String, Object?>, String, int, int, int)>[];
    final prepared = <String>[];
    final svc = FileRangeService(
      beforeKeep: (path) {
        expect(staged, hasLength(2), reason: 'before the first keep upload');
        prepared.add(path);
        return () => true;
      },
      onKeep: (k, p, start, length, total) =>
          kept.add((k, p, start, length, total)),
      find: repo.ownFile,
      upload: () => connected
          ? (bytes, _) async {
              final h = 'h${staged.length}';
              staged[h] = bytes;
              return h;
            }
          : null,
    );

    final a = await svc.range({'sha': sha, 'start': 2, 'length': 3});
    expect(a, {
      'handle': 'h0',
      'start': 2,
      'length': 3,
      'total': 10,
      'sha': sha,
    });
    expect(String.fromCharCodes(staged['h0']!), '234');

    final b = await svc.range({
      'loc': loc,
      'path': song.path,
      'start': 7,
      'length': 100,
    });
    expect((b['length'], b['total']), (3, 10));
    expect(String.fromCharCodes(staged['h1']!), '789');
    expect(kept, isEmpty, reason: 'a part played as it streams');
    // A part the computer copies whole for its queue says so.
    await svc.range({
      'sha': sha,
      'start': 4,
      'length': 2,
      'keep': {'i': 1, 'n': 3},
    });
    expect(prepared, [song.path]);
    expect(kept.single.$1, {'i': 1, 'n': 3});
    expect(kept.single.$2, song.path);
    expect((kept.single.$3, kept.single.$4, kept.single.$5), (4, 2, 10));

    Future<String?> code(Map<String, Object?> p) async {
      try {
        await svc.range(p);
        return null;
      } on RpcException catch (e) {
        return e.code;
      }
    }

    expect(
      await code({
        'loc': 'box-loc',
        'path': '/box/1.flac',
        'start': 0,
        'length': 1,
      }),
      RpcException.notFound,
      reason: 'another device\'s file',
    );
    expect(
      await code({'sha': 'beef', 'start': 0, 'length': 1}),
      RpcException.notFound,
    );
    expect(
      await code({'path': song.path, 'start': 0, 'length': 1}),
      RpcException.badArgs,
      reason: 'a bare path names nothing',
    );
    expect(
      await code({'sha': sha, 'start': 10, 'length': 1}),
      RpcException.badArgs,
    );
    connected = false;
    expect(
      await code({'sha': sha, 'start': 0, 'length': 1}),
      RpcException.offline,
      reason: 'asked again, not a "no"',
    );

    // 5.3: Stream songs decides on mobile data; the first part is refused
    // (and logged), never asked about.
    connected = true;
    String? no =
        'The phone is on mobile data, and streams there only when '
        'its Stream songs setting is Always.';
    final said = <String, Map<String, Object?>>{};
    final gated = FileRangeService(
      find: repo.ownFile,
      upload: () =>
          (bytes, _) async => 'c',
      refuse: () async => no,
      // The stream journal (5.3): the refusal, the parts, the end.
      watch: StreamWatch((k, d) => said[k] = d),
      route: () => 'remote, direct · 40 ms, mobile data',
    );
    final r = await gated.range({'sha': sha, 'start': 0, 'length': 4});
    expect(r['refused'], true);
    expect(r['message'], contains('Stream songs'));
    expect(r.containsKey('handle'), isFalse);
    expect(r.containsKey('needsConfirm'), isFalse);
    expect(said['stream.fail']?['why'], contains('Stream songs'));
    expect(said['stream.fail']?['via'], 'remote, direct · 40 ms, mobile data');
    expect(
      (await gated.range({
        'sha': sha,
        'start': 0,
        'length': 4,
        'confirmed': true,
      }))['refused'],
      true,
      reason: 'a yes on the computer does not override the setting',
    );

    // Always (or Wi-Fi): it serves, with no question.
    no = null;
    said.clear();
    final yes = await gated.range({'sha': sha, 'start': 0, 'length': 4});
    expect(yes['length'], 4);
    expect(
      (await gated.range({'sha': sha, 'start': 4, 'length': 2}))['length'],
      2,
    );
    expect(said.containsKey('stream.ask'), isFalse);
    expect(said['stream.start']?['song'], '1.flac');
    expect(said['stream.first']?['bytes'], 4);
    expect(said.containsKey('stream.done'), isFalse, reason: 'not whole yet');
    await gated.range({'sha': sha, 'start': 6, 'length': 4});
    expect(said['stream.done']?['bytes'], 10);

    // 5.3 H3: the computer's fill (`bg`) waits for Wi-Fi even when Stream
    // songs is Always; a stream to play is served.
    String? fillNo = 'The phone is on mobile data: songs are copied later.';
    final fills = FileRangeService(
      find: repo.ownFile,
      upload: () =>
          (bytes, _) async => 'c',
      refuse: () async => null,
      refuseFill: () async => fillNo,
      watch: StreamWatch((k, d) => said[k] = d),
    );
    said.clear();
    final bg = await fills.range({
      'sha': sha,
      'start': 0,
      'length': 4,
      'bg': true,
    });
    expect(bg['refused'], true);
    expect(bg['message'], contains('copied later'));
    expect(
      (await fills.range({'sha': sha, 'start': 0, 'length': 4}))['length'],
      4,
    );
    fillNo = null;
    said.clear();
    expect(
      (await fills.range({
        'sha': sha,
        'start': 0,
        'length': 4,
        'bg': true,
      }))['length'],
      4,
    );
    expect(said['stream.start']?['for'], 'fill');
    lib.dispose();
  });

  group('converted for the computer (5.3 stream quality)', () {
    late List<(String, int)> made;
    late TranscodeBatteryStatus? power;
    late bool fails;

    final stamp = DateTime.utc(2024);

    StreamConverter converter({int keep = 2, Completer<void>? gate}) =>
        StreamConverter(
          dir: Directory('${dir.path}/conv'),
          keep: keep,
          battery: () async => power,
          toAac: (src, dst, kbps, _) async {
            made.add((src, kbps));
            if (fails) {
              return const TranscodeOutcome.failure(reason: 'no encoder');
            }
            File(dst)
              ..writeAsStringSync('aac$kbps')
              ..setLastModifiedSync(stamp);
            if (gate != null) {
              if (made.length == 2) gate.complete();
              await gate.future;
            }
            return const TranscodeOutcome.success(
              outputPath: '',
              durationMs: 1,
              inputDurationMs: 1,
            );
          },
        );

    setUp(() {
      made = [];
      power = null;
      fails = false;
    });

    FileRangeService service({StreamConverter? conv}) => FileRangeService(
      find: ({sha, loc, path}) async => {
        'path': song.path,
        'sha': 'aa',
        'size': 10,
      },
      upload: () =>
          (bytes, _) async => String.fromCharCodes(bytes),
      convert: conv?.convert,
    );

    Future<String?> code(FileRangeService svc, Map<String, Object?> p) async {
      try {
        await svc.range(p);
        return null;
      } on RpcException catch (e) {
        return e.code;
      }
    }

    test('parts of the AAC, made once; version 2 says so', () async {
      final svc = service(conv: converter());
      final rpc = RpcRegistry();
      svc.registerRpc(rpc);
      expect(rpc.can['file.range'], 2);
      final a = await svc.range({
        'sha': 'aa',
        'start': 0,
        'length': 3,
        'as': 'aac_256k',
      });
      expect(a, {'handle': 'aac', 'start': 0, 'length': 3, 'total': 6});
      final b = await svc.range({
        'sha': 'aa',
        'start': 3,
        'length': 9,
        'as': 'aac256',
      });
      expect((b['handle'], b['total']), ('256', 6));
      expect(made, [(song.path, 256)], reason: 'made once');
      // As it is: the file, with its hash.
      final c = await svc.range({'sha': 'aa', 'start': 0, 'length': 2});
      expect((c['handle'], c['sha']), ('01', 'aa'));
    });

    test('refused when it can\'t: no converter, a CD, a low battery, a '
        'failure, nonsense', () async {
      final old = service();
      final rpc = RpcRegistry();
      old.registerRpc(rpc);
      expect(rpc.can['file.range'], 1);
      expect(
        await code(old, {
          'sha': 'aa',
          'start': 0,
          'length': 1,
          'as': 'aac_192k',
        }),
        RpcException.unavailable,
      );
      final svc = service(conv: converter());
      expect(
        await code(svc, {
          'sha': 'aa',
          'start': 0,
          'length': 1,
          'as': 'flac_16',
        }),
        RpcException.unavailable,
        reason: 'AAC only',
      );
      expect(
        await code(svc, {'sha': 'aa', 'start': 0, 'length': 1, 'as': 'tiny'}),
        RpcException.badArgs,
      );
      expect(
        await code(svc, {
          'sha': 'aa',
          'start': 0,
          'length': 1,
          'as': 'original',
        }),
        RpcException.badArgs,
      );
      power = const TranscodeBatteryStatus(
        percent: 9,
        plugged: false,
        powerSave: false,
        isLow: true,
      );
      expect(
        await code(svc, {
          'sha': 'aa',
          'start': 0,
          'length': 1,
          'as': 'aac_192k',
        }),
        RpcException.unavailable,
      );
      expect(made, isEmpty);
      power = const TranscodeBatteryStatus(
        percent: 9,
        plugged: true,
        powerSave: false,
        isLow: true,
      );
      fails = true;
      expect(
        await code(svc, {
          'sha': 'aa',
          'start': 0,
          'length': 1,
          'as': 'aac_192k',
        }),
        RpcException.unavailable,
        reason: 'on the charger it tries; the encoder failed',
      );
      expect(made, hasLength(1));
      expect(
        Directory('${dir.path}/conv').listSync().whereType<File>(),
        isEmpty,
        reason: 'no half file left',
      );
    });

    test('keeps the newest few even when timestamps tie', () async {
      final conv = converter();
      final paths = <String>[];
      for (final tier in [
        FormatProfile.high,
        FormatProfile.aac256,
        FormatProfile.aac192,
      ]) {
        paths.add(await conv.convert(song.path, tier));
      }
      expect(
        conv.dir.listSync().map((e) => e.path),
        unorderedEquals(paths.skip(1)),
      );
    });

    test('a cache must have room for the returned copy', () {
      expect(() => converter(keep: 0), throwsRangeError);
      expect(() => converter(keep: -1), throwsRangeError);
    });

    test('overlapping ranges can share one cache slot', () async {
      // Release both encodes together. The third request shares the first.
      final conv = converter(keep: 1, gate: Completer<void>());
      final svc = service(conv: conv);
      final parts = await Future.wait([
        for (final tier in [192, 256, 192])
          svc.range({
            'sha': 'aa',
            'start': 0,
            'length': 6,
            'as': 'aac_${tier}k',
          }),
      ]);
      expect(parts.map((p) => p['handle']), ['aac192', 'aac256', 'aac192']);
      expect(made.map((m) => m.$2), unorderedEquals([192, 256]));
      expect(conv.dir.listSync(), hasLength(1));
      expect(song.readAsStringSync(), '0123456789');
    });

    test(
      'AAC handles close on completion, upload failure and cancellation',
      () async {
        final conv = converter();
        final handles = <RandomAccessFile>[];
        final call = _Call();
        var failUpload = false;
        var cancelAfterOpen = false;
        final svc = FileRangeService(
          find: ({sha, loc, path}) async => {'path': song.path},
          convert: (path, tier, {open, cancel}) => conv.convert(
            path,
            tier,
            cancel: cancel,
            open: (copy) {
              open!(_TrackedFile(copy, handles));
              if (cancelAfterOpen) call.cancelled = true;
            },
          ),
          upload: () => (bytes, _) async {
            if (failUpload) throw StateError('upload failed');
            return String.fromCharCodes(bytes);
          },
        );
        final request = {
          'sha': 'aa',
          'as': 'aac_256k',
          'start': 3,
          'length': 3,
        };
        expect((await svc.range(request))['handle'], '256');
        failUpload = true;
        await expectLater(svc.range(request), throwsStateError);
        failUpload = false;
        cancelAfterOpen = true;
        await expectLater(
          svc.range(request, call),
          throwsA(
            isA<RpcException>().having(
              (e) => e.code,
              'code',
              RpcException.cancelled,
            ),
          ),
        );
        expect(handles, hasLength(3));
        for (final handle in handles) {
          expect(handle.lengthSync, throwsA(isA<FileSystemException>()));
        }
        expect(made, [(song.path, 256)]);
      },
    );

    test(
      'a failed open does not fail another range sharing the encode',
      () async {
        final conv = converter();
        final failed = conv.convert(
          song.path,
          FormatProfile.aac256,
          open: (_) =>
              throw const FileSystemException('synthetic open failure'),
        );
        final other = service(
          conv: conv,
        ).range({'sha': 'aa', 'as': 'aac_256k', 'start': 3, 'length': 3});
        await expectLater(failed, throwsA(isA<FileSystemException>()));
        expect((await other)['handle'], '256');
        expect(made, [(song.path, 256)]);
      },
    );

    for (final keep in [1, 4]) {
      for (final separate in [false, true]) {
        final mode = separate ? 'separate DbWorker' : 'coordinated';
        test('hits stay readable with $mode lookups, keep=$keep', () async {
          final db = await DbWorker.open(':memory:', readOnly: false);
          addTearDown(db.close);
          final songs = [
            for (var i = 0; i <= keep; i++)
              File('${dir.path}/song$i.wav')..writeAsStringSync('song$i'),
          ];
          final ready = Completer<void>(), publish = Completer<void>();
          final conv = StreamConverter(
            dir: Directory('${dir.path}/conv'),
            keep: keep,
            toAac: (src, dst, kbps, _) async {
              made.add((src, kbps));
              File(dst)
                ..writeAsStringSync('aac-${File(src).readAsStringSync()}')
                ..setLastModifiedSync(stamp);
              if (src == songs.last.path) {
                ready.complete();
                await publish.future;
              }
              return const TranscodeOutcome.success(
                outputPath: '',
                durationMs: 1,
                inputDurationMs: 1,
              );
            },
          );
          final waiting = [
            for (var i = 0; i < keep; i++) Completer<Map<String, Object?>>(),
          ];
          final rpc = RpcRegistry();
          var hot = false;
          FileRangeService(
            find: ({sha, loc, path}) async {
              final i = int.parse(sha!);
              final at = await _lookup(db, songs[i].path);
              if (hot && i == keep - 1) {
                // Release all lookups together or let each worker reply through.
                if (!separate) {
                  for (var j = 0; j < keep; j++) {
                    waiting[j].complete({'path': songs[j].path});
                  }
                }
                publish.complete();
              }
              if (hot && !separate) return waiting[i].future;
              return {'path': at};
            },
            convert: conv.convert,
            upload: () =>
                (bytes, _) async => String.fromCharCodes(bytes),
          ).registerRpc(rpc);
          expect(rpc.can['file.range'], 2);
          Future<void> read(int i) async {
            final reply = Completer<Map<String, Object?>>();
            rpc.handleCall({
              'id': '$i',
              'm': 'file.range',
              'p': {'sha': '$i', 'start': 4, 'length': 8, 'as': 'aac_256k'},
            }, reply.complete);
            final result = await reply.future;
            expect(result['ok'], isTrue, reason: '${result['err']}');
            expect(result['data'], {
              'handle': 'song$i',
              'start': 4,
              'length': 5,
              'total': 9,
            });
          }

          for (var i = 0; i < keep; i++) {
            await read(i);
          }
          final cold = read(keep);
          await ready.future;
          hot = true;
          await Future.wait([cold, for (var i = 0; i < keep; i++) read(i)]);
          expect(rpc.inFlightCount, 0);
          expect(made, [for (final f in songs) (f.path, 256)]);
          expect(
            conv.dir.listSync().map((e) => File(e.path).readAsStringSync()),
            unorderedEquals([for (var i = 1; i <= keep; i++) 'aac-song$i']),
          );
          for (var i = 0; i <= keep; i++) {
            expect(songs[i].readAsStringSync(), 'song$i');
          }
        });
      }
    }

    test(
      'after restart, file time then path break ties among old copies',
      () async {
        final first = converter(keep: 3);
        final old = [
          await first.convert(song.path, FormatProfile.aac192),
          await first.convert(song.path, FormatProfile.aac256),
        ]..sort();
        final newer = await first.convert(song.path, FormatProfile.high);
        File(newer).setLastModifiedSync(DateTime.utc(2025));
        final next = converter(keep: 3);
        final other = File('${dir.path}/other.m4a')
          ..writeAsStringSync('original');
        final added = await next.convert(other.path, FormatProfile.aac192);
        expect(
          next.dir.listSync().map((e) => e.path),
          unorderedEquals([old.last, newer, added]),
        );
        expect(other.readAsStringSync(), 'original');
      },
    );

    test(
      'a hit refreshes recency and a new AAC is readable across ranges',
      () async {
        final conv = converter();
        final first = await conv.convert(song.path, FormatProfile.high);
        final second = await conv.convert(song.path, FormatProfile.aac256);
        expect(await conv.convert(song.path, FormatProfile.high), first);
        // A coarse filesystem cannot distinguish the hit. The next encoder
        // output even predates both copies, as after a clock change.
        for (final path in [first, second]) {
          File(path).setLastModifiedSync(DateTime.utc(2025));
        }
        final svc = service(conv: conv);
        for (final start in [0, 3, 0]) {
          final part = await svc.range({
            'sha': 'aa',
            'start': start,
            'length': 3,
            'as': 'aac_192k',
          });
          expect(part, {
            'handle': start == 0 ? 'aac' : '192',
            'start': start,
            'length': 3,
            'total': 6,
          });
        }
        expect(File(first).readAsStringSync(), 'aac320');
        expect(File(second).existsSync(), isFalse);
        expect(conv.dir.listSync(), hasLength(2));
        expect(made.map((m) => m.$2), [320, 256, 192]);
        expect(song.readAsStringSync(), '0123456789');
      },
    );
  });
}
