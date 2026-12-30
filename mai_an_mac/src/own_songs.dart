import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'features.dart';

/// Songs that no phone has a file of: phones stream them. A phone analyses
/// the songs it has and looks up their lyrics itself; nobody did so for
/// these, so they had no tempo, no place in the graph and no lyrics. This
/// computer has the files, and sync carries what it finds.
///
/// One song after the other, at low priority, and only while [allowed]:
/// where filling in what songs lack is on ([FactsService]).
class OwnSongs {
  OwnSongs(
    this._cat, {
    required this.self,
    required this.allowed,
    required this.analyse,
    required this.lyrics,
    this.onDone,
    this.pause = const Duration(seconds: 1),
  });

  final Catalogue Function() _cat;

  /// This computer's uid.
  final String Function() self;
  final bool Function() allowed;

  /// The features of the file at this path in wire form, null when it can't
  /// be analysed.
  final Future<Map<String, Object?>?> Function(String path) analyse;

  /// Looks up the lyrics of a song and keeps them. Throws
  /// [LyricsLookupError] when nobody can be asked now.
  final Future<void> Function(int song) lyrics;

  /// So many songs got something in this run.
  final void Function(int songs)? onDone;
  final Duration pause;

  Timer? _timer;
  bool _closed = false;
  Future<int>? _run;

  /// Files that can't be analysed: not again until the next start.
  final _bad = <int>{};

  void start({
    Duration first = const Duration(minutes: 2),
    Duration every = const Duration(minutes: 15),
  }) {
    _timer?.cancel();
    _timer = Timer(first, () {
      unawaited(run());
      _timer = Timer.periodic(every, (_) => unawaited(run()));
    });
  }

  void close() {
    _closed = true;
    _timer?.cancel();
  }

  bool get _may => !_closed && allowed();

  /// One pass; a second call joins the one under way. Returns how many songs
  /// got something.
  Future<int> run() =>
      _run ??= _pass().catchError((_) => 0).whenComplete(() => _run = null);

  Future<int> _pass() async {
    if (!_may) return 0;
    final got = <int>{};
    try {
      for (final (id, codec, files) in _toAnalyse()) {
        if (!_may) return got.length;
        final path = files.where((f) => File(f).existsSync()).firstOrNull;
        if (path == null) continue; // a drive that isn't connected
        final f = await analyse(path);
        if (_closed) return got.length;
        if (f == null) {
          _bad.add(id);
          continue;
        }
        _keep(id, codec, f);
        got.add(id);
        await Future<void>.delayed(pause);
      }
      try {
        for (final id in _may ? _toLookUp() : const <int>[]) {
          if (!_may) return got.length;
          await lyrics(id);
          got.add(id);
          await Future<void>.delayed(pause);
        }
      } on LyricsLookupError {
        // Offline or busy: the next pass goes on.
      }
      return got.length;
    } finally {
      if (got.isNotEmpty && !_closed) onDone?.call(got.length);
    }
  }

  static const _noPhone =
      'NOT EXISTS (SELECT 1 FROM files p JOIN locations pl '
      "ON pl.id = p.location_id WHERE p.song_id = s.id AND pl.kind = 'phone')";

  /// The songs without a current analysis, with their files here: those on
  /// this computer's own disk before those on a drive.
  List<(int, String?, List<String>)> _toAnalyse() {
    final out = <int, (int, String?, List<String>)>{};
    for (final r in _cat().db.select(
      'SELECT s.id, f.codec, f.path, l.root FROM songs s '
      'JOIN files f ON f.song_id = s.id JOIN locations l ON l.id = f.location_id '
      'LEFT JOIN song_features sf ON sf.song_id = s.id '
      'WHERE (sf.song_id IS NULL OR sf.version < ?) '
      'AND (l.device IS NULL OR l.device = ?) '
      "AND (l.root IS NOT NULL OR f.path LIKE '/%') AND $_noPhone "
      "ORDER BY s.id, l.kind = 'drive', f.size",
      [featuresVersion, self()],
    )) {
      final id = r['id'] as int;
      if (_bad.contains(id)) continue;
      final path = r['path'] as String, root = r['root'] as String?;
      (out[id] ??= (
        id,
        r['codec'] as String?,
        [],
      )).$3.add(root == null || path.startsWith('/') ? path : '$root/$path');
    }
    return out.values.toList();
  }

  /// The songs nobody looked up the lyrics of.
  List<int> _toLookUp() {
    final db = _cat().db;
    final want = songsWantingLyrics(db).toSet();
    return [
      for (final r in db.select(
        'SELECT s.id FROM songs s WHERE EXISTS (SELECT 1 FROM files f '
        'JOIN locations l ON l.id = f.location_id WHERE f.song_id = s.id '
        'AND (l.device IS NULL OR l.device = ?)) AND $_noPhone ORDER BY s.id',
        [self()],
      ))
        if (want.contains(r['id'])) r['id'] as int,
    ];
  }

  void _keep(int song, String? codec, Map<String, Object?> f) {
    final b64 = f['timbre_b64'];
    _cat().db.execute(
      // The song may have been joined to another meanwhile.
      'INSERT INTO song_features (song_id, version, codec, bpm, energy, '
      'brightness, rolloff, beat_strength, spectral_flatness, '
      'spectral_contrast, key_index, timbre, analysed) '
      'SELECT id, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ? FROM songs WHERE id = ? '
      'ON CONFLICT(song_id) DO UPDATE SET version = excluded.version, '
      'codec = excluded.codec, bpm = excluded.bpm, energy = excluded.energy, '
      'brightness = excluded.brightness, rolloff = excluded.rolloff, '
      'beat_strength = excluded.beat_strength, '
      'spectral_flatness = excluded.spectral_flatness, '
      'spectral_contrast = excluded.spectral_contrast, '
      'key_index = excluded.key_index, timbre = excluded.timbre, '
      'analysed = excluded.analysed',
      [
        f['features_version'] ?? featuresVersion,
        codec,
        f['bpm'],
        f['energy'],
        f['brightness'],
        f['rolloff'],
        f['beat_strength'],
        f['spectral_flatness'],
        f['spectral_contrast'],
        f['key_index'],
        b64 is String && b64.isNotEmpty ? base64.decode(b64) : null,
        DateTime.now().millisecondsSinceEpoch / 1000,
        song,
      ],
    );
  }
}
