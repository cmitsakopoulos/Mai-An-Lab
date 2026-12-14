import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// What the Mac did that ends Soulseek (5.2 D21).
enum PowerEvent { sleep, lock, userSwitch }

/// `MaiAnPower`, the helper in the app bundle (tool/power): sleep, screen
/// lock and user switch, as they happen. Started once; it quits when the
/// server does (its input closes).
class PowerWatch {
  PowerWatch(this.path);

  final String path;
  Process? _p;
  final _events = StreamController<PowerEvent>.broadcast();

  Stream<PowerEvent> get events => _events.stream;

  /// The helper next to `maian` in "Mai An Companion.app", or null.
  static PowerWatch? find() {
    final exe = File(Platform.resolvedExecutable).parent;
    final f = File('${exe.parent.path}/MacOS/MaiAnPower');
    return f.existsSync() ? PowerWatch(f.path) : null;
  }

  Future<void> start() async {
    if (_p != null) return;
    try {
      final p = _p = await Process.start(path, const []);
      p.stderr.drain<void>();
      read(p.stdout).listen(_events.add);
      unawaited(p.exitCode.then((_) => _p = null));
    } catch (_) {
      _p = null;
    }
  }

  /// The helper's lines as events; anything else is skipped.
  static Stream<PowerEvent> read(Stream<List<int>> out) => out
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .map(parse)
      .where((e) => e != null)
      .cast<PowerEvent>();

  static PowerEvent? parse(String line) {
    try {
      return switch ((jsonDecode(line) as Map)['event']) {
        'sleep' => PowerEvent.sleep,
        'lock' => PowerEvent.lock,
        'switch' => PowerEvent.userSwitch,
        _ => null,
      };
    } catch (_) {
      return null;
    }
  }

  Future<void> close() async {
    final p = _p;
    _p = null;
    if (p != null) await p.stdin.close().catchError((_) {});
    await _events.close();
  }
}
