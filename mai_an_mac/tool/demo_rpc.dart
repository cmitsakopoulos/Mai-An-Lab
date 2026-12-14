// The phone's RPC side, faked for `tool/demo.dart`: enough of each method
// for the Companion's pages to draw and to be clicked through. The shapes
// follow the phone (`mai_an_flutter/lib/sync/*_rpc.dart`); the data is made up.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../mai_an_flutter/lib/search/ranked_searches.dart';
import '../../mai_an_flutter/lib/soulseek/soulseek_models.dart';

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
  void Function(bool on)? onAutoplay;
  void Function(String path)? onRadio;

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

  int _rev = 1;
  String _toml =
      '[general]\ndefault_quality = "cd"\n\n[appearance]\naccent_color = "#FFD60A"\n';

  /// Methods and versions, as the phone's hello advertises them.
  static const can = {
    'settings.manifest': 1,
    'settings.set': 1,
    'settings.ai_test': 1,
    'settings.ai_models': 1,
    'config.raw_read': 1,
    'config.raw_save': 1,
    'art.covers': 1,
    'art.artists': 1,
    'catalogue.inbox': 1,
    'catalogue.review': 1,
    'catalogue.settle': 1,
    'search.landing': 1,
    'search.refresh_releases': 1,
    'search.vpn': 1,
    'meta.track_tags': 1,
    'meta.apply': 1,
    'meta.cover_options': 1,
    'search.image': 1,
    'search.online': 1,
    'search.rows': 1,
    'search.album_tracks': 1,
    'downloads.targets': 1,
    'downloads.state': 1,
    'soulseek.state': 1,
    'soulseek.connect': 1,
    'soulseek.disconnect': 1,
    'soulseek.search': 1,
    'search.preview_audio': 1,
    'player.autoplay': 1,
    'player.start_radio': 1,
    'assistant.state': 1,
    'assistant.subscribe': 1,
    'assistant.send': 1,
    'assistant.clear': 1,
    'assistant.set_tts': 1,
    'phone.maintenance_state': 1,
    'phone.backup_to_mac': 1,
    'maintenance.run': 1,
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

  final Map<String, Object?> _values = {
    'companion.ask_before_download': false,
    'companion.heavy_away': 'home',
    'general.default_quality': 'cd',
    'storage.downloads_folder': 'Download/Mai An',
    'storage.library_folder': '',
    'general.startup_page': 'Library',
    'general.library_sort': 'date',
    'appearance.show_playlists': true,
    'appearance.show_genres': true,
    'appearance.show_artists': true,
    'appearance.show_albums': true,
    'appearance.show_tracks': true,
    'appearance.glass_opacity': 0.46,
    'appearance.pill_style': 'harmonised',
    'appearance.accent_color': '#FF7A59',
    'appearance.show_jarvis': true,
    'landing.show_new_releases': true,
    'landing.show_search_history': true,
    'landing.show_top_artists': true,
    'landing.show_top_genres': false,
    'landing.show_library_stats': true,
    'general.auto_enrich_metadata': true,
    'haptics.haptic_feedback_enabled': true,
    'haptics.eq_drag_intensity': 'light',
    'haptics.swipe_queue_intensity': 'medium',
    'qobuz.use_auth_token': false,
    'qobuz.email_or_userid': 'listener@example.com',
    'qobuz.app_id': '',
    'soulseek.enabled': true,
    'soulseek.username': 'demo_listener',
    'soulseek.listen_port': 50300,
    'soulseek.upload_slots_wifi': 3,
    'soulseek.upload_slots_cellular': 1,
    'soulseek.client_version': 20261201,
    'soulseek.share_folder': '',
    'assistant.llm_enabled': true,
    'assistant.llm_provider': 'gemini',
    'assistant.gemini_model': 'gemini-2.5-flash-lite',
    'assistant.research_mode': 'hybrid',
    'assistant.ollama_endpoint': 'http://192.168.1.20:11434',
    'assistant.ollama_model': 'llama3.2',
    'assistant.personality_prompt': '',
  };
  final Set<String> _secrets = {
    'qobuz.password_or_token',
    'assistant.gemini_api_key',
  };

  Map<String, Object?> _f(
    String key,
    String type,
    String label,
    String group, {
    String? help,
    Object? def,
    bool hasDef = true,
    List<String> keywords = const [],
    bool advanced = false,
    List<List<Object?>>? options,
    Map<String, Object?>? constraints,
    String? phoneOnly,
    String? actionLabel,
    String? rpc,
  }) => {
    'key': key,
    'type': type,
    'label': label,
    'help': ?help,
    if (type == 'secret') 'isSet': _secrets.contains(key),
    if (type != 'secret' && type != 'action') 'value': _values[key],
    'options': ?options?.map((o) => {'value': o[0], 'label': o[1]}).toList(),
    'constraints': ?constraints,
    if (phoneOnly != null) 'phoneOnly': true,
    'phoneOnlyReason': ?phoneOnly,
    'actionLabel': ?actionLabel,
    'rpc': ?rpc,
    'group': group,
    if (keywords.isNotEmpty) 'keywords': keywords,
    if (hasDef && type != 'secret' && type != 'action') 'default': def,
    if (advanced) 'advanced': true,
  };

  Map<String, Object?> manifest() => {
    'rev': _rev,
    'groups': const [
      'playback', 'library', 'downloads', 'discovery', 'jarvis', 'look',
      'sync', 'mac', 'system', 'advanced', //
    ],
    'sections': [
      {
        'id': 'companion',
        'title': 'Companion & Sync',
        'fields': [
          _f(
            'companion.ask_before_download',
            'bool',
            'Ask before downloading tracks from Mac',
            'sync',
            help:
                'When off, tracks sent from this Mac start downloading right away.',
            def: false,
            keywords: ['confirm', 'prompt'],
          ),
          _f(
            'companion.heavy_away',
            'enum',
            'Heavy jobs away from home',
            'sync',
            help:
                'Applies when moving large transfers or jobs over a metered or relayed connection.',
            def: 'ask',
            keywords: ['mobile data', 'cellular', 'metered'],
            options: [
              ['ask', 'Ask each time'],
              ['always', 'Always'],
              ['home', 'Wait until home'],
            ],
          ),
          _f(
            'companion.stay_reachable',
            'bool',
            'Stay reachable',
            'sync',
            help:
                'Keeps one remote QUIC connection open in the background with an Android foreground notification.',
            def: false,
            keywords: ['remote', 'away'],
            phoneOnly:
                'Controlled on Android via the Quick Settings tile or Companion & Sync (foreground notification).',
          ),
        ],
      },
      {
        'id': 'storage',
        'title': 'Storage & Downloads',
        'fields': [
          _f(
            'general.default_quality',
            'enum',
            'Default download quality',
            'downloads',
            help: 'Preferred audio tier when downloading from Qobuz or Deezer.',
            def: '',
            keywords: ['flac', 'mp3', 'hi-res'],
            options: [
              ['', 'Ask every time'],
              ['mp3', 'MP3 320 kbps'],
              ['cd', 'FLAC 16-bit / 44.1 kHz (CD)'],
              ['hires', 'Hi-Res FLAC (24-bit)'],
            ],
          ),
          _f(
            'storage.downloads_folder',
            'string',
            'Downloads directory',
            'downloads',
            hasDef: false,
            keywords: ['directory', 'path'],
            phoneOnly:
                'Folder pickers use Android\'s Storage Access Framework (SAF), so this is chosen on the phone.',
          ),
          _f(
            'storage.library_folder',
            'string',
            'Local music library folder',
            'library',
            hasDef: false,
            keywords: ['music folder', 'scan'],
            phoneOnly:
                'Folder pickers use Android\'s Storage Access Framework (SAF), so this is chosen on the phone.',
          ),
        ],
      },
      {
        'id': 'appearance',
        'title': 'Appearance & Library',
        'fields': [
          _f(
            'general.startup_page',
            'enum',
            'Startup page',
            'library',
            def: 'Library',
            help: 'The page Mai An opens on.',
            options: [
              ['Library', 'Library'],
              ['Search', 'Search'],
              ['Jarvis', 'Jarvis'],
            ],
          ),
          _f(
            'general.library_sort',
            'enum',
            'Default library sort',
            'library',
            def: 'date',
            options: [
              ['date', 'Date added'],
              ['title', 'Title'],
              ['artist', 'Artist'],
              ['album', 'Album'],
              ['duration', 'Duration'],
            ],
          ),
          for (final (k, d) in [
            ('playlists', true),
            ('genres', true),
            ('artists', true),
            ('albums', false),
            ('tracks', true),
          ])
            _f(
              'appearance.show_$k',
              'bool',
              'Library view: ${k[0].toUpperCase()}${k.substring(1)}',
              'library',
              def: d,
              keywords: ['tab', 'view'],
            ),
          _f(
            'appearance.glass_opacity',
            'slider',
            'Glass opacity',
            'look',
            def: 0.46,
            help: 'How see-through the glass panels are.',
            constraints: {'min': 0.2, 'max': 0.9, 'step': 0.02},
          ),
          _f(
            'appearance.pill_style',
            'enum',
            'Category color style',
            'look',
            def: 'harmonised',
            options: [
              ['harmonised', 'Harmonised'],
              ['multi', 'Multi-color'],
            ],
          ),
          _f(
            'appearance.accent_color',
            'string',
            'Accent color (hex)',
            'look',
            def: '#FFD60A',
            keywords: ['colour', 'theme'],
          ),
          _f(
            'appearance.show_jarvis',
            'bool',
            'Show Jarvis tab',
            'jarvis',
            def: true,
          ),
          for (final (k, l) in [
            ('new_releases', 'New releases'),
            ('search_history', 'Most listened tracks'),
            ('top_artists', 'Top artists'),
            ('top_genres', 'Top genres'),
            ('library_stats', 'Library stats'),
          ])
            _f(
              'landing.show_$k',
              'bool',
              'Search landing: $l',
              'discovery',
              def: true,
              keywords: ['search', 'landing'],
            ),
        ],
      },
      {
        'id': 'haptics',
        'title': 'Haptic Feedback',
        'fields': [
          _f(
            'haptics.haptic_feedback_enabled',
            'bool',
            'Enable haptic feedback',
            'system',
            def: true,
            help: 'Vibration for gestures and actions. Android only.',
            keywords: ['vibration'],
          ),
          _f(
            'haptics.eq_drag_intensity',
            'enum',
            'EQ drag',
            'system',
            def: 'light',
            help: 'None turns this one off.',
            options: [
              ['none', 'None'],
              ['light', 'Light'],
              ['medium', 'Medium'],
              ['heavy', 'Heavy'],
            ],
          ),
          _f(
            'haptics.swipe_queue_intensity',
            'enum',
            'Swipe to queue',
            'system',
            def: 'medium',
            help: 'None turns this one off.',
            options: [
              ['none', 'None'],
              ['light', 'Light'],
              ['medium', 'Medium'],
              ['heavy', 'Heavy'],
            ],
          ),
        ],
      },
      {
        'id': 'accounts',
        'title': 'Accounts & Sources',
        'fields': [
          _f(
            'qobuz.use_auth_token',
            'bool',
            'Qobuz: Use session token authentication',
            'downloads',
            def: false,
            advanced: true,
            keywords: ['qobuz', 'token'],
          ),
          _f(
            'qobuz.email_or_userid',
            'string',
            'Qobuz user ID or email',
            'downloads',
            hasDef: false,
            keywords: ['qobuz', 'account'],
          ),
          _f(
            'qobuz.password_or_token',
            'secret',
            'Qobuz password or session token',
            'downloads',
            keywords: ['qobuz', 'password'],
          ),
          _f(
            'qobuz.app_id',
            'string',
            'Qobuz App ID',
            'downloads',
            hasDef: false,
            advanced: true,
            keywords: ['qobuz', 'api'],
          ),
          _f(
            'soulseek.enabled',
            'bool',
            'Enable Soulseek',
            'downloads',
            def: false,
            help: 'Peer-to-peer search and downloads, only through the VPN.',
            keywords: ['soulseek', 'p2p'],
          ),
          _f(
            'soulseek.username',
            'string',
            'Soulseek username',
            'downloads',
            hasDef: false,
            keywords: ['soulseek', 'account'],
          ),
          _f(
            'soulseek.listen_port',
            'int',
            'Soulseek listen port',
            'downloads',
            hasDef: false,
            help: 'The port your VPN forwards to this phone.',
            keywords: ['soulseek', 'port', 'vpn'],
            constraints: {'min': 1024, 'max': 65535},
          ),
          _f(
            'soulseek.upload_slots_wifi',
            'int',
            'Soulseek upload slots (Wi-Fi)',
            'downloads',
            def: 3,
            advanced: true,
            constraints: {'min': 1, 'max': 10},
          ),
          _f(
            'soulseek.upload_slots_cellular',
            'int',
            'Soulseek upload slots (Cellular)',
            'downloads',
            def: 1,
            advanced: true,
            constraints: {'min': 0, 'max': 10},
          ),
          _f(
            'soulseek.client_version',
            'int',
            'Soulseek client minor version',
            'downloads',
            def: 20261201,
            advanced: true,
          ),
        ],
      },
      {
        'id': 'assistant',
        'title': 'Jarvis Assistant',
        'fields': [
          _f(
            'assistant.llm_enabled',
            'bool',
            'Enable LLM agent intelligence',
            'jarvis',
            def: true,
          ),
          _f(
            'assistant.llm_provider',
            'enum',
            'LLM provider',
            'jarvis',
            def: 'gemini',
            options: [
              ['gemini', 'Google Gemini'],
              ['ollama', 'Ollama / Local Server'],
            ],
          ),
          _f(
            'assistant.gemini_api_key',
            'secret',
            'Gemini API key',
            'jarvis',
            keywords: ['key', 'api'],
          ),
          _f(
            'assistant.gemini_model',
            'string',
            'Gemini model',
            'jarvis',
            hasDef: false,
          ),
          _f(
            'assistant.load_models',
            'action',
            'Load Gemini models',
            'jarvis',
            actionLabel: 'Load models',
            rpc: 'settings.ai_models',
          ),
          _f(
            'assistant.test_connection',
            'action',
            'Test connection',
            'jarvis',
            actionLabel: 'Test',
            rpc: 'settings.ai_test',
          ),
          _f(
            'assistant.research_mode',
            'enum',
            'Research mode',
            'jarvis',
            def: 'hybrid',
            options: [
              ['hybrid', 'Smart Hybrid (Recommended)'],
              ['weights', 'Training Weights Only'],
            ],
          ),
          _f(
            'assistant.ollama_endpoint',
            'string',
            'Ollama endpoint',
            'jarvis',
            hasDef: false,
          ),
          _f(
            'assistant.ollama_model',
            'string',
            'Ollama model',
            'jarvis',
            hasDef: false,
          ),
        ],
      },
      {
        'id': 'metadata',
        'title': 'Library & Metadata',
        'fields': [
          _f(
            'general.auto_enrich_metadata',
            'bool',
            'Auto-enrich artist metadata',
            'discovery',
            def: true,
            help:
                'Runs the artist-metadata enrichment pass at launch and after library scans.',
          ),
        ],
      },
      {
        'id': 'permissions',
        'title': 'Android Permissions & System',
        'fields': [
          _f(
            'permissions.android',
            'action',
            'Notifications, microphone & storage access',
            'system',
            actionLabel: 'Manage on phone',
            phoneOnly:
                'Android OS permissions must be granted directly on the phone.',
          ),
          _f(
            'permissions.vpn_consent',
            'action',
            'VPN consent',
            'system',
            actionLabel: 'Manage on phone',
            phoneOnly:
                'Android VPN consent dialogs can only be approved on the phone.',
          ),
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
                'phone_path': '/storage/emulated/0/Music/Teardrop (copy).m4a',
                'phone_field': null,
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
      case 'art.artists':
        // Demo artist pictures reuse the album covers; others have none.
        final names = p['names'];
        if (names is! List) return err('bad_args', 'Missing names');
        const pics = {
          'Massive Attack': 'a1b0c0de000000000000',
          'Boards of Canada': 'a1b0c0de000000000010',
          'Bonobo': 'a1b0c0de000000000020',
        };
        return ok({
          'covers': {for (final x in names) '$x': pics['$x']},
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
      case 'meta.track_tags':
        final paths = p['paths'];
        if (paths is! List) return err('bad_args', 'Missing paths');
        return ok({
          'rev': _rev,
          'tracks': [
            for (final x in paths)
              if (trackOf?.call('$x') case final t?)
                {
                  'path': '$x',
                  'title': t['t'] ?? '',
                  'artist': t['a'] ?? '',
                  'albumartist': t['a'] ?? '',
                  'album': t['al'] ?? '',
                  'year': '${t['y'] ?? ''}',
                  'genre': t['g'] ?? '',
                  'tracknumber': '${t['n'] ?? ''}',
                  'discnumber': '',
                  'tagWritable': true,
                  'folderCover': t['al'] == 'Geogaddi',
                },
          ],
        });
      case 'meta.apply':
        final edits = p['edits'];
        if (edits is! List) return err('bad_args', 'Missing edits');
        final paths = [for (final e in edits) '${(e as Map)['path']}'];
        final cover = edits.any((e) {
          final s = (e as Map)['set'];
          return s is Map &&
              (s['coverBlob'] != null || s['coverRemove'] == true);
        });
        return ok({
          'applied': paths,
          'conflicts': [],
          'errors': [],
          'rev': ++_rev,
          'covers': cover ? paths : [],
        });
      case 'meta.cover_options':
        final album = '${p['album'] ?? ''}'.trim();
        if (album.isEmpty) return err('bad_args', 'Missing album');
        return ok({
          'options': [
            for (var i = 0; i < 3; i++)
              {
                'source': 'musicbrainz',
                'id': 'a1b0c0de0000000000${i}0',
                'title': i == 0 ? album : '$album (Deluxe)',
                'artist': '${p['artist'] ?? ''}',
                'year': '${2001 + i}',
                'type': i == 2 ? 'Single' : 'Album',
                'thumb':
                    'https://coverartarchive.org/release-group/a1b0c0de0000000000${i}0/front-250',
                'full':
                    'https://coverartarchive.org/release-group/a1b0c0de0000000000${i}0/front-1200',
              },
          ],
        });
      case 'search.image':
        final key = RegExp(
          r'/(?:cover|release-group)/([0-9a-f]+)/',
        ).firstMatch('${p['url']}');
        final b = key == null ? null : artBytes?.call(key.group(1)!);
        if (b == null) return err('not_found', 'No cover');
        return ok({'type': 'image/jpeg', 'data': base64Encode(b)});
      case 'search.online' || 'search.preview_audio':
        if (!vpnUp) {
          return err(
            'denied',
            'Turn on the VPN on the phone to search Qobuz or Deezer from the Mac.',
          );
        }
        if (f['m'] == 'search.preview_audio') {
          return err('not_found', 'No preview in the demo');
        }
        final q = '${p['query'] ?? ''}';
        final src = '${p['source'] ?? 'qobuz'}';
        final id = '${p['appendTo'] ?? f['id']}';
        final items = <Map<String, Object?>>[
          if (p['appendTo'] == null)
            for (var i = 1; i <= 6; i++)
              {
                'id': '$src$i',
                'source': src,
                'media_type': i <= 2 ? 'album' : 'track',
                'ui_title': '$q ${i <= 2 ? 'Album' : 'Track'} $i',
                'ui_subtitle': 'Demo Artist',
                'name': '$q $i',
                'artist': 'Demo Artist',
                'num_tracks': i <= 2 ? 10 : null,
                'image':
                    'https://e-cdns-images.dzcdn.net/images/cover/a1b0c0de0000000000${i % 3}0/250x250-000000-80-0-0.jpg',
                'duration': 200 + i * 7,
                'quality': i.isEven ? 'Hi-Res 24/96' : 'CD 16/44.1',
              },
        ];
        if (p['appendTo'] == null) _searches.putOnline(id, src, items);
        return ok({
          'source': src,
          'query': q,
          'searchId': id,
          'items': items,
          'added': items.length,
        });
      case 'search.rows':
        final source = '${p['source'] ?? ''}';
        final rows = _searches.rows(
          '${p['searchId']}',
          refineFromWire(p['refine'], source: source),
          view: '${p['view'] ?? 'all'}',
        );
        return rows == null ? err('not_found', 'Search again') : ok(rows);
      case 'search.album_tracks':
        final source = '${p['source']}';
        return ok({
          'source': source,
          'items': [
            for (var i = 1; i <= 3; i++)
              {
                'id': '${p['albumId']}-$i',
                'source': source,
                'media_type': 'track',
                'ui_title': 'Demo track $i',
                'artist': 'Demo Artist',
                'quality': 'CD 16/44.1',
              },
          ],
        });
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
                'can': ['qobuz', 'deezer', 'soulseek'],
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
      case 'player.autoplay':
        onAutoplay?.call(p['on'] == true);
        return ok({'on': p['on'] == true});
      case 'player.start_radio':
        onRadio?.call('${p['path']}');
        return ok({'started': true});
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
