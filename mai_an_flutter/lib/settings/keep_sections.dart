import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, KeepLook, KeepMode, StreamQuality;

import '../convert/transcoder.dart';
import '../library/free_up.dart';
import '../library/grey_actions.dart' show sizeLabel;
import '../library/library_dialogs.dart' show confirmDelete;
import '../stream/streamer.dart';
import '../sync/keep_here.dart' show SyncChoice;
import '../sync/sync_manager.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'format_tile.dart';
import 'settings_kit.dart';

/// What "metered" covers on iPhone (5.3 stream quality), in the words of
/// iOS's own settings: what `NWPath` reports as expensive or constrained.
const iosMeteredWords =
    'A metered network is mobile data, a Personal Hotspot, or a Wi-Fi in '
    'Low Data Mode.';

/// The same on Android, as it was.
const _meteredWords =
    'A metered network is mobile data, or a Wi-Fi the phone marks '
    'as metered (a hotspot, a capped plan).';

/// Music on this phone (5.3): how much is here, what it keeps, how the rest
/// streams. Both are the app's to decide until somebody opens them. Stream
/// songs alone decides whether the rest streams, and on mobile data.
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

  /// What the songs take in [f], or how this iPhone comes by it.
  String? _qualityLine(FormatProfile f, KeepLook? look) {
    final size = switch (look?.sizes[f.wire]) {
      final b? when b > 0 => '~${sizeLabel(b)}',
      _ => null,
    };
    final line = [
      if (Platform.isIOS)
        TranscodeCapabilities.forPlatform().deviceOptionSubtitle(f),
      ?size,
    ].join(' · ');
    return line.isEmpty ? null : line;
  }

  /// [chosen] as a line: whose choice it is.
  String _formatLine(FormatProfile f, FormatProfile usual) => f == usual
      ? 'The default on all your devices'
      : f.transcodes
      ? 'Made from the lossless file'
      : 'The files as they are';

  Future<void> _setQuality(FormatProfile? f) async {
    if (f == null) return m.setSyncChoice(SyncChoice.automatic);
    // Picked by name, the one Automatic takes is a pick too.
    if (m.keepHere.automatic) await m.setSyncChoice(SyncChoice.independent);
    await m.setKeepFormat(f);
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
          ? 'All are small already'
          : 'The larger ones have no lossless file elsewhere';
    }
    return m.keepHere.swap
        ? '${_songs(n)} to go. On Wi-Fi or the cable, while the battery is '
              'above 30% or charging'
        : '${_songs(n)}, about ${sizeLabel(look.saves)} less';
  }

  /// Every song or not. Automatic is a quality here: it keeps the songs
  /// downloaded, as Songs I choose does.
  Widget _choice(SyncChoice c) {
    final all = m.keepHere.choice == SyncChoice.mirror;
    final on = all == (c == SyncChoice.mirror);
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
        subtitle: c.line,
        onTap: on ? null : () => unawaited(m.setSyncChoice(c)),
      ),
    );
  }

  Widget _rule() => Divider(
    height: 0.5,
    thickness: 0.5,
    indent: SettingsStyle.hPad,
    color: context.tones.borderSubtle,
  );

  /// [row], and under it what it brings: no line is left where it is gone.
  Widget _with(Widget row, Widget? more) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      row,
      Reveal(
        child: more == null
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [_rule(), more],
              ),
      ),
    ],
  );

  /// What it keeps, without opening it.
  String _keepsLine(SyncChoice c, FormatProfile f) => c == SyncChoice.automatic
      ? 'Automatic: the songs you download'
      : '${c.label}, ${f.transcodes ? f.shortLabel : 'original files'}';

  Widget _keeps() {
    final keep = m.keepHere, look = m.keepLook;
    final format = keep.format, usual = keep.automaticFormat;
    return SettingsDisclosure(
      key: const ValueKey('keeps'),
      leading: const SettingsIcon(Icons.download_done_rounded),
      title: 'What it keeps',
      subtitle: _keepsLine(keep.choice, format),
      info:
          'Every device sees every song; this is which files this phone '
          'holds. Songs come on Wi-Fi or '
          '${_iphone ? 'with the computer on your Personal Hotspot' : 'the cable'} '
          'only, never over mobile data. Changing this never deletes a '
          'song.\n\n'
          'Automatic keeps the songs you download from your other devices as '
          '${usual.shortLabel}, made from the lossless file '
          'by the computer that holds it. The computer\'s own file is not '
          'touched. A song this phone downloads itself stays as it is, and so '
          'does an MP3 or AAC: converted again it would lose a second time.',
      children: [
        _choice(SyncChoice.independent),
        _choice(SyncChoice.mirror),
        _with(
          // Null: Automatic, which goes with the songs one chooses.
          SettingsFormatTile(
            key: const ValueKey('keep-quality'),
            icon: Icons.high_quality_rounded,
            title: 'Quality',
            subtitle: keep.automatic
                ? '${format.shortLabel}, the default on all your devices'
                : _formatLine(format, usual),
            value: keep.automatic ? null : format,
            auto: keep.choice == SyncChoice.mirror
                ? null
                : (label: 'Auto', says: '${usual.shortLabel}, to save space'),
            offers: FormatProfile.keepable(iphone: _iphone),
            usual: usual,
            says: (f) => _qualityLine(f, look),
            onChanged: (f) => unawaited(_setQuality(f)),
          ),
          keep.automatic || !format.transcodes || _iphone
              ? null
              : SettingsTile.toggle(
                  leading: const SettingsIcon(Icons.compress_rounded),
                  title: 'Shrink songs already here',
                  subtitle: _swapLine(look),
                  info:
                      'Each song here whose lossless file a computer or '
                      'your server holds gets a smaller copy, and the '
                      'larger file on this phone goes only once that '
                      'copy is here whole. The others keep their file.',
                  value: keep.swap,
                  onChanged: (on) => unawaited(_setSwap(on)),
                ),
        ),
      ],
    );
  }

  static String _as(SongStreamer st, {required bool metered}) =>
      StreamQuality.words(st.quality.setting(metered: metered));

  /// What songs stream in on one network.
  Widget _streamAs(
    SongStreamer st, {
    required bool metered,
    required IconData icon,
    required String title,
  }) {
    final f = st.quality.setting(metered: metered) ?? FormatProfile.original;
    return SettingsFormatTile(
      key: ValueKey(metered ? 'stream-mobile' : 'stream-wifi'),
      icon: icon,
      title: title,
      subtitle: _formatLine(f, st.quality.smaller),
      value: f,
      offers: [
        for (final x in FormatProfile.keepable(iphone: _iphone))
          if (x != FormatProfile.cd) x,
      ],
      usual: st.quality.smaller,
      onChanged: (x) => unawaited(st.setFormat(x!, metered: metered)),
    );
  }

  /// How the rest streams, without opening it.
  static String _streamLine(SongStreamer st) => switch (st.mode) {
    StreamMode.off => 'Off: songs must be downloaded first',
    StreamMode.wifi => 'On Wi-Fi: ${_as(st, metered: false)}',
    StreamMode.always =>
      'On Wi-Fi: ${_as(st, metered: false)} · '
          'Mobile data: ${_as(st, metered: true)}',
  };

  /// Streaming (5.0 D2.5): whether songs this phone hasn't got play from
  /// the device that has them, and the cache of what streamed.
  Widget _streaming(SongStreamer st) => SettingsDisclosure(
    key: const ValueKey('streaming'),
    leading: const SettingsIcon(Icons.cloud_queue_rounded),
    title: 'Streaming',
    subtitle: _streamLine(st),
    info:
        'Songs this phone hasn\'t got play from the computer that has them: '
        'those have a cloud, and a tap plays them. What streamed is kept for '
        'a while, so the next play needs no network.\n\n'
        '${Platform.isIOS ? iosMeteredWords : _meteredWords} What is chosen for '
        'mobile data holds there, and when only the relay connects the two. '
        'A smaller copy is made by the computer. Opus starts soonest: AAC and '
        'MP3 are made whole first.\n\n'
        'Stream songs alone decides whether songs stream over mobile '
        'data, to this phone and from it to a computer. A song kept whole '
        'plays even when streaming is off.',
    children: [
      _with(
        SettingsPickerTile<StreamMode>(
          leading: const SettingsIcon(Icons.wifi_rounded),
          title: 'Stream songs',
          subtitle: st.mode.line,
          value: st.mode,
          options: [
            for (final x in StreamMode.values)
              SettingsOption(x, x.label, subtitle: x.line),
          ],
          onChanged: (x) => unawaited(st.setMode(x)),
        ),
        st.mode == StreamMode.off
            ? null
            : _streamAs(
                st,
                metered: false,
                icon: Icons.high_quality_rounded,
                title: 'On Wi-Fi',
              ),
      ),
      if (st.mode == StreamMode.always)
        _streamAs(
          st,
          metered: true,
          icon: Icons.signal_cellular_alt_rounded,
          title: 'On mobile data',
        ),
      if (st.mode != StreamMode.off)
        SettingsTile.toggle(
          leading: const SettingsIcon(Icons.graphic_eq_rounded),
          title: 'Play the original when connected',
          subtitle: 'In place of the small copy kept here',
          info:
              'On, a song this phone keeps as a small copy plays from the '
              'lossless file your computer or server holds, on Wi-Fi with a '
              'direct link. Without one, or when it doesn\'t answer at once, '
              'the copy here plays, so nothing stops working away from home. '
              'A drive at rest wakes up for it.\n\n'
              'It starts with the next list you play.',
          value: st.playOriginals,
          onChanged: (on) => unawaited(st.setPlayOriginals(on)),
        ),
      SettingsPickerTile<int>(
        leading: const SettingsIcon(Icons.sd_storage_rounded),
        title: 'Keep at most',
        subtitle: 'What played longest ago goes first',
        value: st.limit,
        options: [
          for (final b in streamCacheLimits) SettingsOption(b, sizeLabel(b)),
        ],
        onChanged: (b) => unawaited(st.setLimit(b)),
      ),
      // Asked for once the section is open, not at every redraw.
      Builder(
        builder: (context) => FutureBuilder<int>(
          future: st.usage(),
          builder: (context, snap) {
            final used = snap.data;
            return SettingsTile(
              leading: const SettingsIcon(Icons.delete_sweep_rounded),
              title: 'Clear streamed songs',
              subtitle: switch (used) {
                null when snap.hasError => 'Usage unavailable',
                null => 'Checking cache usage…',
                0 => 'Nothing kept',
                _ => '${sizeLabel(used)} kept on this phone',
              },
              onTap: used == null || used == 0
                  ? null
                  : () async {
                      final ok = await confirmDelete(
                        context,
                        title: 'Clear streamed songs?',
                        message:
                            'They play from the computer again next time. '
                            'Your library is not touched.',
                        confirmLabel: 'Clear',
                      );
                      if (ok) await st.clear();
                    },
            );
          },
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([m, m.streamer]),
    builder: (context, _) {
      final keep = m.keepHere, look = m.keepLook;
      return SettingsSection(
        header: 'Music on this phone',
        children: [
          if (look != null && look.songs > 0)
            KeepBar(
              look,
              format: keep.format,
              swap: keep.swap,
              automatic: keep.automatic,
            ),
          _keeps(),
          if (m.streamer case final st?) _streaming(st),
          // Under Every song, what went would come back.
          if (widget.freeUp case final lib? when keep.mode == KeepMode.picked)
            SettingsTile.nav(
              leading: const SettingsIcon(Icons.cleaning_services_rounded),
              title: 'Free up space',
              info:
                  'Removes music another device holds the very same file of, '
                  'the longest unplayed first. Songs you downloaded from '
                  'another device or marked Always keep stay.',
              onTap: () => freeUpSpace(
                context,
                lib,
                keep: keep.keep,
                release: widget.releasePath,
              ),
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
    this.automatic = false,
  });
  final KeepLook look;
  final FormatProfile format;

  /// Whether the larger files here are being swapped.
  final bool swap;

  /// Under Automatic a larger file is nothing to put right: here is here.
  final bool automatic;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final dim = context.tones.dim, text = context.tones.text;
    final here = automatic
        ? look.done + look.swap.length + look.stays
        : look.done;
    final parts = [
      (
        accent,
        format.transcodes && !automatic ? 'Here, as chosen' : 'Here',
        here,
      ),
      (accent.withValues(alpha: .35), 'Still to come', look.coming),
      if (!automatic)
        (
          context.warning.withValues(alpha: .7),
          swap ? 'Still to make smaller' : 'Larger than chosen',
          look.swap.length,
        ),
      if (!automatic)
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
                  here >= look.songs
                      ? _songs(look.songs)
                      : '${_count(here)} of ${_songs(look.songs)}',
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
            if (automatic && look.coming > 0) ...[
              const SizedBox(height: 8),
              Text(
                '${_songs(look.coming)} still to come',
                style: SettingsStyle.subtitle(context),
              ),
            ],
            if (parts.length > 1 && !automatic) const SizedBox(height: 4),
            if (parts.length > 1 && !automatic)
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
