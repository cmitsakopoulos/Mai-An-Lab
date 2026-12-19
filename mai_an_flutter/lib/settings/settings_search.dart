import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/text_match.dart';

/// settings.py `SettingSearchEntry`: one hub row as the search box sees it.
class SettingEntry {
  const SettingEntry({
    required this.page,
    required this.title,
    required this.subtitle,
    required this.category,
    required this.icon,
    required this.keywords,
  });

  final SettingsPage page;
  final String title, subtitle, category;
  final IconData icon;
  final List<String> keywords;
}

/// The hub's groups the port has (settings.py `open_subpage` names).
enum SettingsPage {
  companion('Devices & Sync'),
  friends('Friends'),
  party('Party'),
  storage('Storage'),
  account('Account'),
  assistant('AI Assistant'),
  appearance('Appearance'),
  audio('Audio & DSP'),
  haptics('Haptic Feedback'),
  metadata('Metadata'),
  permissions('Permissions'),
  database('Database Management'),
  advanced('Advanced'),
  updates('Updates'),
  about('About');

  const SettingsPage(this.title);

  /// Pages that live in the Hub tab (5.3), not Settings: Settings search
  /// still finds them, and opens them there.
  bool get inHub => this == companion || this == friends || this == party;

  /// The sub-page's header (Flet's `_show_sub_page` title).
  final String title;
}

