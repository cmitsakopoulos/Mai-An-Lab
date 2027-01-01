// The phone's RPC side, faked for `tool/demo.dart`: enough of each method
// for the Companion's pages to draw and to be clicked through. The shapes
// follow the phone (`mai_an_flutter/lib/sync/*_rpc.dart`); the data is made up.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../mai_an_flutter/lib/search/ranked_searches.dart';
import '../../mai_an_flutter/lib/soulseek/soulseek_models.dart';
import 'demo_sound.dart';
import 'demo_drives.dart';

class DemoRpc {
  DemoRpc({this.coverOf, this.artBytes, this.trackOf});

  /// The demo library's row for a path (`p`, `t`, `a`, `al`, …), for the
  /// tag editor.
  final Map<String, Object?>? Function(String path)? trackOf;

  /// The demo's album art by key, for `search.image`.
  final List<int>? Function(String key)? artBytes;

  /// The demo phone's VPN (Search's source menu shows it).
  /// `DEMO_VPN=off dart run tool/demo.dart` shows the VPN-off state.
  bool vpnUp = Platform.environment['DEMO_VPN'] != 'off';

  /// The cover key the demo uploaded for a track path, if any.
  final String? Function(String path)? coverOf;

  /// The demo player's Auto-Play switch and Radio, set by `tool/demo.dart`.
  Map<String, Object?> Function()? copies;
  void Function(String? quality)? onQuality;
  void Function(bool on)? onAutoplay;
  void Function(String path)? onRadio;

  /// Other ways to go, on the drawer's road.
  List<Map<String, Object?>> Function()? routes;
  Map<String, Object?> Function()? fork;
  void Function(String label, List<String> paths)? onRoute;
  void Function()? onRouteBack;

  final List<Map<String, Object?>> _chat = [];
  final _searches = RankedSearches();
  bool _soulseekOnline = false;

  Map<String, Object?> get _soulseek => {
    'available': true,
    'enabled': true,
    'connected': _soulseekOnline,
    'phase': _soulseekOnline ? 'online' : 'offline',
    'vpnUp': vpnUp,
    'transfers': const [],
    'uploads': const [],
  };

  /// The demo's equalizer and Punch, and where their meter's readings go.
  final sound = DemoSound(old: Platform.environment['DEMO_OLD_SOUND'] == '1');
  void Function(String frame)? push;

  int _rev = 1;
  String _toml =
      '[general]\ndefault_quality = "cd"\n\n[appearance]\naccent_color = "#FFD60A"\n';

  /// Methods and versions, as the phone's hello advertises them.
  static const can = {
    'settings.manifest': 1,
    'keep.drive': 1,
    'settings.set': 1,
    'settings.ai_test': 1,
    'settings.ai_models': 1,
    'config.raw_read': 1,
    'config.raw_save': 1,
    'art.covers': 1,
    'catalogue.inbox': 1,
    'catalogue.review': 1,
    'catalogue.settle': 1,
    'search.landing': 1,
    'search.refresh_releases': 1,
    'search.vpn': 1,
    'search.image': 1,
    'search.rows': 1,
    'downloads.targets': 1,
    'downloads.state': 1,
    'soulseek.state': 1,
    'soulseek.connect': 1,
    'soulseek.disconnect': 1,
    'soulseek.search': 1,
    'player.copies': 1,
    'player.quality': 1,
    'player.autoplay': 1,
    'player.start_radio': 1,
    'player.routes': 1,
    'player.fork': 1,
    'player.take_route': 1,
    'player.route_back': 1,
    'assistant.state': 1,
    'assistant.subscribe': 1,
    'assistant.send': 1,
    'assistant.clear': 1,
    'assistant.set_tts': 1,
    'phone.maintenance_state': 1,
    'phone.backup_to_mac': 1,
    'maintenance.run': 1,
    ...DemoSound.can,
  };

  Map<String, Object?> _assistant() => {
    'messages': _chat,
    'thinking': false,
    'ttsEnabled': false,
    'hasVoice': true,
    'llmEnabled': true,
    'provider': 'gemini',
    'model': 'gemini-flash-lite-latest',
    'configured': true,
    'live': null,
  };

  bool _checking = false;

  final Map<String, Object?> _values = {};
  final Set<String> _secrets = {'assistant.gemini_api_key'};

  /// What the phone sent for `settings.manifest` on 2027-01-01, so its pages
  /// show the real rows and words.
  final _manifest =
      jsonDecode(
            File.fromUri(
              Platform.script.resolve('demo_manifest.json'),
            ).readAsStringSync(),
          )
          as Map<String, Object?>;

  Map<String, Object?> manifest() => {
    'rev': _rev,
    'groups': _manifest['groups'],
    'sections': [
      for (final s in (_manifest['sections'] as List).cast<Map>())
        {
          ...s,
          'fields': [
            for (final f in (s['fields'] as List).cast<Map>())
              {
                ...f,
                if (f['type'] == 'secret') 'isSet': _secrets.contains(f['key']),
                if (_values.containsKey(f['key'])) 'value': _values[f['key']],
              },
          ],
        },
    ],
  };

