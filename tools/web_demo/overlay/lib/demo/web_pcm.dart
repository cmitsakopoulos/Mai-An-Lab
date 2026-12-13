// The web demo's PCM decoder: the browser decodes a file the visitor
// opened, and the app's own analyser (analysis/) measures it.
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:maian_web_shims/audio.dart';
import 'package:maian_web_shims/io.dart' show MemDisk;

import '../analysis/audio_features.dart';
import '../analysis/dsp_analyser.dart';

class WebPcmDecoder implements PcmDecoder {
  static var _n = 0;

  @override
  Future<DecodedPcm> decode(String path) async {
    final bytes = MemDisk.files[MemDisk.norm(path)];
    if (bytes == null || bytes.isEmpty) {
      throw StateError('no audio for $path in the demo');
    }
    final pcm = await decodePcm16(
      bytes,
      rate: kDspSampleRate,
      maxS: kDspMaxSeconds.toDouble(),
    );
    final out = '/demo/tmp/pcm_${_n++}.pcm';
    MemDisk.put(out, pcm);
    debugPrint('Demo: decoded ${pcm.length ~/ 2} samples for analysis');
    return (path: out, sampleRate: kDspSampleRate);
  }
}