/// settings.py `_build_search_registry`, the ported entries, in hub order.
const kSettingEntries = [
  SettingEntry(
    page: SettingsPage.companion,
    title: 'Devices & Sync',
    subtitle: 'Wireless feature offload and device transfers',
    category: 'HUB',
    icon: Icons.sync_rounded,
    keywords: [
      'companion', 'sync', 'offload', 'dsp', 'mac', 'android', 'wireless', //
      'bluetooth', 'p2p', 'remote', 'pairing', 'pin', 'server',
    ],
  ),
  SettingEntry(
    page: SettingsPage.friends,
    title: 'Friends',
    subtitle: 'Other households you share song names with',
    category: 'HUB',
    icon: Icons.people_alt_rounded,
    keywords: [
      'friends', 'friend', 'invite', 'share', 'sharing', 'household', //
      'people', 'song cards', 'listen along', 'relay',
    ],
  ),
  SettingEntry(
    page: SettingsPage.party,
    title: 'Party',
    subtitle: 'Guests on your Wi-Fi add songs to the queue',
    category: 'HUB',
    icon: Icons.celebration_rounded,
    keywords: [
      'party',
      'guests',
      'queue',
      'vote',
      'skip',
      'qr',
      'link',
      'wifi',
    ],
  ),
  SettingEntry(
    page: SettingsPage.storage,
    title: 'Storage & Paths',
    subtitle: 'Library and download locations',
    category: 'LIBRARY',
    icon: Icons.storage_rounded,
    keywords: [
      'download', 'path', 'folder', 'directory', 'streamrip', 'location', //
      'storage', 'music folder', 'save', 'destination', 'library path',
      'db path', 'disk', 'target',
    ],
  ),
  SettingEntry(
    page: SettingsPage.account,
    title: 'Authentication',
    subtitle: 'Qobuz & Deezer credentials',
    category: 'ACCOUNTS',
    icon: Icons.lock_person_rounded,
    keywords: [
      'qobuz', 'deezer', 'arl', 'token', 'login', 'auth', 'credentials', //
      'account', 'app id', 'app secret', 'password', 'username', 'user',
      'secret', 'qobuz app', 'session', 'sign in', 'reauthenticate',
    ],
  ),
  SettingEntry(
    page: SettingsPage.assistant,
    title: 'AI Assistant (Jarvis)',
    subtitle: 'Google Gemini API key, providers & LLM settings',
    category: 'ACCOUNTS',
    icon: Icons.smart_toy_rounded,
    keywords: [
      'gemini', 'ollama', 'api key', 'llm', 'jarvis', 'ai', 'assistant', //
      'personality', 'prompt', 'zax', 'model', 'voice', 'speech', 'stt',
      'tts', 'agent', 'intelligence', 'endpoint', 'lm studio', 'local server',
      'chat', 'bot', 'system directive', 'voice command', 'apikey', 'disable',
      'enable',
    ],
  ),
  SettingEntry(
    page: SettingsPage.appearance,
    title: 'Appearance',
    subtitle: 'Glass opacity, accent colors and UI behavior',
    category: 'APP',
    icon: Icons.palette_rounded,
    keywords: [
      'accent', 'color', 'theme', 'dark', 'light', 'visual', 'ui', //
      'appearance', 'font', 'startup', 'sort', 'landing', 'default sort',
      'history', 'stats', 'display', 'style', 'pill', 'pills', 'tabs', 'glow',
      'glass', 'opacity', 'transparency', 'blur', 'solid', 'frosted',
      'most played', 'most listened', 'top artists', 'top genres',
    ],
  ),
  SettingEntry(
    page: SettingsPage.audio,
    title: 'Audio & DSP',
    subtitle: 'Equalizer, presets & dynamism enhancement',
    category: 'LISTENING',
    icon: Icons.graphic_eq_rounded,
    keywords: [
      'eq', 'equalizer', 'bands', 'gain', 'dynamism', 'preset', 'acoustic', //
      'flat', 'bass', 'treble', 'dsp', 'loudness', 'boost', 'audio',
      'frequency', 'sound', 'volume', 'curve', 'enhancement', 'headroom',
      'preamp', 'decibel', 'db',
    ],
  ),
  SettingEntry(
    page: SettingsPage.haptics,
    title: 'Haptic Feedback',
    subtitle: 'A vibration pattern per action, and strength',
    category: 'LISTENING',
    icon: Icons.vibration_rounded,
    keywords: [
      'vibration', 'haptic', 'intensity', 'feedback', 'touch', 'tactile', //
      'drag', 'swipe', 'vibrate', 'motor', 'click', 'pattern', 'feel',
    ],
  ),
  SettingEntry(
    page: SettingsPage.metadata,
    title: 'Metadata',
    subtitle: 'Fix artist tags that power Auto-Play recommendations',
    category: 'LIBRARY',
    icon: Icons.label_important_rounded,
    keywords: [
      'metadata', 'artist', 'tags', 'workbench', 'wizard', 'enrichment', //
      'genre', 'cleaning', 'auto-play', 'recommendations', 'tagger', 'id3',
      'album artist', 'mbid', 'musicbrainz', 'canonical', 'cleaner',
    ],
  ),
  SettingEntry(
    page: SettingsPage.permissions,
    title: 'Permissions',
    subtitle: 'Notifications, audio, and file access',
    category: 'APP',
    icon: Icons.shield_outlined,
    keywords: [
      'permissions', 'audio', 'mic', 'microphone', 'record', //
      'storage permission', 'notification', 'android', 'macos', 'access',
      'privacy', 'security', 'record_audio', 'grant', 'allow',
    ],
  ),
  SettingEntry(
    page: SettingsPage.database,
    title: 'Database Management',
    subtitle: 'Wipe database, compute DSP & PCA',
    category: 'LIBRARY',
    icon: Icons.dns_rounded,
    keywords: [
      'database', 'db', 'wipe', 'reset', 'pca', 'dsp computation', //
      'cache', 'clear', 'sqlite', 'index', 'rebuild', 'features',
      'tracks.db', 'downloads.db', 'purge',
    ],
  ),
  SettingEntry(
    page: SettingsPage.advanced,
    title: 'Advanced',
    subtitle: 'Edit TOML config and data maintenance',
    category: 'APP',
    icon: Icons.terminal_rounded,
    keywords: [
      'toml', 'config', 'advanced', 'raw', 'editor', 'maintenance', //
      'configuration', 'config.toml', 'file', 'text editor', 'export',
      'backup', 'import', 'developer', 'lobotomize', 'fresh install',
      'reset', 'onboarding test', 'demo', 'sample results', 'mock search',
    ],
  ),
  SettingEntry(
    page: SettingsPage.updates,
    title: 'Updates',
    subtitle: 'New versions from GitHub and the Soulseek engine',
    category: 'APP',
    icon: Icons.system_update_rounded,
    keywords: [
      'update', 'updates', 'upgrade', 'new version', 'github', 'release', //
      'check', 'apk', 'install', 'soulseek engine', 'engine', 'daily',
    ],
  ),
  SettingEntry(
    page: SettingsPage.about,
    title: 'About',
    subtitle: 'App version and developer info',
    category: 'APP',
    icon: Icons.info_outline_rounded,
    keywords: [
      'about', 'version', 'developer', 'info', 'github', 'release', //
      'credits', 'license', 'update', 'mai an lab', 'streamrip', 'build',
    ],
  ),
];

