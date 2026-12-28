/// The page's player as the phone sees it (5.0 D2.9): a Companion plays in
/// a browser tab of its page, so the phone can hand its queue over only
/// while one is open. Commands go to the tab opened last, over its event
/// stream; the tab says what it plays now and then. Once a tab took a
/// handover, the phone's commands go to that tab while it stays open, even
/// if another tab opens (or reconnects its stream) later.
class PagePlayer {
  PagePlayer({DateTime Function()? now}) : _now = now ?? DateTime.now;

  final DateTime Function() _now;

  /// The open tabs, oldest first: each takes commands.
  final _tabs = <void Function(Map<String, Object?>)>[];

  /// The tab that took the last handover (`play_paths`), while it is open.
  void Function(Map<String, Object?>)? _holder;

  /// What the page's player said last, and when.
  Map<String, Object?>? _said;
  DateTime? _at;

  /// The page's whole queue, for the phone to keep its own the same. It
  /// changes far less often than [_said], which names its `rev`.
  Map<String, Object?>? _queue;

  /// The phone's handover that nothing of could play (`{key}`).
  Object? _refused;

  /// Whether a tab of the page is open.
  bool get open => _tabs.isNotEmpty;

  /// A tab opened: [send] carries a command to it. Returns its leaving.
  void Function() attach(void Function(Map<String, Object?>) send) {
    _tabs.add(send);
    return () {
      _tabs.remove(send);
      if (identical(_holder, send)) _holder = null;
      if (_tabs.isEmpty) {
        _said = null;
        _at = null;
        _queue = null;
        _refused = null;
      }
    };
  }

  /// The ops the phone may send.
  static const ops = {
    'play_paths',
    'toggle',
    'play',
    'pause',
    'next',
    'previous',
    'seek',
    'stop',
    'quality',
    'copy',
    'requeue',
  };

  /// What the page's player said last, as it said it.
  Map<String, Object?>? get said => _said;

  /// Sends [cmd]: a handover to the tab opened last (which then holds it),
  /// anything else to the holder, or the tab opened last. Throws [FormatException] for an
  /// op it doesn't know or one without what it needs; [StateError] when no
  /// tab is open.
  void send(Map<String, Object?> cmd) {
    final op = cmd['op'];
    if (op is! String || !ops.contains(op)) {
      throw const FormatException('Unknown op');
    }
    if (op == 'play_paths' || op == 'requeue') {
      final refs = cmd['paths'];
      if (refs is! List || refs.isEmpty || refs.any((r) => r is! String)) {
        throw const FormatException('Which songs?');
      }
    }
    if (op == 'seek' && cmd['ms'] is! num) {
      throw const FormatException('Seek where?');
    }
    if (op == 'copy' && cmd['copy'] is! Map) {
      throw const FormatException('Which copy?');
    }
    if (_tabs.isEmpty) throw StateError('No page is open');
    final replacement = op == 'play_paths' && cmd['replaceHandover'] == true;
    final to = op == 'play_paths' && !replacement
        ? _tabs.last
        : (_holder ?? _tabs.last);
    if (op == 'play_paths') _holder = to;
    to({
      'op': op,
      if (replacement) 'replaceHandover': true,
      if (cmd['paths'] case final List p) 'paths': [for (final r in p) '$r'],
      if (cmd['start'] case final num s) 'start': s.toInt(),
      if (cmd['at'] case final num a) 'at': a.toDouble(),
      if (cmd['ms'] case final num m) 'ms': m.toInt(),
      if (cmd['paused'] == true) 'paused': true,
      if (cmd['from'] case final String f) 'from': f,
      if (cmd['nr'] case final int n) 'nr': n,
      if (op == 'play_paths' || op == 'requeue') 'fork': ?_fork(cmd['fork']),
      if (cmd['key'] case final String k) 'key': k,
      if (op == 'requeue') ...{
        if (cmd['rev'] case final String r) 'rev': r,
        if (cmd['edit'] case final int e) 'edit': e,
      },
      if (op == 'copy') ...{'copy': cmd['copy'], 'ref': cmd['ref']},
    });
  }

  /// Where the listener has been on the phone: the route they are `on`, the
  /// queue waiting at `home`, and the route `left` last. Anything that isn't
  /// so is dropped: the songs play all the same.
  static Map<String, Object?>? _fork(Object? f) {
    if (f is! Map) return null;
    List<Object?> only<T>(Object? of) => [
      if (of is List)
        for (final x in of.take(500))
          if (x is T) x,
    ];
    final on = f['on'], left = f['left'];
    return {
      if (on is String) ...{
        'on': on,
        'home': only<String>(f['home']),
        'route': only<int>(f['route']),
      },
      if (left is Map && left['label'] is String)
        'left': {'label': left['label'], 'songs': only<String>(left['songs'])},
    };
  }

  /// The page's player says what it plays (null: nothing): its song, where
  /// it is (`pos`, `dur` in ms), whether it plays, and `i`, its place in
  /// the songs the phone handed over (null when it plays something else).
  /// [queue]: its queue when that changed. Returns the `rev` of the one kept,
  /// so the page can tell whether to send it.
  String? report(
    Map<String, Object?>? now, {
    Map<String, Object?>? queue,
    Object? refused,
  }) {
    _said = now;
    _at = _now();
    _refused = refused;
    if (now == null) {
      _queue = null;
    } else if (queue != null) {
      _queue = queue;
    }
    return _queue?['rev'] as String?;
  }

  /// For the phone: whether a tab is open, and what it plays, its position
  /// moved on by the time since it said so. [have]: the `rev` of the queue
  /// the phone knows; another one comes along whole. Null from a phone that
  /// doesn't ask.
  Map<String, Object?> toJson({String? have}) {
    final s = _said, at = _at;
    Map<String, Object?>? now;
    if (s != null && at != null) {
      final pos = (s['pos'] as num?)?.toDouble() ?? 0;
      final age = _now().difference(at).inMilliseconds;
      final dur = (s['dur'] as num?)?.toDouble() ?? 0;
      // Not while it waits for more of the song: its time stands still.
      final runs = s['playing'] == true && s['loading'] != true;
      var p = runs ? pos + age : pos;
      if (dur > 0 && p > dur) p = dur;
      now = {...s, 'pos': p.round()};
    }
    final rev = _queue?['rev'];
    // One that isn't here yet is no help to the phone.
    if (now?['q'] case {'rev': final r} when r != rev) now?.remove('q');
    return {
      'open': open,
      // What the browser decodes is for this computer alone.
      'now': now?..remove('can'),
      if (have != null && rev != null && have != rev) 'queue': _queue,
      'refused': ?_refused,
    };
  }
}