  bool _settled = false;

  /// The `result` frame for a `call` frame.
  Map<String, Object?> handle(Map f) {
    final id = f['id'];
    final p = f['p'] is Map
        ? (f['p'] as Map).cast<String, Object?>()
        : <String, Object?>{};
    Map<String, Object?> ok(Object? data) => {
      't': 'result',
      'id': id,
      'ok': true,
      'data': data,
    };
    Map<String, Object?> err(String code, String message) => {
      't': 'result',
      'id': id,
      'ok': false,
      'err': {'code': code, 'message': message},
    };
    switch (f['m']) {
      case 'keep.drive':
        return ok(demoPhoneDrive(p));
      case 'settings.manifest':
        return ok(manifest());
      case 'settings.set':
        final key = '${p['key']}';
        if (p['baseRev'] != _rev)
          return err('conflict', 'Settings changed on the phone. Refreshing.');
        _rev++;
        if (_secrets.contains(key) ||
            key.endsWith('_key') ||
            key.contains('password')) {
          final v = p['value'];
          if (v is String && v.isNotEmpty) {
            _secrets.add(key);
          } else {
            _secrets.remove(key);
          }
          return ok({'rev': _rev, 'key': key, 'isSet': _secrets.contains(key)});
        }
        _values[key] = p['value'];
        return ok({'rev': _rev, 'key': key, 'value': p['value']});
      case 'settings.ai_test':
        return ok({'ok': true, 'message': '✓ Connected to Gemini (demo)'});
      case 'settings.ai_models':
        return ok({
          'models': [
            {
              'value': 'gemini-2.5-flash-lite',
              'label': 'gemini-2.5-flash-lite (default)',
            },
            {'value': 'gemini-3.5-pro', 'label': 'gemini-3.5-pro'},
          ],
        });
      case 'catalogue.inbox':
        return ok({
          'reviews': const [],
          'proposals': [
            if (!_settled)
              {
                'id': 7,
                'source': 'file-tags',
                'field': 'composer',
                'value': 'Robert Del Naja',
                'current': null,
                'song': {
                  'id': 3,
                  'title': 'Teardrop',
                  'artist': 'Massive Attack',
                  'album': 'Mezzanine',
                },
                'file': {
                  'path': '/storage/emulated/0/Music/Teardrop (copy).m4a',
                  'codec': 'AAC',
                  'location': 'This phone',
                },
              },
          ],
        });
      case 'catalogue.settle':
      case 'catalogue.review':
        _settled = true;
        return ok({'settled': 1});
      case 'art.covers':
        final paths = p['paths'];
        if (paths is! List) return err('bad_args', 'Missing paths');
        return ok({
          'covers': {for (final x in paths) '$x': coverOf?.call('$x')},
        });
      case 'search.landing':
        final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
        final rel = [
          (
            'Massive Attack',
            'Heligoland (Remastered)',
            'album',
            'a1b0c0de000000000000',
            '2 days ago',
          ),
          (
            'Boards of Canada',
            'Tomorrow\'s Harvest Live',
            'album',
            'a1b0c0de000000000010',
            'Last week',
          ),
          (
            'Bonobo',
            'Fragments II',
            'album',
            'a1b0c0de000000000020',
            'This month',
          ),
          (
            'Aphex Twin',
            'Blackbox Life Recorder 22f',
            'single',
            null,
            'This month',
          ),
          ('Bonobo', 'Otomo (Edit)', 'single', null, 'Last month'),
        ];
        return ok({
          'sections': {'newReleases': true},
          'refreshingReleases': _checking,
          'newReleases': [
            for (final r in rel)
              {
                'artist': r.$1,
                'title': r.$2,
                'type': r.$3,
                if (r.$4 != null)
                  'cover':
                      'https://e-cdns-images.dzcdn.net/images/cover/${r.$4}/250x250.jpg',
                'dateLabel': r.$5,
              },
          ],
          'releaseSync': {
            'finishedAt': now - 5400,
            'artistsChecked': 4,
            'newFound': 5,
          },
          'mostPlayed': [],
          'topArtists': [
            {'name': 'Massive Attack', 'plays': 8, 'tracks': 5},
            {'name': 'Aphex Twin', 'plays': 3, 'tracks': 2},
          ],
          'topGenres': [],
        });
      case 'search.vpn':
        return ok({'known': true, 'vpnUp': vpnUp});
      case 'search.image':
        final key = RegExp(
          r'/(?:cover|release-group)/([0-9a-f]+)/',
        ).firstMatch('${p['url']}');
        final b = key == null ? null : artBytes?.call(key.group(1)!);
        if (b == null) return err('not_found', 'No cover');
        return ok({'type': 'image/jpeg', 'data': base64Encode(b)});
      case 'search.rows':
        final source = '${p['source'] ?? ''}';
        final rows = _searches.rows(
          '${p['searchId']}',
          refineFromWire(p['refine'], source: source),
          view: '${p['view'] ?? 'all'}',
        );
        return rows == null ? err('not_found', 'Search again') : ok(rows);
      case 'downloads.targets':
        return ok({
          'defaultTier': 'cd',
          'targets': [
            for (final (uid, name, kind) in [
              ('', 'This phone', 'phone'),
              ('demo-server', 'Demo Server', 'server'),
            ])
              {
                'uid': uid,
                'name': name,
                'kind': kind,
                'reachable': true,
                'can': ['soulseek'],
                'vpn': vpnUp,
              },
          ],
        });
      case 'downloads.state':
        return ok({'jobs': const [], 'activeCount': 0, 'soulseek': _soulseek});
      case 'soulseek.state':
        return ok(_soulseek);
      case 'soulseek.connect':
        if (!vpnUp) return err('denied', 'The demo phone’s VPN is off.');
        _soulseekOnline = true;
        return ok(_soulseek);
      case 'soulseek.disconnect':
        _soulseekOnline = false;
        return ok(_soulseek);
      case 'soulseek.search':
        if (!vpnUp) return err('denied', 'The demo phone’s VPN is off.');
        _soulseekOnline = true;
        final id = '${f['id']}';
        final set = _searches.putSoulseek(id);
        for (final (peer, free) in [('demo-one', true), ('demo-two', false)]) {
          set.add(
            SoulseekResponse(
              username: peer,
              hasFreeUploadSlot: free,
              uploadSpeed: 1000000,
              queueLength: free ? 0 : 3,
              files: [
                for (var i = 1; i <= 3; i++)
                  SoulseekFile(
                    filename:
                        'Demo Artist - ${p['query']}\\0$i - Demo track $i.flac',
                    size: 10000000 + i,
                    bitDepth: 16,
                    sampleRate: 44100,
                  ),
              ],
            ),
          );
        }
        return ok({'searchId': id, 'soulseek': _soulseek});
      case 'search.refresh_releases':
        _checking = true;
        Future.delayed(const Duration(seconds: 6), () => _checking = false);
        return ok({'started': true});
      case 'player.copies':
        return ok(copies?.call() ?? const <String, Object?>{});
      case 'player.quality':
        onQuality?.call(p['quality'] as String?);
        return ok({'ok': true});
      case 'player.autoplay':
        onAutoplay?.call(p['on'] == true);
        return ok({'on': p['on'] == true});
      case 'player.start_radio':
        onRadio?.call('${p['path']}');
        return ok({'started': true});
      case 'player.routes':
        return ok({
          'path': p['path'],
          'routes': routes?.call() ?? const [],
          'fork': fork?.call(),
        });
      case 'player.fork':
        return ok(fork?.call() ?? const <String, Object?>{});
      case 'player.take_route':
        onRoute?.call('${p['label']}', [
          for (final x in p['paths'] as List) '$x',
        ]);
        return ok({
          'ok': true,
          'said': '${p['label']} after this song.',
          'more': false,
          'fork': fork?.call(),
        });
      case 'player.route_back':
        onRouteBack?.call();
        return ok({
          'ok': true,
          'said': 'Your queue after this song.',
          'more': false,
          'fork': fork?.call(),
        });
      case 'assistant.state' || 'assistant.subscribe':
        return ok(
          f['m'] == 'assistant.state' ? _assistant() : {'state': _assistant()},
        );
      case 'assistant.send':
        _chat
          ..add({'sender': 'user', 'text': '${p['text']}'})
          ..add({
            'sender': 'assistant',
            'text': 'Playing **something chill** from your library.',
            'tools': [
              {'name': 'play', 'label': 'Play a mix', 'ok': true},
            ],
          });
        return ok(_assistant());
      case 'assistant.clear':
        _chat.clear();
        return ok(_assistant());
      case 'phone.maintenance_state':
        return ok({
          'backup': {'available': true, 'running': false},
          'database': {'available': true, 'writable': true, 'busy': false},
        });
      case 'assistant.set_tts':
        return ok(_assistant());
      case 'config.raw_read':
        return ok({'text': _toml});
      case 'config.raw_save':
        _toml = '${p['text']}';
        _rev++;
        return ok({'saved': true});
      case final String m when m.startsWith('dsp.'):
        final r = sound.handle(
          m,
          p,
          '$id',
          (d) =>
              push?.call(jsonEncode({'t': 'event', 'sub': '$id', 'data': d})),
        );
        return r is String ? err('bad_args', r) : ok(r);
    }
    return err('not_found', 'The demo phone has no ${f['m']}');
  }

  Iterable<String> frames(Map f) sync* {
    final result = handle(f);
    if (f['m'] == 'soulseek.search' && result['ok'] == true) {
      final params = f['p'] as Map;
      final id = '${f['id']}';
      final rows = _searches.rows(
        id,
        refineFromWire(params['refine'], source: 'soulseek'),
        view: '${params['view'] ?? 'files'}',
      );
      yield jsonEncode({
        't': 'event',
        'sub': id,
        'data': {'kind': 'rows', ...?rows},
      });
    }
    yield jsonEncode(result);
  }
}
