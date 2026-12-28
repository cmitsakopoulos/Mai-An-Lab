// Companion v3 step 4: the play queue shared with the Mac over the live
// link, and the Mac's queue edits applied (or refused) here.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/player/play_queue.dart';
import 'package:mai_an_lab/player/queue_entry.dart';
import 'package:mai_an_lab/sync/queue_share.dart';

QueueEntry _row(String name, {bool autoplay = false}) => QueueEntry({
  'path': '/m/$name.flac',
  'track_title': name,
  'artist_name': 'Artist $name',
  'album_title': 'Album',
  'duration': 200.5,
  if (autoplay) kAutoplay: true,
});

/// A real [PlayQueue] behind the interface, so the edits behave as the
/// player's do.
class _Queue extends ChangeNotifier implements RemoteQueue {
  final q = PlayQueue();
  List<int> order = const [];
  final library = <String>{'/m/x.flac', '/m/y.flac'};
  final calls = <String>[];

  void set(List<QueueEntry> rows, [int start = 0]) {
    q.set(rows, start);
    notifyListeners();
  }

  @override
  List<QueueEntry> get rows => q.entries;
  @override
  int get current => q.currentIndex;
  @override
  bool get shuffle => q.shuffle;
  @override
  List<(int, QueueEntry)> upcoming() =>
      q.isEmpty ? const [] : q.upcoming(order);
  @override
  int get orderHash => q.shuffle ? Object.hashAll(order) : 0;
  @override
  int turns = 0;
  @override
  void playAt(int index) {
    calls.add('play $index');
    q.currentIndex = index;
    notifyListeners();
  }

  @override
  void removeAt(int index) {
    q.removeAt(index);
    notifyListeners();
  }

  @override
  void move(int from, int to) {
    q.move(from, to);
    notifyListeners();
  }

  @override
  void insertNext(List<QueueEntry> rows) {
    q.insertAfterCurrent([for (final r in rows) r.asQueued()]);
    notifyListeners();
  }

  @override
  void addLast(List<QueueEntry> rows) {
    q.queueLastMany(rows);
    notifyListeners();
  }

  @override
  void removeIndices(List<int> indices) {
    q.removeIndices(indices);
    notifyListeners();
  }

  @override
  void replaceWith(List<QueueEntry> rows, int start) {
    calls.add('replace ${rows.length} at $start');
    q.set(rows, start);
    notifyListeners();
  }

  @override
  Future<Map<String, QueueEntry>> lookup(List<String> paths) async => {
    for (final p in paths)
      if (library.contains(p)) p: _row(p.split('/').last.split('.').first),
  };
}

