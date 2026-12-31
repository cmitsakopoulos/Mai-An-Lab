import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'playback.dart';

/// A song's page (Library 4.0 step 2.10b): every field, every file with its
/// technical facts, its history with undo, and how it's been listened to.
/// Songs the phone holds are edited there (the phone keeps their truth and
/// their history); songs this Mac holds are edited and undone here.
class SongPage {
  SongPage(this._cat, this._pb, {this.phoneLive, this.me});
  final Catalogue _cat;
  final MacPlayback _pb;
  final bool Function()? phoneLive;

  /// This computer's id in the catalogue.
  final String? me;

  /// What a person calls the device [id] stands for (its uid, or how that
  /// starts): `mac` is this computer, as in the plays it keeps.
  String _deviceName(String id) {
    if (id == 'mac' || (me != null && me!.startsWith(id))) return 'mac';
    final r = _cat.db.select(
      'SELECT name FROM devices WHERE substr(uid, 1, ?) = ? LIMIT 1',
      [id.length, id],
    );
    return r.isEmpty ? 'A device no longer linked' : r.first['name'] as String;
  }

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
    final files = <Map<String, Object?>>[];
    String? phonePath;
    for (final f in _cat.db.select(
      'SELECT f.*, ${Catalogue.locationName} AS location, l.kind, l.root, l.write_tags, '
      's.meta_rev, (${Catalogue.staleWhere}) AS stale '
      'FROM files f JOIN locations l ON l.id = f.location_id '
      'JOIN songs s ON s.id = f.song_id WHERE f.song_id = ?',
      [sid],
    )) {
      final kind = f['kind'] as String;
      final root = f['root'] as String?;
      final full = kind == 'phone' || root == null
          ? f['path'] as String
          : safePathAt(root, f['path'] as String) ?? '';
      if (kind == 'phone') phonePath ??= full;
      files.add({
        'id': f['id'],
        'location': f['location'],
        'kind': kind,
        'path': full,
        'codec': '${f['codec'] ?? ''}'.toUpperCase(),
        'lossless': isLosslessFile({...f}),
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
    final names = <String, String>{};
    String? device(Object? id) =>
        id == null ? null : names['$id'] ??= _deviceName('$id');
    Map<String, int> count(String k) {
      final m = <String, int>{};
      for (final p in plays) {
        if (p['event'] == 'skipped_early') continue;
        final v = (k == 'device' ? device(p[k]) : p[k] as String?) ?? 'unknown';
        m[v] = (m[v] ?? 0) + 1;
      }
      return m;
    }

    final lrc = storedLyrics(_cat.db, sid);
    final listens = plays.where((p) => p['event'] != 'skipped_early').length;
    return {
      'id': sid,
      'uid': song['uid'],
      'ref': phonePath ?? 'song:$sid',
      'phonePath': phonePath,
      'fields': {for (final f in Catalogue.songFields) f: song[f]},
      'songLyrics': lrc?.toJson(withLines: true),
      'duration': song['duration'],
      'rev': song['meta_rev'],
      'editable': true,
      'files': files,
      'history': [
        for (final h in _cat.history(sid))
          {
            ...h,
            if ('${h['author']}'.startsWith('sync:'))
              'device': device('${h['author']}'.substring(5)),
          },
      ],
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
              'device': device(p['device']),
            },
        ],
      },
    };
  }

  Map<String, Object?> _cleanChanges(Map<String, Object?> changes) {
    for (final k in changes.keys) {
      if (!editable.contains(k)) {
        throw ArgumentError.value(k, 'field', 'can\'t be edited here');
      }
    }
    return {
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
  }

  /// Edits a song this Mac holds; the files follow by projection. Values
  /// are trimmed, an empty one clears the field, numbers are checked.
  int edit(int id, Map<String, Object?> changes, {String author = 'mac'}) =>
      _cat.editSong(id, _cleanChanges(changes), author: author);

  /// Applies [changes] (and optional sequential `track_no` when [renumber])
  /// across [ids]. Returns counts and phone paths for optional live RPC sync.
  Map<String, Object?> batchEdit(
    List<int> ids,
    Map<String, Object?> changes, {
    bool renumber = false,
    int startTrack = 1,
    String author = 'mac',
  }) {
    final clean = _cleanChanges(changes);
    final updated = <int>[];
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      if (_cat.song(id) == null) continue;
      final patch = {...clean, if (renumber) 'track_no': startTrack + i};
      if (patch.isEmpty) continue;
      _cat.editSong(id, patch, author: author);
      updated.add(id);
    }
    final phonePaths = <String>[];
    if (updated.isNotEmpty) {
      final ph = List.filled(updated.length, '?').join(',');
      for (final r in _cat.db.select(
        "SELECT f.path FROM files f JOIN locations l ON l.id = f.location_id "
        "WHERE f.song_id IN ($ph) AND l.kind = 'phone'",
        updated,
      )) {
        final p = r['path'] as String?;
        if (p != null && p.isNotEmpty) phonePaths.add(p);
      }
    }
    return {
      'updated': updated.length,
      'songIds': updated,
      'phonePaths': phonePaths,
    };
  }

  static const _albums =
      'LEFT JOIN albums al ON al.id = s.album_id '
      'LEFT JOIN artists ar ON ar.id = al.artist_id';

  static Map<String, Object?> _shown(Map<String, Object?> t) => {...t}
    ..remove('_albKey')
    ..remove('_albBy');

  /// Catalogue-backed browser for the desktop Metadata Studio (`mode`:
  /// `'tracks'` or `'albums'`). Works whether the phone is live or offline.
  Map<String, Object?> browse({
    String mode = 'tracks',
    String query = '',
    String filter = 'all',
    String sort = 'artist',
    int offset = 0,
    int limit = 100,
  }) {
    final db = _cat.db;
    final hasLrcTable = db
        .select(
          "SELECT 1 FROM sqlite_master WHERE type='table' AND name='song_lyrics'",
        )
        .isNotEmpty;
    final songRows = db.select(
      hasLrcTable
          ? 'SELECT s.*, al.uid AS album_uid, ar.name AS album_by, sl.status AS sl_status, sl.source AS sl_source, sl.fetched AS sl_fetched '
                'FROM songs s $_albums LEFT JOIN song_lyrics sl ON sl.song_id = s.id'
          : 'SELECT s.*, al.uid AS album_uid, ar.name AS album_by, NULL AS sl_status, NULL AS sl_source, NULL AS sl_fetched '
                'FROM songs s $_albums',
    );
    final fileAgg = <int, _FileSummary>{};
    for (final r in db.select(
      'SELECT f.song_id, f.path, f.codec, f.written_rev, l.kind, l.write_tags, '
      '(${Catalogue.staleWhere}) AS is_stale '
      'FROM files f JOIN locations l ON l.id = f.location_id JOIN songs s ON s.id = f.song_id',
    )) {
      final sid = r['song_id'] as int;
      final sum = fileAgg.putIfAbsent(sid, _FileSummary.new);
      final kind = '${r['kind'] ?? ''}';
      final codec = '${r['codec'] ?? ''}'.toUpperCase();
      if (sum.format.isEmpty && codec.isNotEmpty) sum.format = codec;
      if (kind == 'phone') {
        sum.phonePath ??= r['path'] as String?;
      } else {
        sum.hasMac = true;
        if (r['write_tags'] == 1) {
          sum.macWritable = true;
          if (r['is_stale'] == 1) sum.stale = true;
        }
      }
    }

    int missingGenre = 0, missingYear = 0, staleCount = 0;
    int lrcSynced = 0, lrcPlain = 0, lrcInst = 0, lrcMissing = 0;
    final albumKeys = <String>{};
    final words = query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();

    final tracks = <Map<String, Object?>>[];
    for (final s in songRows) {
      final sid = s['id'] as int;
      final fs = fileAgg[sid] ?? _FileSummary();
      final slStatus = s['sl_status'] as String?;
      final tagLrc = (s['lyrics'] as String?)?.trim() ?? '';
      final lrcStatus = switch (slStatus) {
        'synced' => 'synced',
        'plain' => 'plain',
        'instrumental' => 'instrumental',
        'missing' when tagLrc.isNotEmpty => 'tags',
        'missing' => 'missing',
        _ => tagLrc.isNotEmpty ? 'tags' : 'none',
      };
      switch (lrcStatus) {
        case 'synced':
          lrcSynced++;
        case 'plain' || 'tags':
          lrcPlain++;
        case 'instrumental':
          lrcInst++;
        default:
          lrcMissing++;
      }

      final genre = '${s['genre'] ?? ''}'.trim();
      final year = '${s['year'] ?? ''}'.trim();
      if (genre.isEmpty) missingGenre++;
      if (year.isEmpty) missingYear++;
      if (fs.stale) staleCount++;

      final title = '${s['title'] ?? ''}';
      final artist = '${s['artist'] ?? ''}';
      final albumArtist = '${s['album_artist'] ?? ''}';
      final album = '${s['album'] ?? ''}';
      final albKey = album.trim().isEmpty ? '' : '${s['album_uid'] ?? ''}';
      if (albKey.isNotEmpty) albumKeys.add(albKey);

      final keep = switch (filter) {
        'missing_genre' => genre.isEmpty,
        'missing_year' => year.isEmpty,
        'missing_meta' => genre.isEmpty || year.isEmpty || album.trim().isEmpty,
        'stale' => fs.stale,
        'no_lyrics' => lrcStatus == 'none' || lrcStatus == 'missing',
        'plain_lyrics' => lrcStatus == 'plain' || lrcStatus == 'tags',
        'synced_lyrics' => lrcStatus == 'synced',
        'instrumental' => lrcStatus == 'instrumental',
        _ => true,
      };
      if (!keep) continue;

      if (words.isNotEmpty) {
        final hay =
            '$title $artist $albumArtist $album $genre ${s['composer'] ?? ''} ${fs.phonePath ?? ''}'
                .toLowerCase();
        if (!words.every(hay.contains)) continue;
      }

      tracks.add({
        'id': sid,
        'uid': s['uid'],
        'title': title,
        'artist': artist,
        'album_artist': albumArtist,
        'album': album,
        'track_no': s['track_no'],
        'disc_no': s['disc_no'],
        'year': year,
        'genre': genre,
        'composer': s['composer'] ?? '',
        'isrc': s['isrc'] ?? '',
        'mb_recording': s['mb_recording'] ?? '',
        'duration': s['duration'],
        'meta_rev': s['meta_rev'],
        'added': s['created'],
        'phonePath': fs.phonePath,
        'coverRef': fs.phonePath ?? 'song:$sid',
        'hasMac': fs.hasMac,
        'macWritable': fs.macWritable,
        'stale': fs.stale,
        'format': fs.format,
        'lyricsStatus': lrcStatus,
        'lyricsSource': s['sl_source'] ?? (tagLrc.isNotEmpty ? 'tags' : ''),
        '_albKey': albKey,
        '_albBy': s['album_by'],
      });
    }

    int cmpText(Object? a, Object? b) {
      final x = '${a ?? ''}'.toLowerCase(), y = '${b ?? ''}'.toLowerCase();
      if (x.isEmpty != y.isEmpty) return x.isEmpty ? 1 : -1;
      return x.compareTo(y);
    }

    int cmpNum(Object? a, Object? b) => ((a as num?)?.toInt() ?? 999999)
        .compareTo((b as num?)?.toInt() ?? 999999);

    final counts = {
      'songs': songRows.length,
      'albums': albumKeys.length,
      'missingGenre': missingGenre,
      'missingYear': missingYear,
      'stale': staleCount,
      'lyricsSynced': lrcSynced,
      'lyricsPlain': lrcPlain,
      'lyricsInstrumental': lrcInst,
      'lyricsMissing': lrcMissing,
    };

    if (mode == 'albums') {
      final grouped = <String, List<Map<String, Object?>>>{};
      for (final t in tracks) {
        if (t['_albKey'] == '') continue;
        grouped.putIfAbsent(t['_albKey']! as String, () => []).add(t);
      }
      final albums = <Map<String, Object?>>[];
      for (final e in grouped.entries) {
        final list = e.value
          ..sort((a, b) {
            var c = cmpNum(a['disc_no'], b['disc_no']);
            if (c != 0) return c;
            c = cmpNum(a['track_no'], b['track_no']);
            if (c != 0) return c;
            return cmpText(a['title'], b['title']);
          });
        final first = list.first;
        final years = {
          for (final x in list)
            if ('${x['year']}'.isNotEmpty) '${x['year']}',
        };
        final genres = {
          for (final x in list)
            if ('${x['genre']}'.isNotEmpty) '${x['genre']}',
        };
        final phonePaths = [
          for (final x in list)
            if (x['phonePath'] is String) x['phonePath']! as String,
        ];
        albums.add({
          'key': e.key,
          'album': first['album'],
          'artist': first['_albBy'] ?? first['artist'],
          'year': years.length == 1
              ? years.first
              : (years.isEmpty ? '' : 'Mixed'),
          'genre': genres.length == 1
              ? genres.first
              : (genres.isEmpty ? '' : 'Mixed'),
          'trackCount': list.length,
          'songIds': [for (final x in list) x['id']],
          'phonePaths': phonePaths,
          'coverRef': phonePaths.isNotEmpty
              ? phonePaths.first
              : first['coverRef'],
          'hasMac': list.any((x) => x['hasMac'] == true),
          'macWritable': list.any((x) => x['macWritable'] == true),
          'stale': list.any((x) => x['stale'] == true),
          'missing': list
              .where((x) => '${x['genre']}'.isEmpty || '${x['year']}'.isEmpty)
              .length,
          'tracks': [for (final x in list) _shown(x)],
        });
      }
      albums.sort((a, b) {
        final c = switch (sort) {
          'album' => cmpText(a['album'], b['album']),
          'year' => cmpText(b['year'], a['year']),
          'tracks' => ((b['trackCount'] as int?) ?? 0).compareTo(
            (a['trackCount'] as int?) ?? 0,
          ),
          'missing' => ((b['missing'] as int?) ?? 0).compareTo(
            (a['missing'] as int?) ?? 0,
          ),
          _ => cmpText(a['artist'], b['artist']),
        };
        if (c != 0) return c;
        return cmpText(a['album'], b['album']);
      });
      final start = offset.clamp(0, albums.length);
      final end = (start + limit).clamp(start, albums.length);
      return {
        'mode': 'albums',
        'counts': counts,
        'total': albums.length,
        'rows': albums.sublist(start, end),
      };
    }

    tracks.sort((a, b) {
      final c = switch (sort) {
        'title' => cmpText(a['title'], b['title']),
        'album' => cmpText(a['album'], b['album']),
        'year' => cmpText(b['year'], a['year']),
        'recent' => ((b['added'] as num?) ?? 0).compareTo(
          (a['added'] as num?) ?? 0,
        ),
        'missing' =>
          (('${a['genre']}'.isEmpty ? 1 : 0) + ('${a['year']}'.isEmpty ? 1 : 0))
                  .compareTo(
                    ('${b['genre']}'.isEmpty ? 1 : 0) +
                        ('${b['year']}'.isEmpty ? 1 : 0),
                  ) *
              -1,
        _ => cmpText(a['artist'], b['artist']),
      };
      if (c != 0) return c;
      var k = cmpText(a['album'], b['album']);
      if (k != 0) return k;
      k = cmpNum(a['disc_no'], b['disc_no']);
      if (k != 0) return k;
      k = cmpNum(a['track_no'], b['track_no']);
      if (k != 0) return k;
      return cmpText(a['title'], b['title']);
    });
    final start = offset.clamp(0, tracks.length);
    final end = (start + limit).clamp(start, tracks.length);
    return {
      'mode': 'tracks',
      'counts': counts,
      'total': tracks.length,
      'rows': [for (final t in tracks.sublist(start, end)) _shown(t)],
    };
  }

  ({int rev, List<String> skipped}) undo(int id, int rev) =>
      _cat.revert(id, rev);
}

class _FileSummary {
  String? phonePath;
  bool hasMac = false;
  bool macWritable = false;
  bool stale = false;
  String format = '';
}
