import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/services.dart';
import 'package:maian_native/maian_native.dart';
import 'package:permission_handler/permission_handler.dart';

import '../core/notification_health.dart';
import '../analysis/library_analysis.dart';
import '../core/app_config.dart';
import '../core/app_version.dart';
import '../core/haptics.dart';
import '../library/browse_controller.dart';
import '../library/browse_view.dart';
import '../library/library_dialogs.dart';
import '../library/track_query.dart';
import '../player/queue_store.dart' show Prefs;
import '../scan/library_folder.dart';
import '../scan/ios_folders.dart';
import '../soulseek/soulseek_legal.dart';
import '../data/state_export.dart' show defaultBundleDir;
import '../sync/remote_confirms.dart';
import '../sync/state_bundles.dart' show kSnapshotName;
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'accent_picker.dart';
import 'folder_browser.dart';
import 'maintenance_jobs.dart';
import 'settings_kit.dart';
import 'settings_page.dart';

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
  SettingsOption('hires', 'Hi-Res', subtitle: '24-bit FLAC (Deezer: 16-bit)'),
];

class _StorageGroupState extends State<StorageGroup> {
  String _dl = '', _lib = '';
  String _quality = '';

  SettingsDeps get d => widget.deps;

  @override
  void initState() {
    super.initState();
    _quality = _storedQuality;
    _refresh();
  }

  String get _storedQuality =>
      d.config.string('general', 'default_quality', '').toLowerCase();

