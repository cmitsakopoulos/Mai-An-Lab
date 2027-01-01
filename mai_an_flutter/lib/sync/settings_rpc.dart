import 'dart:async';
import 'dart:io' show Platform;

import '../assistant/llm_engine.dart';
import '../assistant/personality_presets.dart';
import '../core/app_config.dart';
import '../settings/config_controller.dart';
import '../core/haptics.dart' show HapticsConfig;
import '../settings/groups.dart' show HapticsGroup;
import '../ui/tokens.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, StreamQuality;

import '../library/track_query.dart' show LibrarySort;
import '../stream/streamer.dart' show StreamMode;
import 'keep_here.dart' show SyncChoice;
import 'reachability.dart';
import 'rpc.dart';
import 'settings_meta.dart';
import 'sync_manager.dart';

/// Manifest-driven phone settings exposed to the Mac Companion over RPC
/// (`settings.manifest` and `settings.set`, Phase B3).
///
/// - Every write carries `baseRev`; a stale `baseRev` returns `conflict` with
///   the current `rev` so the Mac refreshes instead of silently overwriting.
/// - Secret fields (`type: 'secret'`) are strictly write-only: `settings.manifest`
///   only reports `isSet: bool` and never returns stored secret values, and the
///   audit summary only logs the key name.
/// - Settings that require Android OS dialogs (SAF folder picker, OS
///   permissions, VPN consent, Quick Settings foreground tile) are marked
///   `phoneOnly: true` with an explicit `phoneOnlyReason` and refused if written.
class RemoteSettingsService {
  RemoteSettingsService({
    required this.config,
    this.sync,
    this.reachability,
    this.isIPhone = false,
    this.hasIPhoneSoulseek = false,
    LlmEngine Function(AssistantConfig a)? engineFor,
    Future<List<GeminiModel>> Function(String apiKey)? listModels,
  }) : _engineFor = engineFor ?? _defaultEngine,
       _listModels = listModels ?? listGeminiModels {
    config.addListener(_onSourceChanged);
    sync?.addListener(_onSourceChanged);
    reachability?.addListener(_onSourceChanged);
  }

  final bool isIPhone;
  final bool hasIPhoneSoulseek;
  final ConfigController config;
  final CompanionSyncManager? sync;
  final Reachability? reachability;
  final LlmEngine Function(AssistantConfig a) _engineFor;
  final Future<List<GeminiModel>> Function(String apiKey) _listModels;

  /// Settings → AI Assistant's Test Connection, on what is saved.
  static LlmEngine _defaultEngine(AssistantConfig a) => LlmEngine(
    provider: a.llmProvider.isEmpty ? 'gemini' : a.llmProvider,
    apiKey: a.geminiApiKey.trim(),
    model: a.geminiModel.isEmpty ? defaultGeminiModel : a.geminiModel,
    ollamaEndpoint: a.ollamaEndpoint.trim().isEmpty
        ? defaultOllamaEndpoint
        : a.ollamaEndpoint.trim(),
    ollamaModel: a.ollamaModel.trim().isEmpty
        ? defaultOllamaModel
        : a.ollamaModel.trim(),
  );

  int _rev = 1;
  bool _writing = false;

  /// Monotonic settings revision for optimistic concurrency (`baseRev`).
  int get rev => _rev;

  static const rpcMethodNames = [
    'settings.manifest',
    'settings.set',
    'settings.ai_test',
    'settings.ai_models',
  ];

  void dispose() {
    config.removeListener(_onSourceChanged);
    sync?.removeListener(_onSourceChanged);
    reachability?.removeListener(_onSourceChanged);
  }

