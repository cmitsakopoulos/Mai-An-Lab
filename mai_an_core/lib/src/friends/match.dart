import '../catalogue.dart';
import '../fingerprint.dart';

String? _text(Object? v, int max) {
  if (v is! String) return null;
  final t = v.trim();
  if (t.isEmpty) return null;
  return t.length > max ? t.substring(0, max) : t;
}

String? normalIsrc(Object? v) {
  final t = _text(v, 40)?.replaceAll(RegExp(r'[^A-Za-z0-9]'), '').toUpperCase();
  return t != null && RegExp(r'^[A-Z]{2}[A-Z0-9]{3}\d{7}$').hasMatch(t)
      ? t
      : null;
}

final _mbRe = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
);

/// A song as one household describes it to another: identity only, never a
/// file, path, device or stream (Friends plan, section 2).
class ForeignSong {
  const ForeignSong({
    required this.title,
    required this.artist,
    this.album,
    this.isrc,
    this.mbRecording,
    this.mbRelease,
    this.duration,
    this.fingerprint,
  });

  final String title;
  final String artist;
  final String? album;
  final String? isrc;
  final String? mbRecording;

  /// For cover art from Cover Art Archive when the receiver has no copy.
  final String? mbRelease;

  /// Seconds.
  final double? duration;

  /// Chromaprint, only when asked for (it is large).
  final String? fingerprint;

  /// What this household says about one of its songs. [withFingerprint]
  /// adds a fingerprint when a file here has one.
  static ForeignSong? fromCatalogue(
    Catalogue cat,
    String uid, {
    bool withFingerprint = false,
  }) {
    final r = cat.db.select(
      'SELECT s.id, s.title, s.artist, s.album, s.isrc, s.mb_recording, '
      's.duration FROM songs s WHERE s.uid = ?',
      [uid],
    ).firstOrNull;
    if (r == null) return null;
    String? fp;
    if (withFingerprint) {
      fp =
          cat.db.select(
                'SELECT fingerprint FROM files WHERE song_id = ? '
                'AND fingerprint IS NOT NULL LIMIT 1',
                [r['id']],
              ).firstOrNull?['fingerprint']
              as String?;
    }
    return ForeignSong(
      title: '${r['title'] ?? ''}',
      artist: '${r['artist'] ?? ''}',
      album: r['album'] as String?,
      isrc: normalIsrc(r['isrc']),
      mbRecording: r['mb_recording'] as String?,
      duration: (r['duration'] as num?)?.toDouble(),
      fingerprint: fp,
    );
  }

  Map<String, Object?> toJson() => {
    'title': title,
    'artist': artist,
    if (album != null) 'album': album,
    if (isrc != null) 'isrc': isrc,
    if (mbRecording != null) 'mb_recording': mbRecording,
    if (mbRelease != null) 'mb_release': mbRelease,
    if (duration != null) 'duration': duration,
    if (fingerprint != null) 'fingerprint': fingerprint,
  };

  /// Strict: unknown fields are dropped, sizes capped, ids checked.
  static ForeignSong? fromJson(Object? v) {
    if (v is! Map) return null;
    final title = _text(v['title'], 300);
    final artist = _text(v['artist'], 300) ?? '';
    if (title == null) return null;
    final mb = _text(v['mb_recording'], 40)?.toLowerCase();
    final rel = _text(v['mb_release'], 40)?.toLowerCase();
    final d = v['duration'];
    final fp = v['fingerprint'];
    return ForeignSong(
      title: title,
      artist: artist,
      album: _text(v['album'], 300),
      isrc: normalIsrc(v['isrc']),
      mbRecording: mb != null && _mbRe.hasMatch(mb) ? mb : null,
      mbRelease: rel != null && _mbRe.hasMatch(rel) ? rel : null,
      duration: d is num && d > 0 && d < 36000 ? d.toDouble() : null,
      fingerprint: fp is String && fp.length <= 20000 ? fp : null,
    );
  }
}

enum MatchWhere {
  /// A file of it is on this device.
  here,

  /// It's in the household's library, with files on other devices only.
  household,

  /// Not in the library.
  none,
}

enum MatchConfidence { exact, probable }

