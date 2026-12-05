import 'dart:convert';
import 'dart:typed_data';

import 'package:sqlite3/sqlite3.dart';

import '../analysis/audio_features.dart' show AudioFeatures;
import 'catalogue_sync.dart' show phoneLocation;
import 'library_repository.dart' show kFeaturesVersion;

/// The acoustic features of one track, as server.py moves them between the
/// two apps (`stored_features` / `persist_features`): the `song_features`
/// columns, with the timbre BLOB base64-encoded.

/// The file at this phone with [path], as `(song id, codec)`, or null.
({int song, String? codec})? _fileOf(Database db, String path) {
  final r = db.select(
    'SELECT song_id, codec FROM files WHERE location_id = ? AND path = ?',
    [phoneLocation(db), path],
  );
  return r.isEmpty
      ? null
      : (song: r.first['song_id'] as int, codec: r.first['codec'] as String?);
}

/// server.py `stored_features`: null when the track hasn't been analysed
/// (no row, or no bpm).
Map<String, Object?>? storedFeaturesJob(Database db, String path) {
  final rows = db.select(
    'SELECT sf.bpm, sf.energy, sf.brightness, sf.rolloff, sf.beat_strength, '
    'sf.spectral_flatness, sf.spectral_contrast, sf.key_index, sf.timbre, '
    'sf.version AS features_version FROM files f '
    'JOIN song_features sf ON sf.song_id = f.song_id '
    'WHERE f.location_id = ? AND f.path = ?',
    [phoneLocation(db), path],
  );
  if (rows.isEmpty || rows.first['bpm'] == null) return null;
  final r = rows.first;
  final timbre = r['timbre'];
  final v = r['features_version'];
  return {
    'bpm': r['bpm'],
    'energy': r['energy'],
    'brightness': r['brightness'],
    'rolloff': r['rolloff'],
    'beat_strength': r['beat_strength'],
    'spectral_flatness': r['spectral_flatness'],
    'spectral_contrast': r['spectral_contrast'],
    'key_index': r['key_index'],
    'timbre_b64': timbre is Uint8List && timbre.isNotEmpty
        ? base64.encode(timbre)
        : '',
    'features_version': (v is int && v != 0) ? v : kFeaturesVersion,
  };
}

/// Stores an analysis against the song of the file at [path]; a path the
/// library doesn't have has no song to hold it, so it is dropped.
void storeFeatures(
  Database db,
  String path, {
  required Object? bpm,
  required Object? energy,
  required Object? brightness,
  required Object? rolloff,
  required Object? beatStrength,
  required Object? spectralFlatness,
  required Object? spectralContrast,
  required Object? keyIndex,
  required Object? timbre,
  required Object? version,
}) {
  final f = _fileOf(db, path);
  if (f == null) return;
  db.execute(
    '''
    INSERT INTO song_features (song_id, version, codec, bpm, energy, brightness,
        rolloff, beat_strength, spectral_flatness, spectral_contrast, key_index,
        timbre, analysed)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(song_id) DO UPDATE SET
        version = EXCLUDED.version,
        codec = EXCLUDED.codec,
        bpm = EXCLUDED.bpm,
        energy = EXCLUDED.energy,
        brightness = EXCLUDED.brightness,
        rolloff = EXCLUDED.rolloff,
        beat_strength = EXCLUDED.beat_strength,
        spectral_flatness = EXCLUDED.spectral_flatness,
        spectral_contrast = EXCLUDED.spectral_contrast,
        key_index = EXCLUDED.key_index,
        timbre = EXCLUDED.timbre,
        analysed = EXCLUDED.analysed
    ''',
    [
      f.song,
      version ?? 0,
      f.codec,
      bpm,
      energy,
      brightness,
      rolloff,
      beatStrength,
      spectralFlatness,
      spectralContrast,
      keyIndex,
      timbre,
      DateTime.now().millisecondsSinceEpoch / 1000,
    ],
  );
}

/// server.py `persist_features` (db_manager `update_track_features`): store
/// wire-form features against a local file.
void Function(Database) persistFeaturesJob(
  String path,
  Map<String, Object?> dsp,
) => (db) {
  final b64 = dsp['timbre_b64'];
  final timbre = (b64 is String && b64.isNotEmpty) ? base64.decode(b64) : null;
  storeFeatures(
    db,
    path,
    bpm: dsp['bpm'],
    energy: dsp['energy'],
    brightness: dsp['brightness'],
    rolloff: dsp['rolloff'],
    beatStrength: dsp['beat_strength'],
    spectralFlatness: dsp['spectral_flatness'],
    spectralContrast: dsp['spectral_contrast'],
    keyIndex: dsp['key_index'],
    timbre: timbre,
    // dsp.get("features_version", FEATURES_VERSION): a present null stays.
    version: dsp.containsKey('features_version')
        ? dsp['features_version']
        : kFeaturesVersion,
  );
};

/// db_manager `update_track_features`: an on-phone analysis result stored
/// against [path].
void Function(Database) updateTrackFeaturesJob(
  String path,
  AudioFeatures f, [
  int featuresVersion = kFeaturesVersion,
]) =>
    (db) => storeFeatures(
      db,
      path,
      bpm: f.bpm,
      energy: f.energy,
      brightness: f.brightness,
      rolloff: f.rolloff,
      beatStrength: f.beatStrength,
      spectralFlatness: f.spectralFlatness,
      spectralContrast: f.spectralContrast,
      keyIndex: f.keyIndex,
      timbre: f.timbreBlob(),
      version: featuresVersion,
    );
