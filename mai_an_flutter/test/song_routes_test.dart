import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/song_fork.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/player/autoplay.dart';
import 'package:mai_an_lab/player/computer_remote.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/player/song_routes.dart';
import 'package:mai_an_lab/stations/alternatives.dart';
import 'package:mai_an_lab/stations/station.dart';
import 'package:mai_an_lab/sync/routes_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

import 'fake_backend.dart';

Track _track(String path) => Track(
  id: path.hashCode,
  path: path,
  title: path.split('/').last,
  artist: 'Artist',
  album: 'Album',
  duration: 200,
  format: 'mp3',
);

class _Station implements StationHandle {
  _Station(String seed, this.used)
    : songs = [for (var i = 1; i <= 40; i++) '$seed+$i'];
  final List<String> songs;
  final Set<String> used;
  @override
  String? get flavour => 'Rock';
  @override
  List<String> take(int n) {
    final out = songs.where((p) => !used.contains(p)).take(n).toList();
    used.addAll(out);
    return out;
  }

  @override
  void exclude(Iterable<String> paths) => used.addAll(paths);
  @override
  void accept(String path) {}
  @override
  void reject(Iterable<String> paths) => used.addAll(paths);
  @override
  void forgive(Iterable<String> paths) {}
}

class _Library extends ChangeNotifier implements AutoPlayLibrary {
  /// The seeds stations were opened from.
  final opened = <String>[];

  /// No routes to be found.
  bool none = false;

  /// How often they were looked for.
  int asked = 0;
  @override
  bool get stationsAvailable => true;
  @override
  Future<bool> hasCurrentFeatures(String path) async => true;
  @override
  Future<List<String>> recentPaths(int limit) async => const [];
  @override
  Future<Map<String, Track>> tracksBrief(List<String> paths) async => {
    for (final p in paths) p: _track(p),
  };
  @override
  Future<StationHandle?> openStation(
    String seed, {
    required Set<String> avoid,
    required bool focused,
    required int maxPerArtist,
    required int maxPerAlbum,
    required int window,
  }) async {
    opened.add(seed);
    return _Station(seed, {...avoid});
  }

  @override
  Future<List<Alternative>> alternatives(
    String seed, {
    required Set<String> avoid,
  }) async {
    asked++;
    return [
      if (!none) ...[
        (label: 'Jazz', paths: [for (var i = 0; i < 5; i++) '/jazz/$seed/$i']),
        (
          label: 'Calmer',
          paths: [for (var i = 0; i < 5; i++) '/calm/$seed/$i'],
        ),
      ],
    ];
  }
}

