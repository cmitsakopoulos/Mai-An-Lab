import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, KeepLook;

import '../convert/transcoder.dart';
import '../library/free_up.dart';
import '../library/grey_actions.dart' show sizeLabel;
import '../sync/keep_here.dart' show SyncChoice;
import '../sync/sync_manager.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';

/// What this phone keeps of the library (5.3): how far it is, which songs,
/// and in which quality. Stream songs, below it on the page, decides alone
/// whether the rest streams, and on mobile data.
class KeepSections extends StatefulWidget {
  const KeepSections({
    super.key,
    required this.manager,
    this.freeUp,
    this.releasePath,
  });
  final CompanionSyncManager manager;

  /// Free up space (5.0 D.5); null leaves it out.
  final FreeUpLibrary? freeUp;

  /// Lets the player go of a file before Free up space deletes it.
  final void Function(String path)? releasePath;

  @override
  State<KeepSections> createState() => _KeepSectionsState();
}

String _songs(int n) => '${_count(n)} song${n == 1 ? '' : 's'}';

String _count(int n) =>
    '$n'.replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

class _KeepSectionsState extends State<KeepSections> {
  CompanionSyncManager get m => widget.manager;

  bool get _iphone => Theme.of(context).platform == TargetPlatform.iOS;

  @override
  void initState() {
    super.initState();
    unawaited(m.lookAgain());
  }

  String _qualityLine(FormatProfile f, KeepLook? look) {
    final size = switch (look?.sizes[f.wire]) {
      final b? when b > 0 => 'about ${sizeLabel(b)}',
      _ => null,
    };
    final parts = [
      if (f == FormatProfile.suggested(iphone: _iphone)) 'Suggested',
      if (Platform.isIOS)
        TranscodeCapabilities.forPlatform().deviceOptionSubtitle(f)
      else if (!f.transcodes)
        'The files as they are'
      else if (size == null)
        f.subtitle,
      ?size,
    ];
    final line = parts.join(' · ');
    return '${line[0].toUpperCase()}${line.substring(1)}';
  }

