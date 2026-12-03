import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';

import 'library_link.dart';
import 'library_where.dart';
import 'playback.dart';
import 'song_page.dart';

/// Your library from any tool (4.1, step 3.1): an MCP server inside
/// `maian`, so Claude Desktop, Claude Code or any MCP client on this Mac
/// can search the library, read a song with its files and history, edit or
/// suggest metadata, and find duplicates and gaps.
///
/// Writes go through the same checks as the Companion's song page and are
/// revisions by `mcp:<client>`, so each one can be undone. One song this Mac
/// holds is changed at once; anything else (several songs, or a song the
/// phone holds) becomes suggestions the listener accepts or turns down in
/// Settings → Library & Files → To review, as the plan asks ("bulk changes
/// ask for confirmation in the Companion").
class McpTools {
  McpTools({
    required this.cat,
    required this.songs,
    required this.where,
    this.library,
    this.onChange,
  });

  final Catalogue cat;
  final SongPage songs;
  final LibraryWhere where;
  final LibraryLink? library;

  /// After a write: the page fetches again, files follow.
  final void Function()? onChange;

  static const _fieldDoc =
      'Fields: title, artist, album_artist, album, track_no, disc_no, year, '
      'genre, composer, isrc.';

  static const gapKinds = {
    'missing_year': 'year',
    'missing_genre': 'genre',
    'missing_album': 'album',
    'missing_artist': 'artist',
    'missing_album_artist': 'album_artist',
    'missing_track_no': 'track_no',
    'missing_composer': 'composer',
    'missing_isrc': 'isrc',
    'not_on_phone': null,
    'only_on_phone': null,
    'tags_waiting': null,
    'low_bitrate': null,
  };

