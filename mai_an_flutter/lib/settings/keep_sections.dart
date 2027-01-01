import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, StreamQuality;

import 'package:mai_an_core/shared_settings.dart' show DeviceChoices;

import '../library/grey_actions.dart' show sizeLabel;
import '../library/library_dialogs.dart' show confirmDelete;
import '../stream/streamer.dart';
import '../sync/drive_here.dart';
import '../sync/sync_manager.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'computer_drives.dart';
import 'format_tile.dart';
import 'phone_drive.dart';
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

/// Where songs are (5.3): This device, which songs this phone holds and in
/// which quality; and Remote / Server, the disks the music is on and how the
/// rest streams. A choice is shown only while it does something.
class KeepSections extends StatefulWidget {
  const KeepSections({super.key, required this.manager, this.drive});
  final CompanionSyncManager manager;

  /// This phone as a drive; null (tests) leaves out what needs its files.
  final DriveHere? drive;

  @override
  State<KeepSections> createState() => _KeepSectionsState();
}

String _count(int n) =>
    '$n'.replaceAllMapped(RegExp(r'(?<=\d)(?=(\d{3})+$)'), (_) => ',');

class _KeepSectionsState extends State<KeepSections> {
  CompanionSyncManager get m => widget.manager;
  late final _drive = widget.drive ?? DriveHere(m, null);

  bool get _iphone => Theme.of(context).platform == TargetPlatform.iOS;

  /// What streamed songs take on this phone, null until it is known.
  int? _streamed;

  @override
  void initState() {
    super.initState();
    unawaited(m.lookAgain());
    unawaited(_countStreamed());
  }

  Future<void> _countStreamed() async {
    final n = await m.streamer?.usage().catchError((Object _) => 0);
    if (mounted) setState(() => _streamed = n);
  }

  /// Whether [f] is the household's choice.
  String? _formatLine(FormatProfile f, FormatProfile usual) =>
      f == usual ? 'The default on all your devices' : null;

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
      across: (
        key: metered ? DeviceChoices.metered : DeviceChoices.wifi,
        value: f.wire,
      ),
      onChanged: (x) => unawaited(st.setFormat(x!, metered: metered)),
    );
  }

  /// Streaming (5.0 D2.5): whether songs this phone hasn't got play from
  /// the device that has them, and under it in which quality.
  Widget _streaming(SongStreamer st) {
    final always = st.mode == StreamMode.always;
    return _with(
      SettingsSegmentedTile<StreamMode>(
        title: 'Stream songs',
        inline: false,
        subtitle: st.mode.line,
        info:
            'Songs this phone hasn\'t got have a cloud, and a tap plays them '
            'from the computer that has them.\n\n'
            '${Platform.isIOS ? iosMeteredWords : _meteredWords}'
            '${always ? ' What is chosen for mobile data holds there.' : ''}\n\n'
            'Away from home, when only the relay connects the two, songs '
            'stream as ${StreamQuality.words(st.quality.settings.capFor(relayed: true, metered: true))}. '
            'Opus starts soonest: AAC and MP3 are made whole first.',
        value: st.mode,
        options: [
          for (final x in StreamMode.values) SettingsOption(x, x.label),
        ],
        onChanged: (x) => unawaited(st.setMode(x)),
      ),
      st.mode == StreamMode.off
          ? null
          : SettingsUnder(
              children: [
                _streamAs(
                  st,
                  metered: false,
                  icon: always
                      ? Icons.wifi_rounded
                      : Icons.high_quality_rounded,
                  title: always ? 'On Wi-Fi' : 'Quality',
                ),
                if (always)
                  _streamAs(
                    st,
                    metered: true,
                    icon: Icons.signal_cellular_alt_rounded,
                    title: 'On mobile data',
                  ),
              ],
            ),
    );
  }

  /// The songs kept of what streamed.
  Widget _kept(SongStreamer st) => SettingsDisclosure(
    key: const ValueKey('streamed'),
    leading: const SettingsIcon(Icons.cloud_done_rounded),
    title: 'Streamed songs',
    subtitle: switch (_streamed) {
      final n? when n > 0 =>
        '${sizeLabel(n)} kept, so they play again without a network',
      _ => 'Kept for a while, so they play again without a network',
    },
    children: [
      SettingsPickerTile<int>(
        leading: const SettingsIcon(Icons.sd_storage_rounded),
        title: 'Keep at most',
        subtitle: 'What played longest ago goes first',
        value: st.limit,
        options: [
          for (final b in streamCacheLimits) SettingsOption(b, sizeLabel(b)),
        ],
        onChanged: (b) =>
            unawaited(st.setLimit(b).then((_) => _countStreamed())),
      ),
      if ((_streamed ?? 0) > 0)
        SettingsTile(
          leading: const SettingsIcon(Icons.delete_sweep_rounded),
          title: 'Clear streamed songs',
          onTap: () async {
            final ok = await confirmDelete(
              context,
              title: 'Clear streamed songs?',
              message:
                  'They play from the computer again next time. '
                  'Your library is not touched.',
              confirmLabel: 'Clear',
            );
            if (!ok) return;
            await st.clear();
            await _countStreamed();
          },
        ),
    ],
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([m, m.streamer]),
    builder: (context, _) {
      final here = SettingsSection(
        header: 'This device',
        children: [PhoneDrive(drive: _drive)],
      );
      final st = m.streamer;
      if (st == null) return here;
      final remoteHeader =
          m.computerPlaces?.name ?? m.macName('Remote / Server');
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          here,
          const SizedBox(height: 20),
          SettingsSection(
            header: remoteHeader,
            children: [
              ...computerDrives(m),
              _streaming(st),
              if (st.mode != StreamMode.off || (_streamed ?? 0) > 0) _kept(st),
            ],
          ),
        ],
      );
    },
  );
}

