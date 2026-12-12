import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// The Companion's messages, as desktop notifications only
/// (PLAN_NOTIFICATIONS.md, M). The same kinds as the phone's `notify()`:
///
/// * [NoticeKind.confirm]: what a click did. One notification for all of
///   them, so they replace each other; it goes away by itself.
/// * [NoticeKind.problem]: something didn't work. One per title, kept.
/// * [NoticeKind.done]: a job's outcome or an event (a phone paired, songs
///   received). One per title.
///
/// A server (the role, or a computer with no desktop) sends none.
enum NoticeKind { confirm, problem, done }

/// A button on a notification: [id] comes back when it's pressed.
typedef NoticeButton = ({String id, String label});

class Notice {
  const Notice(
    this.title,
    this.body, {
    this.kind = NoticeKind.done,
    this.key,
    this.route = '',
    this.buttons = const [],
  });

  final String title;
  final String body;
  final NoticeKind kind;

  /// Replaces the notification posted with the same key.
  final String? key;

  /// Where a click opens the page (`#transfers`); the page as it was when
  /// empty.
  final String route;
  final List<NoticeButton> buttons;

  /// How long a confirmation stays, longer with a button.
  static const confirmFor = Duration(seconds: 4);
  static const confirmWithButtonFor = Duration(seconds: 8);

  String get id =>
      key ??
      switch (kind) {
        NoticeKind.confirm => 'confirm',
        NoticeKind.problem => 'problem:$title',
        NoticeKind.done => 'done:$title',
      };

  /// Zero: stays until dismissed.
  Duration get timeout => kind != NoticeKind.confirm
      ? Duration.zero
      : buttons.isEmpty
      ? confirmFor
      : confirmWithButtonFor;

  static NoticeKind kindOf(String? name) => switch (name) {
    'confirm' => NoticeKind.confirm,
    'problem' => NoticeKind.problem,
    _ => NoticeKind.done,
  };

  factory Notice.fromJson(Map<String, Object?> j) => Notice(
    '${j['title'] ?? ''}',
    '${j['body'] ?? ''}',
    kind: kindOf(j['kind'] as String?),
    key: j['key'] as String?,
    route: '${j['route'] ?? ''}',
    buttons: [
      for (final b in (j['buttons'] as List? ?? const []))
        if (b is Map) (id: '${b['id']}', label: '${b['label']}'),
    ],
  );

  Map<String, Object?> toJson() => {
    'title': title,
    'body': body,
    'kind': kind.name,
    'key': ?key,
    'route': route,
    'buttons': [
      for (final b in buttons) {'id': b.id, 'label': b.label},
    ],
  };
}

/// What happened to a posted notice: clicked ([button] null) or one of its
/// buttons pressed.
typedef NoticeEvent = ({String id, String route, String? button});

/// Clicks and button presses, from whichever way the notice was shown.
final noticeEvents = StreamController<NoticeEvent>.broadcast(sync: true);

/// `MaiAnNotify`, the Swift helper in the app bundle (tool/notify): real
/// macOS notifications under the Companion's name and icon, with buttons,
/// replaced by key, and clicks that come back. Started once, on first use.
class MacNotifyHelper {
  MacNotifyHelper(this.path);

  final String path;
  Process? _p;
  bool _dead = false;
  final _routes = <String, String>{};

  /// Whether the user allowed notifications (null: not known yet).
  bool? allowed;

  /// The helper next to `maian` in "Mai An Companion.app" (maian is in
  /// Contents/Resources, the helper in Contents/MacOS), or null.
  static MacNotifyHelper? find() {
    final exe = File(Platform.resolvedExecutable).parent;
    final f = File('${exe.parent.path}/MacOS/MaiAnNotify');
    return f.existsSync() ? MacNotifyHelper(f.path) : null;
  }

  /// False once the helper couldn't start or stopped: use the fallback.
  bool get usable => !_dead;

  Future<Process?> _start() async {
    if (_p != null || _dead) return _p;
    try {
      final p = await Process.start(path, const []);
      _p = p;
      p.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(_line);
      p.stderr.drain<void>();
      unawaited(
        p.exitCode.then((_) {
          _p = null;
          _dead = true;
        }),
      );
      return p;
    } catch (_) {
      _dead = true;
      return null;
    }
  }

  void _line(String line) {
    Map<String, Object?> m;
    try {
      m = (jsonDecode(line) as Map).cast<String, Object?>();
    } catch (_) {
      return;
    }
    final id = '${m['id'] ?? ''}';
    switch (m['op']) {
      case 'status':
        allowed = switch (m['status']) {
          'authorized' => true,
          'denied' => false,
          _ => null,
        };
        _statusChanged?.call();
      case 'click':
        noticeEvents.add((id: id, route: '${m['route'] ?? ''}', button: null));
      case 'press':
        noticeEvents.add((
          id: id,
          route: _routes[id] ?? '',
          button: '${m['button']}',
        ));
    }
  }

  void Function()? _statusChanged;

  /// Asks the helper for the permission again; [then] runs on the answer.
  Future<void> checkStatus([void Function()? then]) async {
    _statusChanged = then;
    _send({'op': 'status'});
  }

  Future<void> _send(Map<String, Object?> m) async {
    final p = await _start();
    if (p == null) return;
    try {
      p.stdin.writeln(jsonEncode(m));
    } catch (_) {
      _dead = true;
    }
  }

  /// Returns false when the helper can't be used (the caller falls back).
  bool post(Notice n) {
    if (_dead) return false;
    _routes[n.id] = n.route;
    unawaited(
      _send({
        'op': 'post',
        'id': n.id,
        'thread': n.kind.name,
        'title': n.title,
        'body': n.body,
        'route': n.route,
        'buttons': [
          for (final b in n.buttons) {'id': b.id, 'title': b.label},
        ],
        'timeout': n.timeout.inMilliseconds,
      }),
    );
    return true;
  }

  void remove(String id) => unawaited(_send({'op': 'remove', 'id': id}));
}
