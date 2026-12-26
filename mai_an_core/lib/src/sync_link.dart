import 'sync.dart';
import 'sync_show.dart';

/// Link protocol 3: what two devices say to each other to sync (4.5).
///
/// Both sides are a [SyncStore]: a device's own (`EngineStore`, over its
/// engine) or the other one's, across a link ([RemoteStore]). A transport
/// only has to carry `(op, JSON body) → JSON` between [RemoteStore] and
/// [SyncResponder]; the phone is the one that asks (over HTTP, whatever way
/// the link runs), the Mac answers, and either can tell the other that it has
/// something new (a poke) so the phone comes and does [syncWith] again.
///
/// A round trip is: `hello` (who, and what each has seen), the phone **pulls**
/// what the Mac has that it has not seen, a page at a time, then **pushes**
/// what it has that the Mac has not. Where one has nothing the other lacks,
/// that half is not asked for: most rounds are the `hello` alone. A page is
/// one transaction on the side that takes it; that side's vector moves with
/// it, so a link that drops in the middle loses nothing and the next round
/// carries on.

/// The protocol number `hello` carries.
const kSyncProtocol = 3;

/// The most one page may carry, whatever a peer asks for.
const kSyncMaxPage = 2000;

/// What a device says about itself.
class SyncHello {
  const SyncHello({
    required this.device,
    required this.name,
    required this.kind,
    required this.vector,
    this.protocol = kSyncProtocol,
  });

  factory SyncHello.fromJson(Map<String, Object?> j) => SyncHello(
    device: j['device'] as String,
    name: (j['name'] as String?) ?? '',
    kind: (j['kind'] as String?) ?? '',
    vector: _vector(j['vector']),
    protocol: (j['protocol'] as num?)?.toInt() ?? 0,
  );

  final String device, name, kind;
  final Map<String, int> vector;
  final int protocol;

  Map<String, Object?> toJson() => {
    'protocol': protocol,
    'device': device,
    'name': name,
    'kind': kind,
    'vector': vector,
  };
}

/// A page of changes, with what the sender had seen **at that moment**.
class SyncPage {
  const SyncPage(this.rows, this.vector, {required this.more});

  factory SyncPage.fromJson(Map<String, Object?> j) => SyncPage(
    [
      for (final r in (j['rows'] as List? ?? const []))
        SyncRow.fromJson((r as Map).cast<String, Object?>()),
    ],
    _vector(j['vector']),
    more: j['more'] == true,
  );

  final List<SyncRow> rows;
  final Map<String, int> vector;

  /// There may be more after this page (it came back full).
  final bool more;

  Map<String, Object?> toJson() => {
    'rows': [for (final r in rows) r.toJson()],
    'vector': vector,
    'more': more,
  };
}

Map<String, int> _vector(Object? v) => {
  if (v is Map)
    for (final e in v.entries) '${e.key}': (e.value as num).toInt(),
};

/// One side of a sync, this device's or the other's.
abstract interface class SyncStore {
  /// [seen] is what the one asking has seen.
  Future<SyncHello> hello({Map<String, int>? seen});

  /// Up to [limit] changes the holder of [theirs] has not seen.
  Future<SyncPage> pull(Map<String, int> theirs, int limit);

  /// Takes a page of changes, in one transaction. When [seen] is given, the
  /// page was the last of an answer, and what its sender had seen has been
  /// seen here too. Returns what this side has seen now.
  Future<Map<String, int>> accept(List<SyncRow> rows, {Map<String, int>? seen});
}

/// A page of what the holder of [theirs] has not seen of [engine]'s changes:
/// at most [limit], and about [kSyncPageChars] in size.
SyncPage syncPageOf(SyncEngine engine, Map<String, int> theirs, int limit) {
  final n = limit.clamp(1, kSyncMaxPage);
  final p = engine.pullUpTo(theirs, limit: n, chars: kSyncPageChars);
  return SyncPage(p.rows, engine.vector(), more: p.cut || p.rows.length >= n);
}

/// A device's own side, over its [engine].
class EngineStore implements SyncStore {
  EngineStore(this.engine, {this.name = '', this.kind = ''});

  final SyncEngine engine;
  final String name, kind;

  @override
  Future<SyncHello> hello({Map<String, int>? seen}) async => SyncHello(
    device: engine.deviceUid,
    name: name,
    kind: kind,
    vector: engine.vector(),
  );

  @override
  Future<SyncPage> pull(Map<String, int> theirs, int limit) async {
    return syncPageOf(engine, theirs, limit);
  }

  @override
  Future<Map<String, int>> accept(
    List<SyncRow> rows, {
    Map<String, int>? seen,
  }) async {
    if (rows.isNotEmpty) engine.apply(rows);
    if (seen != null) engine.mergeVector(seen);
    return engine.vector();
  }
}

/// The other device, reached by [send]: `op` is `hello`, `pull` or `accept`.
class RemoteStore implements SyncStore {
  RemoteStore(this.send, {this.device});

  /// The catalogue id of the device asking, said in `hello`: a computer that
  /// was told to forget it, by a device it has not heard from yet or for a
  /// key that names nobody, can then refuse it.
  final String? device;

  final Future<Map<String, Object?>> Function(
    String op,
    Map<String, Object?> body,
  )
  send;

  @override
  Future<SyncHello> hello({Map<String, int>? seen}) async => SyncHello.fromJson(
    await send('hello', {'device': ?device, 'vector': ?seen}),
  );

  @override
  Future<SyncPage> pull(Map<String, int> theirs, int limit) async =>
      SyncPage.fromJson(await send('pull', {'vector': theirs, 'limit': limit}));