class ForeignMatch {
  const ForeignMatch(this.where, {this.confidence, this.songUid, this.by});
  static const none = ForeignMatch(MatchWhere.none);

  final MatchWhere where;
  final MatchConfidence? confidence;
  final String? songUid;

  /// What matched: `isrc`, `mb`, `name`, `fingerprint`.
  final String? by;

  bool get found => where != MatchWhere.none;
  bool get probable => confidence == MatchConfidence.probable;

  Map<String, Object?> toJson() => {
    'where': where.name,
    if (confidence != null) 'confidence': confidence!.name,
    if (songUid != null) 'song': songUid,
    if (by != null) 'by': by,
  };
}

/// Finds a friend's song in this library (Friends plan, F0): ISRC, then
/// MusicBrainz recording (both exact), then folded artist + title with a
/// duration within [durationSlack] seconds (probable), then, only with
/// [useFingerprint] and a fingerprint given, Chromaprint similarity among
/// songs of about the same length.
ForeignMatch matchForeign(
  Catalogue cat,
  ForeignSong s, {
  bool useFingerprint = false,
  double durationSlack = 3,
}) {
  final db = cat.db;

  ForeignMatch pick(List<int> ids, MatchConfidence c, String by) {
    if (ids.isEmpty) return ForeignMatch.none;
    // Prefer a song with a file here.
    for (final id in ids) {
      if (_hasLocal(cat, id)) {
        return ForeignMatch(
          MatchWhere.here,
          confidence: c,
          songUid: _uid(cat, id),
          by: by,
        );
      }
    }
    return ForeignMatch(
      MatchWhere.household,
      confidence: c,
      songUid: _uid(cat, ids.first),
      by: by,
    );
  }

  List<int> ids(String sql, List<Object?> args) => [
    for (final r in db.select(sql, args)) r['id'] as int,
  ];

  if (s.isrc != null) {
    final m = pick(
      ids(
        "SELECT id FROM songs WHERE upper(replace(isrc, '-', '')) = ? "
        'ORDER BY id',
        [s.isrc],
      ),
      MatchConfidence.exact,
      'isrc',
    );
    if (m.found) return m;
  }
  if (s.mbRecording != null) {
    final m = pick(
      ids('SELECT id FROM songs WHERE lower(mb_recording) = ? ORDER BY id', [
        s.mbRecording,
      ]),
      MatchConfidence.exact,
      'mb',
    );
    if (m.found) return m;
  }
  final key = Catalogue.matchKey(s.artist, s.title);
  if (key.isNotEmpty) {
    final rows = db.select(
      'SELECT id, duration FROM songs WHERE match_key = ? ORDER BY id',
      [key],
    );
    final close = [
      for (final r in rows)
        if (s.duration == null ||
            r['duration'] == null ||
            ((r['duration'] as num) - s.duration!).abs() <= durationSlack)
          r['id'] as int,
    ];
    final m = pick(close, MatchConfidence.probable, 'name');
    if (m.found) return m;
  }
  if (useFingerprint && s.fingerprint != null && s.duration != null) {
    final rows = db.select(
      'SELECT song_id, fingerprint FROM files '
      'WHERE fingerprint IS NOT NULL AND duration BETWEEN ? AND ?',
      [s.duration! - 5, s.duration! + 5],
    );
    var best = 0.0;
    int? bestId;
    for (final r in rows) {
      final sim = fingerprintSimilarity(
        s.fingerprint!,
        r['fingerprint'] as String,
      );
      if (sim > best) {
        best = sim;
        bestId = r['song_id'] as int;
      }
    }
    if (bestId != null && best >= 0.75) {
      return pick(
        [bestId],
        best >= 0.9 ? MatchConfidence.exact : MatchConfidence.probable,
        'fingerprint',
      );
    }
  }
  return ForeignMatch.none;
}

bool _hasLocal(Catalogue cat, int songId) => cat.db.select(
  "SELECT 1 FROM files WHERE song_id = ? AND origin IS NOT 'mirror' LIMIT 1",
  [songId],
).isNotEmpty;

String _uid(Catalogue cat, int id) =>
    cat.db.select('SELECT uid FROM songs WHERE id = ?', [id]).first['uid']
        as String;