  /// The tools, as `tools/list` answers them.
  List<Map<String, Object?>> get definitions => [
    _tool(
      'search_songs',
      'Search the Mai An music library (the phone\'s songs and this Mac\'s '
          'folders and drives). Every word must match the title, artist, '
          'album, album artist or genre; case and accents don\'t matter. '
          'An empty query lists songs. Each result has the song id the '
          'other tools take, and where its copies are.',
      {
        'query': {'type': 'string', 'description': 'Words to find.'},
        'where': {
          'type': 'string',
          'enum': [...LibraryWhere.filters],
          'description':
              'Only songs only on this Mac, only on the phone, with a '
              'lossless copy, or with tags waiting to be written.',
        },
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 200},
        'offset': {'type': 'integer', 'minimum': 0},
      },
    ),
    _tool(
      'get_song',
      'Everything about one song: every field (lyrics included), every '
          'copy with its technical facts (codec, bit depth, sample rate, '
          'bitrate, size, path), how it has been listened to, and, for '
          'songs this Mac holds, its edit history (each change\'s rev, for '
          'undo_edit).',
      {
        'id': {'type': 'integer', 'description': 'The song id.'},
      },
      required: ['id'],
    ),
    _tool(
      'edit_song',
      'Change one song\'s metadata. $_fieldDoc A song this Mac holds is '
          'changed now, as one revision that undo_edit can undo, and its '
          'files follow where the listener lets tags be written. A song the '
          'phone holds can\'t be changed from here: the changes become '
          'suggestions the listener accepts in the Companion. An empty '
          'value clears a field. For several songs use suggest_changes.',
      {
        'id': {'type': 'integer'},
        'changes': {
          'type': 'object',
          'description': 'Field → new value.',
          'additionalProperties': {
            'type': ['string', 'integer', 'null'],
          },
        },
      },
      required: ['id', 'changes'],
    ),
    _tool(
      'suggest_changes',
      'Suggest metadata changes for one or many songs. Nothing changes '
          'until the listener accepts each one in the Mai An Companion '
          '(Settings → Library & Files → To review). Use this for bulk '
          'fixes and for songs the phone holds. $_fieldDoc Values equal to '
          'the song\'s, or already suggested, are skipped.',
      {
        'songs': {
          'type': 'array',
          'maxItems': 500,
          'items': {
            'type': 'object',
            'properties': {
              'id': {'type': 'integer'},
              'changes': {
                'type': 'object',
                'additionalProperties': {
                  'type': ['string', 'integer'],
                },
              },
            },
            'required': ['id', 'changes'],
          },
        },
      },
      required: ['songs'],
    ),
    _tool(
      'undo_edit',
      'Undo one change to a song this Mac holds (a rev from get_song\'s '
          'history). Puts back what it replaced; fields changed again since '
          'stay as they are and are named in the answer.',
      {
        'id': {'type': 'integer'},
        'rev': {'type': 'integer'},
      },
      required: ['id', 'rev'],
    ),
    _tool(
      'find_duplicates',
      'Songs that look like the same recording: the same artist and title '
          '(case, accents, punctuation and "feat." ignored) on separate '
          'songs, and matches a scan wasn\'t sure of. Merging is done by '
          'the listener in the Companion.',
      {
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 200},
      },
    ),
    _tool(
      'find_gaps',
      'Songs with something missing: a field (missing_year, missing_genre, '
          '…), no copy on the phone (not_on_phone), no copy on this Mac '
          '(only_on_phone), tags waiting to be written (tags_waiting), or '
          'only lossy copies under 192 kbps (low_bitrate). Answers the '
          'total and the first songs.',
      {
        'kind': {
          'type': 'string',
          'enum': [...gapKinds.keys],
        },
        'limit': {'type': 'integer', 'minimum': 1, 'maximum': 500},
      },
      required: ['kind'],
    ),
    _tool(
      'listening',
      'What the listener has heard over the last days (0 = all time), on '
          'the phone and this Mac: time listened, listens, skips, and the '
          'top artists, albums, songs and genres.',
      {
        'days': {'type': 'integer', 'minimum': 0, 'maximum': 3650},
      },
    ),
  ];

  static Map<String, Object?> _tool(
    String name,
    String description,
    Map<String, Object?> props, {
    List<String> required = const [],
  }) => {
    'name': name,
    'description': description,
    'inputSchema': {
      'type': 'object',
      'properties': props,
      if (required.isNotEmpty) 'required': required,
    },
  };

  /// Runs tool [name]. A mistake the caller can fix throws [McpToolError].
  Object? call(String name, Map<String, Object?> args, {required String by}) {
    try {
      return switch (name) {
        'search_songs' => _search(args),
        'get_song' => _get(_int(args, 'id')),
        'edit_song' => _edit(args, by),
        'suggest_changes' => _suggest(args, by),
        'undo_edit' => _undo(_int(args, 'id'), _int(args, 'rev')),
        'find_duplicates' => _duplicates(_limit(args, 50, 200)),
        'find_gaps' => _gaps(args),
        'listening' => _listening(args),
        _ => throw McpToolError('No tool "$name".'),
      };
    } on ArgumentError catch (e) {
      throw McpToolError(
        e.invalidValue == null
            ? '${e.message}'
            : '${e.name ?? 'value'} ${jsonEncode(e.invalidValue)}: ${e.message}',
      );
    } on StateError catch (e) {
      throw McpToolError(e.message);
    }
  }

  static int _int(Map<String, Object?> a, String k) {
    final v = a[k];
    if (v is int) return v;
    if (v is num && v == v.roundToDouble()) return v.toInt();
    throw McpToolError('"$k" must be a whole number.');
  }

  static int _limit(Map<String, Object?> a, int def, int max) {
    final v = a['limit'];
    return v is num ? v.toInt().clamp(1, max) : def;
  }

  // ── Search ──

  String _hayKey = '';
  final _hay = <(int, String)>[];

  void _index() {
    final key =
        '${cat.db.select('SELECT total_changes() AS n').first['n']}-'
        '${cat.db.select('PRAGMA data_version').first.values.first}';
    if (key == _hayKey) return;
    _hayKey = key;
    _hay.clear();
    for (final r in cat.db.select(
      'SELECT id, title, artist, album, album_artist, genre FROM songs '
      'ORDER BY artist COLLATE NOCASE, album COLLATE NOCASE, disc_no, '
      'track_no, title COLLATE NOCASE',
    )) {
      _hay.add((
        r['id'] as int,
        ' ${[
          for (final k in const ['title', 'artist', 'album', 'album_artist', 'genre']) Catalogue.fold(r[k] as String?),
        ].join(' ')} ',
      ));
    }
  }

  Map<String, Object?> _search(Map<String, Object?> a) {
    _index();
    final words = Catalogue.fold(
      '${a['query'] ?? ''}',
    ).split(' ').where((w) => w.isNotEmpty).toList();
    final filter = a['where'];
    if (filter != null && !LibraryWhere.filters.contains(filter)) {
      throw McpToolError(
        '"where" is one of ${LibraryWhere.filters.join(', ')}.',
      );
    }
    final limit = _limit(a, 25, 200);
    final offset = a['offset'] is num ? (a['offset'] as num).toInt() : 0;
    final hits = <int>[];
    for (final (id, hay) in _hay) {
      if (!words.every(hay.contains)) continue;
      if (filter != null && !_passes(id, filter as String)) continue;
      hits.add(id);
    }
    return {
      'total': hits.length,
      'songs': [
        for (final id in hits.skip(max(0, offset)).take(limit)) _row(id),
      ],
    };
  }

  bool _passes(int id, String filter) {
    final copies = where.copiesOf('song:$id');
    final onPhone = copies.any((c) => c['k'] == 'phone');
    return switch (filter) {
      'mac_only' => !onPhone && copies.isNotEmpty,
      'phone_only' => onPhone && copies.every((c) => c['k'] == 'phone'),
      _ => where.passes('song:$id', filter),
    };
  }

  /// A song in a list: its fields and where its copies are.
  Map<String, Object?> _row(int id) {
    final s = cat.song(id)!;
    return {
      'id': id,
      for (final f in const [
        'title',
        'artist',
        'album',
        'album_artist',
        'track_no',
        'year',
        'genre',
      ])
        if (s[f] != null) f: s[f],
      if (s['duration'] case final num d) 'duration_s': d.round(),
      'copies': [
        for (final c in where.copiesOf('song:$id'))
          {
            'place': c['n'],
            'kind': c['k'],
            'format': '${c['f'] ?? ''}'.toUpperCase(),
            if (MacPlayback.isLossless(c)) 'lossless': true,
            if (c['on'] != true) 'offline': true,
          },
      ],
    };
  }

  // ── One song ──

  Map<String, Object?> _get(int id) {
    final d = songs.describe('song:$id');
    if (d == null) throw McpToolError('No song $id.');
    final plays = d['plays']! as Map<String, Object?>;
    return {
      'id': id,
      'fields': {
        for (final e in (d['fields']! as Map<String, Object?>).entries)
          if (e.value != null && e.key != 'artwork') e.key: e.value,
      },
      'duration_s': d['duration'],
      'held_by': d['editable'] == true ? 'this Mac' : d['owner'],
      'editable_here': d['editable'],
      'files': [
        for (final f in (d['files']! as List).cast<Map<String, Object?>>())
          {
            for (final e in f.entries)
              if (e.value != null && e.value != false && e.key != 'id')
                e.key: e.value,
          },
      ],
      'listening': {
        for (final e in plays.entries)
          if (e.key != 'recent') e.key: e.value,
        'recent': [
          for (final p
              in (plays['recent']! as List)
                  .take(10)
                  .cast<Map<String, Object?>>())
            {..._when(p['at']), 'event': p['event'], 'device': p['device']},
        ],
      },
      if (d['editable'] == true)
        'history': [
          for (final h in (d['history']! as List).cast<Map<String, Object?>>())
            {
              'rev': h['rev'],
              ..._when(h['at']),
              'author': h['author'],
              'changes': h['changes'],
            },
        ],
    };
  }

  static Map<String, Object?> _when(Object? at) => at is num
      ? {
          'at': DateTime.fromMillisecondsSinceEpoch(
            (at * 1000).round(),
          ).toIso8601String(),
        }
      : const {};

  // ── Writes ──

  Map<String, Object?> _changes(Object? v) {
    if (v is! Map || v.isEmpty) {
      throw McpToolError('"changes" maps fields to new values.');
    }
    return v.cast<String, Object?>();
  }

  Map<String, Object?> _edit(Map<String, Object?> a, String by) {
    final id = _int(a, 'id');
    final changes = _changes(a['changes']);
    final s = cat.song(id);
    if (s == null) throw McpToolError('No song $id.');
    for (final k in changes.keys) {
      if (!SongPage.editable.contains(k)) {
        throw McpToolError(
          '"$k" can\'t be edited. ${_fieldDoc.replaceFirst('Fields', 'Editable')}',
        );
      }
    }
    if (s['owner'] == null) {
      final before = s['meta_rev'];
      final rev = songs.edit(id, changes, author: by);
      if (rev != before) onChange?.call();
      return {
        'changed': rev != before,
        'rev': rev,
        if (rev != before)
          'note':
              'Done. undo_edit with id $id and rev $rev puts it back. Files '
              'follow where the listener lets tags be written.',
      };
    }
    final kept = {
      for (final e in changes.entries)
        if (e.value != null && '${e.value}'.trim().isNotEmpty) e.key: e.value,
    };
    final n = kept.isEmpty ? 0 : cat.suggest(id, kept, source: by);
    if (n > 0) onChange?.call();
    final where = _ownerName(s['owner'] as String);
    return {
      'changed': false,
      'suggested': n,
      'note':
          'This song is held by $where, so it\'s changed there: the listener '
          'sees ${n == 1 ? 'the suggestion' : 'the $n suggestions'} in the '
          'Companion (Settings → Library & Files → To review) and accepts '
          'or turns each down.'
          '${kept.length < changes.length ? ' Clearing a field isn\'t suggested.' : ''}'
          '${_phoneCant(kept.keys)}',
    };
  }

  String _ownerName(String uid) =>
      cat.db.select('SELECT name FROM locations WHERE uid = ?', [
            uid,
          ]).firstOrNull?['name']
          as String? ??
      'another device';

  static String _phoneCant(Iterable<String> fields) {
    final cant = [
      for (final f in fields)
        if (kEditorFields[f] == null) f,
    ];
    return cant.isEmpty
        ? ''
        : ' The phone\'s tag editor can\'t set ${cant.join(', ')}: those are '
              'settled in its library when accepted there.';
  }

  Map<String, Object?> _suggest(Map<String, Object?> a, String by) {
    final list = a['songs'];
    if (list is! List || list.isEmpty) {
      throw McpToolError('"songs" lists {id, changes}.');
    }
    if (list.length > 500) throw McpToolError('At most 500 songs at once.');
    var added = 0, songsTouched = 0;
    final problems = <Map<String, Object?>>[];
    for (final item in list) {
      if (item is! Map) {
        problems.add({'error': 'each item is {id, changes}'});
        continue;
      }
      final m = item.cast<String, Object?>();
      try {
        final id = _int(m, 'id');
        final ch = _changes(m['changes']);
        for (final k in ch.keys) {
          if (!SongPage.editable.contains(k)) {
            throw McpToolError('"$k" isn\'t a field suggestions take.');
          }
        }
        final n = cat.suggest(id, ch, source: by);
        added += n;
        if (n > 0) songsTouched++;
      } on McpToolError catch (e) {
        problems.add({'id': m['id'], 'error': e.message});
      } on ArgumentError catch (e) {
        problems.add({
          'id': m['id'],
          'error': '${e.name ?? ''} ${e.message}'.trim(),
        });
      }
    }
    if (added > 0) onChange?.call();
    return {
      'suggested': added,
      'songs': songsTouched,
      if (problems.isNotEmpty) 'problems': problems,
      'note': added == 0
          ? 'Nothing new to suggest.'
          : 'Waiting for the listener in the Companion (Settings → Library & '
                'Files → To review).',
    };
  }

  Map<String, Object?> _undo(int id, int rev) {
    final s = cat.song(id);
    if (s == null) throw McpToolError('No song $id.');
    if (s['owner'] != null) {
      throw McpToolError(
        'This song is held by ${_ownerName(s['owner'] as String)}; its '
        'history lives there.',
      );
    }
    final r = songs.undo(id, rev);
    onChange?.call();
    return {
      'rev': r.rev,
      if (r.skipped.isNotEmpty) 'kept_as_they_are': r.skipped,
      'note': r.skipped.isEmpty
          ? 'Undone.'
          : 'Undone, except ${r.skipped.join(', ')}, changed again since.',
    };
  }

  // ── Finding things ──

  Map<String, Object?> _duplicates(int limit) {
    final groups = <List<int>>[];
    for (final r in cat.db.select(
      "SELECT group_concat(id) AS ids FROM songs WHERE match_key IS NOT NULL "
      "AND match_key != '' GROUP BY match_key HAVING COUNT(*) > 1 "
      'ORDER BY MIN(artist) COLLATE NOCASE, MIN(title) COLLATE NOCASE',
    )) {
      groups.add([for (final s in '${r['ids']}'.split(',')) int.parse(s)]);
    }
    final reviews = cat.openReviews(limit: limit);
    return {
      'same_artist_and_title': {
        'total': groups.length,
        'groups': [
          for (final g in groups.take(limit)) [for (final id in g) _row(id)],
        ],
      },
      'unsure_matches': {
        'total': reviews.length,
        'note':
            'A scan wasn\'t sure these files are the songs they look like; '
            'the listener settles them in Settings → Library & Files → To '
            'review.',
        'items': [
          for (final r in reviews)
            {
              if (_songOfFile(r['file_id']) case final int a) 'song': _row(a),
              if (r['song_id'] case final int b when cat.song(b) != null)
                'might_be': _row(b),
              if (r['reason'] != null) 'reason': r['reason'],
            },
        ],
      },
    };
  }

  int? _songOfFile(Object? fileId) {
    final r = cat.db.select('SELECT song_id FROM files WHERE id = ?', [fileId]);
    final id = r.firstOrNull?['song_id'] as int?;
    return id != null && cat.song(id) != null ? id : null;
  }

  Map<String, Object?> _gaps(Map<String, Object?> a) {
    final kind = a['kind'];
    if (kind is! String || !gapKinds.containsKey(kind)) {
      throw McpToolError('"kind" is one of ${gapKinds.keys.join(', ')}.');
    }
    final limit = _limit(a, 50, 500);
    final field = gapKinds[kind];
    List<int> ids;
    if (field != null) {
      ids = [
        for (final r in cat.db.select(
          'SELECT id FROM songs WHERE $field IS NULL OR $field = \'\' '
          'ORDER BY artist COLLATE NOCASE, album COLLATE NOCASE, track_no',
        ))
          r['id'] as int,
      ];
    } else {
      final all = [
        for (final r in cat.db.select(
          'SELECT id FROM songs ORDER BY artist COLLATE NOCASE, '
          'album COLLATE NOCASE, track_no',
        ))
          r['id'] as int,
      ];
      bool test(int id) {
        final copies = where.copiesOf('song:$id');
        if (copies.isEmpty) return false;
        return switch (kind) {
          'not_on_phone' => !copies.any((c) => c['k'] == 'phone'),
          'only_on_phone' => copies.every((c) => c['k'] == 'phone'),
          'tags_waiting' => copies.any((c) => c['stale'] == true),
          _ =>
            !copies.any(MacPlayback.isLossless) &&
                copies.every((c) {
                  final br = (c['bitrate'] as num?) ?? 0;
                  return br > 0 && (br > 10000 ? br / 1000 : br) < 192;
                }),
        };
      }

      ids = all.where(test).toList();
    }
    return {
      'total': ids.length,
      'songs': [for (final id in ids.take(limit)) _row(id)],
    };
  }

  Map<String, Object?> _listening(Map<String, Object?> a) {
    final lib = library;
    if (lib == null) throw McpToolError('Listening isn\'t available.');
    final days = a['days'] is num ? (a['days'] as num).toInt() : 30;
    final s = lib.stats(days: days.clamp(0, 3650), top: 10, where: where);
    List<Map<String, Object?>> top(String k, List<String> keep) => [
      for (final r in (s[k]! as List).cast<Map<String, Object?>>())
        {
          for (final f in keep)
            if (r[f] != null) f: r[f],
        },
    ];
    return {
      'days': s['days'],
      'hours_listened': ((s['seconds'] as num) / 360).round() / 10,
      'listens': s['listens'],
      'skips': s['skips'],
      'songs_played': s['tracksPlayed'],
      'artists_played': s['artistsPlayed'],
      'top_artists': top('topArtists', ['name', 'n', 's']),
      'top_albums': top('topAlbums', ['name', 'artist', 'n', 's']),
      'top_songs': top('topTracks', ['t', 'a', 'al', 'n', 's']),
      'top_genres': top('topGenres', ['name', 'n', 's']),
      'note': 'n = listens, s = seconds; t/a/al = title/artist/album.',
    };
  }
}

