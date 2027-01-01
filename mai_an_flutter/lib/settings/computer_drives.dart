import 'dart:async';

import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../sync/sync_manager.dart';
import '../ui/tokens.dart';
import 'drive_card.dart';
import 'keep_sections.dart' show MusicPlace, diskLabel;
import 'settings_kit.dart';

/// The drives of the computer this phone is with (5.3): all its music and
/// room, then a row for each, which opens to the controls the computer's own
/// page has.
List<Widget> computerDrives(CompanionSyncManager m) {
  final c = m.computerPlaces;
  if (c == null) return const [];
  final more = c.places.length > 1;
  String name(Map<String, Object?> j) =>
      j['name'] as String? ?? (more ? '${c.name}’s own disk' : c.name);
  return [
    if (more) DrivesSummary(computer: c.name, places: c.places),
    for (final j in c.places)
      ComputerDrive(
        key: ValueKey('drive-${j['key'] ?? j['name']}'),
        manager: m,
        computer: c.name,
        facts: j,
        open: !more,
        title: name(j),
      ),
    if (more && m.isConnected && c.places.every((j) => j['key'] is String))
      NewSongsTile(
        manager: m,
        places: [
          for (final j in c.places)
            if (j['here'] != false || j['into'] == true)
              (
                key: j['key']! as String,
                name: name(j),
                into: j['into'] == true,
              ),
        ],
      ),
  ];
}

/// "65 GB of music", and where it is.
class DrivesSummary extends StatelessWidget {
  const DrivesSummary({
    super.key,
    required this.computer,
    required this.places,
  });
  final String computer;
  final List<Map<String, Object?>> places;

  @override
  Widget build(BuildContext context) {
    final all = [for (final p in places) MusicPlace.of(p)];
    final on = [
      for (final p in all)
        if (p.here && p.total != null) p,
    ];
    final off = [
      for (final p in all)
        if (!p.here) p.name ?? 'its own disk',
    ];
    final total = on.fold(0, (n, p) => n + p.total!);
    final free = on.fold(0, (n, p) => n + p.free!);
    final music = on.fold(0, (n, p) => n + p.bytes);
    final small = SettingsStyle.subtitle(context);
    final accent = Theme.of(context).colorScheme.primary;
    final card = context.tones.surface, dim = context.tones.dim;
    Color shade(int i) => Color.lerp(accent, card, (i * .42).clamp(0, .8))!;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SettingsStyle.hPad,
        vertical: 13,
      ),
      child: MergeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 6,
              crossAxisAlignment: WrapCrossAlignment.end,
              children: [
                Text(
                  diskLabel(music),
                  style: SettingsStyle.title(
                    context,
                  ).copyWith(fontSize: 20, fontWeight: FontWeight.w700),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 2),
                  child: Text('of music on $computer', style: small),
                ),
              ],
            ),
            if (total > 0) ...[
              const SizedBox(height: 9),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: SizedBox(
                  height: 7,
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (i, p) in on.indexed)
                        if (p.bytes > 0)
                          Expanded(
                            flex: _part(p.bytes, total),
                            child: Padding(
                              padding: const EdgeInsets.only(right: 1.5),
                              child: ColoredBox(color: shade(i)),
                            ),
                          ),
                      Expanded(
                        flex: _part(total - free - music, total),
                        child: ColoredBox(color: dim.withValues(alpha: .5)),
                      ),
                      Expanded(
                        flex: _part(free, total),
                        child: ColoredBox(color: dim.withValues(alpha: .18)),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${diskLabel(free)} free of ${diskLabel(total)}'
                '${off.isEmpty ? '' : '. ${off.join(', ')} '
                          '${off.length == 1 ? "isn't" : "aren't"} connected, '
                          'and not counted.'}',
                style: small,
              ),
            ],
          ],
        ),
      ),
    );
  }

  static int _part(int bytes, int total) =>
      (1000 * bytes / total).round().clamp(4, 1000);
}

/// One drive of the computer.
class ComputerDrive extends StatelessWidget {
  const ComputerDrive({
    super.key,
    required this.manager,
    required this.computer,
    required this.facts,
    required this.title,
    this.open = false,
  });
  final CompanionSyncManager manager;
  final String computer, title;

  /// The drive as the computer last said it.
  final Map<String, Object?> facts;
  final bool open;

  Future<Map<String, Object?>> _ask(Map<String, Object?> body) async {
    final r = await manager.askDrives({...body, 'key': facts['key']});
    if (const {
      'rule',
      'fixed',
      'cancel',
      'clean',
      'mend',
    }.contains(body['do'])) {
      unawaited(manager.askPlaces());
    }
    return r;
  }

  @override
  Widget build(BuildContext context) => DriveCard(
    icon: facts['name'] == null ? Icons.dns_rounded : Icons.storage_rounded,
    title: title,
    facts: facts,
    open: open,
    ask: _ask,
    usual: manager.keepHere.automaticFormat,
    name: (place) =>
        place.replaceAll("This computer's own disk", '$computer’s own disk'),
    why: !manager.isConnected
        ? 'Connect to $computer to change this drive.'
        : facts['accepts'] is! List
        ? 'Update Mai An on $computer to change this drive.'
        : null,
  );
}

/// Which of the computer's drives the songs it gets are saved on.
class NewSongsTile extends StatelessWidget {
  const NewSongsTile({super.key, required this.manager, required this.places});
  final CompanionSyncManager manager;

  /// A drive's key, and its name.
  final List<({String key, String name, bool into})> places;

  @override
  Widget build(BuildContext context) => SettingsPickerTile<String>(
    title: 'New songs go to',
    subtitle: 'Downloaded, or sent to it',
    value: places.where((p) => p.into).firstOrNull?.key ?? '',
    options: [for (final p in places) SettingsOption(p.key, p.name)],
    onChanged: (key) async {
      try {
        await manager.askDrives({'do': 'receive', 'key': key});
        await manager.askPlaces();
      } catch (e) {
        notify(
          'New songs',
          e is StateError ? e.message : 'No answer. Try again.',
          kind: NoticeKind.problem,
        );
      }
    },
  );
}
