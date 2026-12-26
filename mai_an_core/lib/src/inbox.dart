import 'catalogue.dart';

/// What waits for the listener (Library 4.0 step 2.8): unsure matches and
/// proposals, listed the same way on the phone and the Mac.

/// Matches the catalogue wasn't sure of: each a file and the song it
/// might belong to, with enough to decide.
List<Map<String, Object?>> reviewList(Catalogue cat) {
  final out = <Map<String, Object?>>[];
  for (final r in cat.openReviews()) {
    final f = cat.db.select(
      'SELECT f.*, ${Catalogue.locationName} AS location, l.root FROM files f '
      'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
      [r['file_id']],
    );
    if (f.isEmpty) continue;
    final file = f.first;
    final mine = cat.song(file['song_id'] as int);
    final other = cat.song(r['song_id'] as int);
    if (mine == null || other == null) continue;
    Map<String, Object?> brief(Map<String, Object?> s) => {
      'id': s['id'],
      'title': s['title'],
      'artist': s['artist'],
      'album': s['album'],
      'year': s['year'],
      'duration': s['duration'],
      'files': [
        for (final x in cat.files(s['id'] as int))
          {
            'location': x['location'],
            'path': x['path'],
            'codec': x['codec'],
            'duration': x['duration'],
          },
      ],
    };
    out.add({
      'id': r['id'],
      'reason': r['reason'],
      'file': {
        'location': file['location'],
        'path': file['path'],
        'codec': file['codec'],
        'duration': file['duration'],
      },
      'song': brief(mine),
      'candidate': brief(other),
    });
  }
  return out;
}

/// Open proposals: a file says something other than its song. Each with
/// the song's value beside it and the file that said it.
List<Map<String, Object?>> proposalList(Catalogue cat, {int limit = 300}) {
  final out = <Map<String, Object?>>[];
  final songs = <int, Map<String, Object?>?>{};
  for (final p in cat.openProposals(limit: limit)) {
    final sid = p['song_id'] as int;
    final s = songs.putIfAbsent(sid, () => cat.song(sid));
    if (s == null) continue;
    final field = p['field'] as String;
    Map<String, Object?>? file;
    if (p['file_id'] != null) {
      final f = cat.db.select(
        'SELECT f.path, f.codec, ${Catalogue.locationName} AS location, l.kind FROM files f '
        'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
        [p['file_id']],
      );
      if (f.isNotEmpty) file = {...f.first};
    }
    out.add({
      'id': p['id'],
      'at': p['at'],
      'source': p['source'],
      'field': field,
      'value': p['value'],
      'current': s[field],
      'song': {
        'id': sid,
        'title': s['title'],
        'artist': s['artist'],
        'album': s['album'],
      },
      'file': ?file,
    });
  }
  return out;
}
