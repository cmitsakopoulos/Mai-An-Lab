import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, KeepFrom, KeepRule;

import '../core/notify.dart';
import '../data/playlists.dart' show PlaylistRow;
import '../settings/drive_rows.dart';
import '../settings/keep_sections.dart' show MusicPlace, diskLabel;
import '../settings/settings_kit.dart';
import '../sync/sync_manager.dart';
import '../ui/frost.dart';

typedef _List = ({int id, String uid, String name, int songs});

/// A drive of the computer, for a playlist.
typedef _Drive = ({String key, String name, KeepRule rule, MusicPlace place});

/// The computer's drives that can be told what to hold: none while it is
/// away, or is older.
List<_Drive> _drives(CompanionSyncManager m) {
  final c = m.computerPlaces;
  return [
    if (c != null && m.isConnected)
      for (final j in c.places)
        if (j['rule'] is Map && j['key'] is String)
          (
            key: j['key']! as String,
            name:
                j['name'] as String? ??
                (c.places.length > 1 ? '${c.name}’s own disk' : c.name),
            rule: KeepRule.fromJson(j['rule']),
            place: MusicPlace.of(j),
          ),
  ];
}

Future<_List?> _listOf(CompanionSyncManager m, PlaylistRow p) async {
  for (final l in await m.keepablePlaylists()) {
    if (l.id == p.id) return l;
  }
  return null;
}

/// Opens [sheet] for the playlist [p], unless it has no songs.
Future<void> _open(
  BuildContext context,
  CompanionSyncManager m,
  PlaylistRow p,
  Widget Function(_List l) sheet,
) async {
  unawaited(m.askPlaces());
  final l = await _listOf(m, p);
  if (!context.mounted) return;
  if (l == null) {
    return notifyText(p.displayName, 'There are no songs in it yet');
  }
  await showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => sheet(l),
  );
}

/// Which devices and drives keep the songs of [p], a switch for each.
Future<void> keepPlaylistOn(
  BuildContext context,
  CompanionSyncManager m,
  PlaylistRow p,
) => _open(context, m, p, (l) => _KeepOn(manager: m, list: l));

/// The songs of [p] as they are now, to one place.
Future<void> copyPlaylistTo(
  BuildContext context,
  CompanionSyncManager m,
  PlaylistRow p,
) => _open(context, m, p, (l) => _CopyTo(manager: m, list: l));

class _Sheet extends StatelessWidget {
  const _Sheet({
    required this.title,
    required this.line,
    required this.children,
  });
  final String title, line;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            title,
            style: SettingsStyle.title(
              context,
            ).copyWith(fontSize: 18, fontWeight: FontWeight.w700),
          ),
          const SizedBox(height: 2),
          Text(line, style: SettingsStyle.subtitle(context)),
          const SizedBox(height: 10),
          ...children,
        ],
      ),
    ),
  );
}

class _KeepOn extends StatelessWidget {
  const _KeepOn({required this.manager, required this.list});
  final CompanionSyncManager manager;
  final _List list;

  Set<String> _with(KeepRule r, bool on) => {
    for (final u in r.playlists)
      if (u != list.uid) u,
    if (on) list.uid,
  };

  Future<void> _set(_Drive d, bool on) async {
    try {
      await manager.askDrives({
        'do': 'rule',
        'key': d.key,
        'playlists': _with(d.rule, on).toList(),
      });
    } catch (e) {
      notify(
        d.name,
        e is StateError ? e.message : 'The computer didn’t answer. Try again.',
        kind: NoticeKind.problem,
      );
    }
  }

  Widget _row(
    String name,
    KeepRule r,
    String line,
    ValueChanged<bool> onChanged,
  ) {
    final all = r.from == KeepFrom.all;
    return KeepSwitch(
      name: name,
      line: all ? 'Every song is kept there' : line,
      on: all || r.playlists.contains(list.uid),
      onChanged: all ? null : onChanged,
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: manager,
    builder: (context, _) {
      final here = manager.keepHere.rule, drives = _drives(manager);
      return _Sheet(
        title: 'Keep “${list.name}” on',
        line: 'Songs you add to it later come there too.',
        children: [
          _row(
            'This phone',
            here,
            here.format.shortLabel,
            (on) => unawaited(manager.keepPlaylists(_with(here, on))),
          ),
          for (final d in drives)
            _row(
              d.name,
              d.rule,
              d.place.here
                  ? d.rule.format.shortLabel
                  : '${d.rule.format.shortLabel} · Not connected',
              (on) => unawaited(_set(d, on)),
            ),
          if (drives.isEmpty && manager.isPaired)
            Text(
              'The drives of your computer are listed here while it is '
              'connected.',
              style: SettingsStyle.subtitle(context),
            ),
        ],
      );
    },
  );
}

class _CopyTo extends StatefulWidget {
  const _CopyTo({required this.manager, required this.list});
  final CompanionSyncManager manager;
  final _List list;

  @override
  State<_CopyTo> createState() => _CopyToState();
}

class _CopyToState extends State<_CopyTo> {
  /// The drive picked; null: this phone.
  String? _key;

  @override
  Widget build(BuildContext context) {
    final m = widget.manager, l = widget.list;
    final drives = [
      for (final d in _drives(m))
        if (d.place.here) d,
    ];
    final to = drives.where((d) => d.key == _key).firstOrNull;
    final what = {'do': 'once', 'key': to?.key, 'what': 'list:${l.uid}'};
    KeepRule rule(FormatProfile f) => KeepRule(playlists: {l.uid}, format: f);
    int n(Object? v) => v is num ? v.toInt() : 0;
    return _Sheet(
      title: 'Copy “${l.name}” to',
      line: '${songsWord(l.songs)}, as they are now. Nothing follows later.',
      children: [
        PickRow(
          on: to == null,
          title: 'This phone',
          onTap: () => setState(() => _key = null),
        ),
        for (final d in drives)
          PickRow(
            on: d.key == to?.key,
            title: d.name,
            line: d.place.free == null
                ? null
                : '${diskLabel(d.place.free!)} free',
            onTap: () => setState(() => _key = d.key),
          ),
        CopyCard(
          key: ValueKey(to?.key ?? ''),
          format: to?.rule.format ?? m.keepHere.format,
          offers: to == null
              ? FormatProfile.keepable(iphone: m.iphone)
              : FormatProfile.deviceFormats,
          usual: m.keepHere.automaticFormat,
          once: true,
          car: to?.place.drive ?? false,
          label: 'Copy',
          size: (f) async {
            if (to == null) {
              final look = await m.lookAt(rule(f));
              return look == null
                  ? null
                  : (
                      songs: look.coming,
                      have: look.songs - look.coming,
                      passed: 0,
                      bytes: look.comes[f.wire] ?? 0,
                      free: null,
                    );
            }
            final r = await m.askDrives({
              ...what,
              'check': true,
              'format': f.wire,
            });
            return (
              songs: n(r['songs']),
              have: n(r['have']),
              passed: 0,
              bytes: n(r['bytes']),
              free: r['free'] == null ? null : n(r['free']),
            );
          },
          onGo: (f) async {
            final name = to?.name ?? 'This phone';
            try {
              if (to == null) {
                await m.copyOnce(rule(f));
              } else {
                await m.askDrives({...what, 'format': f.wire});
              }
              notifyText(l.name, 'On its way to $name');
              if (context.mounted) Navigator.of(context).pop();
            } catch (e) {
              notify(
                name,
                e is StateError
                    ? e.message
                    : 'The computer didn’t answer. Try again.',
                kind: NoticeKind.problem,
              );
            }
          },
        ),
      ],
    );
  }
}
