import 'catalogue.dart';
import 'copies.dart';

/// What one device holds of the library.
class DeviceHolds {
  DeviceHolds(this.uid);
  final String uid;
  int songs = 0, files = 0, bytes = 0;

  /// Songs it holds a lossless file of, and those no other device does.
  int lossless = 0, onlyLossless = 0;

  /// Songs no other device has any file of.
  int only = 0;

  Map<String, Object?> toJson() => {
    'songs': songs,
    'files': files,
    'bytes': bytes,
    'lossless': lossless,
    'only_lossless': onlyLossless,
    'only': only,
  };
}

/// How the library is doing: the one catalogue every device shares, apart
/// from the files each device holds. Read from the catalogue alone, so every
/// device can say it; it changes nothing.
class LibraryHealth {
  LibraryHealth._();

  factory LibraryHealth.of(Catalogue cat) {
    final h = LibraryHealth._();
    int count(String sql) => cat.db.select(sql).first.values.first as int;
    h
      ..songs = count('SELECT COUNT(*) FROM songs')
      ..playlists = count('SELECT COUNT(*) FROM playlists')
      ..plays = count('SELECT COUNT(*) FROM plays')
      ..waiting = count('SELECT COUNT(*) FROM sync_pending')
      ..review = count(
        "SELECT COUNT(*) FROM match_review WHERE state = 'open'",
      );
    for (final MapEntry(key: name, value: blank) in _blanks.entries) {
      h.gaps[name] = count('SELECT COUNT(*) FROM songs WHERE $blank');
    }

    // Each song's devices, and whether one holds it lossless.
    final on = <int, Map<String, bool>>{};
    for (final r in cat.db.select(
      'SELECT f.song_id, COALESCE(l.device, l.uid) AS dev, f.codec, '
      'f.bit_depth, COUNT(*) AS n, SUM(COALESCE(f.size, 0)) AS bytes '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'GROUP BY f.song_id, dev, f.codec, f.bit_depth',
    )) {
      final uid = '${r['dev']}';
      final d = h.devices[uid] ??= DeviceHolds(uid);
      d.files += r['n'] as int;
      d.bytes += (r['bytes'] as num).toInt();
      final song = on[r['song_id'] as int] ??= {};
      song[uid] = (song[uid] ?? false) || isLosslessFile(r);
    }
    h.nowhere = h.songs - on.length;
    for (final song in on.values) {
      final lossless = [
        for (final e in song.entries)
          if (e.value) e.key,
      ];
      for (final uid in song.keys) {
        h.devices[uid]!.songs++;
      }
      for (final uid in lossless) {
        h.devices[uid]!.lossless++;
      }
      if (song.length == 1) h.devices[song.keys.single]!.only++;
      if (lossless.length == 1) h.devices[lossless.single]!.onlyLossless++;
    }
    return h;
  }

  static const _blanks = {
    'artist': "COALESCE(artist, '') = ''",
    'album': "COALESCE(album, '') = ''",
    'year': 'year IS NULL',
    'genre': "COALESCE(genre, '') = ''",
    'track_no': 'track_no IS NULL',
  };

  int songs = 0, playlists = 0, plays = 0;

  /// Songs no device has a file of.
  int nowhere = 0;

  /// Changes that came by sync and wait for what they point at.
  int waiting = 0;

  /// Songs that may be the same one, for a person to decide.
  int review = 0;

  /// How many songs lack each detail.
  final gaps = <String, int>{};
  final devices = <String, DeviceHolds>{};

  Map<String, Object?> toJson() => {
    'songs': songs,
    'playlists': playlists,
    'plays': plays,
    'nowhere': nowhere,
    'waiting': waiting,
    'review': review,
    'gaps': gaps,
    'devices': {for (final d in devices.values) d.uid: d.toJson()},
  };
}