/// A mistake in a tool call the caller can fix: answered as a tool result
/// with `isError`, so the model sees why.
class McpToolError implements Exception {
  McpToolError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// The MCP protocol over JSON-RPC 2.0, for `POST /mcp` (Streamable HTTP,
/// JSON answers only) and `maian mcp` (stdio, which forwards here).
class McpEndpoint {
  McpEndpoint(this.tools, {required this.version});

  final McpTools tools;
  final String version;

  static const protocols = ['2025-06-18', '2025-03-26', '2024-11-05'];

  /// Session id → the client's name (for authorship).
  final _sessions = <String, String>{};

  /// Who used the library lately: client name → when (epoch ms), tool
  /// calls and writes, for the Settings card.
  final used = <String, Map<String, int>>{};

  /// Goes up with each tool call, so the card fetches again.
  int usedRev = 0;

  static const _writes = {'edit_song', 'suggest_changes', 'undo_edit'};

  void _note(String client, String tool) {
    final u = used.putIfAbsent(
      client,
      () => {'at': 0, 'calls': 0, 'writes': 0},
    );
    u['at'] = DateTime.now().millisecondsSinceEpoch;
    u['calls'] = u['calls']! + 1;
    if (_writes.contains(tool)) u['writes'] = u['writes']! + 1;
    usedRev++;
  }

