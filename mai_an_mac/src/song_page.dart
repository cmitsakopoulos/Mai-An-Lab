import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'playback.dart';

/// A song's page (Library 4.0 step 2.10b): every field, every file with its
/// technical facts, its history with undo, and how it's been listened to.
/// Songs the phone holds are edited there (the phone keeps their truth and
/// their history); songs this Mac holds are edited and undone here.
class SongPage {
  SongPage(this._cat, this._pb, {this.phoneLive});
  final Catalogue _cat;
  final MacPlayback _pb;
  final bool Function()? phoneLive;

  /// Fields the page edits for a song this Mac holds.
  static const editable = [
    'title',
    'artist',
    'album_artist',
    'album',
    'track_no',
    'disc_no',
    'year',
    'genre',
    'composer',
    'isrc',
  ];

  Map<String, Object?>? describe(String ref) {
    final sid = _pb.songOf(ref);
    final song = sid == null ? null : _cat.song(sid);
    if (sid == null || song == null) return null;
    final owner = song['owner'] as String?;
    final ownerRow = owner == null
        ? null
        : _cat.db.select('SELECT name, kind FROM locations WHERE uid = ?', [
            owner,
          ]).firstOrNull;
    final files = <Map<String, Object?>>[];
    String? phonePath;
    for (final f in _cat.db.select(
      'SELECT f.*, l.name AS location, l.kind, l.root, l.write_tags, '
      's.meta_rev, (${Catalogue.staleWhere}) AS stale '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'JOIN songs s ON s.id = f.song_id WHERE f.song_id = ?',
      [sid],
    )) {
      final kind = f['kind'] as String;
      final root = f['root'] as String?;
      final full = kind == 'phone' || root == null
          ? f['path'] as String
          : pathAt(root, f['path'] as String);
      if (kind == 'phone') phonePath ??= full;
      files.add({
        'id': f['id'],
        'location': f['location'],
        'kind': kind,
        'path': full,
        'codec': '${f['codec'] ?? ''}'.toUpperCase(),
        'lossless': MacPlayback.isLossless({...f}),
        'bitrate': f['bitrate'],
        'sample_rate': f['sample_rate'],
        'bit_depth': f['bit_depth'],
        'channels': f['channels'],
        'size': f['size'],
        'duration': f['duration'],
        'added': f['added'],
        'on': kind == 'phone'
            ? (phoneLive?.call() ?? false)
            : root != null && File(full).existsSync(),
        // Tags waiting to be written (only where they are).
        'stale': f['write_tags'] == 1 && f['stale'] == 1,
        'tagsOff': kind != 'phone' && f['write_tags'] != 1,
        'unread': f['origin'] == '3x',
      });
    }
    files.sort(
      (a, b) => (a['kind'] == 'phone' ? 0 : 1) - (b['kind'] == 'phone' ? 0 : 1),
    );
    final plays = _cat.db.select(
      'SELECT at, event, seconds, source, device FROM plays '
      'WHERE song_id = ? ORDER BY at DESC',
      [sid],
    );
    Map<String, int> count(String k) {
      final m = <String, int>{};
      for (final p in plays) {
        if (p['event'] == 'skipped_early') continue;
        final v = '${p[k] ?? 'unknown'}';
        m[v] = (m[v] ?? 0) + 1;
      }
      return m;
    }

    final listens = plays.where((p) => p['event'] != 'skipped_early').length;
    return {
      'id': sid,
      'uid': song['uid'],
      'ref': phonePath ?? 'song:$sid',
      'phonePath': phonePath,
      'fields': {for (final f in Catalogue.songFields) f: song[f]},
      'duration': song['duration'],
      'rev': song['meta_rev'],
      'owner': owner == null ? null : (ownerRow?['name'] ?? 'another device'),
      'ownerKind': ownerRow?['kind'],
      'editable': owner == null,
      'files': files,
      'history': owner == null ? _cat.history(sid) : const [],
      'plays': {
        'listens': listens,
        'skips': plays.length - listens,
        'seconds': plays.fold<double>(
          0,
          (s, p) => s + ((p['seconds'] as num?) ?? 0),
        ),
        'first': plays.isEmpty ? null : plays.last['at'],
        'last': plays.isEmpty ? null : plays.first['at'],
        'byDevice': count('device'),
        'bySource': count('source'),
        'recent': [
          for (final p in plays.take(20))
            {
              'at': p['at'],
              'event': p['event'],
              'source': p['source'],
              'device': p['device'],
            },
        ],
      },
    };
  }

  /// Edits a song this Mac holds; the files follow by projection. Values
  /// are trimmed, an empty one clears the field, numbers are checked.
  int edit(int id, Map<String, Object?> changes, {String author = 'mac'}) {
    for (final k in changes.keys) {
      if (!editable.contains(k)) {
        throw ArgumentError.value(k, 'field', 'can\'t be edited here');
      }
    }
    final clean = <String, Object?>{
      for (final e in changes.entries)
        e.key: switch (e.value) {
          null => null,
          String s when s.trim().isEmpty => null,
          String s when e.key == 'track_no' || e.key == 'disc_no' =>
            int.tryParse(s.trim()) ??
                (throw ArgumentError.value(s, e.key, 'not a number')),
          String s => s.trim(),
          num n => n,
          final v => throw ArgumentError.value(v, e.key, 'not text'),
        },
    };
    return _cat.editSong(id, clean, author: author);
  }

  ({int rev, List<String> skipped}) undo(int id, int rev) =>
      _cat.revert(id, rev);
}
