import '../src/server.dart';

/// The demo's drives, which answer as real ones do: a rule can be set, and
/// what it asks for is said, without a file being copied.
void demoDrives(CompanionServer srv, {bool one = false}) {
  const names = {'loc:one': 'One Touch', 'loc:own': "This computer's own disk"};
  final all = [
    {
      ...srv.places.made!.first..remove('copies'),
      'key': 'own',
      'locs': ['own'],
      if (!one) ...{
        'songs': 1271,
        'bytes': 7310000000,
        'types': {'OPUS': 1256, 'FLAC': 9, 'AAC': 4, 'MP3': 2},
        'rule': {'from': 'same', 'of': 'loc:one', 'format': 'opus_192k'},
        'rule_label': 'Mirror of One Touch',
        'format_label': 'Opus 192',
        'accepts': ['quality'],
      } else ...{
        'songs': 1271,
        'bytes': 58020000000,
        'free': 64000000000,
        'total': 512000000000,
        'types': {'FLAC': 1265, 'AAC': 4, 'MP3': 2},
        'into': true,
        'rule': {'from': 'all', 'format': 'original'},
        'rule_label': 'Mirror of the whole library',
        'format_label': 'Original',
        'accepts': ['quality'],
      },
    },
    if (!one)
      {
        ...srv.places.made!.last,
        'key': 'one',
        'locs': ['one'],
        'into': true,
        'rule': {'from': 'chosen', 'format': 'original'},
        'rule_label': 'Independent',
        'format_label': 'Original',
        'accepts': ['lossless', 'quality'],
      },
  ];
  srv.places.made = all;
  // The demo library's first two playlists.
  const lists = [('l1', 'Late night', 14), ('l2', 'Running', 8)];
  const sizes = {'original': 45.9, 'flac_16': 41.0, 'opus_256k': 7.3};
  srv.driveControl.made = (b) {
    final d = all.firstWhere((d) => d['key'] == b['key'], orElse: () => {});
    final rule = {...?d['rule'] as Map?};
    switch (b['do']) {
      case 'lists':
        return {
          'playlists': [
            for (final (i, (uid, name, n)) in lists.indexed)
              {'id': i + 1, 'uid': uid, 'name': name, 'songs': n},
          ],
        };
      case 'options':
        return {
          'sources': [
            for (final o in all)
              if (o != d)
                {
                  'of': 'loc:${o['key']}',
                  'name': names['loc:${o['key']}'],
                  'songs': o['songs'],
                  'drive': o['key'],
                },
            {'of': 'dev:pixel', 'name': 'Pixel 8', 'songs': 212},
          ],
          'playlists': [
            for (final (uid, name, n) in lists)
              {
                'uid': uid,
                'name': name,
                'songs': n,
                if ((rule['playlists'] as List? ?? const []).contains(uid))
                  'on': true,
              },
          ],
          'library': 1271,
          'look': demoLooks('${b['key']}', ''),
          'formats': [
            for (final f in srv.layout.toPage()['formats']! as List)
              (f as Map)['wire'],
          ],
        };
      case 'rule':
        if (b['from'] != null) rule['from'] = b['from'];
        rule['of'] = b['of'] ?? (b['from'] == null ? rule['of'] : null);
        if (b['format'] != null) rule['format'] = b['format'];
        if (b['playlists'] != null) rule['playlists'] = b['playlists'];
        d['rule'] = rule;
        d['rule_label'] = switch (rule['from']) {
          'all' => 'Mirror of the whole library',
          'same' => 'Mirror of ${names[rule['of']] ?? 'Pixel 8'}',
          _ => 'Independent',
        };
        d['format_label'] =
            '${(srv.layout.toPage()['formats']! as List).firstWhere((f) => (f as Map)['wire'] == rule['format'])['short_label']}';
        d['lists'] = [
          for (final (uid, name, _) in lists)
            if ((rule['playlists'] as List? ?? const []).contains(uid)) name,
        ];
        return {...d};
      case 'once' when b['check'] == true:
        final bytes = ((sizes[b['format']] ?? 5.6) * 1e9).round();
        return {
          'songs': 1040,
          'have': 231,
          'bytes': bytes,
          'free': d['free'],
          if (bytes > (d['free'] as int? ?? 0)) 'full': true,
        };
      case 'once':
        d['jobs'] = [
          {
            'id': 1,
            'title': 'From One Touch',
            'format': 'Opus 192',
            'total': 1040,
            'left': 812,
          },
        ];
        return {'songs': 1040};
      case 'cancel':
        for (final d in all) {
          d.remove('jobs');
        }
        return {'ok': true};
      case 'fixed':
        d['fixed'] = b['accepts'] == 'auto'
            ? d['key'] == 'one'
                  ? 'lossless'
                  : 'quality'
            : b['accepts'];
        return {...d};
      case 'receive':
        for (final x in all) {
          x.remove('into');
        }
        d['into'] = true;
        return {...d};
      case 'look' || 'looked' || 'stop' || 'clean' || 'mend':
        return demoLooks('${b['key']}', '${b['do']}', '${b['what']}');
      default:
        return {'ok': true};
    }
  };
}

