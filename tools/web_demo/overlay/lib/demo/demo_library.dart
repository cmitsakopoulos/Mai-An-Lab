import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

// A made-up library for the web demo. Every artist, album and song name is
// invented; the paths point nowhere.
const _artists = [
  ('Lumen Harbour', 'Electronic', ['Low Tide Signals', 'Night Ferry']),
  ('The Paper Kites Club', 'Indie Rock', ['Small Rooms', 'Fieldwork']),
  ('Nadia Okoro', 'Jazz', ['Blue Hours', 'Second Line Sketches']),
  ('Hollow Pines', 'Folk', ['Cedar & Smoke']),
  ('Kaito Mirai', 'Electronic', ['Neon Arcade', 'Glass City']),
  ('Marisol Vega', 'Latin', ['Calle Luna']),
  ('Orbit Kids', 'Pop', ['Satellite Summer', 'Comet Tail']),
  ('Eskerfield', 'Ambient', ['Slow Weather']),
];
const _words = [
  'Northern Light', 'Halfway Home', 'Paper Moon', 'Static Bloom', 'Undertow',
  'Glasshouse', 'Late Train', 'Silver Thread', 'Open Water', 'Afterglow',
  'Little Fires', 'Echo Park', 'Weightless', 'Sundial', 'Harbour Lights',
  'Slow Motion', 'Driftwood', 'Midnight Run', 'Wildflower', 'Blue Room',
];

List<(String, List<Object?>)> demoSeed() {
  final out = <(String, List<Object?>)>[];
  var album = 0, track = 0, word = 0;
  for (var a = 0; a < _artists.length; a++) {
    final (name, genre, albums) = _artists[a];
    out.add(('INSERT INTO artists (id, name) VALUES (?, ?)', [a + 1, name]));
    for (final title in albums) {
      album++;
      out.add((
        'INSERT INTO albums (id, artist_id, title, genre, year) VALUES (?, ?, ?, ?, ?)',
        [album, a + 1, title, genre, '${2014 + album % 11}'],
      ));
      for (var n = 1; n <= 8; n++) {
        track++;
        final t = _words[word++ % _words.length];
        out.add((
          'INSERT INTO tracks (album_id, title, track_num, path, added_date, duration, format) '
              'VALUES (?, ?, ?, ?, ?, ?, ?)',
          [album, t, n, '/demo/music/$name/$title/$n $t.flac', 1700000000 + track * 3600, 150 + (track * 37) % 180, 'flac'],
        ));
        if (track % 3 == 0) {
          out.add((
            'INSERT INTO play_counts (track_path, count, last_played) VALUES (?, ?, ?)',
            ['/demo/music/$name/$title/$n $t.flac', 1 + track % 17, 1765000000 + track],
          ));
        }
      }
    }
  }
  return out;
}

/// Made-up analysis results for a made-up track: each genre has its own
/// sound, each artist a variation on it, each track a little noise. The
/// app's own graph build turns these into station coordinates, as it does
/// with real analysis. (The visitor's own files get the real analysis.)
Map<String, Object?>? demoFeatures(String path) {
  final parts = path.split('/');
  if (parts.length < 6 || parts[2] != 'music') return null;
  final artist = _artists.where((a) => a.$1 == parts[3]).firstOrNull;
  if (artist == null) return null;
  final genre = artist.$2;
  final g = Random(genre.hashCode), a = Random(artist.$1.hashCode);
  final t = Random(path.hashCode);
  double around(double centre, double spread, Random r) =>
      centre + (r.nextDouble() * 2 - 1) * spread;
  final timbre = ByteData(68 * 4);
  for (var i = 0; i < 68; i++) {
    final double base, scale;
    if (i < 20) {
      base = i == 0 ? -180 : 40 / (i + 1);
      scale = i == 0 ? 60 : 25 / (i + 1);
    } else if (i < 40) {
      base = 30 / (i - 18);
      scale = 12 / (i - 18);
    } else {
      base = 0.5;
      scale = 0.4;
    }
    final v = base + (g.nextDouble() * 2 - 1) * scale
        + (a.nextDouble() * 2 - 1) * scale * 0.35
        + (t.nextDouble() * 2 - 1) * scale * 0.12;
    timbre.setFloat32(i * 4, v, Endian.little);
  }
  final tempo = {'Electronic': 124.0, 'Indie Rock': 132.0, 'Jazz': 96.0,
      'Folk': 88.0, 'Latin': 104.0, 'Pop': 118.0, 'Ambient': 72.0}[genre] ?? 110;
  return {
    'bpm': around(tempo, 6, t),
    'energy': around(genre == 'Ambient' ? 0.04 : 0.15, 0.03, t),
    'brightness': around(1500 + g.nextDouble() * 1800, 250, t),
    'rolloff': around(3500 + g.nextDouble() * 3000, 500, t),
    'beat_strength': around(0.6 + g.nextDouble() * 1.2, 0.15, t),
    'spectral_flatness': around(0.02, 0.01, t),
    'spectral_contrast': around(18 + g.nextDouble() * 10, 2, t),
    'key_index': t.nextInt(12),
    'timbre_b64': base64.encode(timbre.buffer.asUint8List()),
  };
}