  void _onSourceChanged() {
    if (!_writing) _rev++;
  }

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(
        name: 'settings.manifest',
        version: 1,
        mutates: false,
        handler: (_, _) => manifest(),
      ),
      RpcMethod(
        name: 'settings.set',
        version: 1,
        mutates: true,
        // Never include the value in the audit log (secrets are write-only).
        summarize: (p) => 'key=${p['key']}',
        handler: (p, _) => applySet(p),
      ),
      RpcMethod(
        name: 'settings.ai_test',
        version: 1,
        mutates: false,
        summarize: (_) => 'test',
        handler: (_, _) => aiTest(),
      ),
      RpcMethod(
        name: 'settings.ai_models',
        version: 1,
        mutates: false,
        summarize: (_) => 'models',
        handler: (_, _) => aiModels(),
      ),
    ]);
  }

  /// Test Connection: one short request to the saved provider. A failed
  /// test is an answer, not an error. On Gemini the model list comes too.
  Future<Map<String, Object?>> aiTest() async {
    final a = config.config.assistant;
    final engine = _engineFor(a);
    if (!engine.isConfigured) {
      throw const RpcException(
        RpcException.badArgs,
        'Enter your API key or a local endpoint first.',
      );
    }
    final provider = engine.provider;
    try {
      final res = await engine.chatCompletion([
        {'role': 'user', 'content': 'Reply with the single word: OK'},
      ]);
      if (!res.success) {
        return {
          'ok': false,
          'message': '✗ Connection failed: ${res.errorMessage}',
        };
      }
    } catch (e) {
      return {'ok': false, 'message': '✗ Connection failed: $e'};
    }
    Map<String, Object?>? models;
    if (provider == 'gemini') {
      try {
        models = await aiModels();
      } catch (_) {
        // The test passed; the list is a bonus.
      }
    }
    return {'ok': true, 'message': '✓ $provider connection OK.', ...?models};
  }

  /// Load Gemini Models for the saved key.
  Future<Map<String, Object?>> aiModels() async {
    final a = config.config.assistant;
    final key = a.geminiApiKey.trim();
    if (key.isEmpty) {
      throw const RpcException(
        RpcException.badArgs,
        'Enter your Gemini API key first.',
      );
    }
    final List<GeminiModel> list;
    try {
      list = await _listModels(key);
    } catch (e) {
      throw RpcException(
        RpcException.unavailable,
        "Couldn't load Gemini models: $e",
      );
    }
    final current = a.geminiModel.isEmpty ? defaultGeminiModel : a.geminiModel;
    return {
      'current': current,
      'models': [
        for (final m in list)
          {
            'value': m.id,
            'label': m.id == defaultGeminiModel ? '${m.id} (default)' : m.id,
          },
        if (!list.any((m) => m.id == current))
          {'value': current, 'label': '$current (not offered for this key)'},
      ],
    };
  }

  Map<String, Object?> manifest() {
    final c = config.config;
    final raw = config.raw;
    final sk = c.sources.soulseek;
    final asst = c.assistant;
    final reach = reachability;
    final s = sync;

    final rawAppearance = raw['appearance'];
    final rawGeneral = raw['general'];
    final rawSoulseek = raw['soulseek'];

    bool tabVisible(String name, bool fallback) => LibraryTabs.parseBool(
      rawAppearance is Map ? rawAppearance['show_$name'] : null,
      fallback,
    );

    final rawAccent =
        rawAppearance is Map && rawAppearance['accent_color'] is String
        ? (rawAppearance['accent_color'] as String).trim()
        : '#FFD60A';

    final rawPill =
        rawAppearance is Map && rawAppearance['pill_style'] is String
        ? (rawAppearance['pill_style'] as String).trim()
        : c.libraryTabs.categoryStyle.name;

    final rawQuality =
        rawGeneral is Map && rawGeneral['default_quality'] is String
        ? (rawGeneral['default_quality'] as String).trim().toLowerCase()
        : '';

    final shareFolder =
        rawSoulseek is Map && rawSoulseek['share_folder'] is String
        ? rawSoulseek['share_folder'] as String
        : '';

    final sections = <Map<String, Object?>>[
      if (s != null)
        {
          'id': 'companion',
          'title': 'Devices & Sync',
          'subtitle': 'What this phone keeps, streaming and staying reachable',
          'fields': [
            // Sync this phone (5.3 H2): the Mac may set it too, as on the
            // phone, which asks nothing either.
            {
              'key': 'companion.sync',
              'type': 'enum',
              'label': 'Sync this phone',
              'help':
                  'Automatic keeps the songs you download, in a quality that saves space, and streams the rest. Every song keeps the whole library here. Songs I choose lets you pick the quality.',
              'value': s.keepHere.choice.wire,
              'options': [
                for (final c in SyncChoice.values)
                  {'value': c.wire, 'label': c.label},
              ],
            },
            {
              'key': 'companion.sync_quality',
              'type': 'enum',
              'label': 'Quality of the songs kept',
              'help':
                  'Made from the lossless file as a song comes to the phone; an MP3 or AAC stays as it is.',
              'value': s.keepHere.format.wire,
              'default': s.keepHere.automaticFormat.wire,
              'formats': true,
              'usual': s.keepHere.automaticFormat.wire,
              'options': [
                for (final f in FormatProfile.keepable(iphone: Platform.isIOS))
                  {'value': f.wire, 'label': f.shortLabel},
              ],
            },
            if (s.streamer case final st?)
              {
                'key': 'companion.stream_songs',
                'type': 'enum',
                'label': 'Stream songs',
                'help':
                    'Whether songs not on this phone stream, and over mobile data.',
                'value': st.mode.wire,
                'options': [
                  for (final m in StreamMode.values)
                    {'value': m.wire, 'label': m.label},
                ],
              },
            if (s.streamer case final st?)
              for (final metered in [false, true])
                {
                  'key': metered
                      ? 'companion.stream_mobile'
                      : 'companion.stream_wifi',
                  'type': 'enum',
                  'label': metered
                      ? 'Streams on mobile data as'
                      : 'Streams on Wi-Fi as',
                  'help': metered
                      ? 'Also on metered Wi-Fi, and over the relay.'
                      : 'Opus starts soonest: AAC and MP3 are made whole first.',
                  'value':
                      (st.quality.setting(metered: metered) ??
                              FormatProfile.original)
                          .wire,
                  'formats': true,
                  'usual': st.quality.smaller.wire,
                  'options': [
                    for (final f in FormatProfile.keepable(
                      iphone: Platform.isIOS,
                    ))
                      if (f != FormatProfile.cd)
                        {'value': f.wire, 'label': f.shortLabel},
                  ],
                },
            if (s.streamer case final st?)
              {
                'key': 'companion.play_originals',
                'type': 'bool',
                'label': 'Play the original when connected',
                'help':
                    'Songs kept here as a small copy play from the lossless file on a computer or server, on Wi-Fi.',
                'value': st.playOriginals,
              },
            if (!isIPhone && reach != null)
              {
                'key': 'companion.reachable_timer',
                'type': 'enum',
                'label': 'Stay reachable auto-off timer',
                'help':
                    'How long Stay reachable keeps the remote link open before dropping to Off.',
                'value': reach.timerMinutes,
                'options': const [
                  {'value': 30, 'label': '30 minutes'},
                  {'value': 60, 'label': '1 hour'},
                  {'value': 120, 'label': '2 hours'},
                  {'value': 240, 'label': '4 hours'},
                  {'value': 0, 'label': 'Never'},
                ],
              },
            if (!isIPhone && reach != null)
              {
                'key': 'companion.reachable_battery',
                'type': 'enum',
                'label': 'Stay reachable battery floor',
                'help':
                    'Turns Stay reachable off automatically if the phone battery drops below this level.',
                'value': reach.batteryFloor,
                'options': [
                  for (final f in Reachability.floorChoices)
                    {'value': f, 'label': Reachability.floorLabel(f)},
                ],
              },
            if (!isIPhone)
              {
                'key': 'companion.stay_reachable',
                'type': 'bool',
                'label': 'Stay reachable',
                'help':
                    'Keeps one remote QUIC connection open in the background with an Android foreground notification.',
                'value': reach?.on ?? false,
                'phoneOnly': true,
                'phoneOnlyReason':
                    'Controlled on Android via the Quick Settings tile or Hub → Devices & Sync (foreground notification).',
              },
          ],
        },
      {
        'id': 'storage',
        'title': 'Storage',
        'subtitle': 'Library and download folders',
        'fields': [
          {
            'key': 'storage.downloads_folder',
            'type': 'string',
            'label': 'Download folder',
            'description': c.downloadsFolder.isEmpty
                ? 'Default app downloads folder'
                : c.downloadsFolder,
            'value': c.downloadsFolder,
            'phoneOnly': true,
            'phoneOnlyReason': isIPhone
                ? 'Manage folders on the iPhone.'
                : 'Requires Android\'s SAF folder picker on the phone.',
          },
          {
            'key': 'storage.library_folder',
            'type': 'string',
            'label': 'Library folder',
            'description': isIPhone
                ? 'Managed on the iPhone.'
                : 'Managed through Android storage access on the phone.',
            'value': '',
            'phoneOnly': true,
            'phoneOnlyReason': isIPhone
                ? 'Manage folders on the iPhone.'
                : 'Requires Android\'s SAF folder picker on the phone.',
          },
        ],
      },
      {
        'id': 'appearance',
        'title': 'Appearance & pages',
        'subtitle': 'Theme, glass opacity, startup tab and visible views',
        'fields': [
          {
            'key': 'general.startup_page',
            'type': 'enum',
            'label': 'Startup page',
            'help': 'Which tab opens first when launching Mai An on the phone.',
            'value': _validStartupPages.contains(c.startupPage)
                ? c.startupPage
                : 'Library',
            'options': const [
              {'value': 'Library', 'label': 'Library'},
              {'value': 'Search', 'label': 'Search'},
              {'value': 'Jarvis', 'label': 'Hub'},
            ],
          },
          {
            'key': 'general.library_sort',
            'type': 'enum',
            'label': 'Default library sort',
            'help': 'Initial sort order for tracks in the phone Library.',
            'shared': true,
            'value': c.librarySort.name,
            'options': [
              for (final s in LibrarySort.values)
                {'value': s.name, 'label': s.label},
            ],
          },
          {
            'key': 'appearance.glass_opacity',
            'type': 'slider',
            'label': 'Glass opacity',
            'help': 'Opacity of frosted glass cards and navigation surfaces.',
            'value': double.parse(c.glassOpacity.toStringAsFixed(2)),
            'constraints': {
              'min': Tokens.minGlassOpacity,
              'max': Tokens.maxGlassOpacity,
              'step': 0.05,
            },
          },
          {
            'key': 'appearance.pill_style',
            'type': 'enum',
            'label': 'Category color style',
            'help': 'How artist, album and genre pills are tinted.',
            'value': _validPillStyles.contains(rawPill)
                ? rawPill
                : 'harmonised',
            'options': const [
              {'value': 'harmonised', 'label': 'Harmonised'},
              {'value': 'multi', 'label': 'Multi-color'},
            ],
          },
          {
            'key': 'appearance.accent_color',
            'type': 'string',
            'label': 'Accent color (hex)',
            'help': 'Six-digit hex accent color such as #FFD60A or #0A84FF.',
            'shared': true,
            'value': rawAccent,
            'constraints': {
              'pattern': r'^#[0-9a-fA-F]{6}$',
              'patternError': 'Use a hex color like #FFD60A',
              'maxLength': 7,
            },
          },
          {
            'key': 'appearance.show_jarvis',
            'type': 'bool',
            'label': 'Show Jarvis tab',
            'help':
                'Shows or hides the Jarvis AI tab in the phone navigation bar.',
            'value': c.showJarvis,
          },
          {
            'key': 'appearance.show_playlists',
            'type': 'bool',
            'label': 'Library view: Playlists',
            'help': 'Hidden views leave the Library view bar.',
            'value': tabVisible('playlists', true),
          },
          {
            'key': 'appearance.show_genres',
            'type': 'bool',
            'label': 'Library view: Genres',
            'help': 'Hidden views leave the Library view bar.',
            'value': tabVisible('genres', true),
          },
          {
            'key': 'appearance.show_artists',
            'type': 'bool',
            'label': 'Library view: Artists',
            'help': 'Hidden views leave the Library view bar.',
            'value': tabVisible('artists', true),
          },
          {
            'key': 'appearance.show_albums',
            'type': 'bool',
            'label': 'Library view: Albums',
            'help': 'Hidden views leave the Library view bar.',
            'value': tabVisible('albums', false),
          },
          {
            'key': 'appearance.show_tracks',
            'type': 'bool',
            'label': 'Library view: Tracks',
            'help': 'Hidden views leave the Library view bar.',
            'value': tabVisible('tracks', true),
          },
          {
            'key': 'landing.new_releases',
            'type': 'bool',
            'label': 'Search landing: New releases',
            'help':
                'Looks online once a day for new releases by your artists. '
                'Off until you switch it on.',
            'value': c.landing.newReleases,
          },
          {
            'key': 'landing.show_search_history',
            'type': 'bool',
            'label': 'Search landing: Most listened tracks',
            'help': 'What the Search tab shows before you type.',
            'value': c.landing.mostListened,
          },
          {
            'key': 'landing.show_top_artists',
            'type': 'bool',
            'label': 'Search landing: Top artists',
            'help': 'What the Search tab shows before you type.',
            'value': c.landing.topArtists,
          },
          {
            'key': 'landing.show_top_genres',
            'type': 'bool',
            'label': 'Search landing: Top genres',
            'help': 'What the Search tab shows before you type.',
            'value': c.landing.topGenres,
          },
          {
            'key': 'landing.show_library_stats',
            'type': 'bool',
            'label': 'Search landing: Library stats',
            'help': 'What the Search tab shows before you type.',
            'value': c.landing.stats,
          },
        ],
      },
      {
        'id': 'haptics',
        'title': 'Haptic Feedback',
        'subtitle': 'Tactile feedback on the phone',
        'fields': [
          {
            'key': 'haptics.haptic_feedback_enabled',
            'type': 'bool',
            'label': 'Haptic feedback',
            'help': 'Tactile feedback for gestures and actions.',
            'value': c.haptics.enabled,
          },
          {
            'key': 'haptics.strength',
            'type': 'slider',
            'label': 'Strength',
            'help': 'Scales every pattern.',
            'value': c.haptics.strength,
            'constraints': {
              'min': HapticsConfig.minStrength,
              'max': 1.0,
              'step': 0.1,
            },
          },
          for (final (k, label, about, def) in HapticsConfig.actions)
            {
              'key': 'haptics.${k}_pattern',
              'type': 'enum',
              'label': label,
              'help': '$about. None turns this one off.',
              'default': def,
              'value': c.haptics.choiceFor(k),
              'options': [
                for (final (v, t, _) in HapticsGroup.options)
                  {'value': v, 'label': t},
              ],
            },
        ],
      },
      {
        'id': 'accounts',
        'title': 'Soulseek',
        'subtitle': isIPhone
            ? 'Soulseek accounts stay on the device that connects.'
            : 'Soulseek credentials. Secrets are write-only and never read back.',
        'fields': [
          if (isIPhone && hasIPhoneSoulseek)
            {
              'key': 'soulseek.on_device',
              'type': 'action',
              'label': 'Soulseek account, connection and shared folder',
              'actionLabel': 'Manage on iPhone',
              'phoneOnly': true,
              'phoneOnlyReason':
                  'Choose a route on the iPhone. Each route uses the account saved on the device that connects.',
            },
          {
            'key': 'general.default_quality',
            'type': 'enum',
            'label': 'Default quality',
            'help': 'Preferred audio tier for downloads.',
            'shared': true,
            'value': _validQuality.contains(rawQuality) ? rawQuality : '',
            'options': const [
              {'value': '', 'label': 'Ask every time'},
              {'value': 'mp3', 'label': 'MP3 320 kbps'},
              {'value': 'cd', 'label': 'FLAC 16-bit / 44.1 kHz (CD)'},
              {'value': 'hires', 'label': 'Hi-Res FLAC (24-bit)'},
            ],
          },
          if (!isIPhone) ...[
            {
              'key': 'soulseek.enabled',
              'type': 'bool',
              'label': 'Use Soulseek',
              'help': 'Search and download from Soulseek.',
              'value': sk.enabled,
            },
            {
              'key': 'soulseek.username',
              'type': 'string',
              'label': 'Soulseek username',
              'value': sk.username,
              'constraints': {'maxLength': 120},
            },
            {
              'key': 'soulseek.password',
              'type': 'secret',
              'label': 'Soulseek password',
              'help':
                  'Stored on the phone only; never sent back to the computer.',
              'isSet': sk.password.isNotEmpty,
            },
            {
              'key': 'soulseek.listen_port',
              'type': 'int',
              'label': 'Soulseek listen port',
              'help': 'Port the Soulseek engine listens on (1024–65535).',
              'value': sk.listenPort > 0 ? sk.listenPort : 50300,
              'constraints': {'min': 1024, 'max': 65535, 'step': 1},
            },
            {
              'key': 'soulseek.upload_slots_wifi',
              'type': 'int',
              'label': 'Soulseek upload slots (Wi-Fi)',
              'help': 'Concurrent uploads allowed on Wi-Fi (1–10).',
              'value': sk.uploadSlotsWifi,
              'constraints': {'min': 1, 'max': 10, 'step': 1},
            },
            {
              'key': 'soulseek.upload_slots_cellular',
              'type': 'int',
              'label': 'Soulseek upload slots (Cellular)',
              'help': 'Concurrent uploads allowed on mobile data (1–10).',
              'value': sk.uploadSlotsCellular,
              'constraints': {'min': 1, 'max': 10, 'step': 1},
            },
            {
              'key': 'soulseek.client_version',
              'type': 'int',
              'label': 'Soulseek client minor version',
              'help': 'Client minor version reported at Soulseek login.',
              'value': sk.clientVersion,
              'constraints': {'min': 1, 'max': 999, 'step': 1},
            },
            {
              'key': 'soulseek.share_folder',
              'type': 'string',
              'label': 'Soulseek shared folder',
              'description': shareFolder.isEmpty ? 'Not set' : shareFolder,
              'value': shareFolder,
              'phoneOnly': true,
              'phoneOnlyReason': 'Uses Android\'s folder picker on the phone.',
            },
          ],
        ],
      },
      {
        'id': 'assistant',
        'title': 'AI Assistant (Jarvis)',
        'subtitle':
            'LLM provider, Gemini key, Ollama endpoint and research mode',
        'fields': [
          {
            'key': 'assistant.llm_enabled',
            'type': 'bool',
            'label': 'Jarvis',
            'value': asst.llmEnabled,
          },
          {
            'key': 'assistant.llm_provider',
            'type': 'enum',
            'label': 'AI provider',
            'value': asst.llmProvider.isEmpty ? 'gemini' : asst.llmProvider,
            'options': const [
              {'value': 'gemini', 'label': 'Google Gemini'},
              {'value': 'ollama', 'label': 'Ollama / local server'},
            ],
          },
          {
            'key': 'assistant.gemini_api_key',
            'type': 'secret',
            'label': 'Gemini API key',
            'help':
                'Write-only from the computer; stored on the phone in config.toml.',
            'isSet': asst.geminiApiKey.trim().isNotEmpty,
          },
          {
            'key': 'assistant.gemini_model',
            'type': 'string',
            'label': 'Gemini model',
            'value': asst.geminiModel.isEmpty
                ? defaultGeminiModel
                : asst.geminiModel,
            'constraints': {'maxLength': 120},
          },
          {
            'key': 'assistant.load_models',
            'type': 'action',
            'label': 'Gemini models',
            'help':
                'Lists the models your saved Gemini key can use, so the model '
                'above becomes a list to pick from.',
            'actionLabel': 'Load Gemini models',
            'rpc': 'settings.ai_models',
          },
          {
            'key': 'assistant.test_connection',
            'type': 'action',
            'label': 'AI connection',
            'help':
                'Sends one short request to the saved provider and says '
                'whether it answered.',
            'actionLabel': 'Test connection',
            'rpc': 'settings.ai_test',
          },
          {
            'key': 'assistant.research_mode',
            'type': 'enum',
            'label': 'Web research',
            'value': _validResearchModes.contains(asst.researchMode)
                ? asst.researchMode
                : 'hybrid',
            'options': const [
              {'value': 'hybrid', 'label': 'Smart hybrid (recommended)'},
              {'value': 'weights', 'label': 'Training weights only'},
              {'value': 'web_snippets', 'label': 'Web search snippets'},
              {'value': 'google_grounding', 'label': 'Google Search grounding'},
            ],
          },
          {
            'key': 'assistant.ollama_endpoint',
            'type': 'string',
            'label': 'Ollama endpoint URL',
            'value': asst.ollamaEndpoint.isEmpty
                ? defaultOllamaEndpoint
                : asst.ollamaEndpoint,
            'constraints': {'maxLength': 240},
          },
          {
            'key': 'assistant.ollama_model',
            'type': 'string',
            'label': 'Ollama model',
            'value': asst.ollamaModel.isEmpty
                ? defaultOllamaModel
                : asst.ollamaModel,
            'constraints': {'maxLength': 120},
          },
          {
            'key': 'assistant.personality_prompt',
            'type': 'string',
            'label': 'Instructions',
            'help':
                'Custom personality prompt for Jarvis. Leave blank for default.',
            'value': asst.personalityPrompt,
            'constraints': {'maxLength': 2000},
            'multiline': true,
            'presets': [
              for (final (label, text, _) in kPersonalityPresets)
                {'label': label, 'value': text},
            ],
          },
        ],
      },
      {
        'id': 'metadata',
        'title': 'Library & Metadata',
        'subtitle': 'Missing details and library behaviour',
        'fields': [
          {
            'key': 'general.fill_song_details',
            'type': 'bool',
            'label': 'Fill in missing details',
            'help':
                'Looks songs up by name on MusicBrainz, Deezer and iTunes, and fills in missing details, covers and artist pictures, and covers for search results. Music files are not changed. Left to a computer that does it.',
            'value': c.fillSongDetails,
          },
        ],
      },
      if (!isIPhone)
        {
          'id': 'updates',
          'title': 'Updates',
          'subtitle': 'New versions of Mai An from GitHub',
          'fields': [
            {
              'key': 'general.check_updates',
              'type': 'bool',
              'label': 'Check for updates daily',
              'help':
                  'Once a day the phone asks GitHub whether a newer Mai An is '
                  'out. Nothing downloads until you tap Update.',
              'value': c.checkUpdates,
            },
          ],
        },
      if (isIPhone)
        {
          'id': 'permissions',
          'title': 'iPhone permissions',
          'fields': [
            {
              'key': 'permissions.ios',
              'type': 'action',
              'label': 'App permissions',
              'actionLabel': 'Manage on iPhone',
              'phoneOnly': true,
              'phoneOnlyReason':
                  'Open Settings on the iPhone to manage app permissions.',
            },
          ],
        }
      else
        {
          'id': 'permissions',
          'title': 'Android Permissions & System',
          'subtitle': 'OS-level consents managed directly on the phone',
          'fields': [
            {
              'key': 'permissions.android',
              'type': 'action',
              'label': 'Notifications, microphone & storage access',
              'actionLabel': 'Manage on phone',
              'phoneOnly': true,
              'phoneOnlyReason':
                  'Android OS permissions must be granted directly on the phone.',
            },
            {
              'key': 'permissions.vpn_consent',
              'type': 'action',
              'label': 'VPN consent',
              'actionLabel': 'Manage on phone',
              'phoneOnly': true,
              'phoneOnlyReason':
                  'Android VPN consent dialogs can only be approved on the phone.',
            },
          ],
        },
    ];

    return {
      'rev': _rev,
      'groups': kSettingGroups,
      'sections': attachSettingMeta(sections),
    };
  }

  /// Apply `settings.set {key, value, baseRev}` with optimistic concurrency.
  Future<Map<String, Object?>> applySet(Map<String, Object?> params) async {
    final key = params['key'];
    if (key is! String || key.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'Missing setting key');
    }
    final baseRev = params['baseRev'];
    if (baseRev is! num) {
      throw const RpcException(RpcException.badArgs, 'Missing baseRev');
    }
    final field = _findField(key);
    if (field == null) {
      throw RpcException(RpcException.notFound, 'Unknown setting $key');
    }
    if (field['phoneOnly'] == true) {
      throw RpcException(
        RpcException.denied,
        '${field['phoneOnlyReason'] ?? 'This setting can only be changed on the phone.'}',
      );
    }
    if (baseRev.toInt() != _rev) {
      throw RpcException(
        RpcException.conflict,
        'Settings changed on the phone. Refreshing.',
        details: {'rev': _rev},
      );
    }

    final rawVal = params['value'];
    final type = field['type'] as String? ?? 'string';
    final validated = _validate(key, type, rawVal, field);

    _writing = true;
    try {
      await _persist(key, validated, type);
      _rev++;
    } finally {
      _writing = false;
    }

    if (type == 'secret') {
      final isSet = validated is String && validated.isNotEmpty;
      return {'rev': _rev, 'key': key, 'isSet': isSet};
    }
    return {'rev': _rev, 'key': key, 'value': validated};
  }

  Map<String, Object?>? _findField(String key) {
    final secs = manifest()['sections'] as List<Map<String, Object?>>;
    for (final sec in secs) {
      for (final f in sec['fields'] as List<Map<String, Object?>>) {
        if (f['key'] == key) return f;
      }
    }
    return null;
  }

  Object? _validate(
    String key,
    String type,
    Object? value,
    Map<String, Object?> field,
  ) {
    final c = field['constraints'] as Map<String, Object?>? ?? const {};
    switch (type) {
      case 'bool':
        if (value is! bool) {
          throw RpcException(RpcException.badArgs, '$key requires a boolean');
        }
        if (key.startsWith('appearance.show_') &&
            key != 'appearance.show_jarvis' &&
            !value) {
          final target = key.substring('appearance.show_'.length);
          final remaining = config.config.libraryTabs.visible
              .where((t) => t != target)
              .toList();
          if (remaining.isEmpty) {
            throw const RpcException(
              RpcException.badArgs,
              'At least one Library view must stay visible',
            );
          }
        }
        return value;
      case 'enum':
        final options = (field['options'] as List? ?? const [])
            .map((o) => o is Map ? o['value'] : o)
            .toList();
        if (!options.contains(value)) {
          throw RpcException(RpcException.badArgs, 'Invalid option for $key');
        }
        return value;
      case 'int':
        if (value is! num || value != value.roundToDouble()) {
          throw RpcException(RpcException.badArgs, '$key requires an integer');
        }
        final v = value.toInt();
        final min = c['min'] as num?;
        final max = c['max'] as num?;
        if ((min != null && v < min) || (max != null && v > max)) {
          throw RpcException(
            RpcException.badArgs,
            '$key must be between ${min ?? '-∞'} and ${max ?? '∞'}',
          );
        }
        return v;
      case 'slider' || 'float' || 'number':
        if (value is! num || value.isNaN || value.isInfinite) {
          throw RpcException(RpcException.badArgs, '$key requires a number');
        }
        final v = value.toDouble();
        final min = c['min'] as num?;
        final max = c['max'] as num?;
        if ((min != null && v < min - 1e-6) ||
            (max != null && v > max + 1e-6)) {
          throw RpcException(
            RpcException.badArgs,
            '$key must be between ${min ?? '-∞'} and ${max ?? '∞'}',
          );
        }
        return v;
      case 'secret':
        if (value == null) return '';
        if (value is! String) {
          throw RpcException(
            RpcException.badArgs,
            '$key requires a string or null',
          );
        }
        if (value.length > 4096) {
          throw RpcException(
            RpcException.badArgs,
            'Value for $key is too long',
          );
        }
        return value.trim();
      case 'string':
        if (value is! String) {
          throw RpcException(RpcException.badArgs, '$key requires a string');
        }
        final trimmed = key == 'assistant.personality_prompt'
            ? value
            : value.trim();
        final maxLen = c['maxLength'] as int?;
        if (maxLen != null && trimmed.length > maxLen) {
          throw RpcException(
            RpcException.badArgs,
            '$key must be at most $maxLen characters',
          );
        }
        final pat = c['pattern'] as String?;
        if (pat != null && !RegExp(pat).hasMatch(trimmed)) {
          throw RpcException(
            RpcException.badArgs,
            '${c['patternError'] ?? 'Invalid format for $key'}',
          );
        }
        return trimmed;
      default:
        throw RpcException(
          RpcException.badArgs,
          'Unsupported setting type $type',
        );
    }
  }

  Future<void> _persist(String key, Object? value, String type) async {
    // Companion & Reachability prefs
    if (key == 'companion.sync') {
      await sync!.setSyncChoice(SyncChoice.parse(value));
      return;
    }
    if (key == 'companion.sync_quality') {
      await sync!.setKeepFormat(
        FormatProfile.tryParse(value) ?? sync!.keepHere.format,
      );
      return;
    }
    if (key == 'companion.stream_songs') {
      await sync!.streamer!.setMode(StreamMode.parse(value));
      return;
    }
    if (key == 'companion.stream_wifi' || key == 'companion.stream_mobile') {
      if (StreamQuality.pickOf(value) case final f?) {
        await sync!.streamer!.setFormat(f, metered: key.endsWith('_mobile'));
      }
      return;
    }
    if (key == 'companion.play_originals') {
      await sync!.streamer!.setPlayOriginals(value == true);
      return;
    }
    if (key == 'companion.reachable_timer') {
      await reachability!.configure(timerMinutes: (value! as num).toInt());
      return;
    }
    if (key == 'companion.reachable_battery') {
      await reachability!.configure(batteryFloor: (value! as num).toInt());
      return;
    }

    final dot = key.indexOf('.');
    if (dot <= 0 || dot >= key.length - 1) {
      throw RpcException(RpcException.internal, 'Unmapped setting key $key');
    }
    final section = key.substring(0, dot);
    final field = key.substring(dot + 1);
    final tomlValue = key == 'appearance.accent_color' && value is String
        ? value.toUpperCase()
        : value;
    final ok = await config.update({
      section: {field: tomlValue},
    });
    if (!ok) {
      throw const RpcException(
        RpcException.internal,
        'Could not write config.toml',
      );
    }
  }

  static const _validQuality = {'', 'mp3', 'cd', 'hires'};
  static const _validStartupPages = {'Library', 'Search', 'Jarvis'};
  static const _validPillStyles = {'harmonised', 'multi'};
  static const _validResearchModes = {
    'hybrid',
    'weights',
    'web_snippets',
    'google_grounding',
  };
}