  @override
  Future<Map<String, int>> accept(
    List<SyncRow> rows, {
    Map<String, int>? seen,
  }) async {
    final r = await send('accept', {
      'rows': [for (final x in rows) x.toJson()],
      'seen': ?seen,
    });
    return _vector(r['vector']);
  }
}

/// The answering end of a [RemoteStore]: JSON in, JSON out, over [store].
class SyncResponder {
  SyncResponder(this.store);

  final SyncStore store;

  Future<Map<String, Object?>> handle(
    String op,
    Map<String, Object?> body,
  ) async {
    switch (op) {
      case 'hello':
        return (await store.hello()).toJson();
      case 'pull':
        final limit = (body['limit'] as num?)?.toInt() ?? kSyncDefaultLimit;
        return (await store.pull(_vector(body['vector']), limit)).toJson();
      case 'accept':
        final rows = [
          for (final r in (body['rows'] as List? ?? const []))
            SyncRow.fromJson((r as Map).cast<String, Object?>()),
        ];
        final seen = body['seen'];
        final v = await store.accept(
          rows,
          seen: seen is Map ? _vector(seen) : null,
        );
        return {'vector': v};
    }
    throw ArgumentError('Unknown sync operation: $op');
  }
}

/// How a [syncWith] round went.
class SyncReport {
  const SyncReport({
    required this.peer,
    required this.peerName,
    required this.pulled,
    required this.pushed,
    required this.complete,
  });

  /// The other device's uid and name.
  final String peer, peerName;

  /// How many changes came from it and went to it.
  final int pulled, pushed;

  /// Both directions ran to the end (not stopped, not stalled).
  final bool complete;

  /// Something changed here.
  bool get changedHere => pulled > 0;

  /// The round in words, for the user.
  String get said {
    if (!complete && pushed == 0 && pulled == 0) return 'Sync incomplete';
    final moved = switch ((pushed, pulled)) {
      (0, 0) => 'Already in sync',
      (0, _) => 'Got ${changesCount(pulled)}',
      (_, 0) => 'Sent ${changesCount(pushed)}',
      _ => 'Sent ${changesCount(pushed)}, got $pulled',
    };
    return complete ? moved : '$moved. Sync incomplete';
  }

  /// This round and [next], as one.
  SyncReport then(SyncReport next) => SyncReport(
    peer: next.peer,
    peerName: next.peerName,
    pulled: pulled + next.pulled,
    pushed: pushed + next.pushed,
    complete: next.complete,
  );

  @override
  String toString() =>
      'sync with $peerName: $pulled in, $pushed out'
      '${complete ? '' : ' (not finished)'}';
}

/// The two devices are not at the same protocol.
class SyncProtocolMismatch implements Exception {
  const SyncProtocolMismatch(this.mine, this.theirs);
  final int mine, theirs;
  @override
  String toString() => 'Sync protocol $mine cannot talk to $theirs';
}

/// One round between [local] and [remote]: [local] pulls what [remote] has
/// that it has not seen, then pushes what it has that [remote] has not. Each
/// page is applied (one transaction) before the next is asked for, so a
/// round that is cut short keeps what it got. [stop] is asked between pages,
/// [onStep] hears what goes on, each page before it is applied.
Future<SyncReport> syncWith(
  SyncStore local,
  SyncStore remote, {
  int page = kSyncDefaultLimit,
  bool Function()? stop,
  void Function(SyncStep step)? onStep,
}) async {
  onStep?.call(const SyncStep.comparing());
  final me = await local.hello();
  final them = await remote.hello(seen: me.vector);
  if (them.protocol != kSyncProtocol) {
    throw SyncProtocolMismatch(kSyncProtocol, them.protocol);
  }
  if (them.device == me.device) {
    throw StateError('A device cannot sync with itself');
  }
  var mine = me.vector, theirs = them.vector;
  var pulled = 0, pushed = 0, complete = true;

  // Pull: what the other has seen that this has not.
  while (_ahead(theirs, mine)) {
    if (stop?.call() == true) {
      complete = false;
      break;
    }
    final p = await remote.pull(mine, page);
    if (p.rows.isNotEmpty) {
      onStep?.call(SyncStep.moving(incoming: true, rows: p.rows.length));
    }
    final next = await local.accept(p.rows, seen: p.more ? null : p.vector);
    pulled += p.rows.length;
    final moved = !_same(mine, next);
    mine = next;
    if (!p.more) break;
    if (!moved) {
      // A full page that moved nothing: it would repeat for ever.
      complete = false;
      break;
    }
  }

  // Push: what this has seen that the other has not.
  while (_ahead(mine, theirs)) {
    if (stop?.call() == true) {
      complete = false;
      break;
    }
    final p = await local.pull(theirs, page);
    if (p.rows.isNotEmpty) {
      onStep?.call(SyncStep.moving(incoming: false, rows: p.rows.length));
    }
    final next = await remote.accept(p.rows, seen: p.more ? null : p.vector);
    pushed += p.rows.length;
    if (!p.more) break;
    if (_same(theirs, next)) {
      complete = false;
      break;
    }
    theirs = next;
  }
  return SyncReport(
    peer: them.device,
    peerName: them.name,
    pulled: pulled,
    pushed: pushed,
    complete: complete,
  );
}

/// Whether [a] has seen something that [b] has not.
bool _ahead(Map<String, int> a, Map<String, int> b) =>
    a.entries.any((e) => e.value > (b[e.key] ?? 0));

bool _same(Map<String, int> a, Map<String, int> b) {
  if (a.length != b.length) return false;
  for (final e in a.entries) {
    if (b[e.key] != e.value) return false;
  }
  return true;
}