const _demoSongs = [
  {'title': 'Roygbiv', 'artist': 'Boards of Canada'},
  {'title': 'Teardrop', 'artist': 'Massive Attack'},
  {'title': 'Kerala', 'artist': 'Bonobo'},
  {'title': 'Archangel', 'artist': 'Burial'},
  {'title': 'Avril 14th', 'artist': 'Aphex Twin'},
  {'title': 'Glue', 'artist': 'Bicep'},
];

/// When a lookup was started on a drive, by drive and kind.
final _started = <String, DateTime>{};

/// Clean up and Check as a real drive answers: 1,256 songs in eight seconds.
Map<String, Object?> demoLooks(String drive, String verb, [String what = '']) {
  if (verb == 'look') _started['$drive $what'] = DateTime.now();
  if (verb == 'stop') _started.removeWhere((k, _) => k.startsWith(drive));
  if (verb == 'clean') {
    _started.remove('$drive clean');
    return {'files': 212, 'bytes': 6100000000, 'kept': 0, 'failed': <String>[]};
  }
  if (verb == 'mend') return {'done': 3, 'coming': what == 'doubles' ? 0 : 1};
  return {
    for (final k in ['clean', 'check'])
      if (_started['$drive $k'] case final at?)
        k: () {
          final done =
              DateTime.now().difference(at).inMilliseconds * 157 ~/ 1000;
          return {
            'what': k,
            if (done < 1256) ...{
              'running': true,
              'done': done,
              'total': 1256,
              'rows': [
                for (var i = 3; i >= 0; i--)
                  if (done ~/ 60 - i case final n when n >= 0)
                    {
                      ..._demoSongs[n % 6],
                      'marks': [
                        if (k == 'check')
                          {'name': 'Plays', 'ok': true}
                        else ...[
                          {'name': 'Pixel 8', 'ok': n % 3 != 1},
                          {'name': "This computer's own disk", 'ok': false},
                        ],
                      ],
                    },
              ],
            } else ...{
              'at': DateTime.now().millisecondsSinceEpoch,
              'result': k == 'clean'
                  ? {
                      'files': 212,
                      'bytes': 6100000000,
                      'where': {'Pixel 8': 212},
                      'songs': _demoSongs,
                    }
                  : {
                      'seen': 1278,
                      'damaged': {
                        'n': 2,
                        'nowhere': 1,
                        'songs': _demoSongs.take(2).toList(),
                      },
                      'doubles': {
                        'n': 3,
                        'bytes': 94000000,
                        'songs': _demoSongs.take(3).toList(),
                      },
                      'lossy': {'n': 6, 'songs': _demoSongs},
                    },
            },
          };
        }(),
  };
}

final _phone = <String, Object?>{
  'key': 'phone',
  'here': true,
  'phone': true,
  'tools': true,
  'into': true,
  'comes': 'Wi-Fi or the cable',
  'songs': 391,
  'bytes': 3650000000,
  'types': {'OPUS': 380, 'FLAC': 11},
  'free': 61000000000,
  'total': 128000000000,
  'rule': {'from': 'chosen', 'format': 'opus_192k'},
  'rule_label': 'Independent',
  'format_label': 'Opus 192',
  'accepts': ['quality'],
  'work': {'left': 21},
};

/// The demo's phone as a drive (`keep.drive`).
Map<String, Object?> demoPhoneDrive(Map<Object?, Object?> b) {
  switch (b['do']) {
    case 'options':
      return {
        'sources': [
          {'of': 'loc:one', 'name': 'One Touch', 'songs': 1256},
          {'of': 'loc:own', 'name': 'Studio Mac’s own disk', 'songs': 1271},
        ],
        'library': 1271,
        'playlists': const <Object?>[],
        'look': demoLooks('phone', ''),
        'formats': [
          'original',
          'opus_128k',
          'opus_192k',
          'opus_256k',
          'aac_256k',
          'mp3_256k',
        ],
        'usual': 'opus_192k',
      };
    case 'rule':
      _phone['rule'] = {
        ...?_phone['rule'] as Map?,
        if (b['from'] != null) ...{'from': b['from'], 'of': b['of']},
        'format': ?b['format'],
      };
    case 'fixed':
      _phone['fixed'] = b['accepts'] == null ? null : 'quality';
    case 'once':
      return {
        'songs': 865,
        'have': 391,
        'bytes': 5100000000,
        'free': 61000000000,
      };
    case 'look' || 'looked' || 'stop' || 'clean' || 'mend':
      return demoLooks('phone', '${b['do']}', '${b['what']}');
  }
  return {..._phone};
}
