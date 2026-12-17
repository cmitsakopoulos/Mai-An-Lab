/// Where each remote setting sits on the Companion's Settings page, and what
/// it is found by.
///
/// `settings.manifest` keeps its sections (the phone's own order), and each
/// field gains:
///
/// - `group`: the rail group on the Mac, by what the setting is *for* rather
///   than which device holds it (see [kSettingGroups]);
/// - `keywords`: extra words search finds it by;
/// - `default`: the value a fresh install has, so the Mac can show "changed
///   from default" (left out when there is no single default, e.g. folders);
/// - `advanced`: true for rows most people never need; the Mac folds them.
///
/// Older Companions ignore these fields, so adding them needs no protocol
/// bump. `settings_meta_test.dart` checks every manifest field has an entry.
library;

import '../sources/source_config.dart';

/// Rail groups, in rail order. The Mac owns the titles; these are the ids.
const kSettingGroups = [
  'playback', // Playback & Sound
  'library', // Library & Files
  'downloads', // Downloads & Sources
  'discovery', // Discovery & Metadata
  'jarvis', // Jarvis
  'look', // Look & feel
  'sync', // Sync & Remote
  'mac', // This Mac (Mac-only rows)
  'system', // Phone system (Android-only)
  'advanced', // Advanced
];

class SettingMeta {
  const SettingMeta(
    this.group, {
    this.keywords = const [],
    this.def = _noDefault,
    this.advanced = false,
  });

  final String group;
  final List<String> keywords;
  final Object? def;
  final bool advanced;

  bool get hasDefault => !identical(def, _noDefault);
}

const Object _noDefault = _NoDefault();

class _NoDefault {
  const _NoDefault();
}

const _haptics = SettingMeta(
  'system',
  keywords: ['vibration', 'vibrate', 'feedback', 'tactile', 'pattern', 'feel'],
);

/// The entry for [key], or null when there is none (a test catches that).
SettingMeta? settingMetaFor(String key) {
  final m = kSettingMeta[key];
  if (m != null) return m;
  if (key.startsWith('haptics.') && key.endsWith('_pattern')) return _haptics;
  return null;
}

/// Returns [sections] with `group`, `keywords`, `default` and `advanced`
/// added to each field. A field that already carries `default` (haptics rows
/// know theirs) keeps it. Fields are copied, since a literal whose values are
/// all strings is a `Map<String, String>` and can't take a list or a bool.
List<Map<String, Object?>> attachSettingMeta(
  List<Map<String, Object?>> sections,
) => [
  for (final sec in sections)
    {
      ...sec,
      'fields': <Map<String, Object?>>[
        for (final f in sec['fields'] as List<Map<String, Object?>>)
          _withMeta(f),
      ],
    },
];

Map<String, Object?> _withMeta(Map<String, Object?> f) {
  final out = Map<String, Object?>.of(f);
  final m = settingMetaFor(f['key'] as String);
  if (m == null) return out;
  out['group'] = m.group;
  if (m.keywords.isNotEmpty) out['keywords'] = m.keywords;
  if (m.hasDefault && !out.containsKey('default')) out['default'] = m.def;
  if (m.advanced) out['advanced'] = true;
  return out;
}

