import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/player/playback_backend.dart' show Repeat;
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/sync/now_share.dart';
import 'package:mai_an_lab/sync/queue_share.dart';
import 'package:mai_an_lab/sync/rpc.dart';

QueueEntry _entry(String path, String title, {double duration = 180}) =>
    QueueEntry({
      'path': path,
      'track_title': title,
      'artist_name': 'Artist',
      'album_title': 'Album',
      'duration': duration,
    });

class _FakePlayer extends ChangeNotifier implements RemotePlayer {
  QueueEntry? track = _entry('/m/a.flac', 'Alpha', duration: 200);
  bool _playing = false;
  bool _shuffle = false;
  Repeat _repeat = Repeat.none;
  Duration _pos = Duration.zero;
  final ValueNotifier<Duration> _ticks = ValueNotifier(Duration.zero);

  bool _autoplay = false;
  String? _autoplayGenre;
  final double _loudnessBoost = 0.0;
  String? lastRadioPath;

  @override
  bool get autoplay => _autoplay;
  @override
  String? get autoplayGenre => _autoplayGenre;
  @override
  bool get onRoute => false;
  @override
  double get loudnessBoost => _loudnessBoost;
  @override
  void setAutoplay(bool on) {
    _autoplay = on;
    notifyListeners();
  }

  @override
  Future<bool> startRadio(String path) async {
    lastRadioPath = path;
    _autoplay = true;
    notifyListeners();
    return path.isNotEmpty && !path.contains('missing');
  }

  @override
  QueueEntry? get nowPlaying => track;
  @override
  bool get playing => _playing;
  @override
  bool get shuffle => _shuffle;
  @override
  Repeat get repeat => _repeat;
  @override
  Duration get position => _pos;
  @override
  Duration get duration => const Duration(seconds: 200);
  @override
  String? get art => null;
  @override
  ValueListenable<Duration> get positionTicks => _ticks;

  int nextCalls = 0;
  int prevCalls = 0;

  @override
  void play() {
    _playing = true;
    notifyListeners();
  }

  @override
  void pause() {
    _playing = false;
    notifyListeners();
  }

  @override
  void toggle() {
    _playing = !_playing;
    notifyListeners();
  }

  @override
  void next() => nextCalls++;

  @override
  void previous() => prevCalls++;

  @override
  void seek(Duration to) {
    _pos = to;
    _ticks.value = to;
    notifyListeners();
  }

  @override
  void toggleShuffle() {
    _shuffle = !_shuffle;
    notifyListeners();
  }

  @override
  void cycleRepeat() {
    _repeat = Repeat.values[(_repeat.index + 1) % Repeat.values.length];
    notifyListeners();
  }
}

class _FakeQueue extends ChangeNotifier implements RemoteQueue {
  _FakeQueue(this.rows);

  @override
  final List<QueueEntry> rows;
  @override
  int current = 0;
  @override
  bool shuffle = false;

  final Map<String, QueueEntry> library = {
    '/m/c.flac': _entry('/m/c.flac', 'Gamma'),
  };

  @override
  int get orderHash => 0;

  @override
  List<(int, QueueEntry)> upcoming() => [
    for (var i = current; i < rows.length; i++) (i, rows[i]),
  ];

  @override
  void playAt(int index) {
    current = index;
    notifyListeners();
  }

  @override
  void removeAt(int index) {
    rows.removeAt(index);
    notifyListeners();
  }

  @override
  void move(int from, int to) {
    final r = rows.removeAt(from);
    rows.insert(to, r);
    notifyListeners();
  }

  @override
  void insertNext(List<QueueEntry> add) {
    rows.insertAll(current + 1, add);
    notifyListeners();
  }

  @override
  void addLast(List<QueueEntry> add) {
    rows.addAll(add);
    notifyListeners();
  }

  @override
  void removeIndices(List<int> indices) {
    final sorted = indices.toList()..sort((a, b) => b.compareTo(a));
    for (final i in sorted) {
      rows.removeAt(i);
    }
    notifyListeners();
  }

  @override
  void replaceWith(List<QueueEntry> add, int start) {
    rows
      ..clear()
      ..addAll(add);
    current = start;
    notifyListeners();
  }