  /// `refresh`: the resolved folders.
  Future<void> _refresh() async {
    final (library, download, _) = await resolveFolders(d.dataDir);
    if (!mounted) return;
    setState(() {
      _dl = IosFolders.isReference(download)
          ? IosFolders.unavailable
          : download;
      _lib = IosFolders.isReference(library) ? IosFolders.unavailable : library;
      _quality = _storedQuality;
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

  Future<void> _setQuality(String q) async {
    setState(() => _quality = q);
    await d.config.update({
      'general': {'default_quality': q},
    });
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
        backgroundColor: Tokens.surface,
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
              : 'Downloads land in the download folder. The library folder is '
                    'scanned to index your local audio files, tags and artwork.',
          children: [
            SettingsAnchor(
              id: 'storage.download_folder',
              child: SettingsTile.nav(
                leading: const SettingsIcon(Icons.download_rounded),
                title: 'Downloads Directory',
                subtitle: _dl.isEmpty ? null : _dl,
                onTap: () => _browse(download: true),
              ),
            ),
            SettingsAnchor(
              id: 'storage.library_folder',
              child: SettingsTile.nav(
                leading: const SettingsIcon(Icons.library_music_rounded),
                title: 'Local Music Library',
                subtitle: _lib.isEmpty ? null : _lib,
                onTap: () => _browse(download: false),
              ),
            ),
          ],
        ),
        if (d.sync?.householdDownloads case final household?)
          ListenableBuilder(
            listenable: household,
            builder: (ctx, _) => SettingsSection(
              header: 'Search',
              children: [
                for (final source in const ['qobuz', 'deezer', 'soulseek'])
                  if (household.devices.any(
                    (d) => d.uid.isNotEmpty && d.sources.contains(source),
                  ))
                    SettingsPickerTile<String>(
                      leading: const SettingsIcon(Icons.devices_rounded),
                      title:
                          '${source[0].toUpperCase()}${source.substring(1)} downloads',
                      sheetTitle: 'Download on',
                      value: household.targetFor(source),
                      options: [
                        if (household.needsComputer(source))
                          const SettingsOption('', 'Ask each time'),
                        for (final d in household.devices)
                          if (d.sources.contains(source))
                            SettingsOption(d.uid, d.name),
                      ],
                      onChanged: (uid) => household.setDefault(source, uid),
                    ),
              ],
            ),
          ),
        SettingsSection(
          header: 'Downloads',
          info:
              'Pick a tier to skip the quality sheet on every download. '
              '"Ask every time" restores the prompt.',
          children: [
            SettingsAnchor(
              id: 'storage.quality',
              child: SettingsPickerTile<String>(
                leading: const SettingsIcon(Icons.high_quality_rounded),
                title: 'Default Download Quality',
                sheetTitle: 'Default Quality',
                value: _quality,
                options: kDefaultQualityOptions,
                onChanged: _setQuality,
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

/// The accent presets, around the colour wheel, neutrals last. The twelve
/// of settings.py `_build_color_selector` are all here, so stored values
/// still match a swatch; anything else shows on the Custom swatch.
const kAccentChoices = [
  ('Red', '#FF453A'),
  ('Coral', '#FF7A59'),
  ('Orange', '#FF9F0A'),
  ('Yellow', '#FFD60A'),
  ('Lime', '#B4E33D'),
  ('Green', '#30D158'),
  ('Emerald', '#25E89B'),
  ('Teal', '#2EC4B6'),
  ('Mint', '#63E6E2'),
  ('Cyan', '#64D2FF'),
  ('Blue', '#0A84FF'),
  ('Periwinkle', '#8E9BFF'),
  ('Indigo', '#5E5CE6'),
  ('Purple', '#BF5AF2'),
  ('Lavender', '#D0BCFF'),
  ('Orchid', '#E07BE0'),
  ('Pink', '#FF375F'),
  ('Rose', '#FF8FB1'),
  ('Sand', '#E3CBA5'),
  ('Silver', '#C7C7CC'),
];

/// settings.py `_build_appearance_group` and `_save_appearance_settings`.
/// The Jarvis switch waits for its tab (phase 5); its stored value is
/// written back unchanged.
class AppearanceGroup extends StatefulWidget {
  const AppearanceGroup({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<AppearanceGroup> createState() => _AppearanceGroupState();
}

class _AppearanceGroupState extends State<AppearanceGroup> {
  late final Map<String, Object?> _state = _read();
  Future<void> _writeChain = Future<void>.value();

  SettingsDeps get d => widget.deps;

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
      'new_releases': landing('show_new_releases'),
      'jarvis': tab('jarvis', true),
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
          'show_jarvis': s['jarvis'],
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
          'show_new_releases': s['new_releases'],
        },
        'general': {
          'startup_page': s['startup_page'],
          'default_sort': s['default_sort'],
          'library_sort': s['default_sort'],
        },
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
      accent: Tokens.legibleAccent(accent),
      style: style,
    );
    final current = '${_state['accent_color']}'.toLowerCase();
    final isPreset = kAccentChoices.any((c) => c.$2.toLowerCase() == current);

    SettingsTile toggle(String key, String title, {Widget? leading}) =>
        SettingsTile.toggle(
          title: title,
          leading: leading,
          value: _state[key] == true,
          onChanged: (v) => _set(key, v),
        );

    return GroupBody(
      spacing: 26,
      children: [
        SettingsSection(
          header: 'Glass & Color',
          children: [
            SettingsCustomTile(
              child: _GlassPreview(
                opacity: opacity,
                accent: accent,
                palette: palette,
              ),
            ),
            SettingsAnchor(
              id: 'appearance.opacity',
              child: SettingsSliderTile(
                title: 'Glass Opacity',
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
                title: 'Accent Color',
                child: Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    for (final (name, hex) in kAccentChoices)
                      _AccentDot(
                        name: name,
                        color: AppConfig.parseAccent(hex)!,
                        selected: hex.toLowerCase() == current,
                        onTap: () => _set('accent_color', hex),
                      ),
                    _CustomAccentDot(
                      color: isPreset ? null : accent,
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
                title: 'Color Style',
                info:
                    'Harmonised: every colour in the app takes a shade near '
                    'your accent.\n\n'
                    'Multi-Color: every colour keeps its own fixed value.',
                inline: false,
                value: style,
                options: const [
                  SettingsOption(CategoryStyle.harmonised, 'Harmonised'),
                  SettingsOption(CategoryStyle.multi, 'Multi-Color'),
                ],
                onChanged: (v) => _set('pill_style', v.config),
              ),
            ),
          ],
        ),
        SettingsSection(
          header: 'Navigation',
          children: [
            SettingsAnchor(
              id: 'appearance.startup',
              child: SettingsSegmentedTile<String>(
                title: 'Startup Page',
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
                title: 'Default Library Sort',
                value: LibrarySort.fromConfig('${_state['default_sort']}'),
                options: [
                  for (final s in LibrarySort.values)
                    SettingsOption(s, s.label),
                ],
                onChanged: (s) => _set('default_sort', s.name),
              ),
            ),
          ],
        ),
        SettingsAnchor(
          id: 'appearance.library_views',
          child: SettingsSection(
            header: 'Library Views',
            info: 'Hidden views leave the Library view bar.',
            children: [
              for (final (key, view, label) in const [
                ('tracks', LibraryView.tracks, 'Tracks'),
                ('albums', LibraryView.albums, 'Albums'),
                ('artists', LibraryView.artists, 'Artists'),
                ('genres', LibraryView.genres, 'Genres'),
                ('playlists', LibraryView.playlists, 'Playlists'),
              ])
                toggle(
                  key,
                  label,
                  leading: SettingsIcon(
                    ViewBar.icon(view),
                    color: ViewBar.color(palette, view),
                  ),
                ),
            ],
          ),
        ),
        SettingsAnchor(
          id: 'appearance.search_landing',
          child: SettingsSection(
            header: 'Search Landing',
            info: 'What the Search tab shows before you type.',
            children: [
              toggle('new_releases', 'New From Your Artists'),
              toggle('most_listened', 'Most Listened Tracks'),
              toggle('top_artists', 'Most Listened Artists'),
              toggle('top_genres', 'Most Listened Genres'),
              toggle('library_stats', 'Library Stats'),
            ],
          ),
        ),
        SettingsAnchor(
          id: 'appearance.jarvis_tab',
          child: SettingsSection(
            header: 'Assistant',
            children: [toggle('jarvis', 'Show Jarvis in the Hub')],
          ),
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
                    const Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Now Playing Preview',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: Tokens.text,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          Text(
                            'Floating Glass Pill',
                            maxLines: 1,
                            style: TextStyle(color: Tokens.dim, fontSize: 10),
                          ),
                        ],
                      ),
                    ),
                    Icon(Icons.play_arrow_rounded, color: accent, size: 22),
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.skip_next_rounded,
                      color: Tokens.dim,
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
  });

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
        child: AnimatedContainer(
          duration: Tokens.motionFast,
          width: size,
          height: size,
          decoration: BoxDecoration(
            color: color,
            shape: BoxShape.circle,
            border: selected
                ? Border.all(color: Tokens.text, width: 2.5)
                : Border.all(color: Tokens.edge),
          ),
          child: selected
              ? Icon(
                  Icons.check_rounded,
                  size: 17,
                  color: Tokens.onAccent(color),
                )
              : null,
        ),
      ),
    ),
  );
}

/// The last swatch: a colour wheel that opens the custom picker. Once a
/// custom accent is chosen ([color] non-null) it shows that colour, ticked,
/// ringed by the wheel.
class _CustomAccentDot extends StatelessWidget {
  const _CustomAccentDot({required this.color, required this.onTap});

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
        child: Container(
          width: _AccentDot.size,
          height: _AccentDot.size,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(shape: BoxShape.circle, gradient: _wheel),
          child: Container(
            decoration: BoxDecoration(
              color: color ?? Tokens.surface,
              shape: BoxShape.circle,
            ),
            child: Icon(
              color == null ? Icons.add_rounded : Icons.check_rounded,
              size: 16,
              color: color == null ? Tokens.text : Tokens.onAccent(color!),
            ),
          ),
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
                title: 'Enable Haptic Feedback',
                info: defaultTargetPlatform == TargetPlatform.iOS
                    ? 'Tactile feedback for gestures and actions on this iPhone. '
                          'Your iPhone System Haptics setting also applies.'
                    : 'Vibration for gestures and actions. Android only. '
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
                  sheetTitle: label,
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
              'Mai An says everything through notifications: what a '
              'tap did (with Undo), problems, and how downloads and '
              'other jobs went. Nothing is shown inside the app '
              'instead, so with these off you miss them.',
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
        ? Tokens.dim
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
// Database Management

/// settings.py `_build_database_management_group`: the maintenance
/// buttons and the compute pipeline (on-phone DSP compute, a full
/// recompute, and Recompute PCA over the features already stored).
class DatabaseGroup extends StatefulWidget {
  const DatabaseGroup({super.key, required this.deps});

  final SettingsDeps deps;

  @override
  State<DatabaseGroup> createState() => _DatabaseGroupState();
}

class _DatabaseGroupState extends State<DatabaseGroup> {
  SettingsDeps get d => widget.deps;

  /// A maintenance job, or a PCA recompute, is running.
  bool _busy = false, _pcaBusy = false;

  late final MaintenanceJobs _jobs = MaintenanceJobs(
    dataDir: d.dataDir,
    library: d.library,
    player: d.player,
  );

  /// main.py `open_maintenance_confirmation` / `open_wipe_confirmation`;
  /// the texts are the ones the Mac shows ([kRemoteConfirms]).
  Future<void> _confirmThen(String kind) async {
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

  /// `_do_recompute_pca`: `build_acoustic_edges` alone.
  Future<void> _recomputePca() async {
    setState(() => _pcaBusy = true);
    try {
      await d.library.rebuildSimilarityGraph(metadata: false);
      notifySettings('PCA space rebuilt.');
    } catch (e) {
      notifySettings('PCA recompute failed: $e', problem: true);
    } finally {
      if (mounted) setState(() => _pcaBusy = false);
    }
  }

  Future<void> _confirmRecomputeAllDsp() async {
    final ok = await confirmDelete(
      context,
      title: 'Recompute All DSP Features?',
      message:
          'This will purge all existing DSP features and recompute every track '
          'in your library from scratch. Depending on library size, this may '
          'take a while.\n\nYour audio files and play counts will NOT be '
          'touched.',
      confirmLabel: 'Recompute All',
    );
    if (!ok || !mounted) return;
    _computeDsp(DspEntry.recomputeAll);
  }

  /// settings.py `_do_compute_dsp` / `_do_recompute_all_dsp`.
  void _computeDsp(DspEntry entry) {
    d.library.analysis
        .run(
          entry,
          notice: (n) =>
              notifySettings(n.text, problem: n.kind == DspNoticeKind.error),
        )
        .ignore();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: d.library.analysis,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final repo = d.library.repository;
    final analysis = d.library.analysis;
    final can =
        !_busy && !_pcaBusy && !analysis.running && (repo?.writable ?? false);
    VoidCallback? when(VoidCallback f) => can ? f : null;
    return GroupBody(
      spacing: 26,
      children: [
        SettingsSection(
          header: 'Database Maintenance',
          info:
              'Wipe or reset specific tables and indexes in the local '
              'application database. Your actual music files will NOT be '
              'touched.',
          children: [
            SettingsAnchor(
              id: 'database.library_index',
              child: SettingsTile.action(
                leading: const SettingsIcon(Icons.format_list_bulleted_rounded),
                title: 'Library Index',
                subtitle: 'Clear indexed music, playlists and metadata',
                destructive: true,
                onTap: when(() => _confirmThen('library_index')),
              ),
            ),
            SettingsAnchor(
              id: 'database.dsp_features',
              child: SettingsTile.action(
                leading: const SettingsIcon(Icons.graphic_eq_rounded),
                title: 'DSP Features',
                subtitle: 'Purge acoustic features and the PCA space',
                destructive: true,
                onTap: when(() => _confirmThen('dsp_features')),
              ),
            ),
            SettingsAnchor(
              id: 'database.wipe',
              child: SettingsTile.action(
                leading: SettingsIcon(
                  Icons.delete_forever_rounded,
                  color: context.danger,
                ),
                title: 'Wipe DB',
                subtitle: 'Clear the search index and all metadata',
                destructive: true,
                onTap: when(() => _confirmThen('wipe_db')),
              ),
            ),
            if (_busy)
              const SettingsCustomTile(child: LinearProgressIndicator()),
          ],
        ),
        SettingsAnchor(
          id: 'database.compute',
          child: SettingsSection(
            header: 'Compute Pipeline',
            info:
                'Run the DSP / graph / PCA pipeline manually instead of going '
                'through Jarvis.',
            children: [
              SettingsTile.action(
                leading: const SettingsIcon(Icons.play_arrow_rounded),
                title: 'Commence/Continue DSP Compute',
                onTap: when(() => _computeDsp(DspEntry.settings)),
              ),
              SettingsTile.action(
                leading: const SettingsIcon(Icons.replay_rounded),
                title: 'Recompute All DSP Features',
                onTap: when(_confirmRecomputeAllDsp),
              ),
              SettingsAnchor(
                id: 'database.pca',
                child: SettingsTile.action(
                  leading: const SettingsIcon(Icons.scatter_plot_rounded),
                  title: 'Recompute PCA',
                  onTap: when(_recomputePca),
                ),
              ),
              if (analysis.running) ...[
                SettingsCustomTile(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      LinearProgressIndicator(value: analysis.progress),
                      if (analysis.status.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Text(analysis.status, style: SettingsStyle.subtitle),
                      ],
                    ],
                  ),
                ),
                SettingsTile.action(title: 'Cancel', onTap: analysis.cancel),
              ] else if (_pcaBusy)
                const SettingsCustomTile(child: LinearProgressIndicator()),
            ],
          ),
        ),
      ],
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
            header: 'Backup & Migration',
            info:
                'On every startup the app writes a snapshot ($kSnapshotName) '
                'to your library folder, so the Companion picks up your '
                'state on its own. Export or import here for a point-in-time '
                'backup.',
            children: [
              SettingsAnchor(
                id: 'advanced.export',
                child: SettingsTile.nav(
                  title: 'Export State',
                  leading: const SettingsIcon(Icons.ios_share_rounded),
                  onTap: _exportClick,
                ),
              ),
              SettingsAnchor(
                id: 'advanced.import',
                child: SettingsTile.nav(
                  title: 'Import State',
                  leading: const SettingsIcon(Icons.file_download_rounded),
                  onTap: _importClick,
                ),
              ),
            ],
          ),
        SettingsAnchor(
          id: 'advanced.cache',
          child: SettingsSection(
            header: 'Cache',
            children: [
              SettingsTile.action(
                title: 'Clear Album Artwork Cache',
                leading: SettingsIcon(
                  Icons.image_rounded,
                  color: context.palette.album,
                ),
                onTap: () => _snackOf(_jobs.clearAlbumCache),
              ),
              SettingsTile.action(
                title: 'Clear Preview Cache',
                leading: SettingsIcon(
                  Icons.music_note_rounded,
                  color: context.palette.track,
                ),
                onTap: () => _snackOf(_jobs.clearPreviewCache),
              ),
            ],
          ),
        ),
        SettingsAnchor(
          id: 'advanced.toml',
          child: SettingsSection(
            header: 'Raw Configuration',
            info: 'Edits config.toml directly; saved exactly as typed.',
            children: [
              SettingsCustomTile(
                child: TextField(
                  controller: _editor,
                  minLines: 15,
                  maxLines: 25,
                  style: const TextStyle(
                    color: Tokens.text,
                    fontFamily: 'monospace',
                    fontSize: 11,
                    height: 1.4,
                  ),
                  decoration: InputDecoration(
                    filled: true,
                    fillColor: Tokens.surface2,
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
                title: 'Save Configuration',
                leading: const SettingsIcon(Icons.save_rounded),
                onTap: _saveConfig,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// About

/// settings.py `_build_about_group`.
class AboutGroup extends StatelessWidget {
  const AboutGroup({super.key});

  static const github = 'https://github.com/cmitsakopoulos/Mai-An-Lab';

  static const _features = [
    (
      'High-Fidelity Audio & Streaming',
      'Seamless Qobuz & Deezer integration supporting Hi-Res FLAC and MP3 '
          'streaming, metadata fetching, and track downloading with your '
          'personal accounts.',
      Icons.high_quality_rounded,
    ),
    (
      'DSP & Similarity Engine',
      'Native audio analysis (spectral centroid, RMS energy, rhythm/tempo, '
          'timbre vectors) powering intelligent Auto-Play queues and track '
          'similarity matching.',
      Icons.graphic_eq_rounded,
    ),
    (
      'Jarvis AI Assistant',
      'Natural language voice & text control powered by Google Gemini or '
          'local LLM servers (Ollama, LM Studio) for queue, playback, and '
          'discovery management.',
      Icons.smart_toy_rounded,
    ),
    (
      'Parametric Equalizer & DSP',
      'Interactive 5-band equalizer with real-time curve rendering, custom '
          'preset saving, and audio dynamism enhancement.',
      Icons.tune_rounded,
    ),
    (
      'Metadata Workbench',
      'Advanced tag cleaning, canonical artist normalization, and '
          'MusicBrainz metadata enrichment to optimize library intelligence.',
      Icons.label_important_rounded,
    ),
    (
      'Library & Playback Analytics',
      'Track play history, listener statistics, most listened breakdown, '
          'and local cache management.',
      Icons.analytics_rounded,
    ),
  ];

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
              const Text('Version $kAppVersion', style: SettingsStyle.value),
              const SizedBox(height: 14),
              const Text(
                'A high-fidelity audio player and streaming app. Built with '
                'Flutter, it pairs audiophile-grade playback with DSP '
                'similarity search, an AI assistant and full library tools.',
                textAlign: TextAlign.center,
                style: SettingsStyle.footer,
              ),
            ],
          ),
        ),
        SettingsSection(
          header: 'Core Features',
          children: [
            for (final (title, desc, icon) in _features)
              SettingsTile(
                title: title,
                subtitle: desc,
                leading: SettingsIcon(icon),
              ),
          ],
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
                leading: const SettingsIcon(
                  Icons.gavel_rounded,
                  color: Tokens.dim,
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
                leading: const SettingsIcon(
                  Icons.gavel_rounded,
                  color: Tokens.dim,
                ),
                onTap: () => _showSoulseekLicense(context),
              ),
            ),
            SettingsTile.nav(
              title: 'Soulseek.NET source',
              value: 'Copy link',
              leading: const SettingsIcon(
                Icons.code_rounded,
                color: Tokens.dim,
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
            SettingsTile(title: 'Streamrip', subtitle: 'nathom and community'),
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
                  style: const TextStyle(
                    color: Tokens.text,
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