void main() {
  late Directory dir;
  late FakeBackend backend;
  late _Library lib;
  late PlayerController p;
  late AutoPlay ap;
  late SongRoutes routes;

  Future<void> settle() async {
    for (var i = 0; i < 4; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await p.settled;
    }
  }

  Future<void> make() async {
    p = PlayerController(
      backend: backend = FakeBackend(),
      store: QueueStore(dir.path),
      prefs: Prefs(dir.path),
      libraryTracks: () async => [
        for (var i = 0; i < 30; i++) _track('/lib/$i'),
      ],
    );
    ap = p.autoplay = AutoPlay(player: p, library: lib);
    await p.init();
    routes = SongRoutes(p);
  }

  setUp(() async {
    SongRoutes.settle = Duration.zero;
    dir = Directory.systemTemp.createTempSync('song_routes');
    lib = _Library();
    await make();
  });
  tearDown(() async {
    SongRoutes.settle = const Duration(milliseconds: 700);
    routes.dispose();
    await p.flush();
    p.dispose();
    dir.deleteSync(recursive: true);
  });

  List<String> queue() => [for (final r in p.queue.entries) r.path];
  List<QueueEntry> rows() => p.queue.entries.toList();

  /// /a plays, then /b to /e.
  Future<void> play() async {
    p.setQueueEntries([
      for (final s in ['a', 'b', 'c', 'd', 'e'])
        QueueEntry.fromTrack(_track('/$s')),
    ]);
    await settle();
    expect(routes.routes, hasLength(2));
  }

  List<String> labels() => [for (final r in routes.routes) r.label];

  Future<String?> take(int i) async {
    // A road the listener knows is taken without looking.
    routes.pick(i);
    expect(routes.picked, routes.routes[i].known ? isNull : i);
    final said = routes.go(i);
    await settle();
    return said;
  }

  test('how it works is said once, until a road is looked at', () async {
    await play();
    expect(routes.hint, isTrue);
    routes.pick(0);
    expect(routes.hint, isFalse);
    p.next();
    await settle();
    expect(routes.routes, hasLength(2));
    expect(routes.hint, isFalse);
  });

  test('looking and cancelling change nothing', () async {
    await play();
    final before = rows();
    final ops = backend.ops.length;
    routes.pick(0);
    expect(routes.route?.label, 'Jazz');
    routes
      ..pick(1)
      ..cancel();
    await settle();
    expect(rows(), before);
    expect(backend.ops.length, ops);
    expect(ap.enabled, isFalse);
  });

  test('a route takes over after this song, which plays on', () async {
    await play();
    final playing = p.queue.current;
    final reloads = backend.ops.where((o) => o.startsWith('set')).length;
    expect(await take(0), 'Jazz after this song. Auto-Play is on.');
    expect(identical(p.queue.current, playing), isTrue);
    expect(queue().take(6), ['/a', for (var i = 0; i < 5; i++) '/jazz//a/$i']);
    expect(backend.rows.map((r) => r.path), queue(), reason: 'in the player');
    expect(
      backend.ops.where((o) => o.startsWith('set')).length,
      reloads,
      reason: 'spliced, not loaded again',
    );
    expect(ap.enabled, isTrue);
    expect(labels(), ['Calmer', 'My queue'], reason: 'both still there');
    expect(routes.canGoBack, isTrue);

    // It goes on in the new direction.
    for (var i = 0; i < 4; i++) {
      p.next();
      await settle();
    }
    expect(lib.opened.toSet(), {'/jazz//a/0'});
    expect(queue(), contains('/jazz//a/0+1'));
    expect(routes.routes, hasLength(2), reason: 'the next song has its own');
  });

  test('home is a road, and so is the route left for it', () async {
    await play();
    final before = rows();
    await take(0);
    expect(routes.routes.last.kind, WayKind.home);
    expect(routes.routes.last.songs.map((r) => r.path), ['/b', '/c', '/d']);
    expect(routes.mirrored, isFalse);

    // One tap, nothing to look at first.
    expect(routes.go(1), 'Your queue after this song. Auto-Play is off.');
    await settle();
    expect(rows(), before);
    expect(labels(), ['Jazz', 'Calmer'], reason: 'as it was');
    expect(routes.routes.first.kind, WayKind.left);

    // And forward again, onto the same songs.
    await take(0);
    expect(queue().take(6), ['/a', for (var i = 0; i < 5; i++) '/jazz//a/$i']);
    await take(0);
    expect(labels(), ['My queue', 'Jazz'], reason: 'neither is lost');
    expect(routes.turn?.main, 1);
    await take(0);
    expect(rows(), before);
    expect(labels(), ['Jazz', 'Calmer'], reason: 'the last one left is Calmer');
  });

  test('the route left stays on offer at the next songs, until something '
      'else is played', () async {
    await play();
    await take(0);
    routes.goBack();
    await settle();
    p.next();
    await settle();
    expect(p.currentPath, '/b');
    expect(labels(), ['Jazz', 'Calmer']);
    expect(routes.routes.first.kind, WayKind.left);
    expect(routes.routes.first.songs.first.path, '/jazz//a/0');
    p.setQueueEntries([
      for (final s in ['/x', '/y']) QueueEntry.fromTrack(_track(s)),
    ]);
    await settle();
    expect(routes.routes.map((r) => r.kind), [WayKind.offer, WayKind.offer]);
  });

  test('a song added on a route comes first on the road home', () async {
    await play();
    await take(0);
    p.queueNextEntry(QueueEntry.fromTrack(_track('/added')));
    await settle();
    expect(routes.routes.last.songs.map((r) => r.path), ['/added', '/b', '/c']);
  });

  test('a route with no more to offer still shows the way home', () async {
    lib.none = true;
    p.setQueueEntries([
      for (final s in ['a', 'b']) QueueEntry.fromTrack(_track('/$s')),
    ]);
    await settle();
    ap.takeRoute([
      for (var i = 0; i < 5; i++) QueueEntry.fromTrack(_track('/r/$i')),
    ], label: 'Rock');
    await settle();
    expect(labels(), ['My queue']);
    expect(routes.mirrored, isTrue, reason: 'on the right, as after a turn');
    p.next();
    await settle();
    expect(labels(), ['My queue']);
    expect(routes.looking, isFalse);
  });

  test('a handover to the computer takes the way back along', () async {
    final sent = <Map<String, Object?>>[];
    ComputerRemote remote() => ComputerRemote(
      p,
      link: () => (
        uid: 'studio',
        name: 'Studio',
        state: () async => {'open': true},
        choices: () async => const <String, Object?>{},
        send: (cmd) async => sent.add(cmd),
      ),
      phoneName: 'Pixel',
      every: const Duration(hours: 1),
    );
    Future<Object?> handed() async {
      final r = remote();
      expect(await r.handOver(), isNull);
      r.dispose();
      return sent.last['fork'];
    }

    await play();
    expect(await handed(), isNull, reason: 'on their own way');
    await take(0);
    p.queueNextEntry(QueueEntry.fromTrack(_track('/added')));
    await settle();
    final fork = await handed() as Map;
    final paths = sent.last['paths'] as List;
    expect(fork['on'], 'Jazz');
    expect(fork['home'], ['/b', '/c', '/d', '/e']);
    expect(paths[1], '/added');
    expect(fork['route'], [for (var k = 2; k < paths.length; k++) k]);
    expect(fork, isNot(contains('left')));
    routes.goBack();
    await settle();
    final home = await handed() as Map;
    expect(home.keys, ['left']);
    expect((home['left'] as Map)['label'], 'Jazz');
    expect((home['left'] as Map)['songs'], contains('/jazz//a/1'));
  });

  test('Back restores the exact rows, and Auto-Play as it was', () async {
    await play();
    final before = rows();
    await take(0);
    routes.goBack();
    await settle();
    expect(rows(), before);
    expect(backend.rows, before);
    expect(ap.enabled, isFalse);
    expect(ap.held, isEmpty);
    expect(routes.canGoBack, isFalse);
    expect(routes.routes, hasLength(2), reason: 'offered again');
  });

  test(
    'Back with Auto-Play on: its songs, its start and what it held',
    () async {
      await play();
      ap.setMode(true);
      await settle();
      final before = rows(), held = [...ap.held], anchor = ap.anchor;
      expect(held, hasLength(4));
      await take(1);
      expect(queue()[1], '/calm//a/0');
      routes.goBack();
      await settle();
      expect(rows(), before);
      expect(ap.held, held);
      expect(ap.anchor, anchor);
      expect(ap.enabled, isTrue);
    },
  );

  test('songs from "Play next" step aside too, and come back', () async {
    await play();
    p.queueNextEntry(QueueEntry.fromTrack(_track('/pick')));
    await settle();
    final before = rows();
    await take(0);
    expect(queue(), isNot(contains('/pick')));
    routes.goBack();
    await settle();
    expect(rows(), before);
  });

  test('songs heard meanwhile are not played again; added ones stay in '
      'front', () async {
    p.setQueueEntries([
      for (final s in ['/a', '/jazz//a/0', '/c'])
        QueueEntry.fromTrack(_track(s)),
    ]);
    await settle();
    await take(0);
    p.next();
    await settle();
    expect(p.currentPath, '/jazz//a/0');
    p.queueNextEntry(QueueEntry.fromTrack(_track('/added')));
    await settle();
    routes.goBack();
    await settle();
    expect(queue(), ['/a', '/jazz//a/0', '/added', '/c']);
    expect(p.currentPath, '/jazz//a/0');
  });

  test('turning twice keeps the first queue', () async {
    await play();
    final before = rows();
    await take(0);
    p.next();
    await settle();
    expect(labels(), ['Calmer', 'My queue']);
    await take(0);
    expect(queue().sublist(0, 3), ['/a', '/jazz//a/0', '/calm//jazz//a/0/0']);
    routes.goBack();
    await settle();
    expect(rows().skip(2), before.skip(1));
  });

  test('shuffled: off for the route, the whole library again after', () async {
    await play();
    await p.toggleShuffle();
    await settle();
    expect(p.queue.length, greaterThanOrEqualTo(30));
    expect(
      await take(0),
      'Jazz after this song. Shuffle is off. Auto-Play is on.',
    );
    expect(p.shuffle, isFalse);
    expect(backend.shuffleOn, isFalse);
    expect(queue().first, '/a');
    expect(p.queue.length, lessThan(12));
    routes.goBack();
    await settle();
    expect(p.shuffle, isTrue);
    expect(ap.enabled, isFalse);
    expect(p.queue.length, greaterThanOrEqualTo(30));
    // Shuffle off still leads to the queue from before all this.
    await p.toggleShuffle();
    await settle();
    expect(queue(), ['/a', '/b', '/c', '/d', '/e']);
  });

  test('the switches lead back as well', () async {
    await play();
    final before = rows();
    await take(0);
    ap.setMode(false);
    await settle();
    expect(rows(), before);
    expect(routes.canGoBack, isFalse);

    await p.toggleShuffle();
    await settle();
    await take(0);
    await p.toggleShuffle();
    await settle();
    expect(p.shuffle, isTrue);
    expect(p.queue.length, greaterThanOrEqualTo(30));
  });

  test('playing something else forgets the way back', () async {
    await play();
    await take(0);
    p.setQueueEntries([
      for (final s in ['/x', '/y']) QueueEntry.fromTrack(_track(s)),
    ]);
    await settle();
    expect(routes.canGoBack, isFalse);
  });

  test('tapping a later song of the route stays on it', () async {
    await play();
    await take(0);
    await p.selectQueueRow(3);
    await settle();
    expect(p.currentPath, '/jazz//a/2');
    expect(routes.canGoBack, isTrue);
  });

  test('the song ends while a route is looked at: the queue goes on', () async {
    await play();
    routes.pick(0);
    p.next();
    await settle();
    expect(routes.picked, isNull);
    expect(p.currentPath, '/b');
    expect(ap.enabled, isFalse);
    expect(routes.take(), isNull);
  });

  test('too close to the end nothing can be taken', () async {
    await play();
    routes.pick(0);
    backend
      ..position = const Duration(milliseconds: 198500)
      ..emit();
    final before = rows();
    expect(routes.take(), isNull);
    expect(routes.picked, isNull);
    routes.pick(1);
    expect(routes.picked, isNull);
    expect(rows(), before);
  });

  test('the queue changes while a route is looked at', () async {
    await play();
    routes.pick(0);
    p.removeAt(1);
    p.queueNextEntry(QueueEntry.fromTrack(_track('/new')));
    await settle();
    expect(routes.picked, 0);
    final before = rows();
    await take(0);
    expect(queue()[1], '/jazz//a/0');
    routes.goBack();
    await settle();
    expect(rows(), before);
  });

  test('Next at the same moment lands on the route', () async {
    await play();
    routes.pick(0);
    routes.take();
    p.next();
    await settle();
    expect(p.currentPath, '/jazz//a/0');
    expect(backend.rows.map((r) => r.path), queue());
  });

  test('a repeating song has no other ways', () async {
    await play();
    p.cycleRepeat();
    await settle();
    expect(routes.routes, isEmpty);
    p
      ..cycleRepeat()
      ..cycleRepeat();
    await settle();
    expect(routes.routes, hasLength(2));
  });

  test('the way back survives closing the app', () async {
    await play();
    await take(0);
    routes.dispose();
    await p.saveQueue();
    await p.flush();
    p.dispose();
    await make();
    ap.enabled = true; // as main.dart does from the settings
    await settle();
    expect(queue()[1], '/jazz//a/0');
    expect(routes.canGoBack, isTrue);
    expect(ap.back?.label, 'Jazz');
    routes.goBack();
    await settle();
    expect(queue(), ['/a', '/b', '/c', '/d', '/e']);
    expect(ap.enabled, isFalse);
  });

  group('from the computer', () {
    late RoutesRpc rpc;
    setUp(() => rpc = RoutesRpc(() => p));

    final moved = throwsA(
      isA<RpcException>().having((e) => e.message, 'message', contains('on')),
    );

    test('asks, takes and goes back', () async {
      await play();
      final before = rows();
      final r = await rpc.routes({'path': '/a'});
      final list = r['routes']! as List;
      expect([for (final x in list) (x as Map)['label']], ['Jazz', 'Calmer']);
      final songs = (list.first as Map)['songs'] as List;
      expect((songs.first as Map)['path'], '/jazz//a/0');
      expect((songs.first as Map)['dur'], 200000);

      final paths = [for (final s in songs) (s as Map)['path']];
      final done = await rpc.take({
        'from': '/a',
        'label': 'Jazz',
        'paths': paths,
      });
      await settle();
      expect(done['said'], 'Jazz after this song. Auto-Play is on.');
      expect(done['more'], isTrue);
      final fork = done['fork']! as Map;
      expect(fork['on'], 'Jazz');
      expect(fork['turns'], ap.turns);
      expect(
        [for (final s in fork['home'] as List) (s as Map)['path']],
        ['/b', '/c', '/d'],
      );
      expect(fork['left'], isNull);
      expect(queue().take(3), ['/a', '/jazz//a/0', '/jazz//a/1']);
      expect(routes.canGoBack, isTrue);
      expect(labels(), ['Calmer', 'My queue'], reason: 'the phone turns too');
      expect(routes.turn?.taken, 0);
      final home = rpc.back();
      await settle();
      expect(labels(), ['Jazz', 'Calmer']);
      expect(rows(), before);
      expect(home['said'], 'Your queue after this song. Auto-Play is off.');
      final now = home['fork']! as Map;
      expect(now['on'], isNull);
      expect(now['home'], isNull);
      expect((now['left'] as Map)['label'], 'Jazz');
      expect(((now['left'] as Map)['songs'] as List).length, greaterThan(1));
      expect(rpc.fork(), now);
      expect(rpc.back, throwsA(isA<RpcException>()));
    });

    test('offers what the phone offers, looked for once', () async {
      await play();
      final asked = lib.asked;
      final r = await rpc.routes({'path': '/a'});
      expect(
        [for (final x in r['routes']! as List) (x as Map)['label']],
        ['Jazz', 'Calmer'],
      );
      expect(lib.asked, asked, reason: 'the phone has found them already');
      expect((r['fork']! as Map)['turns'], 0);
    });

    test('not when the song moved on, repeats, or is nearly over', () async {
      await play();
      final before = rows();
      final f = {
        'from': '/z',
        'paths': ['/jazz//a/0'],
      };
      await expectLater(rpc.take(f), moved);
      f['from'] = '/a';
      backend
        ..position = const Duration(milliseconds: 198500)
        ..emit();
      await expectLater(rpc.take(f), moved);
      expect(rows(), before);
      backend
        ..position = Duration.zero
        ..emit();
      p.cycleRepeat();
      await settle();
      expect((await rpc.routes({'path': '/a'}))['routes'], isEmpty);
      await expectLater(rpc.take(f), moved);
    });

    test('for a song playing there, without what is queued there', () async {
      await play();
      expect((await rpc.routes({'path': '/x'}))['routes'], isEmpty);
      final r = await rpc.routes({'path': '/x', 'here': true});
      expect(r['routes'], hasLength(2));
    });
  });

  group('finding them', () {
    const families = [
      ['trip hop', 'electronic', 'downtempo'],
      ['jazz', 'nu jazz', 'fusion'],
      ['rock', 'indie rock', 'alternative rock'],
      ['house', 'deep house', 'techno'],
    ];

    /// An invented library: artists in families, every third also at home in
    /// the next one when [bridges].
    StationSource library({
      bool bridges = true,
      bool tags = true,
      int n = 600,
    }) {
      final r = math.Random(1);
      final rows = <StationRow>[];
      final meta = <String, ArtistMeta>{};
      for (var i = 0; i < n; i++) {
        final a = i % 40, f = families[a % 4];
        final path = '/m/$i';
        rows.add(
          StationRow(
            path: path,
            coords: Uint8List.sublistView(
              Float32List.fromList([
                for (var k = 0; k < 18; k++)
                  math.sin(a * 7.0 + k) + r.nextDouble(),
              ]),
            ),
            bpm: 70 + r.nextDouble() * 90,
            energy: .1 + .8 * r.nextDouble(),
            title: 'T$i',
            artist: 'Artist $a',
            album: 'Album ${i % 200}',
          ),
        );
        meta[path] = ArtistMeta(
          artist: 'Artist $a',
          genres: [
            if (tags) ...[
              f[0],
              f[1 + a % 2],
              if (bridges && a % 3 == 0) families[(a + 1) % 4][0],
            ],
          ],
        );
      }
      return StationSource.build(StationData(rows: rows, enrichment: meta));
    }

    Future<List<Alternative>> ask(
      StationSource src,
      String seed, [
      Set<String> avoid = const {},
    ]) => alternativesTo(
      src,
      seed,
      avoid: avoid,
      open: (path, avoid) => src.open(path, avoid: avoid, focused: true),
    );

    test('another genre, and another mood, five songs each', () async {
      final src = library();
      var genres = 0, moods = 0;
      for (var i = 0; i < 40; i++) {
        final seed = '/m/$i';
        final s = src.indexOf[seed]!;
        final found = await ask(src, seed);
        expect(found.length, lessThanOrEqualTo(2));
        final all = [for (final a in found) ...a.paths];
        expect(all.toSet(), hasLength(all.length));
        expect(all, isNot(contains(seed)));
        for (final a in found) {
          expect(a.paths, hasLength(5));
          final first = src.indexOf[a.paths.first]!;
          final change = src.energy[first] - src.energy[s];
          switch (a.label) {
            case 'Calmer':
              moods++;
              expect(change, lessThan(-.15));
            case 'More energy':
              moods++;
              expect(change, greaterThan(.15));
            default:
              genres++;
              final mine = src.graph.topTagsOf(src.graph.unitOf[s], limit: 3);
              expect(mine, isNot(contains(a.label)));
          }
        }
        expect(await ask(src, seed), hasLength(found.length));
      }
      expect(genres, greaterThan(10));
      expect(moods, greaterThan(20));
    });

    test('songs to avoid are not offered', () async {
      final src = library();
      final first = await ask(src, '/m/0');
      final gone = {for (final a in first) ...a.paths};
      final again = await ask(src, '/m/0', gone);
      expect({for (final a in again) ...a.paths}.intersection(gone), isEmpty);
    });

    test('nothing weak: no tags leaves only moods, a tiny library and an '
        'unknown song nothing', () async {
      for (final a in await ask(library(tags: false), '/m/0')) {
        expect(a.label, anyOf('Calmer', 'More energy'));
      }
      expect(await ask(library(n: 4), '/m/0'), isEmpty);
      expect(await ask(library(), '/other'), isEmpty);
    });
  });
}