void main() {
  late _Queue q;
  late List<Map<String, Object?>> sent;
  late QueueShare share;

  setUp(() {
    q = _Queue()
      ..set([
        for (final n in ['a', 'b', 'c', 'd', 'e']) _row(n),
      ], 1);
    sent = [];
    share = QueueShare(q, debounce: const Duration(milliseconds: 20), cap: 2);
  });
  tearDown(() => share.detach());

  Future<void> settle([int ms = 60]) =>
      Future<void>.delayed(Duration(milliseconds: ms));
  List<String> titles(Map<String, Object?> f) => [
    for (final r in f['rows'] as List) (r as Map)['title'] as String,
  ];
  Future<Map<String, Object?>> cmd(Map<String, Object?> f) =>
      share.handle({'t': 'cmd', 'id': 'c1', ...f});

  test('a turn goes with the queue it made', () async {
    share.attach(sent.add);
    expect(sent.single['turns'], 0);
    // Even one that changes no row (an empty way home).
    q
      ..turns = 1
      ..notifyListeners();
    await settle();
    expect(sent.last['turns'], 1);
    expect(sent.last['rev'], greaterThan(sent.first['rev']! as int));
  });

  test('a frame on attach: the playing row and the next [cap]', () {
    share.attach(sent.add);
    final f = sent.single;
    expect(f['t'], 'queue');
    expect(f['current'], 1);
    expect(f['total'], 4);
    expect(f['shuffle'], false);
    expect(f['rev'], share.rev);
    expect((f['rows'] as List).first, {
      'i': 1,
      'path': '/m/b.flac',
      'title': 'b',
      'artist': 'Artist b',
      'dur': 200500,
    });
    expect(titles(f), ['b', 'c', 'd']);
  });

  test('changes are debounced into one frame with a new rev', () async {
    share.attach(sent.add);
    final rev0 = sent.single['rev'] as int;
    q.removeAt(4);
    q.removeAt(3);
    // A notify that changes nothing sends nothing.
    q.notifyListeners();
    await settle();
    expect(sent, hasLength(2));
    expect(sent.last['rev'], greaterThan(rev0));
    expect(sent.last['total'], 2);
    q.notifyListeners();
    await settle();
    expect(sent, hasLength(2));
  });

  test('autoplay and queued rows are marked', () async {
    q.set([_row('a'), _row('b', autoplay: true)]);
    q.insertNext([_row('n')]);
    share.attach(sent.add);
    final rows = (sent.single['rows'] as List).cast<Map<String, Object?>>();
    expect(rows[1]['q'], true);
    expect(rows[2]['ap'], true);
    expect(rows[0].containsKey('q'), false);
  });

  test('play_at, remove and move with the current rev', () async {
    share.attach(sent.add);
    var a = await cmd({'op': 'move', 'from': 4, 'to': 2, 'rev': share.rev});
    expect(a, {'t': 'ack', 'id': 'c1', 'ok': true});
    expect([for (final r in q.rows) r.title], ['a', 'b', 'e', 'c', 'd']);
    a = await cmd({'op': 'remove', 'index': 3, 'rev': share.rev});
    expect(a['ok'], true);
    expect([for (final r in q.rows) r.title], ['a', 'b', 'e', 'd']);
    a = await cmd({'op': 'play_at', 'index': 2, 'rev': share.rev});
    expect(a['ok'], true);
    expect(q.calls, ['play 2']);
    await settle();
    expect(titles(sent.last), ['e', 'd']);
  });

  test('an index edit against an older queue is refused', () async {
    share.attach(sent.add);
    final seen = share.rev;
    q.removeAt(4);
    for (final f in [
      {'op': 'remove', 'index': 2, 'rev': seen},
      {'op': 'move', 'from': 3, 'to': 2, 'rev': seen},
      {'op': 'play_at', 'index': 2, 'rev': seen},
      {'op': 'play_at', 'index': 2},
    ]) {
      final a = await cmd(f);
      expect(a['ok'], false, reason: '$f');
      expect(a['error'], contains('changed'));
    }
    expect(q.rows, hasLength(4));
    expect(q.calls, isEmpty);
  });

  test('an older rev is fine while the row is still the track named', () async {
    share.attach(sent.add);
    final seen = share.rev;
    // Two removes in a row: the second sent before the first's frame.
    var a = await cmd({
      'op': 'remove',
      'index': 4,
      'path': '/m/e.flac',
      'rev': seen,
    });
    expect(a['ok'], true);
    a = await cmd({
      'op': 'remove',
      'index': 3,
      'path': '/m/d.flac',
      'rev': seen,
    });
    expect(a['ok'], true);
    a = await cmd({
      'op': 'remove',
      'index': 2,
      'path': '/m/zz.flac',
      'rev': seen,
    });
    expect(a['ok'], false);
    a = await cmd({
      'op': 'move',
      'from': 2,
      'to': 3,
      'path': '/m/c.flac',
      'rev': seen,
    });
    expect(a['ok'], false, reason: 'out of range now');
    expect([for (final r in q.rows) r.title], ['a', 'b', 'c']);
  });

  test('the playing row stays put; out of range is refused', () async {
    share.attach(sent.add);
    expect(
      (await cmd({'op': 'remove', 'index': 1, 'rev': share.rev}))['error'],
      contains('playing'),
    );
    expect(
      (await cmd({'op': 'move', 'from': 1, 'to': 3, 'rev': share.rev}))['ok'],
      false,
    );
    expect(
      (await cmd({'op': 'move', 'from': 3, 'to': 0, 'rev': share.rev}))['ok'],
      false,
    );
    expect(
      (await cmd({'op': 'remove', 'index': 9, 'rev': share.rev}))['error'],
      'That row is gone',
    );
    expect(q.rows, hasLength(5));
  });

  test('no reordering under shuffle', () async {
    q.q.shuffle = true;
    q.order = [3, 1, 0, 4, 2];
    q.notifyListeners();
    share.attach(sent.add);
    // Play order, not row order.
    expect(titles(sent.single), ['b', 'a', 'e']);
    expect(sent.single['shuffle'], true);
    final a = await cmd({'op': 'move', 'from': 4, 'to': 2, 'rev': share.rev});
    expect(a['error'], contains('shuffle'));
  });

  test('play next and add to queue from library paths', () async {
    share.attach(sent.add);
    var a = await cmd({
      'op': 'queue_next',
      'paths': ['/m/x.flac', '/m/nope.flac', '/m/y.flac'],
    });
    expect(a['ok'], true);
    expect(
      [for (final r in q.rows) r.title],
      ['a', 'b', 'x', 'y', 'c', 'd', 'e'],
    );
    expect(q.rows[2].queued, true);
    a = await cmd({
      'op': 'queue_last',
      'paths': ['/m/x.flac'],
    });
    expect(a['ok'], true);
    // Last of the listener's picks, ahead of the rest of the queue.
    expect(
      [for (final r in q.rows) r.title],
      ['a', 'b', 'x', 'y', 'x', 'c', 'd', 'e'],
    );
    a = await cmd({
      'op': 'queue_last',
      'paths': ['/m/nope.flac'],
    });
    expect(a['error'], 'Those tracks are not on the phone');
    a = await cmd({'op': 'queue_next', 'paths': <String>[]});
    expect(a['ok'], false);
  });

  test('play_paths replaces the queue, from the row named', () async {
    share.attach(sent.add);
    var a = await cmd({
      'op': 'play_paths',
      'paths': ['/m/nope.flac', '/m/x.flac', '/m/y.flac'],
      'start': 2,
    });
    expect(a['ok'], true);
    // The missing track drops out; the start follows /m/y.flac.
    expect(q.calls.last, 'replace 2 at 1');
    expect([for (final r in q.rows) r.title], ['x', 'y']);
    expect(q.current, 1);
    a = await cmd({
      'op': 'play_paths',
      'paths': ['/m/nope.flac'],
    });
    expect(a['error'], 'Those tracks are not on the phone');
  });

  test('clear upcoming keeps the playing row and what came before', () async {
    share.attach(sent.add);
    final a = await cmd({'op': 'clear_upcoming'});
    expect(a['ok'], true);
    expect([for (final r in q.rows) r.title], ['a', 'b']);
    await settle();
    expect(sent.last['total'], 1);
  });

  test('unknown ops are refused; detach stops frames', () async {
    share.attach(sent.add);
    expect((await cmd({'op': 'shuffle'}))['ok'], false);
    share.detach();
    q.removeAt(4);
    await settle();
    expect(sent, hasLength(1));
  });
}
