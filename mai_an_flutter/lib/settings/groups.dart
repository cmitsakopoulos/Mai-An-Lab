import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/shared_settings.dart'
    show SharedSetting, kAccentChoices;
import 'package:maian_native/maian_native.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/notification_health.dart';
import '../core/app_config.dart';
import '../core/app_version.dart';
import '../core/haptics.dart';
import '../library/browse_controller.dart';
import '../library/browse_view.dart';
import '../library/library_dialogs.dart';
import '../library/track_query.dart';
import '../library/playlist_cover.dart' show forgetCoverArt;
import '../player/audio_handler.dart' show AudioPlayerHandler;
import '../player/queue_store.dart' show Prefs;
import '../scan/library_folder.dart';
import '../scan/ios_folders.dart';
import '../soulseek/soulseek_legal.dart';
import '../data/state_export.dart' show defaultBundleDir;
import '../core/notify.dart';
import '../sync/backup_upload.dart';
import '../sync/remote_confirms.dart';
import '../sync/state_bundles.dart' show kSnapshotName;
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'accent_picker.dart';
import 'across.dart';
import 'folder_browser.dart';
import 'maintenance_jobs.dart';
import 'settings_kit.dart';
import 'settings_page.dart';

export 'package:mai_an_core/shared_settings.dart' show kAccentChoices;

// ---------------------------------------------------------------------------
// Storage & Paths

