import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'ffmpeg.dart';
import 'home.dart';
import 'shared.dart';
import 'store.dart';

/// `FEATURES_VERSION`: a cached row of any other version is stale.
const featuresVersion = kDspFeaturesVersion;

/// A track's features in wire form (what /dsp/extract answers and
/// /dsp/match returns): the scalars, `timbre_b64`, `features_version`.
Map<String, Object?> wireOf(AudioFeatures f) => {
  'bpm': f.bpm,
  'energy': f.energy,
  'brightness': f.brightness,
  'rolloff': f.rolloff,
  'beat_strength': f.beatStrength,
  'spectral_flatness': f.spectralFlatness,
  'spectral_contrast': f.spectralContrast,
  'key_index': f.keyIndex,
  'timbre_b64': base64.encode(f.timbreBlob()),
  'features_version': featuresVersion,
};

Map<String, Object?> _extractInIsolate(String pcmPath, int sr) =>
    wireOf(extractFeaturesFromPcmBytes(File(pcmPath).readAsBytesSync(), sr));

/// Decode [audio] with ffmpeg and extract its features on a worker isolate:
/// the same pipeline as the phone's `analyzeTrack`.
Future<Map<String, Object?>> analyseFile(
  Ffmpeg ffmpeg,
  String audio,
  Directory scratch,
) async {
  final pcm = '${scratch.path}/dsp_${pid}_${_seq++}.pcm';
  try {
    await ffmpeg.decodePcm(audio, pcm);
    return await Isolate.run(() => _extractInIsolate(pcm, kDspSampleRate));
  } finally {
    try {
      File(pcm).deleteSync();
    } catch (_) {}
  }
}

int _seq = 0;

/// The Mac's feature cache (Flet: tools/offload_cache/feature_cache.db): a
/// phone asking about a track the Mac already analysed gets the answer
/// without uploading the audio again. Rows live in `companion.db`.
class FeatureCache {
  FeatureCache(this._home);
  final MaiAnHome _home;
  Store get _store => _home.store;

  int get length =>
      _store.db.select('SELECT count(*) AS n FROM features').first['n'] as int;

  /// Import `features.jsonl` from before companion.db (once).
  void load() {
    _store.importLegacy(_home.featuresFile, (text) {
      _store.db.execute('DELETE FROM features');
      for (final line in const LineSplitter().convert(text)) {
        if (line.isEmpty) continue;
        try {
          final m = jsonDecode(line) as Map<String, Object?>;
          _write(m['path']! as String, m);
        } catch (_) {
          // A torn last line from a crash: skip it.
        }
      }
    });
  }

  /// The cached wire row for [path], only if it is the current version.
  Map<String, Object?>? get(String path) {
    final r = _store.db.select(
      'SELECT body FROM features WHERE path = ? AND version = ?',
      [path, featuresVersion],
    );
    if (r.isEmpty) return null;
    try {
      return (jsonDecode(r.first['body'] as String) as Map<String, Object?>)
        ..remove('path');
    } catch (_) {
      return null;
    }
  }

  void put(String path, Map<String, Object?> wire) => _write(path, wire);

  void _write(String path, Map<String, Object?> wire) {
    final row = {...wire}..remove('path');
    _store.db.execute(
      'INSERT INTO features (path, version, body) VALUES (?, ?, ?) '
      'ON CONFLICT (path) DO UPDATE SET version = excluded.version, '
      'body = excluded.body',
      [path, row['features_version'], jsonEncode(row)],
    );
  }

  /// Nothing to flush: each row is written as it comes.
  Future<void> close() async {}
}

/// At most [size] jobs at once.
class Pool {
  Pool(this._size);
  int _size;
  int _active = 0;
  final _waiting = Queue<Completer<void>>();

  /// How many jobs run at once. Lowering it lets running jobs finish.
  int get size => _size;
  set size(int n) {
    _size = n < 1 ? 1 : n;
    while (_active < _size && _waiting.isNotEmpty) {
      _active++;
      _waiting.removeFirst().complete();
    }
  }

  Future<T> run<T>(Future<T> Function() job) async {
    if (_active >= _size) {
      final c = Completer<void>();
      _waiting.add(c);
      await c.future;
    } else {
      _active++;
    }
    try {
      return await job();
    } finally {
      if (_waiting.isNotEmpty && _active <= _size) {
        _waiting.removeFirst().complete();
      } else {
        _active--;
      }
    }
  }
}