/// One findable row or section inside a Settings page (row-level
/// search). [id] matches the page's `SettingsAnchor`; separate from
/// [kSettingEntries], whose search must list what Flet lists.
class SettingRow {
  const SettingRow(this.page, this.id, this.title, this.keywords);

  final SettingsPage page;
  final String id, title;
  final List<String> keywords;
}

const kSettingRows = [
  SettingRow(
    SettingsPage.storage,
    'storage.download_folder',
    'Downloads Directory',
    ['download folder', 'path', 'destination', 'directory'],
  ),
  SettingRow(
    SettingsPage.storage,
    'storage.library_folder',
    'Local Music Library',
    ['library folder', 'music folder', 'scan', 'path'],
  ),
  SettingRow(
    SettingsPage.storage,
    'storage.quality',
    'Default Download Quality',
    ['quality', 'flac', 'hi-res', 'hires', 'mp3', 'bitrate', 'lossless'],
  ),
  SettingRow(SettingsPage.appearance, 'appearance.opacity', 'Glass Opacity', [
    'glass',
    'opacity',
    'transparency',
    'blur',
    'frosted',
    'solid',
  ]),
  SettingRow(SettingsPage.appearance, 'appearance.accent', 'Accent Color', [
    'accent',
    'colour',
    'color',
    'theme',
  ]),
  SettingRow(
    SettingsPage.appearance,
    'appearance.category_colors',
    'Color Style',
    [
      'category', 'colour', 'color', 'artist', 'album', 'genre', //
      'harmonised', 'harmonized', 'multi', 'palette',
    ],
  ),
  SettingRow(SettingsPage.appearance, 'appearance.startup', 'Startup Page', [
    'startup',
    'landing',
    'launch',
    'tab',
  ]),
  SettingRow(
    SettingsPage.appearance,
    'appearance.sort',
    'Default Library Sort',
    ['sort', 'order', 'library'],
  ),
  SettingRow(
    SettingsPage.appearance,
    'appearance.library_views',
    'Library Views',
    ['library', 'views', 'tabs', 'pills'],
  ),
  SettingRow(
    SettingsPage.appearance,
    'appearance.search_landing',
    'Search Landing',
    ['search', 'landing', 'most played', 'top artists', 'stats', 'history'],
  ),
  SettingRow(
    SettingsPage.appearance,
    'appearance.jarvis_tab',
    'Show Jarvis in the Hub',
    ['jarvis', 'assistant', 'tab'],
  ),
  SettingRow(SettingsPage.audio, 'audio.acoustic_index', 'Acoustic Index', [
    'acoustic',
    'analyse',
    'analyze',
    'features',
    'dsp',
    'rebuild',
  ]),
  SettingRow(
    SettingsPage.audio,
    'audio.auto_analyse',
    'Auto-analyse new tracks',
    ['auto', 'analyse', 'analyze', 'dsp', 'scan'],
  ),
  SettingRow(
    SettingsPage.audio,
    'audio.dynamism',
    'Enable Dynamism Enhancement',
    ['dynamism', 'punchiness', 'boost', 'loudness', 'energy'],
  ),
  SettingRow(SettingsPage.audio, 'audio.punch', 'Enable Punch', [
    'punch',
    'transient',
    'kick',
    'compander',
    'expander',
  ]),
  SettingRow(SettingsPage.audio, 'audio.eq', 'Enable 10-Band Equalizer', [
    'eq',
    'equalizer',
    'equaliser',
    'bands',
    'gain',
    'bass',
    'treble',
  ]),
  SettingRow(SettingsPage.audio, 'audio.preset', 'EQ Preset', [
    'preset',
    'eq',
    'rock',
    'pop',
    'jazz',
    'bass booster',
    'vocal',
  ]),
  SettingRow(SettingsPage.haptics, 'haptics.enable', 'Enable Haptic Feedback', [
    'haptic',
    'vibration',
    'vibrate',
  ]),
  SettingRow(SettingsPage.haptics, 'haptics.strength', 'Haptic Strength', [
    'strength',
    'intensity',
    'vibration',
  ]),
  SettingRow(SettingsPage.haptics, 'haptics.intensity', 'Haptic Patterns', [
    'pattern',
    'feel',
    'intensity',
    'vibration',
  ]),
  SettingRow(
    SettingsPage.permissions,
    'permissions.access',
    'Permission Access',
    ['permission', 'notification', 'microphone', 'storage', 'grant'],
  ),
  SettingRow(
    SettingsPage.database,
    'database.library_index',
    'Clear Library Index',
    ['library index', 'clear', 'reset'],
  ),
  SettingRow(
    SettingsPage.database,
    'database.dsp_features',
    'Clear DSP Features',
    ['dsp', 'features', 'purge', 'clear'],
  ),
  SettingRow(SettingsPage.database, 'database.wipe', 'Wipe Database', [
    'wipe',
    'database',
    'db',
    'reset',
  ]),
  SettingRow(SettingsPage.database, 'database.compute', 'Compute Pipeline', [
    'compute',
    'dsp',
    'recompute',
    'pipeline',
  ]),
  SettingRow(SettingsPage.database, 'database.pca', 'Recompute PCA', [
    'pca',
    'similarity',
    'graph',
  ]),
  SettingRow(SettingsPage.advanced, 'advanced.export', 'Export State', [
    'export',
    'backup',
    'bundle',
  ]),
  SettingRow(SettingsPage.advanced, 'advanced.import', 'Import State', [
    'import',
    'restore',
    'bundle',
  ]),
  SettingRow(SettingsPage.advanced, 'advanced.cache', 'Clear Caches', [
    'cache',
    'artwork',
    'preview',
    'clear',
  ]),
  SettingRow(SettingsPage.advanced, 'advanced.toml', 'Raw Configuration', [
    'toml',
    'config',
    'raw',
    'editor',
  ]),
  SettingRow(SettingsPage.updates, 'updates.check', 'Check for updates', [
    'check',
    'update',
    'daily',
    'github',
    'version',
    'apk',
    'install',
  ]),
  SettingRow(SettingsPage.updates, 'updates.engine', 'Soulseek engine', [
    'soulseek',
    'engine',
    'install',
  ]),
  SettingRow(SettingsPage.about, 'about.licenses', 'Licenses', [
    'license',
    'licenses',
    'open source',
  ]),
  SettingRow(SettingsPage.account, 'account.qobuz', 'Qobuz Account', [
    'qobuz',
    'user id',
    'token',
    'password',
    'login',
  ]),
  SettingRow(
    SettingsPage.account,
    'account.token',
    'Use Session Token Authentication',
    ['token', 'session', 'qobuz'],
  ),
  SettingRow(
    SettingsPage.account,
    'account.qobuz_keys',
    'Qobuz Developer API Keys',
    ['app id', 'app secret', 'qobuz', 'api'],
  ),
  SettingRow(SettingsPage.account, 'account.deezer', 'Deezer Account', [
    'deezer',
    'arl',
    'cookie',
    'login',
  ]),
  SettingRow(
    SettingsPage.account,
    'account.soulseek_download_confirmation',
    'Ask before downloading',
    ['soulseek', 'confirmation', 'permission', 'prompt', 'don’t ask again'],
  ),
  SettingRow(SettingsPage.account, 'account.soulseek', 'Soulseek', [
    'soulseek',
    'slsk',
    'p2p',
    'vpn',
    'port',
  ]),
  SettingRow(
    SettingsPage.account,
    'account.soulseek_sharing',
    'Soulseek sharing',
    ['share', 'shared folder', 'upload', 'slots', 'soulseek'],
  ),
  SettingRow(
    SettingsPage.assistant,
    'assistant.enable',
    'Enable LLM Agent Intelligence',
    ['llm', 'jarvis', 'ai', 'enable', 'disable'],
  ),
  SettingRow(SettingsPage.assistant, 'assistant.provider', 'AI Provider', [
    'provider',
    'gemini',
    'ollama',
    'local server',
    'lm studio',
  ]),
  SettingRow(SettingsPage.assistant, 'assistant.api_key', 'Gemini API Key', [
    'api key',
    'apikey',
    'gemini',
    'key',
  ]),
  SettingRow(SettingsPage.assistant, 'assistant.model', 'Gemini Model', [
    'model',
    'gemini',
  ]),
  SettingRow(
    SettingsPage.assistant,
    'assistant.research',
    'Research Paradigm',
    ['research', 'web', 'grounding', 'snippets'],
  ),
  SettingRow(
    SettingsPage.assistant,
    'assistant.directive',
    'System Directive',
    ['personality', 'prompt', 'directive', 'zax'],
  ),
  SettingRow(SettingsPage.companion, 'companion.sync', 'Companion Sync', [
    'companion',
    'sync',
    'mac',
    'pair',
    'find mac',
  ]),
  SettingRow(
    SettingsPage.companion,
    'companion.manual_ip',
    'Manual IP Connection',
    ['ip', 'manual', 'connect', 'address'],
  ),
  SettingRow(
    SettingsPage.companion,
    'companion.ask',
    'Ask before downloading',
    ['transfers', 'ask', 'download', 'mac'],
  ),
  SettingRow(
    SettingsPage.companion,
    'companion.heavy',
    'Heavy jobs away from home',
    ['mobile data', 'relay', 'metered', 'remote', 'away', 'cellular'],
  ),
  SettingRow(SettingsPage.companion, 'companion.reachable', 'Stay reachable', [
    'remote',
    'reachable',
    'tile',
    'quick settings',
    'away',
  ]),
  SettingRow(
    SettingsPage.companion,
    'companion.offload',
    'DSP Acoustic Offload',
    ['offload', 'dsp', 'mac', 'analysis'],
  ),
  SettingRow(
    SettingsPage.companion,
    'companion.backup',
    'Library State Backup',
    ['backup', 'mac', 'bundle'],
  ),
  SettingRow(SettingsPage.companion, 'companion.report', 'Report a Problem', [
    'report',
    'problem',
    'bug',
    'feedback',
    'log',
  ]),
];