/// A disk's sizes, counted as the computer and every disk's box do: a drive
/// of 1 TB has 1,000 GB.
String diskLabel(int bytes) => bytes >= 1e12
    ? '${(bytes / 1e12).toStringAsFixed(2)} TB'
    : bytes >= 1e10
    ? '${(bytes / 1e9).round()} GB'
    : bytes >= 1e9
    ? '${(bytes / 1e9).toStringAsFixed(1)} GB'
    : bytes > 0 && bytes < 1e6
    ? '1 MB'
    : '${(bytes / 1e6).round()} MB';

/// One disk with music, as the computer says it.
class MusicPlace {
  MusicPlace.of(Map<String, Object?> j)
    : name = j['name'] as String?,
      drive = j['drive'] == true,
      here = j['here'] != false,
      songs = _int(j['songs']),
      bytes = _int(j['bytes']),
      free = j['total'] == null ? null : _int(j['free']),
      total = switch (_int(j['total'])) {
        0 => null,
        final n => n,
      },
      kinds = switch (j['types']) {
        final Map<Object?, Object?> m => {
          for (final e in m.entries) '${e.key}': _int(e.value),
        },
        _ => const {},
      },
      folders = [
        if (j['folders'] case final List<Object?> l)
          for (final f in l) '$f',
      ],
      locs = [
        if (j['locs'] case final List<Object?> l)
          for (final f in l) '$f',
      ],
      types = switch (j['types']) {
        final Map<Object?, Object?> m when m.isNotEmpty => [
          for (final e in m.entries) '${_count(_int(e.value))} ${e.key}',
        ].join(', '),
        _ => null,
      };

  /// Null: the computer's own disk.
  final String? name;
  final bool drive, here;
  final int songs, bytes;
  final int? free, total;

  /// "1,278 FLAC, 2 MP3".
  final String? types;

  /// How many of each file type.
  final Map<String, int> kinds;

  /// Its folders, and how the library knows them.
  final List<String> folders, locs;

  static int _int(Object? v) => v is num ? v.toInt() : 0;
}
