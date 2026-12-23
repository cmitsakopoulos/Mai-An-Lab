import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// What this computer did that ends Soulseek (5.2 D21); [sleep] is also
/// said to the phones, so they stop looking for it.
enum PowerEvent { sleep, lock, userSwitch }

/// This computer going to sleep and, on a Mac, its screen locking or its
/// user switching, as they happen.
///
/// * Mac: `MaiAnPower`, the helper in the app bundle (tool/power). It quits
///   when the server does (its input closes).
/// * Linux: logind's PrepareForSleep, through `gdbus monitor`. No event
///   where there is no gdbus or no logind.
class PowerWatch {
  PowerWatch(this.path, [this.args = const [], this._parse = parse]);

  final String path;
  final List<String> args;
  final PowerEvent? Function(String line) _parse;
  Process? _p;
  final _events = StreamController<PowerEvent>.broadcast();

  Stream<PowerEvent> get events => _events.stream;

  /// The helper next to `maian` in "Mai An Companion.app", or logind on an
  /// installed Linux Companion; null when run from the sources (tests).
  static PowerWatch? find() {
    final exe = File(Platform.resolvedExecutable);
    if (Platform.isLinux) {
      return exe.uri.pathSegments.last == 'maian' ? logind() : null;
    }
    final f = File('${exe.parent.parent.path}/MacOS/MaiAnPower');
    return f.existsSync() ? PowerWatch(f.path) : null;
  }

  static PowerWatch logind() => PowerWatch('gdbus', const [
    'monitor',
    '--system',
    '--dest',
    'org.freedesktop.login1',
    '--object-path',
    '/org/freedesktop/login1',
  ], parseLogind);

  Future<void> start() async {
    if (_p != null) return;
    try {
      final p = _p = await Process.start(path, args);
      p.stderr.drain<void>();
      read(p.stdout, _parse).listen(_events.add);
      unawaited(p.exitCode.then((_) => _p = null));
    } catch (_) {
      _p = null;
    }
  }

  /// The helper's lines as events; anything else is skipped.
  static Stream<PowerEvent> read(
    Stream<List<int>> out, [
    PowerEvent? Function(String line) parse = parse,
  ]) => out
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

  /// `…login1.Manager.PrepareForSleep (true,)`: about to sleep. `(false,)`
  /// is waking up.
  static PowerEvent? parseLogind(String line) =>
      line.contains('Manager.PrepareForSleep (true') ? PowerEvent.sleep : null;

  Future<void> close() async {
    final p = _p;
    _p = null;
    if (p != null) {
      await p.stdin.close().catchError((_) {});
      // gdbus doesn't mind its input.
      if (args.isNotEmpty) p.kill();
    }
    await _events.close();
  }
}