  final _rand = Random.secure();

  /// Answers one message. Returns the reply (null for a notification) and
  /// the session id, new after `initialize`.
  ({Map<String, Object?>? reply, String? session}) handle(
    Object? msg, {
    String? session,
  }) {
    if (msg is! Map) {
      return (
        reply: _error(null, -32600, 'Not a JSON-RPC message'),
        session: session,
      );
    }
    final id = msg['id'];
    final method = msg['method'];
    final params = msg['params'] is Map
        ? (msg['params'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    if (method is! String) {
      // A reply from the client (we never ask it anything): ignore.
      return (reply: null, session: session);
    }
    if (id == null) return (reply: null, session: session); // notification
    switch (method) {
      case 'initialize':
        final asked = params['protocolVersion'];
        final client = params['clientInfo'] is Map
            ? '${(params['clientInfo'] as Map)['name'] ?? ''}'
            : '';
        final sid = List.generate(
          16,
          (_) => _rand.nextInt(256).toRadixString(16).padLeft(2, '0'),
        ).join();
        if (_sessions.length > 200) _sessions.remove(_sessions.keys.first);
        _sessions[sid] = client.trim().isEmpty ? 'tool' : client.trim();
        return (
          reply: _result(id, {
            'protocolVersion': protocols.contains(asked)
                ? asked
                : protocols.first,
            'capabilities': {'tools': {}},
            'serverInfo': {'name': 'mai-an', 'version': version},
            'instructions':
                'The Mai An music library on this Mac: the phone\'s songs '
                'and this Mac\'s folders and drives, one song with a file in '
                'each place. Find songs with search_songs, read one with '
                'get_song. Edits to a song this Mac holds apply at once and '
                'can be undone; everything else is a suggestion the '
                'listener accepts in the Companion.',
          }),
          session: sid,
        );
      case 'ping':
        return (reply: _result(id, {}), session: session);
      case 'tools/list':
        return (
          reply: _result(id, {'tools': tools.definitions}),
          session: session,
        );
      case 'tools/call':
        final name = params['name'];
        final args = params['arguments'] is Map
            ? (params['arguments'] as Map).cast<String, Object?>()
            : <String, Object?>{};
        if (name is! String) {
          return (reply: _error(id, -32602, 'Which tool?'), session: session);
        }
        final client = _sessions[session] ?? 'tool';
        _note(client, name);
        final by = 'mcp:$client';
        final author = by.length > 48 ? by.substring(0, 48) : by;
        try {
          final out = tools.call(name, args, by: author);
          return (
            reply: _result(id, {
              'content': [
                {'type': 'text', 'text': jsonEncode(out)},
              ],
              'isError': false,
            }),
            session: session,
          );
        } on McpToolError catch (e) {
          return (
            reply: _result(id, {
              'content': [
                {'type': 'text', 'text': e.message},
              ],
              'isError': true,
            }),
            session: session,
          );
        }
      default:
        return (
          reply: _error(id, -32601, 'No method $method'),
          session: session,
        );
    }
  }

  static Map<String, Object?> _result(Object? id, Object? result) => {
    'jsonrpc': '2.0',
    'id': id,
    'result': result,
  };

  static Map<String, Object?> _error(Object? id, int code, String message) => {
    'jsonrpc': '2.0',
    'id': id,
    'error': {'code': code, 'message': message},
  };
}

/// Where the MCP key lives: a file only this user can read, there only
/// while "Other apps" is on. `maian mcp` reads it to reach the server.
class McpKey {
  McpKey(this.file);
  final File file;

  String? read() {
    try {
      final t = file.readAsStringSync().trim();
      return t.isEmpty ? null : t;
    } on FileSystemException {
      return null;
    }
  }

  bool get on => read() != null;

  /// Turns access on (a new key) or off (the key goes).
  void set(bool on) {
    if (!on) {
      if (file.existsSync()) file.deleteSync();
      return;
    }
    if (read() != null) return;
    final r = Random.secure();
    final key = List.generate(
      32,
      (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    file.parent.createSync(recursive: true);
    // Made private before the key goes in.
    file.writeAsStringSync('');
    if (!Platform.isWindows) Process.runSync('chmod', ['600', file.path]);
    file.writeAsStringSync(key);
  }

  /// Whether [header] (an `Authorization` value) carries the key.
  bool accepts(String? header) {
    final key = read();
    if (key == null || header == null) return false;
    final given = header.startsWith('Bearer ') ? header.substring(7) : '';
    if (given.length != key.length) return false;
    var diff = 0;
    for (var i = 0; i < key.length; i++) {
      diff |= given.codeUnitAt(i) ^ key.codeUnitAt(i);
    }
    return diff == 0;
  }
}
