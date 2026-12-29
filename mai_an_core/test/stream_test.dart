import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

// 5.0 D2.5/D2.6: the cache of streamed songs and the range reader, shared
// by the phone and the computer.

Uint8List bytesOf(int n, [int seed = 7]) =>
    Uint8List.fromList(List.generate(n, (i) => (i * seed + i ~/ 256) % 256));

String shaOf(List<int> b) => '${sha256.convert(b)}';

class _IndexRead implements File {
  _IndexRead(this.read);
  final Future<Uint8List> Function() read;
  @override
  Future<bool> exists() async => true;
  @override
  Future<Uint8List> readAsBytes() => read();
  @override
  Future<String> readAsString({Encoding encoding = utf8}) async =>
      encoding.decode(await readAsBytes());
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A device holding [file]: answers parts, counts them, and can stop
/// answering after [failAfter] requests.
class FakeHolder {
  FakeHolder(this.file, {this.failAfter});
  final Uint8List file;
  int? failAfter;
  final asked = <(int, int)>[];

  Future<({Uint8List bytes, int total})> fetch(int start, int length) async {
    if (failAfter != null && asked.length >= failAfter!) {
      throw const SocketException('gone');
    }
    asked.add((start, length));
    final end = (start + length).clamp(0, file.length);
    return (bytes: Uint8List.sublistView(file, start, end), total: file.length);
  }
}

SongCopy copy({
  required int file,
  required String device,
  String name = '',
  String codec = 'flac',
  int? bitDepth,
  int? sampleRate,
  int? bitrate,
  int? size,
  String? sha,
  bool here = false,
  String path = '/m/a.flac',
}) => SongCopy.fromRow({
  'id': file,
  'song_id': 1,
  'dev': device,
  'device_name': name,
  'path': path,
  'location': 'Music',
  'kind': here ? 'phone' : 'folder',
  'root': null,
  'loc_uid': 'loc-$device',
  'codec': codec,
  'bitrate': bitrate,
  'sample_rate': sampleRate,
  'bit_depth': bitDepth,
  'size': size,
  'duration': 200.0,
  'sha256': sha,
}, here: here ? device : 'phone');

Future<List<int>> collect(Stream<List<int>> s) async => [
  for (final c in await s.toList()) ...c,
];

void main() {
  late Directory dir;
  late StreamCache cache;
  var clock = 1000;

  setUp(() {
    SongStream.retryPauses = const [Duration.zero, Duration.zero];
    LinkPace.forget();
    dir = Directory.systemTemp.createTempSync('mai_an_stream');
    clock = 1000;
    cache = StreamCache(Directory('${dir.path}/cache'), now: () => clock);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  group('the cache', () {
    test(
      'parts written out of order are held, merged and read back; a '
      'whole file is checked against its hash and survives a restart',
      () async {
        final file = bytesOf(10000);
        final e = await cache.open('k', total: 10000, sha: shaOf(file));
        await e.write(6000, file.sublist(6000, 8000));
        await e.write(0, file.sublist(0, 3000));
        expect(e.heldUntil(100), 3000);
        expect(e.heldUntil(3000), isNull);
        expect(e.nextHeld(3000), 6000);
        expect(e.nextHeld(8000), 10000);
        expect(await e.finish(), isFalse, reason: 'not whole yet');
        await e.write(3000, file.sublist(3000, 6000));
        await e.write(8000, file.sublist(8000));
        expect(e.have, [(0, 10000)]);
        expect(await e.read(2990, 3010), file.sublist(2990, 3010));
        expect(await e.finish(), isTrue);
        expect(e.done, isTrue);

        final again = StreamCache(Directory('${dir.path}/cache'));
        final f = await again.finished('k');
        expect(f, isNotNull);
        expect(await f!.readAsBytes(), file);
      },
    );

    test('a whole file that doesn\'t match its hash is thrown away', () async {
      final file = bytesOf(4000);
      final e = await cache.open(
        'bad',
        total: 4000,
        sha: shaOf(bytesOf(4000, 3)),
      );
      await e.write(0, file);
      expect(await e.finish(), isFalse);
      expect(await cache.find('bad'), isNull);
      expect(File('${dir.path}/cache/bad.data').existsSync(), isFalse);
    });

    test('over the limit the one played longest ago goes, never one in use; '
        'Clear empties all but what is in use', () async {
      for (final (i, k) in ['old', 'mid', 'new'].indexed) {
        clock = 1000 + i;
        final e = await cache.open(k, total: 1000);
        await e.write(0, bytesOf(1000));
      }
      cache.busy.add('old');
      expect(await cache.usage(), 3000);
      expect(await cache.trim(2000), 1000);
      expect(await cache.find('mid'), isNull, reason: 'old is in use');
      expect(await cache.find('old'), isNotNull);
      expect(await cache.clear(), 1000);
      expect(await cache.find('new'), isNull);
      expect(await cache.usage(), 1000, reason: 'old is still in use');
    });

    test(
      'a file of another size or hash under the same name starts over',
      () async {
        final e = await cache.open('k', total: 100);
        await e.write(0, bytesOf(100));
        final f = await cache.open('k', total: 200);
        expect(f.have, isEmpty);
        expect(f.total, 200);
      },
    );
  });

  group('a song streamed', () {
    test('plays as it arrives: the part asked for first, a seek ahead '
        'fetched where it lands, the rest from the cache', () async {
      final file = bytesOf(5000);
      final mac = FakeHolder(file);
      final s = await SongStream.open(
        cache,
        shaOf(file),
        sha: shaOf(file),
        sources: [RangeSource('mac', 'Studio Mac', mac.fetch)],
        chunk: 1000,
      );
      expect(s.total, 5000);
      expect(mac.asked, [(0, 1000)], reason: 'the first part tells the size');
      // A seek ahead: only what is needed from there.
      expect(await collect(s.read(3500, 4200)), file.sublist(3500, 4200));
      expect(mac.asked.last, (3500, 1000));
      // Back to the start: from the cache, no request.
      mac.asked.clear();
      expect(await collect(s.read(0, 800)), file.sublist(0, 800));
      expect(mac.asked, isEmpty);
      // The whole file: only the gaps are fetched, then it is checked.
      expect(await collect(s.read(0, 5000)), file);
      expect(mac.asked, [(1000, 1000), (2000, 1000), (3000, 500), (4500, 500)]);
      expect(s.done, isTrue);
    });

    test('5.1 N2: a link that drops for a moment is asked again, not '
        'passed over', () async {
      final file = bytesOf(4000);
      final mac = FakeHolder(file);
      final box = FakeHolder(file);
      var calls = 0;
      final s = await SongStream.open(
        cache,
        shaOf(file),
        sha: shaOf(file),
        sources: [
          RangeSource('mac', 'Studio Mac', (start, length) {
            // The third request finds the link gone, once.
            if (++calls == 3) throw const SocketException('reset');
            return mac.fetch(start, length);
          }),
          RangeSource('box', 'box', box.fetch),
        ],
        chunk: 1000,
      );
      expect(await collect(s.read(0, 4000)), file);
      expect(calls, 5);
      expect(box.asked, isEmpty);
      expect(s.from?.name, 'Studio Mac');
      expect(s.lastError, contains('reset'));
      expect(s.done, isTrue);
    });

    test('when its device drops mid-song, another copy with the same hash '
        'carries on from the same byte', () async {
      final file = bytesOf(4000);
      final mac = FakeHolder(file, failAfter: 2);
      final box = FakeHolder(file);
      final s = await SongStream.open(
        cache,
        shaOf(file),
        sha: shaOf(file),
        sources: [
          RangeSource('mac', 'Studio Mac', mac.fetch),
          RangeSource('box', 'box', box.fetch),
        ],
        chunk: 1000,
      );
      expect(await collect(s.read(0, 4000)), file);
      expect(mac.asked, [(0, 1000), (1000, 1000)]);
      expect(box.asked.first, (2000, 1000));
      expect(s.from?.name, 'box');
      expect(s.lastError, contains('gone'));
      expect(s.done, isTrue);
    });

    test('5.3: on a weak link the parts get smaller, and what came is '
        'kept', () async {
      final file = bytesOf(300 << 10);
      final asked = <(int, int)>[];
      final s = await SongStream.open(
        cache,
        'weak',
        sources: [
          RangeSource('pixel', 'Pixel 8', (start, length) async {
            asked.add((start, length));
            // Nothing over 40 KB makes it in the time allowed.
            if (length > 40 << 10) {
              throw const PartTimedOut('The phone did not answer');
            }
            return (
              bytes: Uint8List.sublistView(file, start, start + length),
              total: file.length,
            );
          }),
        ],
      );
      expect(asked, [(0, 128 << 10), (0, 32 << 10)]);
      expect(LinkPace.of('pixel').part, greaterThanOrEqualTo(32 << 10));
      expect(await collect(s.read(0, file.length)), file);
      expect(s.done, isTrue);
      // No byte that arrived was asked for again.
      final got = [
        for (final a in asked)
          if (a.$2 <= 40 << 10) a.$1,
      ];
      expect(got.toSet(), hasLength(got.length));
    });

    test('5.3: a link too weak for any part says so, and whether it is '
        'direct', () async {
      Future<void> fails(String device, bool direct, String words) =>
          expectLater(
            SongStream.open(
              cache,
              device,
              sources: [
                RangeSource(
                  device,
                  'Pixel 8',
                  (_, _) => throw const PartTimedOut('No answer'),
                  direct: direct,
                ),
              ],
            ),
            throwsA(
              isA<StreamFailed>().having((e) => e.message, 'message', words),
            ),
          );
      const end =
          'to Pixel 8, but the connection is weak: the song didn\'t '
          'arrive in time';
      await fails('a', true, 'Connected directly $end');
      await fails('b', false, 'Connected $end');
    });

    test('a copy of another size is passed over; with no source left it '
        'says so', () async {
      final file = bytesOf(3000);
      final other = FakeHolder(bytesOf(2500));
      final s = await SongStream.open(
        cache,
        'k',
        sources: [
          RangeSource(
            'mac',
            'Studio Mac',
            FakeHolder(file, failAfter: 1).fetch,
          ),
          RangeSource('box', 'box', other.fetch),
        ],
        chunk: 1000,
      );
      await expectLater(
        collect(s.read(0, 3000)),
        throwsA(
          isA<StreamFailed>().having(
            (e) => e.message,
            'message',
            contains('box has a different file'),
          ),
        ),
      );
    });

    test(
      'fill fetches what is missing ahead of its turn and can stop',
      () async {
        final file = bytesOf(3000);
        final mac = FakeHolder(file);
        final s = await SongStream.open(
          cache,
          shaOf(file),
          sha: shaOf(file),
          sources: [RangeSource('mac', 'Studio Mac', mac.fetch)],
          chunk: 1000,
        );
        var n = 0;
        expect(await s.fill(stop: () => ++n > 1), isFalse);
        expect(await s.fill(), isTrue);
        expect(await (await cache.finished(shaOf(file)))!.readAsBytes(), file);
      },
    );
  });

  test('a file is cached under its hash, else its location and path', () {
    expect(streamKey(copy(file: 1, device: 'mac', sha: 'aa')), 'aa');
    final c = copy(file: 9, device: 'mac', sha: null);
    expect(streamKey(c), startsWith('f'));
    expect(
      streamKey(c),
      isNot(streamKey(copy(file: 9, device: 'mac', path: '/b'))),
    );
  });

  test('keep on this device from the cache (5.0 D2.8)', () async {
    final cat = Catalogue(sqlite3.openInMemory());
    final here = cat.ensureLocation(
      uid: 'm1',
      kind: 'folder',
      name: 'Received',
      root: '${dir.path}/Received',
    );
    final far = cat.ensureLocation(
      uid: 'studio-loc',
      kind: 'folder',
      name: 'M',
    );
    final song = cat
        .addFile(
          far,
          'Björk/Post/Isobel.flac',
          tags: const {'title': 'Isobel', 'artist': 'Björk', 'album': 'Post'},
          facts: const FileFacts(codec: 'flac', duration: 200),
        )
        .songId;
    final uid = cat.song(song)!['uid']! as String;
    final file = bytesOf(5000);
    final c = copy(
      file: 9,
      device: 'studio',
      sha: shaOf(file),
      path: 'Björk/Post/Isobel.flac',
    );
    final elsewhere = copy(file: 8, device: 'box', path: '/x/Isobel.mp3');

    // Nothing cached: nothing to keep.
    expect(await cachedCopy(cache, [elsewhere, c]), isNull);
    final s = await SongStream.open(
      cache,
      streamKey(c),
      sha: c.sha,
      sources: [RangeSource('studio', 'Studio', FakeHolder(file).fetch)],
      chunk: 1000,
    );
    expect(await s.fill(), isTrue);
    final got = await cachedCopy(cache, [elsewhere, c]);
    expect(got!.copy, same(c));

    final folder = '${dir.path}/Received/Björk/Post';
    Directory(folder).createSync(recursive: true);
    File('$folder/Isobel.flac').writeAsStringSync('another song');
    final dest = freeNameFor(folder, c);
    expect(dest, '$folder/Isobel (2).flac', reason: 'never over another file');

    final id = await keepFromCache(
      cat,
      cache,
      c,
      songUid: uid,
      locationId: here,
      rel: 'Björk/Post/Isobel (2).flac',
      dest: dest,
    );
    expect(id, isNotNull);
    expect(File(dest).readAsBytesSync(), file);
    expect(await cache.finished(streamKey(c)), isNull, reason: 'moved out');
    final row = cat.db.select(
      'SELECT song_id, sha256, size, codec FROM files WHERE id = ?',
      [id],
    ).single;
    expect(row['song_id'], song, reason: 'joined to its song at once');
    expect(row['sha256'], shaOf(file), reason: 'its checked hash');
    expect(row['size'], 5000);
    expect(row['codec'], 'flac');
    // Asked again: it's gone from the cache.
    expect(
      await keepFromCache(
        cat,
        cache,
        c,
        songUid: uid,
        locationId: here,
        rel: 'x.flac',
        dest: '$folder/x.flac',
      ),
      isNull,
    );

    // Playing now: copied, so it keeps playing from the cache.
    final c2 = copy(file: 10, device: 'studio', sha: shaOf(bytesOf(3000, 3)));
    await (await SongStream.open(
      cache,
      streamKey(c2),
      sha: c2.sha,
      sources: [
        RangeSource('studio', 'Studio', FakeHolder(bytesOf(3000, 3)).fetch),
      ],
      chunk: 1000,
    )).fill();
    cache.busy.add(streamKey(c2));
    expect(await cache.take(streamKey(c2), '$folder/a.flac'), isNotNull);
    expect(await cache.finished(streamKey(c2)), isNotNull);
  });

  test(
    'cache usage counts older entries and follows sparse writes and Clear',
    () async {
      final onDisk = await cache.open('old', total: 1024);
      await onDisk.write(100, [1, 2]);
      final reopened = StreamCache(cache.dir);
      expect(reopened.knownUsage, isNull);
      expect(await reopened.usage(), 2);
      expect(reopened.knownUsage, 2);
      final old = (await reopened.find('old'))!;
      await old.write(101, [2, 3, 4]);
      expect(await reopened.usage(), 4);
      final next = await reopened.open('new', total: 1);
      await next.write(0, [0]);
      expect(await reopened.usage(), 5);
      reopened.busy.add('old');
      expect(await reopened.clear(), 1);
      expect(reopened.knownUsage, 4);
    },
  );

  test(
    'a cache usage scan preserves a song whose index cannot be read',
    () async {
      final old = await cache.open('old', total: 3);
      await old.write(0, [1, 2, 3]);
      final reopened = StreamCache(cache.dir);
      final index = '${cache.dir.path}/old.json';
      final parent = Zone.current;
      var failNextRead = true;
      await IOOverrides.runZoned(
        () =>
            expectLater(reopened.usage(), throwsA(isA<FileSystemException>())),
        createFile: (path) {
          if (path == index && failNextRead) {
            failNextRead = false;
            return _IndexRead(
              () async => throw const FileSystemException('Index unavailable'),
            );
          }
          return parent.run(() => File(path));
        },
      );
      expect(await reopened.usage(), 3);
      expect(await old.data.readAsBytes(), [1, 2, 3]);
    },
  );

  // The Companion's player reads the index itself, whenever it needs to know
  // whether a song is whole here.
  test(
    'a song that is whole reads as whole while its index is saved',
    () async {
      final song = await cache.open('song', total: 3);
      await song.write(0, [1, 2, 3]);
      expect(await song.finish(), isTrue);
      final index = File('${cache.dir.path}/song.json');
      var saving = true, reads = 0;
      final saves = () async {
        for (var i = 0; i < 200; i++) {
          await song.touch();
        }
        saving = false;
      }();
      while (saving) {
        final text = index.readAsStringSync();
        expect(text, contains('"done":true'), reason: 'read ${reads + 1}');
        reads++;
        await Future<void>.delayed(Duration.zero);
      }
      await saves;
      expect(reads, greaterThan(100));
      final left = cache.dir.listSync().map((f) => f.uri.pathSegments.last);
      expect(left, unorderedEquals(['song.json', 'song.data']));
    },
  );

  test('a song cleared just after it started does not come back', () async {
    for (var i = 0; i < 50; i++) {
      final song = await cache.open('song', total: 3);
      await song.write(0, [1, 2, 3]);
      expect(await song.finish(), isTrue);
      final started = song.touch();
      if (i.isOdd) await Future<void>.delayed(Duration.zero);
      expect(await cache.clear(), 3);
      final late = song.touch();
      await (started, late).wait;
      expect(cache.dir.listSync(), isEmpty, reason: 'time ${i + 1}');
    }
  });

  test('playback and prefetch share a newly created cache entry', () async {
    final handles = await Future.wait([
      cache.open('fresh', total: 4),
      cache.open('fresh', total: 4),
    ]);
    await handles.first.write(0, [1]);
    await handles.last.write(1, [2]);
    expect(await cache.usage(), 2);
    expect(await StreamCache(cache.dir).usage(), 2);
  });

  test('a cache usage scan shares an entry opened during its read', () async {
    final old = await cache.open('old', total: 10);
    await old.write(0, [1]);
    final index = File('${cache.dir.path}/old.json');
    final onDisk = await index.readAsBytes();
    final reading = Completer<void>(), resume = Completer<void>();
    final reopened = StreamCache(cache.dir);
    final parent = Zone.current;
    final count = IOOverrides.runZoned(
      reopened.usage,
      createFile: (path) {
        if (path != index.path) return parent.run(() => File(path));
        return _IndexRead(() async {
          reading.complete();
          await resume.future;
          return onDisk;
        });
      },
    );
    await reading.future;
    final playing = await reopened.open('old', total: 10);
    try {
      await playing.write(1, [2, 3]);
    } finally {
      resume.complete();
    }
    expect(await count, 3);
    expect(await reopened.find('old'), same(playing));
  });

  group('current-song read-ahead', () {
    test(
      'starts with one chunk, fills only the target and shares it with the player',
      () async {
        final file = bytesOf(10000), holder = FakeHolder(file);
        final blocked = Completer<void>(), started = Completer<void>();
        final stream = await SongStream.open(
          cache,
          'ahead',
          chunk: 1000,
          durationSeconds: 40,
          readAheadSeconds: 8,
          sources: [
            RangeSource('mac', 'Mac', (start, length) async {
              if (start == 1000 && !started.isCompleted) {
                started.complete();
                await blocked.future;
              }
              return holder.fetch(start, length);
            }),
          ],
        );
        expect(holder.asked, [(0, 1000)]);
        expect(await collect(stream.read(0, 1000)), file.sublist(0, 1000));
        await started.future;
        blocked.complete();
        await Future<void>.delayed(Duration.zero);
        expect(holder.asked, [(0, 1000), (1000, 1000), (2000, 1000)]);
        expect(
          await collect(stream.read(1000, 2000)),
          file.sublist(1000, 2000),
        );
        expect(holder.asked.where((r) => r.$1 == 1000), hasLength(1));
        stream.stopReadAhead();
      },
    );
    test(
      'a player shares a pending range and stopping cancels further work',
      () async {
        final file = bytesOf(10000), holder = FakeHolder(file);
        final waiting = Completer<void>(), release = Completer<void>();
        final asked = <int>[];
        final stream = await SongStream.open(
          cache,
          'pending',
          chunk: 1000,
          durationSeconds: 40,
          readAheadSeconds: 8,
          sources: [
            RangeSource('mac', 'Mac', (start, length) async {
              asked.add(start);
              if (start == 1000) {
                if (!waiting.isCompleted) waiting.complete();
                await release.future;
              }
              return holder.fetch(start, length);
            }),
          ],
        );
        await collect(stream.read(0, 1000));
        await waiting.future;
        final read = collect(stream.read(1000, 2000));
        await Future<void>.delayed(Duration.zero);
        stream.stopReadAhead();
        release.complete();
        expect(await read, file.sublist(1000, 2000));
        expect(asked, [0, 1000]);
      },
    );
    test(
      'a seek plays while the old speculative range is still blocked',
      () async {
        final file = bytesOf(10000), asked = <int>[];
        final blocked = Completer<void>(), started = Completer<void>();
        final stream = await SongStream.open(
          cache,
          'seek',
          chunk: 1000,
          durationSeconds: 40,
          readAheadSeconds: 8,
          sources: [
            RangeSource('mac', 'Mac', (start, length) async {
              asked.add(start);
              if (start == 1000) {
                started.complete();
                await blocked.future;
              }
              return (
                bytes: Uint8List.sublistView(file, start, start + length),
                total: file.length,
              );
            }),
          ],
        );
        await collect(stream.read(0, 1000));
        await started.future;
        expect(
          await collect(stream.read(7000, 8000)),
          file.sublist(7000, 8000),
        );
        expect(asked, [0, 1000, 7000]);
        blocked.complete();
        await Future<void>.delayed(Duration.zero);
        expect(asked, [0, 1000, 7000, 8000, 9000]);
        stream.stopReadAhead();
      },
    );
    test(
      'a speculative fault leaves the holder available for playback',
      () async {
        final file = bytesOf(3000);
        var calls = 0;
        final stream = await SongStream.open(
          cache,
          'retry',
          chunk: 1000,
          durationSeconds: 3,
          readAheadSeconds: 8,
          sources: [
            RangeSource('mac', 'Mac', (start, length) async {
              if (start == 1000 && calls++ == 0) {
                throw const SocketException('transient');
              }
              return (
                bytes: Uint8List.sublistView(file, start, start + length),
                total: file.length,
              );
            }),
          ],
        );
        await collect(stream.read(0, 1000));
        expect(await collect(stream.read(1000, 3000)), file.sublist(1000));
        expect(calls, 2);
        expect(stream.done, isTrue);
      },
    );
  });

  group('the rest of the song playing, in one go', () {
    final file = bytesOf(1000000);
    late FakeHolder mac;
    RangeSource from(
      FakeHolder h, {
      Future<void> Function(int start)? before,
      String device = 'mac',
    }) => RangeSource(device, device, (start, length) async {
      await before?.call(start);
      return h.fetch(start, length);
    });
    Future<SongStream> open(List<RangeSource> sources, {String? sha}) =>
        SongStream.open(
          cache,
          'k',
          sources: sources,
          chunk: 100000,
          durationSeconds: 1000,
          readAheadSeconds: 90,
          sha: sha ?? shaOf(file),
        );
    setUp(() => mac = FakeHolder(file));

    test('comes while it is played, no byte twice', () async {
      final s = await open([
        from(mac, before: (_) => Future<void>.delayed(Duration.zero)),
      ]);
      final rest = s.fetchRest();
      expect(await collect(s.read(0, file.length)), file);
      expect(await rest, isTrue);
      expect(s.done, isTrue);
      expect(s.fetched, file.length);
    });

    test('from where the player is on, then what is before', () async {
      final s = await open([from(mac)]);
      final read = StreamIterator(s.read(600000, file.length));
      await read.moveNext();
      mac.asked.clear();
      expect(await s.fetchRest(), isTrue);
      final starts = [for (final (at, _) in mac.asked) at];
      final back = starts.indexWhere((at) => at < 600000);
      expect(back, greaterThan(0));
      expect(starts.skip(back).every((at) => at < 600000), isTrue);
      await read.cancel();
      expect(await collect(s.read(0, file.length)), file);
    });

    test('a part that fails ends it; the song plays on from the same '
        'device', () async {
      var down = false;
      final other = FakeHolder(file);
      final s = await open([
        from(
          mac,
          before: (_) async {
            if (down) throw const SocketException('gone');
          },
        ),
        from(other, device: 'other'),
      ]);
      down = true;
      expect(await s.fetchRest(), isFalse);
      down = false;
      expect(await collect(s.read(0, file.length)), file);
      expect(other.asked, isEmpty);
    });

    test('stops when told, and says when the file is another one', () async {
      final s = await open([from(mac)], sha: 'not this');
      var bad = 0;
      expect(await s.fetchRest(stop: () => true, onBad: () => bad++), isFalse);
      expect(bad, 0);
      expect(await s.fetchRest(onBad: () => bad++), isFalse);
      expect(bad, 1);
    });
  });

  group('stream activity (D2.10)', () {
    test('records song, endpoints, rate over a sliding window and expiry', () {
      var now = 10000;
      final act = StreamActivity(
        window: const Duration(seconds: 5),
        hold: const Duration(seconds: 15),
        now: () => now,
      );
      expect(act.active(), isEmpty);

      // Single chunk: 500 KB in 250 ms -> 2 MB/s.
      act.record(
        id: 'in:k1',
        song: 'Jóga',
        artist: 'Björk',
        from: 'Server',
        to: 'Studio Mac',
        format: 'FLAC 24/96',
        bytes: 500000,
        total: 4000000,
        durationMs: 250,
      );
      var list = act.active();
      expect(list, hasLength(1));
      expect(list.first.song, 'Jóga');
      expect(list.first.artist, 'Björk');
      expect(list.first.from, 'Server');
      expect(list.first.to, 'Studio Mac');
      expect(list.first.format, 'FLAC 24/96');
      expect(list.first.bytes, 500000);
      expect(list.first.total, 4000000);
      expect(list.first.rate, 2000000);

      // Round-trips JSON cleanly.
      final rt = ActiveStream.fromJson(list.first.toJson());
      expect(rt.song, 'Jóga');
      expect(rt.from, 'Server');
      expect(rt.to, 'Studio Mac');
      expect(rt.rate, 2000000);

      // Second chunk 1 s later: 1,000,000 bytes over 1.25 s -> 800,000 B/s.
      now += 1000;
      act.record(
        id: 'in:k1',
        song: 'Jóga',
        from: 'Backup Mac',
        to: 'Studio Mac',
        bytes: 500000,
        durationMs: 200,
      );
      list = act.active();
      expect(list.first.bytes, 1000000);
      expect(list.first.from, 'Backup Mac', reason: 'follows failover');
      expect(list.first.rate, 800000);

      // Stays visible during hold, drops after hold passes.
      now += 14000;
      expect(act.active().single.rate, 0);
      now += 2000;
      expect(act.active(), isEmpty);
    });

    test(
      'SongStream.onFetched fires only for network fetches, not cache',
      () async {
        final file = bytesOf(2500);
        final h = FakeHolder(file);
        final seen = <(int, String, int)>[];
        final st = await SongStream.open(
          cache,
          'act-k',
          sha: shaOf(file),
          sources: [RangeSource('srv', 'Server', h.fetch)],
          chunk: 1000,
          onFetched: (bytes, _, from, total) =>
              seen.add((bytes, from.name, total)),
        );
        expect(seen, [(1000, 'Server', 2500)]);
        expect(await collect(st.read(0, 2500)), file);
        expect(seen, [
          (1000, 'Server', 2500),
          (1000, 'Server', 2500),
          (500, 'Server', 2500),
        ]);
        // Reading again hits the cache: no new fetch events.
        seen.clear();
        expect(await collect(st.read(0, 2500)), file);
        expect(seen, isEmpty);
      },
    );
  });
}
