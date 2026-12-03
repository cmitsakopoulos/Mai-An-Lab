import 'catalogue.dart';

/// What waits for the listener (Library 4.0 step 2.8): unsure matches and
/// proposals, listed the same way on the phone and the Mac.

/// Matches the catalogue wasn't sure of: each a file and the song it
/// might belong to, with enough to decide.
List<Map<String, Object?>> reviewList(Catalogue cat) {
  final out = <Map<String, Object?>>[];
  for (final r in cat.openReviews()) {
    final f = cat.db.select(
      'SELECT f.*, l.name AS location, l.root FROM files f '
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

/// The phone's tag editor (`meta.apply`) names for song fields it can
/// set; a proposal on the phone's song for another field can't be
/// accepted from here.
const kEditorFields = {
  'title': 'title',
  'artist': 'artist',
  'album_artist': 'albumartist',
  'album': 'album',
  'year': 'year',
  'genre': 'genre',
  'track_no': 'tracknumber',
  'disc_no': 'discnumber',
};

/// Open proposals: a file says something other than its song. Each with
/// the song's value beside it and the file that said it.
///
/// A song the phone holds is changed through the phone's tag editor, so
/// those come with the phone file to edit (`phone_path`) and the editor's
/// name for the field (`phone_field`, null when it can't set it): on the
/// Mac for songs another device owns; on the phone ([phoneLocation]) for
/// every song, preferring the file that made the proposal.
List<Map<String, Object?>> proposalList(
  Catalogue cat, {
  int limit = 300,
  int? phoneLocation,
}) {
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
        'SELECT f.path, f.codec, l.name AS location, l.kind FROM files f '
        'JOIN locations l ON l.id = f.location_id WHERE f.id = ?',
        [p['file_id']],
      );
      if (f.isNotEmpty) file = {...f.first};
    }
    final owner = s['owner'] as String?;
    final viaPhone = owner != null || phoneLocation != null;
    String? phonePath;
    if (viaPhone) {
      final f = cat.db.select(
        'SELECT f.path FROM files f JOIN locations l ON l.id = f.location_id '
        'WHERE f.song_id = ? AND '
        '${phoneLocation != null ? 'l.id = ?' : 'l.uid = ?'} '
        'ORDER BY f.id = ? DESC, f.id LIMIT 1',
        [sid, phoneLocation ?? owner, p['file_id']],
      );
      if (f.isNotEmpty) phonePath = f.first['path'] as String;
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
        'owner': owner,
      },
      'file': ?file,
      if (viaPhone) ...{
        'phone_path': phonePath,
        'phone_field': kEditorFields[field],
      },
    });
  }
  return out;
}