  Future<void> _setSwap(bool on) async {
    final f = m.keepHere.format, look = m.keepLook;
    final n = look?.swap.length ?? 0;
    if (on && n > 0) {
      final yes = await showDialog<bool>(
        context: context,
        builder: (dialog) => AlertDialog(
          title: Text('Make ${_songs(n)} here smaller?'),
          content: Text(
            'Each gets a new ${f.shortLabel} copy, made from the lossless file '
            'your computer or server holds. The larger file on this phone is '
            'deleted once its copy is here whole. Plays, playlists and edits '
            'stay.\n\n'
            'Turn this on once the server holds all your lossless files.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialog, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: const Text('Make them smaller'),
            ),
          ],
        ),
      );
      if (yes != true) return;
    }
    await m.setSwap(on);
  }

  String _swapLine(KeepLook? look) {
    if (look == null) return 'With copies in the quality above';
    final n = look.swap.length;
    if (n == 0) {
      return look.stays == 0
          ? 'None here is larger than the quality above'
          : 'No computer has a lossless file of the larger ones here';
    }
    return m.keepHere.swap
        ? '${_songs(n)} to go. On Wi-Fi or the cable, while the battery is '
              'above 30% or charging'
        : '${_songs(n)}, about ${sizeLabel(look.saves)} less';
  }

  Widget _choice(SyncChoice c) {
    final keep = m.keepHere, on = c == keep.choice;
    final marked = keep.keep.length;
    return Semantics(
      inMutuallyExclusiveGroup: true,
      checked: on,
      child: SettingsTile(
        leading: SettingsIcon(
          on ? Icons.radio_button_checked : Icons.radio_button_off,
          color: on ? null : context.tones.dim,
        ),
        title: c.label,
        // The one picked stands out, not the one that can be tapped.
        titleColor: on
            ? Theme.of(context).colorScheme.primary
            : context.tones.text,
        subtitle: on && c == SyncChoice.independent
            ? '${c.line} ${marked == 0 ? 'None marked yet.' : '${_songs(marked)} marked.'}'
            : c.line,
        onTap: on ? null : () => unawaited(m.setSyncChoice(c)),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (context, _) {
      final keep = m.keepHere, look = m.keepLook;
      final format = keep.format;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (look != null && look.songs > 0) ...[
            SettingsSection(
              header: 'On this phone',
              children: [KeepBar(look, format: format, swap: keep.swap)],
            ),
            const SizedBox(height: 26),
          ],
          SettingsSection(
            header: 'What it keeps',
            info:
                'Every device sees every song; this is which files this phone '
                'holds. Mirror holds every song. Independent holds what you '
                'add here and the songs you download from your other '
                'devices; the rest is grey and streams. Songs come on Wi-Fi or '
                '${_iphone ? 'with the computer on your Personal Hotspot' : 'the cable'} '
                'only, never over mobile data.\n\n'
                'Changing this never deletes a song. Under Independent, Free '
                'up space does that, and never removes a song you downloaded '
                'from another device or marked Always keep. '
                'Whether songs stream, and over mobile data, is Stream songs '
                'alone. Each device chooses for itself.',
            children: [
              for (final c in SyncChoice.values) _choice(c),
              if (widget.freeUp case final lib?
                  when keep.choice == SyncChoice.independent)
                SettingsTile(
                  leading: const SettingsIcon(Icons.cleaning_services_rounded),
                  title: 'Free up space',
                  subtitle:
                      'Removes music another device holds the very same file '
                      'of, the longest unplayed first. Marked songs stay.',
                  onTap: () => freeUpSpace(
                    context,
                    lib,
                    keep: keep.keep,
                    release: widget.releasePath,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 26),
          SettingsSection(
            header: 'In which quality',
            info:
                'A song comes to this phone in this quality, made from its '
                'lossless file by the computer that holds it. An MP3 or AAC '
                'comes as it is: converted again it would lose a second '
                'time.${_iphone ? '' : ' Opus 192 sounds about like AAC 256 and takes a quarter less.'}'
                '${_iphone ? '' : '\n\nSongs already here stay as they are until you turn on Swap the songs already here. Then each one whose lossless file a computer or your server holds gets a smaller copy, and the larger file goes only once that copy is here whole. The others keep their file.'}',
            children: [
              SettingsPickerTile<FormatProfile>(
                leading: const SettingsIcon(Icons.high_quality_rounded),
                title: 'Quality',
                subtitle: _qualityLine(format, look),
                value: format,
                options: [
                  for (final f in FormatProfile.keepable(iphone: _iphone))
                    SettingsOption(
                      f,
                      f.shortLabel,
                      subtitle: _qualityLine(f, look),
                    ),
                ],
                onChanged: (f) => unawaited(m.setKeepFormat(f)),
              ),
              if (format.transcodes && !_iphone)
                SettingsTile.toggle(
                  leading: const SettingsIcon(Icons.swap_horiz_rounded),
                  title: 'Swap the songs already here',
                  subtitle: _swapLine(look),
                  value: keep.swap,
                  onChanged: (on) => unawaited(_setSwap(on)),
                ),
            ],
          ),
        ],
      );
    },
  );
}

/// How much is here, and how far it is from what was chosen.
class KeepBar extends StatelessWidget {
  const KeepBar(
    this.look, {
    super.key,
    required this.format,
    this.swap = false,
  });
  final KeepLook look;
  final FormatProfile format;

  /// Whether the larger files here are being swapped.
  final bool swap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final dim = context.tones.dim, text = context.tones.text;
    final parts = [
      (accent, format.transcodes ? 'Here, as chosen' : 'Here', look.done),
      (accent.withValues(alpha: .35), 'Still to come', look.coming),
      (
        context.warning.withValues(alpha: .7),
        swap ? 'Still to make smaller' : 'Larger than chosen',
        look.swap.length,
      ),
      (
        dim.withValues(alpha: .5),
        'No lossless file: stays as it is',
        look.stays,
      ),
    ].where((p) => p.$3 > 0).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              alignment: WrapAlignment.spaceBetween,
              spacing: 12,
              children: [
                Text(
                  sizeLabel(look.bytes),
                  style: TextStyle(
                    color: text,
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  look.done == look.songs
                      ? 'All ${_songs(look.songs)}'
                      : '${_count(look.done)} of ${_songs(look.songs)}',
                  style: TextStyle(
                    color: accent,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: BorderRadius.circular(5),
              child: SizedBox(
                height: 10,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 2,
                  children: [
                    for (final (color, _, n) in parts)
                      Expanded(
                        flex: n,
                        child: ColoredBox(color: color),
                      ),
                  ],
                ),
              ),
            ),
            if (parts.length > 1) const SizedBox(height: 4),
            if (parts.length > 1)
              for (final (color, label, n) in parts)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          color: color,
                          shape: BoxShape.circle,
                        ),
                      ),
                      const SizedBox(width: 9),
                      Expanded(
                        child: Text(
                          label,
                          style: TextStyle(color: text, fontSize: 14),
                        ),
                      ),
                      Text(
                        _count(n),
                        style: TextStyle(color: dim, fontSize: 14),
                      ),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