/// The rows whose title or keywords hold every word of [query] (two
/// letters or more), in page order.
List<SettingRow> searchSettingRows(
  String query, [
  List<SettingRow> rows = kSettingRows,
]) {
  final q = query.trim().toLowerCase();
  if (q.length < 2) return const [];
  final terms = q.split(_ws).where((t) => t.isNotEmpty).toList();
  return [
    for (final r in rows)
      if (terms.every(
        (t) =>
            r.title.toLowerCase().contains(t) ||
            r.keywords.any((k) => k.contains(t)),
      ))
        r,
  ];
}

/// settings.py `_render_hub_or_search` for a non-empty [query]: the direct
/// matches (substring either way, or every word somewhere), then the
/// typo-tolerant ones, each entry once.
List<SettingEntry> searchSettings(
  String query, [
  List<SettingEntry> entries = kSettingEntries,
]) {
  final q = query.trim().toLowerCase();
  final terms = q.split(_ws).where((t) => t.length > 1).toList();
  final direct = <SettingEntry>[];
  for (final e in entries) {
    final title = e.title.toLowerCase();
    final sub = e.subtitle.toLowerCase();
    final cat = e.category.toLowerCase();
    final kws = [for (final k in e.keywords) k.toLowerCase()];
    if (title.contains(q) ||
        sub.contains(q) ||
        cat.contains(q) ||
        kws.any((k) => k.contains(q)) ||
        kws.any(q.contains)) {
      direct.add(e);
    } else if (terms.isNotEmpty &&
        terms.every(
          (t) =>
              title.contains(t) ||
              sub.contains(t) ||
              cat.contains(t) ||
              kws.any((k) => k.contains(t)),
        )) {
      direct.add(e);
    }
  }
  final out = <SettingEntry>[...direct];
  for (final (_, e) in semanticMatches(query, entries)) {
    if (!out.contains(e)) out.add(e);
  }
  return out;
}

