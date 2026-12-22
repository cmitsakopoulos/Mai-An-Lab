import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// `MaiAnNet`, the helper in the app bundle (tool/net): whether this Mac's
/// network is metered (a Personal Hotspot, or one the system marks
/// expensive or Low Data), once at start and on each change (5.3 stream
/// quality). It quits when the server does (its input closes).
class NetWatch {
  NetWatch(this.path);

  final String path;
  Process? _p;
  final _metered = StreamController<bool>.broadcast();

  /// True while metered; each change once.
  Stream<bool> get metered => _metered.stream;

  /// The helper next to `maian` in "Mai An Companion.app", or null.
  static NetWatch? find() {
    final exe = File(Platform.resolvedExecutable).parent;
    final f = File('${exe.parent.path}/MacOS/MaiAnNet');
    return f.existsSync() ? NetWatch(f.path) : null;
  }

  Future<void> start() async {
    if (_p != null) return;
    try {
      final p = _p = await Process.start(path, const []);
      p.stderr.drain<void>();
      read(p.stdout).listen(_metered.add);
      unawaited(p.exitCode.then((_) => _p = null));
    } catch (_) {
      _p = null;
    }
  }

  /// The helper's lines as metered or not; anything else is skipped.
  static Stream<bool> read(Stream<List<int>> out) => out
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .map(parse)
      .where((m) => m != null)
      .cast<bool>();

  static bool? parse(String line) {
    try {
      final m = jsonDecode(line) as Map;
      return m['event'] == 'net' ? m['metered'] == true : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> close() async {
    final p = _p;
    _p = null;
    if (p != null) await p.stdin.close().catchError((_) {});
    await _metered.close();
  }
}
