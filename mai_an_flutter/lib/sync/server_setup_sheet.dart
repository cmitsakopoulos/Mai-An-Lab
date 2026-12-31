import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;

import '../library/grey_actions.dart' show sizeLabel;
import '../settings/settings_kit.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'keep_here.dart';
import 'server_setup.dart';
import 'sync_manager.dart';

/// Sets up the server this phone was just paired with (H2): what it keeps
/// and which disk that goes on. Later leaves it asking, in Devices & Sync.
Future<void> showServerSetupSheet(
  BuildContext context,
  CompanionSyncManager manager,
) => showFrostedSheet<void>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  minOpacity: 0.9,
  builder: (_) => ServerSetupSheet(manager: manager),
);

class ServerSetupSheet extends StatefulWidget {
  const ServerSetupSheet({super.key, required this.manager});
  final CompanionSyncManager manager;

  @override
  State<ServerSetupSheet> createState() => _ServerSetupSheetState();
}

class _ServerSetupSheetState extends State<ServerSetupSheet> {
  ServerSetup? _setup;
  int? _library;
  String? _error;
  bool _saving = false;

  SyncChoice _choice = SyncChoice.mirror;
  FormatProfile _quality = FormatProfile.original;
  ServerPlace? _place;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() => _error = null);
    try {
      final (s, size) = await (
        widget.manager.serverSetup(),
        widget.manager.librarySize(),
      ).wait;
      if (!mounted) return;
      if (!s.due) return Navigator.of(context).pop();
      setState(() {
        _setup = s;
        _library = size;
        _place = _best(s.places, size ?? 0);
      });
    } catch (e) {
      debugPrint('server setup: $e');
      if (mounted) setState(() => _error = 'The server didn’t answer.');
    }
  }

  /// The folder it uses already, unless the library doesn't fit there: then
  /// the disk with the most room.
  static ServerPlace? _best(List<ServerPlace> places, int library) {
    final open = [
      for (final p in places)
        if (p.writable) p,
    ]..sort((a, b) => (b.free ?? 0).compareTo(a.free ?? 0));
    return open
            .where((p) => p.now && (p.free == null || p.free! > library))
            .firstOrNull ??
        open.firstOrNull;
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final why = await widget.manager.setUpServer(
      _choice,
      quality: _quality,
      place: _place?.path,
    );
    if (!mounted) return;
    if (why == null) return Navigator.of(context).pop();
    setState(() {
      _saving = false;
      _error = why;
    });
  }

  Widget _radio({
    required Key key,
    required bool on,
    required String title,
    required String subtitle,
    VoidCallback? onTap,
  }) => Semantics(
    inMutuallyExclusiveGroup: true,
    checked: on,
    child: SettingsTile(
      key: key,
      leading: SettingsIcon(
        on ? Icons.radio_button_checked : Icons.radio_button_off,
        color: on ? null : context.tones.dim,
      ),
      title: title,
      // The one picked stands out, not those that can be tapped.
      titleColor: on
          ? Theme.of(context).colorScheme.primary
          : context.tones.text,
      subtitle: subtitle,
      enabled: onTap != null,
      onTap: _saving ? null : onTap,
    ),
  );

  String _keeps(SyncChoice c) => switch (c) {
    SyncChoice.mirror => 'Every song in the library.',
    SyncChoice.independent || SyncChoice.automatic =>
      'What you add to it and the songs you mark for it. The rest streams.',
  };

  String get _qualityLine {
    if (_quality.transcodes) {
      return '${_quality.subtitle}. An MP3 or AAC stays as it is.';
    }
    final size = switch (_library) {
      final b? when b > 0 => ': ${sizeLabel(b)} now',
      _ => '',
    };
    return 'The files as they are$size. What your other devices\' smaller '
        'copies are made from.';
  }

  String _room(ServerPlace p) => [
    if (!p.writable)
      'Mai An may not save there yet'
    else if (p.free case final free?)
      p.total == null
          ? '${sizeLabel(free)} free'
          : '${sizeLabel(free)} free of ${sizeLabel(p.total!)}',
    p.path,
  ].join('\n');

  /// Said before it is chosen, not once the disk is full.
  String? get _tooSmall {
    final free = _place?.free, need = _library;
    if (_choice != SyncChoice.mirror ||
        _quality.transcodes ||
        free == null ||
        need == null) {
      return null;
    }
    return need > free
        ? 'Your library is ${sizeLabel(need)}, so not all of it fits there. '
              'The server stops before the disk is full.'
        : null;
  }

  @override
  Widget build(BuildContext context) {
    final s = _setup;
    final dim = TextStyle(color: context.tones.dim, fontSize: 14, height: 1.35);
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 8, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              s == null ? 'Set up the server' : 'Set up ${s.name}',
              style: TextStyle(
                color: context.tones.text,
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Two questions, and it is ready. Your other devices will find it '
              'by themselves.',
              style: dim,
            ),
            const SizedBox(height: 20),
            if (s == null && _error == null)
              const Padding(
                padding: EdgeInsets.symmetric(vertical: 40),
                child: Center(child: CircularProgressIndicator()),
              ),
            if (s != null) ...[
              SettingsSection(
                header: 'What it keeps',
                children: [
                  for (final c in SyncChoice.ofComputers)
                    _radio(
                      key: ValueKey('keeps-${c.wire}'),
                      on: c == _choice,
                      title: c.label,
                      subtitle: _keeps(c),
                      onTap: () => setState(() => _choice = c),
                    ),
                  SettingsPickerTile<FormatProfile>(
                    leading: const SettingsIcon(Icons.high_quality_rounded),
                    title: 'Quality',
                    subtitle: _qualityLine,
                    value: _quality,
                    options: [
                      for (final f in FormatProfile.deviceFormats)
                        SettingsOption(f, f.shortLabel, subtitle: f.subtitle),
                    ],
                    onChanged: (f) => setState(() => _quality = f),
                  ),
                ],
              ),
              if (s.places.isNotEmpty) ...[
                const SizedBox(height: 20),
                SettingsSection(
                  header: 'Where its music goes',
                  children: [
                    for (final p in s.places)
                      _radio(
                        key: ValueKey('place-${p.path}'),
                        on: p == _place,
                        title: p.now
                            ? 'The folder it uses now'
                            : 'The disk “${p.name}”',
                        subtitle: _room(p),
                        onTap: p.writable
                            ? () => setState(() => _place = p)
                            : null,
                      ),
                  ],
                ),
              ],
              if (_tooSmall case final t?) ...[
                const SizedBox(height: 12),
                Text(t, style: dim.copyWith(color: context.warning)),
              ],
            ],
            if (_error case final e?) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(e, style: dim.copyWith(color: context.danger)),
              ),
            ],
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _saving
                  ? null
                  : s != null
                  ? (_place != null ? _save : null)
                  : _error != null
                  ? _load
                  : null,
              child: Text(
                _saving
                    ? 'Setting up…'
                    : s == null && _error != null
                    ? 'Try again'
                    : 'Set up',
              ),
            ),
            TextButton(
              onPressed: _saving ? null : () => Navigator.of(context).pop(),
              child: const Text('Later'),
            ),
          ],
        ),
      ),
    );
  }
}