final _ws = RegExp(r'\s+');

const _weights = {
  'disable': 3.0, 'enable': 3.0, 'turn': 2.0, 'off': 2.5, 'on': 2.5, //
  'change': 2.0, 'set': 2.0, 'boost': 2.5, 'wipe': 3.0, 'clear': 2.5,
  'path': 2.5, 'folder': 2.5, 'bass': 3.0, 'treble': 3.0, 'eq': 3.0,
  'equalizer': 3.0, 'jarvis': 3.0, 'qobuz': 3.0, 'key': 2.5, 'token': 2.5,
  'vibration': 2.8, 'haptic': 2.8, 'metadata': 3.0, 'database': 2.8,
};

/// settings.py `_get_semantic_matches`: weighted word-count cosine, plus
/// 0.15 per query word of 4+ letters within one edit of a keyword; scores
/// of 0.15 and up, best first (a stable sort, as Python's).
List<(double, SettingEntry)> semanticMatches(
  String query, [
  List<SettingEntry> entries = kSettingEntries,
]) {
  final q = query.trim().toLowerCase();
  final qTokens = q.split(_ws).where((t) => t.isNotEmpty).toList();
  if (qTokens.isEmpty) return const [];
  final qWords = qTokens.where((w) => w.length > 1).toList();
  Map<String, double> vec(Iterable<String> tokens) {
    final v = <String, double>{};
    for (final t in tokens) {
      v[t] = (v[t] ?? 0) + (_weights[t] ?? 1.0);
    }
    return v;
  }

  double norm(Map<String, double> v) {
    final n = math.sqrt(v.values.fold(0.0, (a, x) => a + x * x));
    return n == 0 ? 1.0 : n;
  }

  final qVec = vec(qTokens);
  final qNorm = norm(qVec);
  final scores = <(double, SettingEntry)>[];
  for (final e in entries) {
    final doc = '${e.title} ${e.subtitle} ${e.keywords.join(' ')}'
        .toLowerCase()
        .split(_ws)
        .where((t) => t.isNotEmpty);
    final dVec = vec(doc);
    final dNorm = norm(dVec);
    var dot = 0.0;
    qVec.forEach((t, w) => dot += w * (dVec[t] ?? 0.0));
    var score = dot / (qNorm * dNorm);
    for (final w in qWords) {
      if (w.length < 4) continue;
      if (e.keywords.any((k) => levenshtein(w, k.toLowerCase()) <= 1)) {
        score += 0.15;
      }
    }
    if (score >= 0.15) scores.add((score, e));
  }
  mergeSort(scores, compare: (a, b) => b.$1.compareTo(a.$1));
  return scores;
}

/// utils/text_match.py `levenshtein_distance`.
int levenshtein(String a, String b) => levenshteinDistance(a, b);

/// A stable sort (List.sort is not guaranteed stable).
void mergeSort<T>(List<T> list, {required int Function(T, T) compare}) {
  if (list.length < 2) return;
  final mid = list.length ~/ 2;
  final left = list.sublist(0, mid);
  final right = list.sublist(mid);
  mergeSort(left, compare: compare);
  mergeSort(right, compare: compare);
  var i = 0, j = 0, k = 0;
  while (i < left.length && j < right.length) {
    list[k++] = compare(right[j], left[i]) < 0 ? right[j++] : left[i++];
  }
  while (i < left.length) {
    list[k++] = left[i++];
  }
  while (j < right.length) {
    list[k++] = right[j++];
  }
}