  @override
  Future<Map<String, QueueEntry>> lookup(List<String> paths) async => {
    for (final p in paths)
      if (library.containsKey(p)) p: library[p]!,
  };
}

void main() {
  group('RpcRegistry', () {
    test('advertises core methods and notifies on dynamic changes', () async {
      final changes = <Map<String, int>>[];
      final rpc = RpcRegistry(onMethodsChanged: changes.add);
      expect(rpc.can, {'audit.list': 1, 'rpc.methods': 1, 'ui.confirms': 1});

      rpc.register(
        RpcMethod(name: 'demo.ping', version: 2, handler: (_, _) => 'pong'),
      );
      expect(rpc.can['demo.ping'], 2);
      expect(changes.length, 1);

      rpc.unregister('demo.ping');
      expect(rpc.can.containsKey('demo.ping'), isFalse);
      expect(changes.length, 2);

      // ui.confirms returns canonical confirmation copy for the Mac UI.
      final sent = <Map<String, Object?>>[];
      rpc.handleCall({'t': 'call', 'id': 'cf1', 'm': 'ui.confirms'}, sent.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final confirms = ((sent.single['data'] as Map)['confirms'] as Map);
      expect(confirms.containsKey('playlist.delete'), isTrue);
      expect(confirms.containsKey('queue.clear_upcoming'), isTrue);
    });

    test('dispatches calls, validates params, and maps errors', () async {
      final rpc = RpcRegistry();
      rpc.register(
        RpcMethod(
          name: 'math.add',
          handler: (p, _) {
            final a = p['a'];
            final b = p['b'];
            if (a is! num || b is! num) {
              throw const RpcException(
                RpcException.badArgs,
                'Need numbers a and b',
              );
            }
            return {'sum': a + b};
          },
        ),
      );
      rpc.register(
        RpcMethod(name: 'boom', handler: (_, _) => throw StateError('kaboom')),
      );

      final sent = <Map<String, Object?>>[];
      Future<Map<String, Object?>> invoke(Map<String, Object?> frame) async {
        final before = sent.length;
        rpc.handleCall(frame, sent.add);
        for (var i = 0; i < 50 && sent.length == before; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return sent.last;
      }

      expect(
        await invoke({
          't': 'call',
          'id': 'r1',
          'm': 'math.add',
          'p': {'a': 2, 'b': 3},
        }),
        {
          't': 'result',
          'id': 'r1',
          'ok': true,
          'data': {'sum': 5},
        },
      );

      final bad = await invoke({
        't': 'call',
        'id': 'r2',
        'm': 'math.add',
        'p': {'a': 'nope'},
      });
      expect(bad['ok'], isFalse);
      expect((bad['err'] as Map)['code'], RpcException.badArgs);

      final missing = await invoke({'t': 'call', 'id': 'r3', 'm': 'nope'});
      expect((missing['err'] as Map)['code'], RpcException.notFound);

      final nonMap = await invoke({
        't': 'call',
        'id': 'r4',
        'm': 'math.add',
        'p': [1, 2],
      });
      expect((nonMap['err'] as Map)['code'], RpcException.badArgs);

      final err = await invoke({'t': 'call', 'id': 'r5', 'm': 'boom'});
      expect((err['err'] as Map)['code'], RpcException.internal);
    });

    test('streams call events and cancels in-flight calls once', () async {
      final rpc = RpcRegistry();
      final blocker = Completer<void>();
      var sawCancel = false;

      rpc.register(
        RpcMethod(
          name: 'search.slow',
          handler: (p, ctx) async {
            ctx.emit({'hit': 1});
            ctx.onCancel.then((_) => sawCancel = true);
            await blocker.future;
            ctx.emit({'hit': 2}); // suppressed after cancel
            return {'done': true};
          },
        ),
      );

      final sent = <Map<String, Object?>>[];
      rpc.handleCall({'t': 'call', 'id': 'r1', 'm': 'search.slow'}, sent.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sent, [
        {
          't': 'event',
          'sub': 'r1',
          'data': {'hit': 1},
        },
      ]);

      rpc.handleCancel({'t': 'cancel', 'id': 'r1'}, sent.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sawCancel, isTrue);
      expect(sent.last, {
        't': 'result',
        'id': 'r1',
        'ok': false,
        'err': {'code': RpcException.cancelled, 'message': 'Cancelled'},
      });

      // Completing the handler later must not emit a duplicate result or event.
      final countAfterCancel = sent.length;
      blocker.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(sent.length, countAfterCancel);
    });

    test(
      'long-lived subscriptions emit after result and stop on cancel',
      () async {
        final rpc = RpcRegistry();
        var cleanedUp = false;
        late RpcContext savedCtx;
        late String subId;

        rpc.register(
          RpcMethod(
            name: 'sub.open',
            handler: (_, ctx) {
              savedCtx = ctx;
              subId = ctx.subscribe(() => cleanedUp = true);
              return {'sub': subId};
            },
          ),
        );

        final sent = <Map<String, Object?>>[];
        rpc.handleCall({'t': 'call', 'id': 'r1', 'm': 'sub.open'}, sent.add);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(sent.single['ok'], isTrue);
        expect((sent.single['data'] as Map)['sub'], subId);

        savedCtx.emit({'n': 1}, sub: subId);
        expect(sent.last, {
          't': 'event',
          'sub': subId,
          'data': {'n': 1},
        });

        rpc.handleCancel({'t': 'cancel', 'id': subId}, sent.add);
        expect(cleanedUp, isTrue);
        final before = sent.length;
        savedCtx.emit({'n': 2}, sub: subId);
        expect(sent.length, before);
      },
    );

    test('cancelAll cleans up in-flight calls and subscriptions', () async {
      final rpc = RpcRegistry();
      var subCancelled = false;
      var callCancelled = false;
      final never = Completer<void>();

      rpc.register(
        RpcMethod(
          name: 'sub.start',
          handler: (_, ctx) {
            final sub = ctx.subscribe(() => subCancelled = true);
            return {'sub': sub};
          },
        ),
      );
      rpc.register(
        RpcMethod(
          name: 'hang',
          handler: (_, ctx) async {
            ctx.onCancel.then((_) => callCancelled = true);
            await never.future;
            return null;
          },
        ),
      );

      rpc.handleCall({'t': 'call', 'id': 's', 'm': 'sub.start'}, (_) {});
      rpc.handleCall({'t': 'call', 'id': 'h', 'm': 'hang'}, (_) {});
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(rpc.subscriptionCount, 1);
      expect(rpc.inFlightCount, 1);

      rpc.cancelAll();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(subCancelled, isTrue);
      expect(callCancelled, isTrue);
      expect(rpc.subscriptionCount, 0);
      expect(rpc.inFlightCount, 0);
    });
  });

  group('RemoteAuditLog', () {
    test('records mutating calls only, persists, and rotates', () async {
      final tmp = Directory.systemTemp.createTempSync('maian_audit_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final file = File('${tmp.path}/audit.jsonl');

      final log = RemoteAuditLog(file: file, maxEntries: 5);
      final rpc = RpcRegistry(audit: log);
      rpc.register(
        RpcMethod(
          name: 'secret.set',
          mutates: true,
          summarize: (p) => 'key=${p['key']}',
          handler: (_, _) => {'saved': true},
        ),
      );
      rpc.register(
        RpcMethod(name: 'read.only', mutates: false, handler: (_, _) => 42),
      );

      final sent = <Map<String, Object?>>[];
      for (var i = 0; i < 8; i++) {
        rpc.handleCall(
          {
            't': 'call',
            'id': 'm$i',
            'm': 'secret.set',
            'p': {'key': 'k$i', 'value': 'super-secret-$i'},
          },
          sent.add,
          device: 'MacBook',
        );
      }
      rpc.handleCall({'t': 'call', 'id': 'ro', 'm': 'read.only'}, sent.add);
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // Only the 5 most recent mutating calls survive; secret value never stored.
      expect(log.length, 5);
      expect(file.readAsStringSync(), isNot(contains('super-secret')));

      // Reload from disk.
      final reloaded = RemoteAuditLog(file: file, maxEntries: 5);
      expect(reloaded.length, 5);
      expect(reloaded.recent(limit: 2).first['summary'], 'key=k7');
      expect(reloaded.recent(limit: 2).last['summary'], 'key=k6');

      // audit.list RPC method exposes newest-first entries.
      sent.clear();
      rpc.handleCall({
        't': 'call',
        'id': 'a1',
        'm': 'audit.list',
        'p': {'limit': 2},
      }, sent.add);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final entries = ((sent.single['data'] as Map)['entries'] as List);
      expect(entries.length, 2);
      expect((entries.first as Map)['summary'], 'key=k7');
    });
  });

  group('NowShare & QueueShare RPC methods', () {
    test('player.* RPC controls player and logs audit entries', () async {
      final player = _FakePlayer();
      final share = NowShare(player);
      final rpc = RpcRegistry();
      share.registerRpc(rpc);

      final sent = <Map<String, Object?>>[];
      Future<Map<String, Object?>> call(
        String id,
        String method, [
        Map<String, Object?> p = const {},
      ]) async {
        final before = sent.length;
        rpc.handleCall({'t': 'call', 'id': id, 'm': method, 'p': p}, sent.add);
        for (var i = 0; i < 50 && sent.length == before; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return sent.last;
      }

      expect((await call('1', 'player.play'))['ok'], isTrue);
      expect(player.playing, isTrue);

      expect((await call('2', 'player.seek', {'ms': 42000}))['ok'], isTrue);
      expect(player.position, const Duration(seconds: 42));

      final badSeek = await call('3', 'player.seek', {'ms': -1});
      expect(badSeek['ok'], isFalse);
      expect((badSeek['err'] as Map)['code'], RpcException.badArgs);

      expect((await call('4', 'player.shuffle', {'on': true}))['ok'], isTrue);
      expect(player.shuffle, isTrue);

      expect((await call('5', 'player.repeat', {'mode': 'one'}))['ok'], isTrue);
      expect(player.repeat, Repeat.one);

      // Legacy cmd/ack still works.
      final ack = share.handle({'t': 'cmd', 'id': 'c1', 'op': 'pause'});
      expect(ack, {'t': 'ack', 'id': 'c1', 'ok': true});
      expect(player.playing, isFalse);

      expect(rpc.audit.length, 5);
    });

    test('queue.* RPC mutates queue and reports rev conflict', () async {
      final q = _FakeQueue([
        _entry('/m/a.flac', 'Alpha', duration: 100),
        _entry('/m/b.flac', 'Beta', duration: 100),
      ]);
      final share = QueueShare(q);
      final rpc = RpcRegistry();
      share.registerRpc(rpc);

      final sent = <Map<String, Object?>>[];
      Future<Map<String, Object?>> call(
        String id,
        String method, [
        Map<String, Object?> p = const {},
      ]) async {
        final before = sent.length;
        rpc.handleCall({'t': 'call', 'id': id, 'm': method, 'p': p}, sent.add);
        for (var i = 0; i < 50 && sent.length == before; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 5));
        }
        return sent.last;
      }

      final added = await call('1', 'queue.next', {
        'paths': ['/m/c.flac'],
      });
      expect(added['ok'], isTrue);
      final rev = (added['data'] as Map)['rev'] as int;
      expect(q.rows.map((r) => r.path), [
        '/m/a.flac',
        '/m/c.flac',
        '/m/b.flac',
      ]);

      // Stale rev with mismatched path returns structured conflict with rev.
      final stale = await call('2', 'queue.remove', {
        'index': 1,
        'rev': rev - 1,
        'path': '/m/wrong.flac',
      });
      expect(stale['ok'], isFalse);
      expect((stale['err'] as Map)['code'], RpcException.conflict);
      expect(((stale['err'] as Map)['details'] as Map)['rev'], rev);

      // Matching rev succeeds.
      final removed = await call('3', 'queue.remove', {
        'index': 1,
        'rev': rev,
        'path': '/m/c.flac',
      });
      expect(removed['ok'], isTrue);
      expect(q.rows.map((r) => r.path), ['/m/a.flac', '/m/b.flac']);
    });
  });
}