/// settings.py `_build_storage_group`, `_save_paths` and the folder pick.
class StorageGroup extends StatefulWidget {
  const StorageGroup({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<StorageGroup> createState() => _StorageGroupState();
}

/// The default-quality tiers: '' asks on every download.
const kDefaultQualityOptions = [
  SettingsOption('', 'Ask every time'),
  SettingsOption('mp3', 'High', subtitle: 'MP3 / AAC 320kbps'),
  SettingsOption('cd', 'CD Quality', subtitle: '16-bit FLAC'),
  SettingsOption('hires', 'Hi-Res', subtitle: '24-bit FLAC'),
];

class _StorageGroupState extends State<StorageGroup> {
  String _dl = '', _lib = '';

  SettingsDeps get d => widget.deps;

  @override
  void initState() {
    super.initState();
    _refresh();
  }

  /// `refresh`: the resolved folders.
  Future<void> _refresh() async {
    final (library, download, _) = await resolveFolders(d.dataDir);
    if (!mounted) return;
    setState(() {
      _dl = IosFolders.isReference(download)
          ? IosFolders.unavailable
          : download;
      _lib = IosFolders.isReference(library) ? IosFolders.unavailable : library;
    });
  }

  Future<String?> _privateError(String path) async {
    final sp = await storagePathsFor(d.dataDir);
    if (sp.platform.documentsDir != null && !sp.usable(path)) {
      return 'Choose an available folder in Files.';
    }
    return sp.isAppPrivate(path)
        ? "That folder is inside the app's private storage, which no files "
              'app can open. Pick a folder in shared storage.'
        : null;
  }

  /// `_handle_folder_picked`: saved at once. A new library folder is
  /// scanned (the old Save button did that).
  Future<void> _picked(String path, {required bool download}) async {
    path = path.trim();
    if (path.isEmpty) {
      notifySettings('Paths cannot be empty.');
      return;
    }
    if (!IosFolders.enabled && path == (download ? _dl : _lib)) return;
    final bad = IosFolders.enabled && IosFolders.isReference(path)
        ? null
        : await _privateError(path);
    if (!mounted) return;
    if (bad != null) {
      notifySettings(bad);
      return;
    }
    final prefs = Prefs(d.dataDir);
    await prefs.load();
    if (download) {
      final saved = await d.config.update({
        'downloads': {'folder': path},
      });
      if (!saved) {
        if (mounted) notifySettings('Could not save the download folder.');
        return;
      }
      await prefs.set('folder_path', path);
    } else {
      await prefs.set('library_path', path);
    }
    await prefs.flush();
    if (!download) {
      await prefs.load();
      if (prefs['library_path'] != path) {
        if (mounted) notifySettings('Could not save the library folder.');
        return;
      }
    }
    await _refresh();
    if (!mounted) return;
    notifySettings(
      '${download ? 'Download' : 'Library'} folder set: ${download ? _dl : _lib}',
    );
    if (!download) unawaited(d.library.scan());
  }

  /// Android: Flet's folder navigator. Elsewhere (no navigator ported):
  /// type the path.
  Future<void> _browse({required bool download}) async {
    final label = download ? 'Download Folder' : 'Library Folder';
    final String? path;
    if (IosFolders.enabled) {
      try {
        path = await IosFolders.pick(download: download);
      } on FolderAccessException catch (error) {
        if (mounted) notifySettings(error.message);
        return;
      }
    } else if (Platform.isAndroid) {
      final sp = await storagePathsFor(d.dataDir);
      if (!mounted) return;
      path = await showFolderBrowser(
        context,
        label: label,
        isPrivate: sp.isAppPrivate,
        documentsDir: sp.platform.documentsDir,
      );
    } else {
      path = await _typePath(label, download ? _dl : _lib);
    }
    if (path != null && mounted) await _picked(path, download: download);
  }

  Future<String?> _typePath(String label, String current) async {
    final field = TextEditingController(text: current);
    final path = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: ctx.tones.surface,
        title: Text(label),
        content: SizedBox(
          width: 420,
          child: ModernTextField(label: 'Path', controller: field),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, field.text),
            child: const Text('Use Folder'),
          ),
        ],
      ),
    );
    field.dispose();
    return path;
  }

  @override
  Widget build(BuildContext context) {
    return GroupBody(
      spacing: 26,
      children: [
        SettingsSection(
          header: 'Folders',
          info: IosFolders.enabled
              ? 'Source and paired Companion downloads use this download folder. '
                    'Soulseek audio stays in its original on-device music folder. '
                    'The library folder is scanned for local audio.'
              : 'Downloads go to the download folder. Songs in the library folder show in your library.',
          children: [
            SettingsAnchor(
              id: 'storage.download_folder',
              child: SettingsTile.nav(
                leading: const SettingsIcon(Icons.download_rounded),
                title: 'Download folder',
                subtitle: _dl.isEmpty ? null : _dl,
                onTap: () => _browse(download: true),
              ),
            ),
            SettingsAnchor(
              id: 'storage.library_folder',
              child: SettingsTile.nav(
                leading: const SettingsIcon(Icons.library_music_rounded),
                title: 'Library folder',
                subtitle: _lib.isEmpty ? null : _lib,
                onTap: () => _browse(download: false),
              ),
            ),
          ],
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Appearance

/// settings.py `_build_appearance_group` and `_save_appearance_settings`.
/// The Jarvis switch waits for its tab (phase 5); its stored value is
/// written back unchanged.
class AppearanceGroup extends StatefulWidget {
  const AppearanceGroup({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<AppearanceGroup> createState() => _AppearanceGroupState();
}

class _AppearanceGroupState extends State<AppearanceGroup> with ApartShown {
  late final Map<String, Object?> _state = _read();
  Future<void> _writeChain = Future<void>.value();
  int _writing = 0;

  SettingsDeps get d => widget.deps;

  @override
  void initState() {
    super.initState();
    d.config.addListener(_fromElsewhere);
  }

  @override
  void dispose() {
    d.config.removeListener(_fromElsewhere);
    super.dispose();
  }

  /// What is shared may be chosen on another device while this page is open:
  /// shown, and not written over by the next change here.
  void _fromElsewhere() {
    if (!mounted || _writing > 0) return;
    final now = _read();
    final shared = _shared.keys;
    if (shared.every((k) => _state[k] == now[k])) return;
    setState(() {
      for (final k in shared) {
        _state[k] = now[k];
      }
    });
  }

  /// Which household setting each part of [_state] is of.
  static final _shared = {
    'accent_color': SharedSetting.accent,
    'default_sort': SharedSetting.librarySort,
    'pill_style': SharedSetting.colorStyle,
    for (final v in ['tracks', 'albums', 'artists', 'genres', 'playlists'])
      v: SharedSetting.libraryViews,
    for (final v in [
      'new_releases',
      'most_listened',
      'top_artists',
      'top_genres',
      'library_stats',
    ])
      v: SharedSetting.searchLanding,
  };

  /// `refresh`'s reads.
  Map<String, Object?> _read() {
    final c = d.config;
    bool landing(String k) => switch (c.value('landing', k)) {
      null => true,
      final Object v => _pyBool(v),
    };
    bool tab(String k, bool fallback) =>
        _toBool(c.value('appearance', 'show_$k'), fallback);
    final rawAccent = c.string('appearance', 'accent_color', '#FFD60A');
    return {
      'startup_page': c.string('general', 'startup_page', 'Library'),
      'default_sort': c.string('general', 'library_sort', 'date'),
      'pill_style': CategoryStyle.fromConfig(
        c.value('appearance', 'pill_style'),
      ).config,
      'glass_opacity': AppConfig.parseGlassOpacity(
        c.value('appearance', 'glass_opacity'),
      ),
      'most_listened': landing('show_search_history'),
      'library_stats': landing('show_library_stats'),
      'top_artists': landing('show_top_artists'),
      'top_genres': landing('show_top_genres'),
      'new_releases': _toBool(c.value('landing', 'new_releases'), false),
      'playlists': tab('playlists', true),
      'genres': tab('genres', true),
      'artists': tab('artists', true),
      'albums': tab('albums', false),
      'tracks': tab('tracks', true),
      'accent_color':
          AppConfig.legacyAccents[rawAccent.toUpperCase()] ?? rawAccent,
    };
  }

  static bool _pyBool(Object v) => switch (v) {
    bool b => b,
    String s => s.isNotEmpty,
    num n => n != 0,
    List<Object?> l => l.isNotEmpty,
    Map<Object?, Object?> m => m.isNotEmpty,
    _ => true,
  };

  /// settings.py `refresh._to_bool`.
  static bool _toBool(Object? v, bool fallback) => switch (v) {
    null => fallback,
    bool b => b,
    String s => const {'true', '1', 'yes'}.contains(s.trim().toLowerCase()),
    final Object o => _pyBool(o),
  };

  /// Updates local state immediately and persists to config.toml without
  /// requiring a separate Save button.
  void _set(String k, Object? v, {bool persist = true}) {
    if (_shared[k] case final s?) d.shared?.changing(s);
    setState(() => _state[k] = v);
    if (persist) _persist();
  }

  void _persist() {
    final s = Map<String, Object?>.of(_state);
    final opacity =
        ((s['glass_opacity'] as double?) ?? Tokens.defaultGlassOpacity);
    final roundedOpacity = double.parse(opacity.toStringAsFixed(2));
    d.library.setSort(LibrarySort.fromConfig('${s['default_sort']}'));
    _writeChain = _writeChain.then(
      (_) => d.config.update({
        'appearance': {
          'accent_color': s['accent_color'],
          'pill_style': s['pill_style'] ?? CategoryStyle.harmonised.config,
          'glass_opacity': roundedOpacity,
          'show_playlists': s['playlists'],
          'show_genres': s['genres'],
          'show_artists': s['artists'],
          'show_albums': s['albums'],
          'show_tracks': s['tracks'],
        },
        'landing': {
          'show_search_history': s['most_listened'],
          'show_library_stats': s['library_stats'],
          'show_top_artists': s['top_artists'],
          'show_top_genres': s['top_genres'],
          'new_releases': s['new_releases'],
        },
        'general': {
          'startup_page': s['startup_page'],
          'default_sort': s['default_sort'],
          'library_sort': s['default_sort'],
        },
      }),
    );
    _writing++;
    unawaited(
      _writeChain.whenComplete(() {
        _writing--;
        _fromElsewhere();
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final accent =
        AppConfig.parseAccent('${_state['accent_color']}') ??
        Theme.of(context).colorScheme.primary;
    final opacity =
        (_state['glass_opacity'] as double?) ?? Tokens.defaultGlassOpacity;
    final pct = (opacity * 100).round();
    final style = CategoryStyle.fromConfig(_state['pill_style']);
    // What the theme will make of these settings, ahead of the config write.
    final palette = CategoryPalette.resolve(
      accent: context.tones.isLight
          ? Tokens.lightAccent(accent)
          : Tokens.legibleAccent(accent),
      light: context.tones.isLight,
      style: style,
    );
    final current = '${_state['accent_color']}'.toLowerCase();
    final isPreset = kAccentChoices.any((c) => c.$2.toLowerCase() == current);

    // Where the other devices stand among the colours, once asked.
    final colours = apartOf(context, (
      key: SharedSetting.accent.key,
      value: current.toUpperCase(),
    ));
    Widget? accentOf(bool Function(String) here) =>
        !apartShown ? null : DeviceDots(standingAt(colours, here), lit: true);

    // M4: a group of switches as one row with a ticked dropdown (the
    // Friends notifications pattern, S2).
    Widget tickRow({
      required String title,
      required IconData icon,
      required String info,
      required SharedSetting setting,
      required List<(String, String, Widget?)> items,
    }) {
      final on = items.where((i) => _state[i.$1] == true).length;
      final here = (
        key: setting.key,
        value: [
          for (final v in setting.choices!)
            if (_state[v] == true) v,
        ].join(','),
      );
      final apart = apartOf(context, here);
      return Builder(
        builder: (row) => SettingsTile.nav(
          across: here,
          leading: SettingsIcon(icon),
          title: title,
          info: info,
          value: on == 0
              ? 'None'
              : on == items.length
              ? 'All'
              : '$on of ${items.length}',
          onTap: () => showAnchoredMenu<String>(
            row,
            alignRight: true,
            width: 280,
            items: [
              for (final (k, label, leading) in items)
                AnchoredMenuItem(
                  value: k,
                  label: label,
                  leading: leading,
                  checked: _state[k] == true,
                  trailing: DeviceDots(
                    standingAt(apart, (v) => v.split(',').contains(k)),
                  ),
                ),
            ],
            onToggle: (k, v) => _set(k, v),
          ),
        ),
      );
    }

    return GroupBody(
      spacing: 26,
      children: [
        SettingsSection(
          header: 'Glass & color',
          children: [
            if (defaultTargetPlatform == TargetPlatform.iOS)
              SettingsAnchor(
                id: 'appearance.theme_mode',
                child: ListenableBuilder(
                  listenable: d.config,
                  builder: (context, _) => SettingsPickerTile<String>(
                    title: 'Theme',
                    value: d.config.config.themeBrightness?.name ?? 'system',
                    options: const [
                      SettingsOption('system', 'Follow device'),
                      SettingsOption('light', 'Light'),
                      SettingsOption('dark', 'Dark'),
                    ],
                    onChanged: (mode) => d.config.update({
                      'appearance': {'theme_mode': mode},
                    }),
                  ),
                ),
              ),
            SettingsCustomTile(
              child: _GlassPreview(
                opacity: opacity,
                accent: context.tones.isLight ? palette.accent : accent,
                palette: palette,
              ),
            ),
            SettingsAnchor(
              id: 'appearance.opacity',
              child: SettingsSliderTile(
                title: 'Glass opacity',
                value: opacity,
                min: Tokens.minGlassOpacity,
                max: Tokens.maxGlassOpacity,
                valueLabel: opacity >= 0.99
                    ? 'Solid'
                    : pct == 0
                    ? 'Clear'
                    : '$pct%',
                marks: const ['Clear', 'Balanced', 'Solid'],
                onChanged: (v) => _set('glass_opacity', v, persist: false),
                onChangeEnd: (v) => _set('glass_opacity', v),
              ),
            ),
            SettingsAnchor(
              id: 'appearance.accent',
              child: SettingsCustomTile(
                title: 'Accent color',
                across: (
                  key: SharedSetting.accent.key,
                  value: current.toUpperCase(),
                ),
                onApart: showApart,
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final (name, hex) in kAccentChoices)
                      _AccentDot(
                        name: name,
                        color: AppConfig.parseAccent(hex)!,
                        selected: hex.toLowerCase() == current,
                        corner: accentOf((v) => v == hex),
                        onTap: () => _set('accent_color', hex),
                      ),
                    _CustomAccentDot(
                      color: isPreset ? null : accent,
                      corner: accentOf(
                        (v) => !kAccentChoices.any((c) => c.$2 == v),
                      ),
                      onTap: () async {
                        final c = await showAccentPicker(context, accent);
                        if (c != null && mounted) {
                          _set('accent_color', accentHex(c));
                        }
                      },
                    ),
                  ],
                ),
              ),
            ),
            SettingsAnchor(
              id: 'appearance.category_colors',
              child: SettingsSegmentedTile<CategoryStyle>(
                title: 'Color style',
                info:
                    'Harmonised: every colour in the app takes a shade near '
                    'your accent.\n\n'
                    'Multi-Color: every colour keeps its own fixed value.',
                inline: false,
                value: style,
                across: (
                  key: SharedSetting.colorStyle.key,
                  wire: (v) =>
                      v == CategoryStyle.multi ? 'multi' : 'harmonised',
                ),
                options: const [
                  SettingsOption(CategoryStyle.harmonised, 'Harmonised'),
                  SettingsOption(CategoryStyle.multi, 'Multi-Color'),
                ],
                onChanged: (v) => _set('pill_style', v.config),
              ),
            ),
          ],
        ),
        // What each page shows, apart from the look (5.3 fixes W7).
        SettingsSection(
          header: 'Pages',
          children: [
            SettingsAnchor(
              id: 'appearance.startup',
              child: SettingsSegmentedTile<String>(
                title: 'Startup page',
                value: '${_state['startup_page']}',
                options: const [
                  SettingsOption('Library', 'Library'),
                  SettingsOption('Search', 'Search'),
                  // Stored as 'Jarvis' so older builds and the Mac read it.
                  SettingsOption('Jarvis', 'Hub'),
                ],
                onChanged: (v) => _set('startup_page', v),
              ),
            ),
            SettingsAnchor(
              id: 'appearance.sort',
              child: SettingsPickerTile<LibrarySort>(
                title: 'Library sort',
                across: (
                  key: SharedSetting.librarySort.key,
                  wire: (s) => s.name,
                ),
                value: LibrarySort.fromConfig('${_state['default_sort']}'),
                options: [
                  for (final s in LibrarySort.values)
                    SettingsOption(s, s.label),
                ],
                onChanged: (s) => _set('default_sort', s.name),
              ),
            ),
            SettingsAnchor(
              id: 'appearance.library_views',
              child: tickRow(
                title: 'Library views',
                setting: SharedSetting.libraryViews,
                icon: Icons.view_carousel_rounded,
                info: 'Hidden views leave the Library view bar.',
                items: [
                  for (final (key, view, label) in const [
                    ('tracks', LibraryView.tracks, 'Tracks'),
                    ('albums', LibraryView.albums, 'Albums'),
                    ('artists', LibraryView.artists, 'Artists'),
                    ('genres', LibraryView.genres, 'Genres'),
                    ('playlists', LibraryView.playlists, 'Playlists'),
                  ])
                    (
                      key,
                      label,
                      Icon(
                        ViewBar.icon(view),
                        size: 20,
                        color: ViewBar.color(palette, view),
                      ),
                    ),
                ],
              ),
            ),
            SettingsAnchor(
              id: 'appearance.search_landing',
              child: tickRow(
                title: 'Search before you type',
                setting: SharedSetting.searchLanding,
                icon: Icons.search_rounded,
                info:
                    'What the Search tab shows before you type. New From Your '
                    'Artists looks online once a day, so it is off until you '
                    'tick it.',
                items: const [
                  ('new_releases', 'New From Your Artists', null),
                  ('most_listened', 'Most Listened Tracks', null),
                  ('top_artists', 'Most Listened Artists', null),
                  ('top_genres', 'Most Listened Genres', null),
                  ('library_stats', 'Library Stats', null),
                ],
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _GlassPreview extends StatelessWidget {
  const _GlassPreview({
    required this.opacity,
    required this.accent,
    required this.palette,
  });

  final double opacity;
  final Color accent;
  final CategoryPalette palette;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: SizedBox(
        height: 92,
        child: Stack(
          fit: StackFit.expand,
          children: [
            // Vibrant mock rows behind the glass pill so transparency reads clearly.
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    accent.withValues(alpha: 0.45),
                    palette.artist.withValues(alpha: 0.45),
                    palette.album.withValues(alpha: 0.45),
                  ],
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final c in [palette.track, palette.playlist])
                      Row(
                        children: [
                          Container(
                            width: 28,
                            height: 28,
                            decoration: BoxDecoration(
                              color: c,
                              borderRadius: BorderRadius.circular(
                                Tokens.tileRadius(28),
                              ),
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  height: 8,
                                  width: 120,
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.75),
                                    borderRadius: BorderRadius.circular(4),
                                  ),
                                ),
                                const SizedBox(height: 5),
                                Container(
                                  height: 6,
                                  width: 72,
                                  decoration: BoxDecoration(
                                    color: Colors.white.withValues(alpha: 0.4),
                                    borderRadius: BorderRadius.circular(3),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                  ],
                ),
              ),
            ),
            // Live glass mini-pill floating over the mock content.
            Center(
              child: GlassSurface(
                opacity: opacity,
                radius: 18,
                margin: const EdgeInsets.symmetric(horizontal: 14),
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 28,
                      height: 28,
                      decoration: BoxDecoration(
                        color: accent.withValues(alpha: 0.25),
                        borderRadius: BorderRadius.circular(
                          Tokens.tileRadius(28),
                        ),
                      ),
                      child: Icon(
                        Icons.music_note_rounded,
                        color: accent,
                        size: 16,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Now Playing Preview',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.tones.text,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            'Floating Glass Pill',
                            maxLines: 1,
                            style: TextStyle(
                              color: context.tones.dim,
                              fontSize: 10,
                            ),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.play_arrow_rounded, color: accent, size: 22),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.skip_next_rounded,
                      color: context.tones.dim,
                      size: 18,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AccentDot extends StatelessWidget {
  const _AccentDot({
    required this.name,
    required this.color,
    required this.selected,
    required this.onTap,
    this.corner,
  });

  final Widget? corner;
  final String name;
  final Color color;
  final bool selected;
  final VoidCallback onTap;

  static const size = 32.0;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: name,
    child: Semantics(
      button: true,
      selected: selected,
      label: '$name accent',
      child: GestureDetector(
        onTap: onTap,
        child: _cornered(
          AnimatedContainer(
            duration: Tokens.motionFast,
            width: size,
            height: size,
            decoration: BoxDecoration(
              color: color,
              shape: BoxShape.circle,
              border: selected
                  ? Border.all(color: context.tones.text, width: 2.5)
                  : Border.all(color: context.tones.edge),
            ),
            child: selected
                ? Icon(
                    Icons.check_rounded,
                    size: 17,
                    color: Tokens.onAccent(color),
                  )
                : null,
          ),
          corner,
        ),
      ),
    ),
  );
}

Widget _cornered(Widget dot, Widget? corner) => Stack(
  clipBehavior: Clip.none,
  children: [
    dot,
    if (corner != null) Positioned(top: -6, right: -6, child: corner),
  ],
);

/// The last swatch: a colour wheel that opens the custom picker. Once a
/// custom accent is chosen ([color] non-null) it shows that colour, ticked,
/// ringed by the wheel.
class _CustomAccentDot extends StatelessWidget {
  const _CustomAccentDot({
    required this.color,
    required this.onTap,
    this.corner,
  });

  final Widget? corner;

  final Color? color;
  final VoidCallback onTap;

  static final _wheel = SweepGradient(
    colors: [
      for (var h = 0; h <= 360; h += 30)
        HSVColor.fromAHSV(1, h % 360 * 1.0, 0.65, 1).toColor(),
    ],
  );

  @override
  Widget build(BuildContext context) => Tooltip(
    message: 'Custom',
    child: Semantics(
      button: true,
      selected: color != null,
      label: 'Custom accent',
      child: GestureDetector(
        onTap: onTap,
        child: _cornered(
          Container(
            width: _AccentDot.size,
            height: _AccentDot.size,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(shape: BoxShape.circle, gradient: _wheel),
            child: Container(
              decoration: BoxDecoration(
                color: color ?? context.tones.surface,
                shape: BoxShape.circle,
              ),
              child: Icon(
                color == null ? Icons.add_rounded : Icons.check_rounded,
                size: 16,
                color: color == null
                    ? context.tones.text
                    : Tokens.onAccent(color!),
              ),
            ),
          ),
          corner,
        ),
      ),
    ),
  );
}

// ---------------------------------------------------------------------------
// Haptic Feedback

/// settings.py `_build_haptics_group`, since 5.3 a feel per action: every
/// change is saved at once and plays a sample.
class HapticsGroup extends StatefulWidget {
  const HapticsGroup({super.key, required this.deps});

  final SettingsDeps deps;

  /// The pattern choices: `none`, then every [HapticPattern].
  static final options = [
    const ('none', 'None', 'Off for this action'),
    for (final p in HapticPattern.all) (p.id, p.label, p.blurb),
  ];

  @override
  State<HapticsGroup> createState() => _HapticsGroupState();
}

class _HapticsGroupState extends State<HapticsGroup> {
  SettingsDeps get d => widget.deps;
  HapticsConfig get _cfg => HapticsConfig.fromToml(d.config.raw['haptics']);
  late bool _enabled = _cfg.enabled;
  late double _strength = _cfg.strength;
  late final Map<String, String> _choice = {
    for (final (k, _, _, _) in HapticsConfig.actions) k: _cfg.choiceFor(k),
  };

  Future<void> _toggle(bool v) async {
    setState(() => _enabled = v);
    await d.config.update({
      'haptics': {'haptic_feedback_enabled': v},
    });
  }

  Future<void> _pick(String key, String v) async {
    setState(() => _choice[key] = v);
    await d.config.update({
      'haptics': {'${key}_pattern': v},
    });
    if (HapticPattern.byId(v) case final p?) {
      unawaited(d.haptics.play(p, strength: _strength));
    }
  }

  Future<void> _setStrength(double v) async {
    await d.config.update({
      'haptics': {'strength': v},
    });
    unawaited(d.haptics.play(HapticPattern.byId('click')!, strength: v));
  }

  @override
  Widget build(BuildContext context) {
    return GroupBody(
      spacing: 26,
      children: [
        SettingsSection(
          children: [
            SettingsAnchor(
              id: 'haptics.enable',
              child: SettingsTile.toggle(
                title: 'Haptic feedback',
                info: defaultTargetPlatform == TargetPlatform.iOS
                    ? 'Haptic feedback for gestures and actions on this '
                          "iPhone. iOS's own System Haptics switch also applies."
                    : 'Vibration for gestures and actions. '
                          "The phone's own Touch feedback switch also applies.",
                leading: SettingsIcon(
                  Icons.vibration_rounded,
                  color: context.palette.genre,
                ),
                value: _enabled,
                onChanged: _toggle,
              ),
            ),
            SettingsAnchor(
              id: 'haptics.strength',
              child: SettingsSliderTile(
                title: 'Strength',
                value: _strength,
                min: HapticsConfig.minStrength,
                max: 1,
                divisions: 8,
                valueLabel: '${(_strength * 100).round()}%',
                info: 'Scales every pattern. Letting go plays a sample.',
                onChanged: (v) =>
                    setState(() => _strength = (v * 10).round() / 10),
                onChangeEnd: (_) => _setStrength(_strength),
              ),
            ),
          ],
        ),
        SettingsAnchor(
          id: 'haptics.intensity',
          child: SettingsSection(
            header: 'Feel per action',
            info:
                'Give each action its own pattern so you can tell them '
                'apart without looking. Each choice plays a sample; None '
                'turns that one off.',
            children: [
              for (final (k, label, about, _) in HapticsConfig.actions)
                SettingsPickerTile<String>(
                  title: label,
                  subtitle: about,
                  value: _choice[k] ?? '',
                  options: [
                    for (final (v, t, blurb) in HapticsGroup.options)
                      SettingsOption(v, t, subtitle: blurb),
                  ],
                  onChanged: (v) => _pick(k, v),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Permissions

/// settings.py `_PERMISSION_SPECS` and `_build_permissions_group`: each
/// permission's status, re-read whenever the app comes back to the front.
class PermissionsGroup extends StatefulWidget {
  const PermissionsGroup({super.key, this.apple});

  /// iOS's statuses (PermissionStatus.swift); tests pass a fake. Null on
  /// a real iPhone means [ApplePermissions.native].
  final ApplePermissions? apple;

  /// iOS: what each permission is for, in the order shown.
  static const appleSpecs = [
    (
      'notifications',
      'Notifications',
      'Confirmations, problems and job results',
    ),
    ('microphone', 'Microphone', 'Required for Jarvis voice commands'),
    (
      'speechRecognition',
      'Speech Recognition',
      'Transcribes your voice for Jarvis',
    ),
    ('camera', 'Camera', 'Scan the pairing code shown on your Mac Companion'),
    (
      'localNetwork',
      'Local Network',
      'Find and connect to your Mac Companion on Wi-Fi',
    ),
  ];

  static final specs = [
    (
      Permission.notification,
      'Notifications',
      'Media controls, and every message the app sends',
    ),
    (
      Permission.audio,
      'Audio Files',
      'Read access to music files (Android 13+)',
    ),
    (
      Permission.storage,
      'Storage',
      'Read/write external storage (Android ≤12)',
    ),
    (
      Permission.manageExternalStorage,
      'All Files Access',
      'Required to delete or edit songs on Android 11+',
    ),
    (Permission.microphone, 'Microphone', 'Required for Jarvis voice commands'),
  ];

  @override
  State<PermissionsGroup> createState() => _PermissionsGroupState();
}

class _PermissionsGroupState extends State<PermissionsGroup> {
  Map<Permission, PermissionStatus>? _status;
  Map<String, String>? _apple;
  AppLifecycleListener? _lifecycle;

  ApplePermissions? get _applePermissions =>
      widget.apple ?? (Platform.isIOS ? ApplePermissions.native : null);

  @override
  void initState() {
    super.initState();
    if (_applePermissions != null) {
      _refreshApple();
      _lifecycle = AppLifecycleListener(onResume: _refreshApple);
    } else if (Platform.isAndroid) {
      _refresh();
      _lifecycle = AppLifecycleListener(onResume: _refresh);
    }
  }

  Future<void> _refreshApple() async {
    try {
      final out = await _applePermissions!.read();
      if (mounted && out != null) setState(() => _apple = out);
      await AppNotifications.instance.check();
    } catch (e) {
      debugPrint('query iOS permissions failed: $e');
    }
  }

  /// Never asked: ask now. Otherwise only Settings can change it.
  Future<void> _tapApple(String name) async {
    final p = _applePermissions!;
    if (_apple?[name] == 'notDetermined') {
      final s = await p.request(name);
      if (mounted && s != null) setState(() => _apple = {...?_apple, name: s});
      if (name == 'notifications') await AppNotifications.instance.check();
      return;
    }
    await p.openSettings();
  }

  /// The page's one search anchor, around whichever list is shown.
  static Widget _access(Widget section) =>
      SettingsAnchor(id: 'permissions.access', child: section);

  static String _appleLabel(String s) => switch (s) {
    'granted' => 'Allowed',
    'denied' => 'Not Allowed',
    'restricted' => 'Restricted',
    'provisional' => 'Provisional',
    _ => 'Not Asked',
  };

  Widget _messages() => SettingsAnchor(
    id: 'permissions.messages',
    child: ListenableBuilder(
      listenable: AppNotifications.instance,
      builder: (context, _) {
        final h = AppNotifications.instance;
        return SettingsSection(
          header: 'Messages',
          info:
              'Problems, finished downloads and Undo show only as notifications. With these off you miss them.',
          children: [
            SettingsTile(
              title: 'App messages',
              subtitle: h.blocked
                  ? '${h.summary}. Tap to turn them on.'
                  : 'Confirmations, Problems and Task Results are on',
              onTap: h.blocked ? () => unawaited(h.turnOn()) : null,
              trailing: _StatusPill(
                label: h.blocked ? 'Off' : 'On',
                ok: !h.blocked,
                pending: false,
              ),
            ),
            if (Platform.isAndroid)
              SettingsTile.toggle(
                key: const ValueKey('live-progress'),
                title: 'Show progress in the status bar',
                subtitle: 'Long downloads, updates and transfers',
                info:
                    'On Android 16, long jobs show how far they are next to the clock.',
                value: h.liveProgress,
                onChanged: h.setLiveProgress,
              ),
          ],
        );
      },
    ),
  );

  Widget _buildApple(BuildContext context) => GroupBody(
    spacing: 26,
    children: [
      _access(
        SettingsSection(
          header: 'Access',
          info:
              'Tap one that was never asked to ask now. Otherwise it opens '
              'this app in the Settings app, where you can change it.',
          children: [
            for (final (name, label, desc) in PermissionsGroup.appleSpecs)
              SettingsTile(
                title: label,
                subtitle: desc,
                onTap: () => _tapApple(name),
                trailing: _StatusPill(
                  label: switch (_apple?[name]) {
                    null => 'Checking…',
                    final s => _appleLabel(s),
                  },
                  ok: const {'granted', 'provisional'}.contains(_apple?[name]),
                  pending: _apple?[name] == null,
                ),
              ),
          ],
        ),
      ),
      _messages(),
      SettingsSection(
        children: [
          SettingsTile.action(
            title: 'Open Settings',
            leading: SettingsIcon(
              Icons.open_in_new_rounded,
              color: context.success,
            ),
            onTap: () => _applePermissions!.openSettings(),
          ),
        ],
      ),
    ],
  );

  @override
  void dispose() {
    _lifecycle?.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    try {
      final out = {
        for (final (p, _, _) in PermissionsGroup.specs) p: await p.status,
      };
      if (mounted) setState(() => _status = out);
    } catch (e) {
      debugPrint('query permissions failed: $e');
    }
    await AppNotifications.instance.check();
  }

  static String _statusLabel(PermissionStatus s) => switch (s) {
    PermissionStatus.granted => 'Allowed',
    PermissionStatus.limited => 'Limited',
    PermissionStatus.provisional => 'Provisional',
    PermissionStatus.restricted => 'Restricted',
    PermissionStatus.permanentlyDenied => 'Blocked',
    PermissionStatus.denied => 'Not Allowed',
  };

  @override
  Widget build(BuildContext context) {
    if (_applePermissions != null) return _buildApple(context);
    if (!Platform.isAndroid) {
      return const GroupBody(
        children: [
          SettingsSection(
            children: [
              SettingsTile(
                title: 'Managed by the system',
                subtitle:
                    'Permissions are granted in the OS on this platform; '
                    'this page only applies on Android.',
              ),
            ],
          ),
        ],
      );
    }
    return GroupBody(
      spacing: 26,
      children: [
        _access(
          SettingsSection(
            header: 'Access',
            info:
                'Tap a permission to open Android’s App Info, then '
                'Permissions, and set it to Allow.',
            children: [
              for (final (p, label, desc) in PermissionsGroup.specs)
                SettingsTile(
                  title: label,
                  subtitle: desc,
                  onTap: openAppSettings,
                  trailing: _StatusPill(
                    label: switch (_status?[p]) {
                      null => 'Checking…',
                      final s => _statusLabel(s),
                    },
                    ok: _status?[p]?.isGranted ?? false,
                    pending: _status?[p] == null,
                  ),
                ),
            ],
          ),
        ),
        _messages(),
        SettingsSection(
          children: [
            SettingsTile.action(
              title: 'Open System Settings',
              leading: SettingsIcon(
                Icons.open_in_new_rounded,
                color: context.success,
              ),
              onTap: openAppSettings,
            ),
          ],
        ),
      ],
    );
  }
}

/// iOS permission statuses and requests (MaianNative on a real iPhone).
class ApplePermissions {
  const ApplePermissions({
    required this.read,
    required this.request,
    required this.openSettings,
  });

  final Future<Map<String, String>?> Function() read;
  final Future<String?> Function(String name) request;
  final Future<Object?> Function() openSettings;

  static const native = ApplePermissions(
    read: MaianNative.permissionStatuses,
    request: MaianNative.requestPermission,
    openSettings: openAppSettings,
  );
}

class _StatusPill extends StatelessWidget {
  const _StatusPill({
    required this.label,
    required this.ok,
    required this.pending,
  });

  final String label;
  final bool ok, pending;

  @override
  Widget build(BuildContext context) {
    final c = pending
        ? context.tones.dim
        : ok
        ? context.success
        : context.warning;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(Tokens.radiusPill),
      ),
      child: Text(
        label,
        style: TextStyle(color: c, fontSize: 12, fontWeight: FontWeight.w600),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Advanced

/// settings.py `_build_advanced_group`: state bundle export and import,
/// cache maintenance and the raw TOML editor. Demo search, the play-count
/// debug button and the fresh-install reset wait for decision C.
class AdvancedGroup extends StatefulWidget {
  const AdvancedGroup({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<AdvancedGroup> createState() => _AdvancedGroupState();
}

class _AdvancedGroupState extends State<AdvancedGroup> {
  final _editor = TextEditingController();
  SettingsDeps get d => widget.deps;

  /// A reset is running.
  bool _busy = false;

  /// The three wipes (M2, once Settings → Database Management), each
  /// behind the dialog the Mac shows too ([kRemoteConfirms]).
  Future<void> _reset(BuildContext row) async {
    final kind = await showAnchoredMenu<String>(
      row,
      alignRight: true,
      width: 290,
      items: [
        const AnchoredMenuItem(
          value: 'library_index',
          label: 'Library index',
          subtitle: 'Forget the files and playlists; a scan finds them again',
          leading: Icon(Icons.format_list_bulleted_rounded, size: 20),
        ),
        const AnchoredMenuItem(
          value: 'dsp_features',
          label: 'Acoustic features',
          subtitle: 'Analyse every track again',
          leading: Icon(Icons.graphic_eq_rounded, size: 20),
        ),
        AnchoredMenuItem(
          value: 'wipe_db',
          label: 'Everything',
          subtitle: 'Songs, playlists and plays, on every linked device',
          dividerBefore: true,
          leading: Icon(
            Icons.delete_forever_rounded,
            size: 20,
            color: row.danger,
          ),
        ),
      ],
    );
    if (kind == null || !mounted) return;
    final spec = kRemoteConfirms['maintenance.$kind']!;
    final ok = await confirmDelete(
      context,
      title: '${spec['title']}',
      message: '${spec['message']}',
      confirmLabel: '${spec['confirm']}',
    );
    if (!ok || !mounted) return;
    setState(() => _busy = true);
    final r = await _jobs.run(kind);
    if (!mounted) return;
    setState(() => _busy = false);
    notifySettings(r.text);
  }

  /// M3: one row for both caches.
  Future<void> _clearCache(BuildContext row) async {
    final pick = await showAnchoredMenu<String>(
      row,
      alignRight: true,
      items: [
        AnchoredMenuItem(
          value: 'art',
          label: 'Album artwork',
          leading: Icon(
            Icons.image_rounded,
            size: 20,
            color: row.palette.album,
          ),
        ),
        AnchoredMenuItem(
          value: 'preview',
          label: 'Previews',
          leading: Icon(
            Icons.music_note_rounded,
            size: 20,
            color: row.palette.track,
          ),
        ),
        const AnchoredMenuItem(
          value: 'both',
          label: 'Both',
          dividerBefore: true,
          leading: Icon(Icons.cleaning_services_rounded, size: 20),
        ),
      ],
    );
    if (pick == null) return;
    if (pick != 'preview') {
      await _snackOf(_jobs.clearAlbumCache);
      // The files are gone: whoever kept their paths asks again.
      forgetCoverArt();
      final b = d.player.value?.backend;
      if (b is AudioPlayerHandler) b.forgetArt();
    }
    if (pick != 'art') await _snackOf(_jobs.clearPreviewCache);
  }

  /// M3: the raw editor on a page of its own.
  void _openEditor() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => Scaffold(
          body: SafeArea(
            top: false,
            child: SubpageFrame(
              title: 'config.toml',
              onBack: () => Navigator.of(ctx).maybePop(),
              child: GroupBody(children: [_editorSection(ctx)]),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    d.config.readText().then((t) {
      if (mounted) _editor.text = t;
    });
  }

  @override
  void dispose() {
    _editor.dispose();
    super.dispose();
  }

  late final MaintenanceJobs _jobs = MaintenanceJobs(
    dataDir: d.dataDir,
    library: d.library,
    player: d.player,
  );

  /// `_on_export_state_click`: on Android the bundle browser picks the
  /// folder; elsewhere ~/Downloads (Flet's fallback when no folder is
  /// picked; the port has no native picker).
  Future<void> _exportClick() async {
    if (defaultTargetPlatform != TargetPlatform.android && !Platform.isIOS) {
      return _export(defaultBundleDir());
    }
    final documents = Platform.isIOS
        ? await getApplicationDocumentsDirectory()
        : null;
    if (!mounted) return;
    final dir = await showBundleBrowser(
      context,
      import: false,
      appStorage: d.dataDir,
      documentsDir: documents?.path,
    );
    if (dir != null) await _export(dir);
  }

  /// `_on_import_state_click`.
  Future<void> _importClick() async {
    if (defaultTargetPlatform != TargetPlatform.android && !Platform.isIOS) {
      notifySettings(
        'Desktop import: drop a bundle into ~/Downloads and use Android.',
        problem: true,
      );
      return;
    }
    final documents = Platform.isIOS
        ? await getApplicationDocumentsDirectory()
        : null;
    if (!mounted) return;
    final zip = await showBundleBrowser(
      context,
      import: true,
      appStorage: d.dataDir,
      documentsDir: documents?.path,
    );
    if (zip != null) await _import(zip);
  }

  /// One row for every way a state bundle moves: to a file, from a file,
  /// to the computer (5.3 fixes W6; was Export State, Import State and
  /// Devices → Library State Backup).
  Future<void> _backup(BuildContext row) async {
    final linked = d.sync?.isConnected ?? false;
    final pick = await showAnchoredMenu<String>(
      row,
      alignRight: true,
      width: 290,
      items: [
        const AnchoredMenuItem(
          value: 'export',
          label: 'Save a backup',
          subtitle: 'A file you can keep or move',
          leading: Icon(Icons.ios_share_rounded, size: 20),
        ),
        const AnchoredMenuItem(
          value: 'import',
          label: 'Restore from a backup',
          subtitle: 'Replaces this phone\'s library state',
          leading: Icon(Icons.file_download_rounded, size: 20),
        ),
        if (d.sync != null)
          AnchoredMenuItem(
            value: 'send',
            label: 'Send a backup to the computer',
            subtitle: linked ? null : 'Connect to the computer first',
            dimmed: !linked,
            leading: const Icon(Icons.cloud_upload_rounded, size: 20),
          ),
      ],
    );
    if (!mounted) return;
    switch (pick) {
      case 'export':
        await _exportClick();
      case 'import':
        await _importClick();
      case 'send' when linked:
        await _sendBackup();
    }
  }

  /// `_do_upload_bundle` ([BackupUpload]). A second tap while one runs
  /// (here or started from the Mac) does nothing.
  Future<void> _sendBackup() async {
    final bundles = d.bundles, manager = d.sync;
    if (bundles == null || manager == null || BackupUpload.running) return;
    try {
      // The upload's notification says where it went, or why it failed.
      await BackupUpload.run(manager: manager, bundles: bundles);
    } on BackupRefused catch (e) {
      if (!e.busy) notify('Backup', e.message, kind: NoticeKind.problem);
    } catch (_) {
      // Said by the upload's notification.
    }
  }

  /// `_do_export_state`.
  Future<void> _export(String outDir) async {
    final bundles = d.bundles;
    if (bundles == null) return;
    try {
      final out = await bundles.export(outDir: outDir);
      notifySettings('Exported to $out');
    } catch (e) {
      debugPrint('state export failed: $e');
      notifySettings('Export failed: $e', problem: true);
    }
  }

  /// `_do_import_state`. Flet closes the database and asks for a relaunch;
  /// the port reopens the library and re-reads config.toml (§7).
  Future<void> _import(String zipPath) async {
    final bundles = d.bundles;
    if (bundles == null) return;
    try {
      final result = await bundles.import(zipPath);
      final keys = result.replaced.keys;
      final files = keys.where((k) => !k.startsWith('data/')).toList();
      final settings = keys.any((k) => k.startsWith('data/'));
      if (settings) files.add('settings');
      notifySettings(
        'Imported ${files.isEmpty ? 'nothing' : files.join(', ')}. '
        'Library reloaded.'
        '${settings ? ' Close and reopen Mai An to apply the settings.' : ''}',
      );
      final text = await d.config.readText();
      if (mounted) _editor.text = text;
    } catch (e) {
      debugPrint('state import failed: $e');
      notifySettings('Import failed: $e', problem: true);
    }
  }

  Future<void> _snackOf(Future<MaintenanceResult> Function() job) async {
    final r = await job();
    if (mounted) notifySettings(r.text);
  }

  /// `_save_config`: the text as typed.
  Future<void> _saveConfig() async {
    try {
      await d.config.saveText(_editor.text);
      if (mounted) notifySettings('Configuration saved.');
    } catch (e) {
      if (mounted) notifySettings('Save failed: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    return GroupBody(
      spacing: 26,
      children: [
        if (d.bundles != null)
          SettingsSection(
            header: 'Backup',
            info:
                'The app saves a snapshot ($kSnapshotName) to your library folder at every start. You can also save one to a file, or send it to your computer.',
            children: [
              SettingsAnchor(
                id: 'advanced.backup',
                child: Builder(
                  builder: (row) => SettingsTile.nav(
                    title: 'Backup & restore',
                    subtitle: 'Library, play history and settings',
                    leading: const SettingsIcon(Icons.restore_rounded),
                    onTap: () => _backup(row),
                  ),
                ),
              ),
            ],
          ),
        SettingsSection(
          header: 'Maintenance',
          children: [
            SettingsAnchor(
              id: 'advanced.cache',
              child: Builder(
                builder: (row) => SettingsTile.nav(
                  title: 'Clear cache',
                  subtitle: 'Album artwork, previews',
                  leading: const SettingsIcon(Icons.cleaning_services_rounded),
                  onTap: () => _clearCache(row),
                ),
              ),
            ),
            // Rarely touched (5.3 fixes W8).
            SettingsDisclosure(
              anchorIds: const ['advanced.toml'],
              children: [
                SettingsAnchor(
                  id: 'advanced.toml',
                  child: SettingsTile.nav(
                    title: 'Edit config.toml',
                    subtitle: 'Raw configuration, saved exactly as typed',
                    leading: const SettingsIcon(Icons.code_rounded),
                    onTap: _openEditor,
                  ),
                ),
              ],
            ),
          ],
        ),
        SettingsAnchor(
          id: 'advanced.reset',
          child: SettingsSection(
            header: 'Reset',
            info:
                'Clears parts of the library database. Your music files '
                'are never touched.',
            children: [
              Builder(
                builder: (row) => SettingsTile.action(
                  title: 'Reset…',
                  subtitle: 'Library index, acoustic features or everything',
                  destructive: true,
                  leading: SettingsIcon(
                    Icons.delete_forever_rounded,
                    color: context.danger,
                  ),
                  onTap: _busy || !(d.library.repository?.writable ?? false)
                      ? null
                      : () => _reset(row),
                ),
              ),
              if (_busy)
                const SettingsCustomTile(child: LinearProgressIndicator()),
            ],
          ),
        ),
      ],
    );
  }

  Widget _editorSection(BuildContext context) => SettingsSection(
    header: 'Raw configuration',
    info: 'Edits config.toml directly; saved exactly as typed.',
    children: [
      SettingsCustomTile(
        child: TextField(
          controller: _editor,
          minLines: 15,
          maxLines: 25,
          style: TextStyle(
            color: context.tones.text,
            fontFamily: 'monospace',
            fontSize: 11,
            height: 1.4,
          ),
          decoration: InputDecoration(
            filled: true,
            fillColor: context.tones.surface2,
            contentPadding: const EdgeInsets.all(12),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none,
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(
                color: Theme.of(context).colorScheme.primary,
              ),
            ),
          ),
        ),
      ),
      SettingsTile.action(
        title: 'Save configuration',
        leading: const SettingsIcon(Icons.save_rounded),
        onTap: _saveConfig,
      ),
    ],
  );
}

// ---------------------------------------------------------------------------
// About

/// settings.py `_build_about_group`.
class AboutGroup extends StatelessWidget {
  const AboutGroup({super.key});

  static const github = 'https://github.com/cmitsakopoulos/Mai-An-Lab';

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return GroupBody(
      spacing: 26,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            children: [
              Text(
                'Mai An Lab',
                style: TextStyle(
                  color: accent,
                  fontSize: 28,
                  fontWeight: FontWeight.w900,
                ),
              ),
              const SizedBox(height: 4),
              Text('Version $kAppVersion', style: SettingsStyle.value(context)),
              const SizedBox(height: 14),
              Text(
                'Your music, on all your devices.',
                textAlign: TextAlign.center,
                style: SettingsStyle.footer(context),
              ),
            ],
          ),
        ),
        SettingsSection(
          header: 'Project',
          children: [
            SettingsTile.nav(
              title: 'Project GitHub',
              value: 'Copy link',
              leading: SettingsIcon(
                Icons.code_rounded,
                color: context.palette.artist,
              ),
              onTap: () async {
                await Clipboard.setData(const ClipboardData(text: github));
                if (context.mounted) {
                  notifySettings('Link copied: $github');
                }
              },
            ),
            SettingsAnchor(
              id: 'about.licenses',
              child: SettingsTile.nav(
                title: 'Licenses',
                leading: SettingsIcon(
                  Icons.gavel_rounded,
                  color: context.tones.dim,
                ),
                onTap: () => showLicensePage(
                  context: context,
                  applicationName: 'Mai An Lab',
                  applicationVersion: kAppVersion,
                ),
              ),
            ),
            SettingsTile.nav(
              title: 'Developer',
              value: 'Christophoros Mitsakopoulos',
              leading: SettingsIcon(
                Icons.person_rounded,
                color: context.palette.album,
              ),
              onTap: () => notifySettings('Contact: mitsacopoulos@gmail.com'),
            ),
          ],
        ),
        SettingsSection(
          header: 'Soulseek engine',
          footer: SoulseekLegal.disclaimer,
          children: [
            const SettingsTile(
              title: SoulseekLegal.engineName,
              subtitle: SoulseekLegal.notice,
            ),
            SettingsAnchor(
              id: 'about.soulseek_license',
              child: SettingsTile.nav(
                title: 'Soulseek.NET licence',
                value: 'GPL-3.0 + terms',
                leading: SettingsIcon(
                  Icons.gavel_rounded,
                  color: context.tones.dim,
                ),
                onTap: () => _showSoulseekLicense(context),
              ),
            ),
            SettingsTile.nav(
              title: 'Soulseek.NET source',
              value: 'Copy link',
              leading: SettingsIcon(
                Icons.code_rounded,
                color: context.tones.dim,
              ),
              onTap: () async {
                await Clipboard.setData(
                  const ClipboardData(text: SoulseekLegal.libraryUrl),
                );
                if (context.mounted) {
                  notifySettings('Link copied: ${SoulseekLegal.libraryUrl}');
                }
              },
            ),
          ],
        ),
        const SettingsSection(
          header: 'Credits',
          footer: '2026 Mai An Lab',
          children: [
            SettingsTile(
              title: 'Flutter',
              subtitle: 'Flutter and its community',
            ),
          ],
        ),
      ],
    );
  }
}

/// The full Soulseek.NET licence, Additional Terms included, unmodified.
void _showSoulseekLicense(BuildContext context) {
  showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (ctx) => SizedBox(
      height: MediaQuery.sizeOf(ctx).height * 0.85,
      child: FutureBuilder<String>(
        future: rootBundle.loadString(SoulseekLegal.licenseAsset),
        builder: (context, snap) => snap.hasData
            ? SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
                child: SelectableText(
                  snap.data!,
                  style: TextStyle(
                    color: ctx.tones.text,
                    fontSize: 11,
                    height: 1.35,
                    fontFamily: 'monospace',
                  ),
                ),
              )
            : const Center(child: CircularProgressIndicator()),
      ),
    ),
  );
}
