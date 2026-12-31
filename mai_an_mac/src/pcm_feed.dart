import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show sqrt2;
import 'dart:typed_data';

/// Songs as plain sound for the page's player (`/js/pcmaudio.js`).
///
/// WebKitGTK, which the Companion's window on Linux uses, clicks when an
/// `<audio>` element plays through Web Audio, as the equaliser needs. There
/// the page asks for the decoded song instead: one ffmpeg per song started
/// (or seek), whose output the page fetches piece by piece. Pieces of one
/// decoding join exactly, which separate decodings of an MP3 or AAC don't.
class PcmFeed {
  PcmFeed({
    required this.ffmpeg,
    required this.base,
    this.idle = const Duration(minutes: 5),
  });

  /// The ffmpeg to run.
  final String ffmpeg;

  /// This page's own address: ffmpeg reads the song there, so a song that is
  /// still arriving from another device plays the same way.
  final String Function() base;

  /// One nobody asks for ends after this; the page then opens another.
  final Duration idle;

  static const channels = 2;
  static const pieceSeconds = 2;

  /// The song playing, the next, and one of each just left.
  static const most = 4;

  final _open = <String, _Feed>{};
  var _n = 0;

  /// Only the songs `/api/play/resolve` and `/prepare` hand out.
  static final _ours = RegExp(
    r'^/api/play/(file|stream|cached)\?[A-Za-z0-9_\-=&%.~:+]+$',
  );

  /// Starts [url] from second [at], at [rate] samples a second. Its samples
  /// are to be multiplied by `gain`. Throws
  /// [ArgumentError] for anything but this page's own songs.
  Future<({String id, double? seconds, double gain})> open(
    String url, {
    double at = 0,
    required int rate,
  }) async {
    if (!_ours.hasMatch(url)) throw ArgumentError('Not a song of this page');
    if (rate < 8000 || rate > 384000 || !at.isFinite || at < 0) {
      throw ArgumentError('Bad rate or time');
    }
    while (_open.length >= most) {
      close(_open.keys.first);
    }
    final process = await Process.start(ffmpeg, [
      '-hide_banner', '-nostdin', '-nostats', '-loglevel', 'info', //
      '-protocol_whitelist', 'http,tcp',
      if (at > 0) ...['-ss', at.toStringAsFixed(6)],
      '-i', '${base()}$url',
      '-map', '0:a:0', '-ac', '$channels', '-ar', '$rate',
      '-f', 'f32le', 'pipe:1',
    ]);
    final id = '${DateTime.now().microsecondsSinceEpoch}-${_n++}';
    final feed = _Feed(process, rate * pieceSeconds * channels * 4);
    _open[id] = feed;
    _touch(id, feed);
    final about = await feed.about.future;
    return (id: id, seconds: about.seconds, gain: about.gain);
  }

  /// Piece [k] of [id] (32-bit floats, left and right in turn): shorter for
  /// the last one, empty after it. Null when [id] isn't open any more. The
  /// piece given last can be asked for again. Throws when the song broke off.
  Future<Uint8List?> piece(String id, int k) async {
    final feed = _open[id];
    if (feed == null) return null;
    _touch(id, feed);
    return feed.piece(k);
  }

  void close(String id) => _open.remove(id)?.end();

  void closeAll() => _open.keys.toList().forEach(close);

  void _touch(String id, _Feed f) {
    f.idle?.cancel();
    f.idle = Timer(idle, () => close(id));
  }
}

class _Feed {
  _Feed(this._process, this._size) {
    _out = _process.stdout.listen(
      (b) {
        _have.add(b);
        // ffmpeg waits while its output isn't taken.
        if (_have.length >= _size * 2) _out.pause();
        _wake();
      },
      onDone: () async {
        final code = await _process.exitCode;
        await _said;
        if (code != 0 && !_ended) _failed = true;
        _done = true;
        _tellAbout();
        _wake();
      },
    );
    _said = _process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((line) {
          final m = _duration.firstMatch(line);
          if (m != null) {
            _seconds ??=
                int.parse(m[1]!) * 3600 +
                int.parse(m[2]!) * 60 +
                double.parse(m[3]!);
          }
          if (line.contains('Output #0')) {
            _tellAbout();
          } else if (!about.isCompleted &&
              line.contains(' Audio: ') &&
              line.contains(', mono')) {
            _mono = true;
          }
          // The connection broke: ffmpeg ends as if the song were over.
          if (line.contains('ends prematurely') ||
              line.contains('Input/output error')) {
            _failed = true;
          }
        });
  }

  static final _duration = RegExp(r'^\s*Duration: (\d+):(\d+):(\d+\.?\d*)');

  final Process _process;
  final int _size;
  final about = Completer<({double? seconds, double gain})>();
  double? _seconds;
  var _mono = false;
  Timer? idle;

  late final StreamSubscription<List<int>> _out;
  late final Future<void> _said;
  final _have = BytesBuilder();
  var _done = false, _failed = false, _ended = false;
  var _next = 0;
  Uint8List? _last;
  Completer<void>? _more;

  void _tellAbout() {
    if (about.isCompleted) return;
    // ffmpeg makes stereo of mono 3 dB quieter; an <audio> element doesn't.
    about.complete((seconds: _seconds, gain: _mono ? sqrt2 : 1.0));
  }

  void _wake() {
    final m = _more;
    _more = null;
    m?.complete();
  }

  Future<Uint8List?> piece(int k) async {
    if (k == _next - 1) return _last;
    if (k != _next) return null;
    while (_have.length < _size && !_done && !_ended) {
      await (_more ??= Completer<void>()).future;
    }
    if (_ended) return null;
    // Asked for twice at once: the other one took it.
    if (k == _next - 1) return _last;
    if (_have.isEmpty && _failed) {
      throw const FileSystemException('The song broke off');
    }
    final all = _have.takeBytes();
    final n = all.length < _size ? all.length : _size;
    if (n < all.length) _have.add(Uint8List.sublistView(all, n));
    if (_out.isPaused) _out.resume();
    _next++;
    return _last = Uint8List.sublistView(all, 0, n);
  }

  void end() {
    if (_ended) return;
    _ended = true;
    idle?.cancel();
    _out.cancel();
    _tellAbout();
    _process.kill(ProcessSignal.sigkill);
    _wake();
  }
}