const kSettingMeta = <String, SettingMeta>{
  'permissions.ios': SettingMeta('system'),
  'soulseek.on_device': SettingMeta(
    'downloads',
    keywords: ['account', 'sharing'],
  ),
  // Sync & Remote
  'companion.ask_before_download': SettingMeta(
    'sync',
    keywords: ['confirm', 'prompt', 'auto download', 'send', 'mac'],
    def: false,
  ),
  'companion.heavy_away': SettingMeta(
    'sync',
    keywords: ['mobile data', 'cellular', 'metered', 'relay', 'away', 'cost'],
    def: 'ask',
  ),
  'companion.reachable_timer': SettingMeta(
    'sync',
    keywords: ['remote', 'away', 'auto off', 'timeout'],
    def: 60,
  ),
  'companion.reachable_battery': SettingMeta(
    'sync',
    keywords: ['remote', 'battery', 'floor', 'low power'],
    def: 15,
  ),
  'companion.stay_reachable': SettingMeta(
    'sync',
    keywords: ['remote', 'away', 'background', 'notification', 'quic'],
    def: false,
  ),

  // Downloads & Sources
  'general.default_quality': SettingMeta(
    'downloads',
    keywords: ['flac', 'mp3', 'hi-res', 'hires', 'bitrate', 'format', 'tier'],
    def: '',
  ),
  'storage.downloads_folder': SettingMeta(
    'downloads',
    keywords: ['directory', 'path', 'save', 'location'],
  ),
  'qobuz.use_auth_token': SettingMeta(
    'downloads',
    keywords: ['qobuz', 'token', 'login'],
    def: false,
    advanced: true,
  ),
  'qobuz.email_or_userid': SettingMeta(
    'downloads',
    keywords: ['qobuz', 'account', 'login', 'email', 'user'],
  ),
  'qobuz.password_or_token': SettingMeta(
    'downloads',
    keywords: ['qobuz', 'account', 'login', 'password', 'token'],
  ),
  'qobuz.app_id': SettingMeta(
    'downloads',
    keywords: ['qobuz', 'app id', 'api'],
    advanced: true,
  ),
  'qobuz.app_secret': SettingMeta(
    'downloads',
    keywords: ['qobuz', 'secret', 'api'],
    advanced: true,
  ),
  'deezer.arl': SettingMeta(
    'downloads',
    keywords: ['deezer', 'account', 'login', 'cookie', 'arl'],
  ),
  'soulseek.enabled': SettingMeta(
    'downloads',
    keywords: ['soulseek', 'slsk', 'p2p', 'peer'],
    def: false,
  ),
  'soulseek.username': SettingMeta(
    'downloads',
    keywords: ['soulseek', 'account', 'login', 'user'],
  ),
  'soulseek.password': SettingMeta(
    'downloads',
    keywords: ['soulseek', 'account', 'login', 'password'],
  ),
  'soulseek.listen_port': SettingMeta(
    'downloads',
    keywords: ['soulseek', 'port', 'vpn', 'forward', 'network'],
  ),
  'soulseek.upload_slots_wifi': SettingMeta(
    'downloads',
    keywords: ['soulseek', 'upload', 'share', 'wifi'],
    def: 3,
    advanced: true,
  ),
  'soulseek.upload_slots_cellular': SettingMeta(
    'downloads',
    keywords: ['soulseek', 'upload', 'share', 'mobile data', 'cellular'],
    def: 1,
    advanced: true,
  ),
  'soulseek.client_version': SettingMeta(
    'downloads',
    keywords: ['soulseek', 'version', 'login'],
    def: kSoulseekDefaultClientVersion,
    advanced: true,
  ),
  'soulseek.share_folder': SettingMeta(
    'downloads',
    keywords: ['soulseek', 'share', 'upload', 'folder'],
    def: '',
  ),

  // Library & Files
  'storage.library_folder': SettingMeta(
    'library',
    keywords: ['music folder', 'directory', 'path', 'scan', 'location'],
  ),
  'general.startup_page': SettingMeta(
    'library',
    keywords: ['launch', 'open', 'start', 'home', 'first page'],
    def: 'Library',
  ),
  'general.library_sort': SettingMeta(
    'library',
    keywords: ['order', 'sort', 'date added'],
    def: 'date',
  ),
  'appearance.show_playlists': SettingMeta(
    'library',
    keywords: ['tab', 'view', 'hide', 'show'],
    def: true,
  ),
  'appearance.show_genres': SettingMeta(
    'library',
    keywords: ['tab', 'view', 'hide', 'show'],
    def: true,
  ),
  'appearance.show_artists': SettingMeta(
    'library',
    keywords: ['tab', 'view', 'hide', 'show'],
    def: true,
  ),
  'appearance.show_albums': SettingMeta(
    'library',
    keywords: ['tab', 'view', 'hide', 'show'],
    def: false,
  ),
  'appearance.show_tracks': SettingMeta(
    'library',
    keywords: ['tab', 'view', 'hide', 'show'],
    def: true,
  ),

  // Look & feel
  'appearance.glass_opacity': SettingMeta(
    'look',
    keywords: ['glass', 'transparency', 'blur', 'theme'],
    def: 0.46,
  ),
  'appearance.pill_style': SettingMeta(
    'look',
    keywords: ['colour', 'color', 'genre', 'category', 'theme'],
    def: 'harmonised',
  ),
  'appearance.accent_color': SettingMeta(
    'look',
    keywords: ['colour', 'color', 'accent', 'theme', 'hex'],
    def: '#FFD60A',
  ),

  // Discovery & Metadata
  'landing.show_new_releases': SettingMeta(
    'discovery',
    keywords: ['search', 'landing', 'new', 'releases'],
    def: true,
  ),
  'landing.show_search_history': SettingMeta(
    'discovery',
    keywords: ['search', 'landing', 'history', 'most played'],
    def: true,
  ),
  'landing.show_top_artists': SettingMeta(
    'discovery',
    keywords: ['search', 'landing', 'artists'],
    def: true,
  ),
  'landing.show_top_genres': SettingMeta(
    'discovery',
    keywords: ['search', 'landing', 'genres'],
    def: true,
  ),
  'landing.show_library_stats': SettingMeta(
    'discovery',
    keywords: ['search', 'landing', 'stats', 'statistics'],
    def: true,
  ),
  'general.check_updates': SettingMeta(
    'system',
    keywords: ['update', 'updates', 'github', 'version', 'release', 'new'],
    def: true,
  ),
  'general.auto_enrich_metadata': SettingMeta(
    'discovery',
    keywords: ['metadata', 'artist', 'enrich', 'tags', 'bio'],
    def: true,
  ),

  // Jarvis
  'appearance.show_jarvis': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'tab', 'hide', 'show'],
    def: true,
  ),
  'assistant.llm_enabled': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'ai', 'llm', 'agent'],
    def: true,
  ),
  'assistant.llm_provider': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'ai', 'gemini', 'ollama', 'provider'],
    def: 'gemini',
  ),
  'assistant.gemini_api_key': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'ai', 'gemini', 'key', 'api'],
  ),
  'assistant.gemini_model': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'ai', 'gemini', 'model'],
  ),
  'assistant.load_models': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'gemini', 'models', 'refresh'],
  ),
  'assistant.test_connection': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'test', 'connection', 'check'],
  ),
  'assistant.research_mode': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'research', 'web', 'grounding', 'search'],
    def: 'hybrid',
  ),
  'assistant.ollama_endpoint': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'ollama', 'local', 'server', 'url'],
  ),
  'assistant.ollama_model': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'ollama', 'local', 'model'],
  ),
  'assistant.personality_prompt': SettingMeta(
    'jarvis',
    keywords: ['assistant', 'personality', 'prompt', 'persona', 'tone'],
    def: '',
  ),

  // Phone system
  'haptics.haptic_feedback_enabled': SettingMeta(
    'system',
    keywords: ['vibration', 'vibrate', 'feedback', 'tactile'],
    def: true,
  ),
  'haptics.strength': SettingMeta(
    'system',
    keywords: ['vibration', 'haptic', 'strength', 'intensity'],
    def: 1.0,
  ),
  'permissions.android': SettingMeta(
    'system',
    keywords: [
      'permission',
      'notifications',
      'microphone',
      'storage',
      'access',
    ],
  ),
  'permissions.vpn_consent': SettingMeta(
    'system',
    keywords: ['vpn', 'permission', 'consent', 'soulseek'],
  ),
};
