import 'dart:convert';

import 'package:mai_an_core/catalogue.dart';

import '../src/home.dart';

/// A phone's library as sync leaves it in the Mac's `catalogue.db` (4.5):
/// a phone location, each track a song with a file there, plays under the
/// phone's device, playlists with their entries.
///
/// [body] has the shape the pages' rows have: `tracks` `{p, t, a, al, d, f,
/// g, y, br, ad}`, `playlists` `{id, name, color, smart, paths}` and
/// `plays` `{p, at, e, s}`. A track's `u` is its song's uid; `songs` (by
/// `u`) set the song's own fields.
Catalogue seedPhone(
  MaiAnHome home,
  Map<String, Object?> body, {
  String device = 'Pixel',
  String location = 'pixel',
}) {
  final cat = home.catalogue;
  final loc = cat.ensureLocation(uid: location, kind: 'phone', name: device);
  final songOf = <String, int>{};
  for (final t in (body['tracks'] as List? ?? const []).cast<Map>()) {
    final p = t['p'] as String;
    String? text(String k) {
      final v = t[k];
      return v == null || '$v'.isEmpty ? null : '$v';
    }

    final r = cat.addFile(
      loc,
      p,
      tags: {
        'title': text('t') ?? p.split('/').last,
        'artist': text('a'),
        'album': text('al'),
        'genre': text('g'),
        'year': text('y'),
      },
      facts: FileFacts(
        codec: text('f')?.toLowerCase(),
        bitrate: (t['br'] as num?)?.toInt(),
        duration: (t['d'] as num?)?.toDouble(),
      ),
      added: (t['ad'] as num?)?.toDouble(),
    );
    songOf[p] = r.songId;
    if (t['u'] is String) {
      cat.db.execute('UPDATE songs SET uid = ? WHERE id = ?', [
        t['u'],
        r.songId,
      ]);
    }
  }
  // The song's own fields, by its uid (`u`), as a phone's catalogue says them.
  for (final s in (body['songs'] as List? ?? const []).cast<Map>()) {
    cat.db.execute(
      'UPDATE songs SET title = COALESCE(?, title), '
      'artist = COALESCE(?, artist), album = COALESCE(?, album), '
      'duration = COALESCE(?, duration), meta_rev = COALESCE(?, meta_rev) '
      'WHERE uid = ?',
      [s['title'], s['artist'], s['album'], s['d'], s['rev'], s['u']],
    );
  }
  for (final r in (body['plays'] as List? ?? const []).cast<Map>()) {
    final song = songOf[r['p']];
    if (song == null) continue;
    cat.recordPlay(
      song,
      at: (r['at'] as num).toDouble(),
      event: '${r['e']}',
      seconds: (r['s'] as num?)?.toDouble(),
      device: device,
    );
  }
  for (final p in (body['playlists'] as List? ?? const []).cast<Map>()) {
    cat.db.execute(
      'INSERT INTO playlists (id, uid, name, color, smart, created) '
      'VALUES (?, ?, ?, ?, ?, ?)',
      [
        p['id'],
        cat.newUid(),
        p['name'],
        p['color'],
        p['smart'] is Map ? jsonEncode(p['smart']) : p['smart'],
        p['created'] ?? 0,
      ],
    );
    var at = 0.0;
    for (final path in (p['paths'] as List? ?? const []).cast<String>()) {
      final song = songOf[path];
      if (song == null) continue;
      cat.db.execute(
        'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
        'VALUES (?, ?, ?, ?)',
        [cat.newUid(), p['id'], song, at++],
      );
    }
  }
  return cat;
}
