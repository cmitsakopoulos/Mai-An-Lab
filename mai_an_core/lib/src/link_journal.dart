import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The link journal (PLAN_5.1_NETWORK.md, N0): what happened to the link
/// between devices, and what the device was doing when it did, so a drop
/// can be explained from evidence rather than from reading code.
///
/// Every device keeps one. An event is a moment: the link came up or went
/// down (and why), the path changed, the network changed, the screen went
/// off, the phone entered Doze, a keep-alive went unanswered, a transfer
/// stalled. The phone sends its events to the computer whenever it is
/// connected; the computer keeps them beside its own, so its page shows both
/// sides of each drop on one time line.
///
/// Kept as JSON lines in [file] (one event per line, appended), and in
/// memory, the newest [keep]. Plain Dart: the phone and the computers share it.

/// One moment in the journal.
class LinkEvent {
  LinkEvent({
    required this.seq,
    required this.at,
    required this.kind,
    this.dev = '',
    this.data = const {},
  });

  /// This journal's own number for the event, rising by one. Events from
  /// another device keep theirs in [data]`['rseq']`.
  final int seq;

  /// When, in milliseconds since the epoch, by the clock of the device that
  /// recorded it.
  final int at;

  /// What happened: `link.up`, `link.down`, `path`, `net`, `screen`, `idle`,
  /// `power`, `reach`, `keepalive.miss`, `transfer.stall`, `app.start`,
  /// `bench`, … A dotted family name, so the page can filter by family.
  final String kind;

  /// The device that recorded it: '' for this one, else its name.
  final String dev;

  /// The details: plain JSON values only.
  final Map<String, Object?> data;

  Map<String, Object?> toJson() => {
    'seq': seq,
    'at': at,
    'kind': kind,
    if (dev.isNotEmpty) 'dev': dev,
    if (data.isNotEmpty) 'data': data,
  };

  static LinkEvent? fromJson(Object? j) {
    if (j is! Map) return null;
    final seq = j['seq'], at = j['at'], kind = j['kind'];
    if (seq is! int || at is! int || kind is! String) return null;
    final d = j['data'];
    return LinkEvent(
      seq: seq,
      at: at,
      kind: kind,
      dev: j['dev'] is String ? j['dev'] as String : '',
      data: d is Map ? d.map((k, v) => MapEntry('$k', v)) : const {},
    );
  }

  @override
  String toString() => jsonEncode(toJson());
}

class LinkJournal {
  /// [file] null: in memory only (tests, or no data folder yet).
  LinkJournal({this.file, this.keep = 5000, int Function()? now})
    : _now = now ?? (() => DateTime.now().millisecondsSinceEpoch) {
    _load();
  }

  final File? file;

  /// How many events are kept, in memory and (after a rewrite) on disk.
  final int keep;

  final int Function() _now;
  final List<LinkEvent> _events = [];
  int _seq = 0;
  int _linesOnDisk = 0;

  /// Per device, the highest of its own numbers already taken in, so the
  /// same batch sent twice (a reply lost to the very drop it describes) is
  /// taken once.
  final Map<String, int> _seen = {};

  final _added = StreamController<LinkEvent>.broadcast(sync: true);

  /// Each event as it is added, this device's and others'.
  Stream<LinkEvent> get added => _added.stream;

  /// The newest event's number (0 when empty).
  int get lastSeq => _seq;

  /// Everything kept, oldest first.
  List<LinkEvent> get events => List.unmodifiable(_events);

  /// Record [kind] now, on this device.
  LinkEvent add(String kind, [Map<String, Object?> data = const {}]) =>
      _put(LinkEvent(seq: ++_seq, at: _now(), kind: kind, data: data));

  /// Take in events another device recorded ([from], as [toJson] gives
  /// them), under its name [dev]. Returns that device's highest number taken
  /// in, which the sender keeps as its cursor.
  int addFrom(String dev, List<Object?> from) {
    var high = _seen[dev] ?? 0;
    for (final j in from) {
      final e = LinkEvent.fromJson(j);
      if (e == null || e.seq <= high) continue;
      high = e.seq;
      _put(
        LinkEvent(
          seq: ++_seq,
          at: e.at,
          kind: e.kind,
          dev: dev,
          data: {...e.data, 'rseq': e.seq},
        ),
      );
    }
    _seen[dev] = high;
    return high;
  }

  /// This device's own events after number [seq] (for sending on), at most
  /// [limit].
  List<LinkEvent> ownSince(int seq, {int limit = 500}) => _events
      .where((e) => e.dev.isEmpty && e.seq > seq)
      .take(limit)
      .toList();

  /// Every event after number [seq], at most [limit], oldest first; with
  /// [newest], the last [limit] of them.
  List<LinkEvent> since(int seq, {int limit = 500, bool newest = false}) {
    final all = _events.where((e) => e.seq > seq).toList();
    if (all.length <= limit) return all;
    return newest ? all.sublist(all.length - limit) : all.sublist(0, limit);
  }

  LinkEvent _put(LinkEvent e) {
    _events.add(e);
    if (_events.length > keep) _events.removeRange(0, _events.length - keep);
    _append(e);
    _added.add(e);
    return e;
  }

  void _append(LinkEvent e) {
    final f = file;
    if (f == null) return;
    try {
      if (_linesOnDisk >= keep * 2) {
        _rewrite(f);
        return;
      }
      f.writeAsStringSync('$e\n', mode: FileMode.append, flush: false);
      _linesOnDisk++;
    } on FileSystemException {
      // The journal is evidence, not state: a full disk must not stop
      // the link it describes.
    }
  }

  void _rewrite(File f) {
    final tmp = File('${f.path}.tmp');
    tmp.writeAsStringSync(_events.map((e) => '$e\n').join(), flush: true);
    tmp.renameSync(f.path);
    _linesOnDisk = _events.length;
  }

  void _load() {
    final f = file;
    if (f == null || !f.existsSync()) return;
    try {
      final lines = f.readAsLinesSync();
      _linesOnDisk = lines.length;
      final start = lines.length > keep ? lines.length - keep : 0;
      for (final l in lines.skip(start)) {
        try {
          final e = LinkEvent.fromJson(jsonDecode(l));
          if (e != null) _events.add(e);
        } on FormatException {
          // A line cut short by a crash.
        }
      }
      for (final l in lines.take(start)) {
        // Numbers and cursors only, from the part not kept in memory.
        try {
          final e = LinkEvent.fromJson(jsonDecode(l));
          if (e != null) _note(e);
        } on FormatException {
          // As above.
        }
      }
      for (final e in _events) {
        _note(e);
      }
    } on FileSystemException {
      // Unreadable: start a new one beside it.
    }
  }

  void _note(LinkEvent e) {
    if (e.seq > _seq) _seq = e.seq;
    final r = e.data['rseq'];
    if (e.dev.isNotEmpty && r is int && r > (_seen[e.dev] ?? 0)) {
      _seen[e.dev] = r;
    }
  }

  Future<void> close() => _added.close();
}
