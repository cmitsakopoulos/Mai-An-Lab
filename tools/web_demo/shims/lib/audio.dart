// An HTML <audio> element for the web demo's player: plays bytes held in
// memory (a file the visitor opened) through a blob URL.
import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

class HtmlAudio {
  HtmlAudio() {
    _el.preload = 'auto';
    _el.onended = ((web.Event _) => _ended.add(null)).toJS;
    _el.ontimeupdate = ((web.Event _) => _tick.add(null)).toJS;
    _el.onloadedmetadata = ((web.Event _) => _tick.add(null)).toJS;
    _el.onerror = ((web.Event _) => _errors.add('This browser cannot play the file')).toJS;
  }

  final _el = web.HTMLAudioElement();
  final _ended = StreamController<void>.broadcast();
  final _tick = StreamController<void>.broadcast();
  final _errors = StreamController<String>.broadcast();
  String? _url;

  Stream<void> get ended => _ended.stream;
  Stream<void> get ticks => _tick.stream;
  Stream<String> get errors => _errors.stream;

  void load(Uint8List bytes, String mime) {
    unload();
    final blob = web.Blob([bytes.toJS].toJS, web.BlobPropertyBag(type: mime));
    _url = web.URL.createObjectURL(blob);
    _el.src = _url!;
  }

  void unload() {
    _el.pause();
    if (_url case final u?) {
      _el.removeAttribute('src');
      _el.load();
      web.URL.revokeObjectURL(u);
    }
    _url = null;
  }

  bool get loaded => _url != null;

  Future<void> play() async {
    try {
      await _el.play().toDart;
    } catch (e) {
      _errors.add('$e');
    }
  }

  void pause() => _el.pause();
  double get position => _el.currentTime.isFinite ? _el.currentTime : 0;
  set position(double s) => _el.currentTime = s;
  double? get duration => _el.duration.isFinite ? _el.duration : null;
  set volume(double v) => _el.volume = v.clamp(0, 1);
}

/// Decodes [bytes] with the browser's codecs to what the app's analyser
/// reads: mono 16-bit little-endian PCM at [rate], from [skipS] seconds in
/// (from the start when the file is shorter), at most [maxS] seconds.
Future<Uint8List> decodePcm16(
  Uint8List bytes, {
  required int rate,
  double skipS = 15,
  double maxS = 120,
}) async {
  final ctx = web.OfflineAudioContext.new(1.toJS, rate, rate.toDouble());
  final decoded =
      await ctx.decodeAudioData(Uint8List.fromList(bytes).buffer.toJS).toDart;
  final total = (decoded.duration * rate).floor();
  final mix = web.OfflineAudioContext.new(1.toJS, total, rate.toDouble());
  final src = mix.createBufferSource()..buffer = decoded;
  src.connect(mix.destination);
  src.start();
  final rendered = await mix.startRendering().toDart;
  final mono = rendered.getChannelData(0).toDart;
  var from = (skipS * rate).floor();
  if (from >= mono.length) from = 0;
  final to = (from + maxS * rate).floor().clamp(0, mono.length);
  final out = ByteData((to - from) * 2);
  for (var i = from; i < to; i++) {
    final v = (mono[i] * 32767).round().clamp(-32768, 32767);
    out.setInt16((i - from) * 2, v, Endian.little);
  }
  return out.buffer.asUint8List();
}
