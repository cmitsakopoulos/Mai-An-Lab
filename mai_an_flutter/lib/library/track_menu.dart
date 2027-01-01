import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;

import '../data/library_repository.dart';
import '../player/ui/artwork.dart';
import '../ui/choice_menu.dart';
import '../ui/expandable_tile.dart' show ExpandChevron, QuietPress;
import '../ui/format_badge.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'song_cover.dart';
import 'track_row.dart';
import '../ui/format_card.dart';
import '../ui/frost.dart';

/// What the long-press menu can do; what is null is left out, or for a quick
/// button shown disabled.
typedef TrackMenuActions = ({
  VoidCallback? select,
  VoidCallback? playNext,
  VoidCallback? addToQueue,
  VoidCallback? startRadio,
  VoidCallback? addToPlaylist,
  VoidCallback? removeFromDevice,
  VoidCallback? deleteFromLibrary,
});

/// What a playlist's page adds: where the song stands in it, and taking it
/// out. All null in a playlist that fills itself.
typedef InPlaylistActions = ({
  VoidCallback? top,
  VoidCallback? bottom,
  VoidCallback? remove,
});

/// Getting a song onto this phone, or with [cancels] stopping it; greyed when
/// [run] is null. [line] says what it weighs, or why not. [as] is the choice
/// of another quality, behind a button; null when there is nothing to
/// choose.
typedef BringHere = ({
  bool cancels,
  String? line,
  VoidCallback? run,
  BringAs? as,
});

/// The qualities a song can come in: [now] is what a tap takes, [usual] the
/// household's default, [says] what it weighs in one, [run] fetches it so.
typedef BringAs = ({
  FormatProfile now,
  FormatProfile usual,
  List<FormatProfile> offers,
  String? Function(FormatProfile f) says,
  void Function(FormatProfile f) run,
});

/// The long-press menu, the same for every song wherever its file is: the
/// track card, quick buttons (Play next, Queue, Playlist, and Radio for a song
/// that is here), then Select, Share (to a computer or a friend) and On this
/// phone (keep, convert, redownload, remove), which fold open, Edit, and
/// Delete from library on its own at the end. A group with one entry shows it
/// as a plain row. For a song this phone lacks, [bring] stands where On this
/// phone does, and says all there is to say about it. On a playlist's page
/// ([inPlaylist]) the end is Remove from this playlist, and what only the
/// Library does is left out. Each action runs after the sheet has closed.
Future<void> showTrackMenu(
  BuildContext context,
  Track t,
  TrackMenuActions a, {
  VoidCallback? redownload,
  String? sendLabel,
  VoidCallback? send,
  bool kept = false,
  VoidCallback? keep,
  VoidCallback? convert,
  VoidCallback? sendToFriend,
  VoidCallback? addToShared,
  VoidCallback? edit,
  VoidCallback? playlistFrom,
  InPlaylistActions? inPlaylist,
  BringHere? bring,
}) async {
  final picked = await showFrostedSheet<VoidCallback>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (sheet) {
      VoidCallback? close(VoidCallback? run) =>
          run == null ? null : () => Navigator.pop(sheet, run);
      final dim = sheet.tones.dim;
      final share = <_MenuEntry>[
        if (send != null)
          _MenuEntry(
            Icons.computer_rounded,
            sendLabel ?? 'Send to computer',
            send,
            iconColor: sheet.success,
          ),
        if (sendToFriend != null)
          _MenuEntry(Icons.send_rounded, 'Send to a friend…', sendToFriend),
        if (addToShared != null)
          _MenuEntry(
            Icons.playlist_add_rounded,
            "Add to a friend's playlist…",
            addToShared,
          ),
      ];
      final here = <_MenuEntry>[
        if (bring != null)
          _MenuEntry(
            bring.cancels ? Icons.close_rounded : Icons.download_rounded,
            bring.cancels ? 'Cancel download' : 'Download to this phone',
            bring.run,
            subtitle: bring.line,
            iconColor: bring.run == null ? dim.withValues(alpha: .38) : null,
            choice: bring.as,
          ),
        if (keep != null)
          _MenuEntry(
            kept ? Icons.push_pin_outlined : Icons.push_pin_rounded,
            kept ? 'Stop always keeping' : 'Always keep on this phone',
            keep,
            subtitle: kept ? null : 'Free up space leaves it alone',
            iconColor: dim,
          ),
        if (convert != null)
          _MenuEntry(
            Icons.autorenew_rounded,
            'Convert…',
            convert,
            iconColor: dim,
          ),
        if (redownload != null)
          _MenuEntry(
            Icons.download_rounded,
            'Redownload (Different Quality)',
            redownload,
            iconColor: dim,
          ),
        if (a.removeFromDevice != null)
          _MenuEntry(
            Icons.phonelink_erase_rounded,
            'Remove from this device',
            a.removeFromDevice,
            subtitle: 'Frees space. The song stays in your library',
            iconColor: dim,
          ),
      ];
      final red = context.status(const Color(0xFFFF4444));
      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
          child: _TrackMenuBody(
            card: TrackMenuCard(track: t),
            quick: [
              _QuickAction(
                Icons.queue_play_next_rounded,
                'Play next',
                close(a.playNext),
              ),
              _QuickAction(
                Icons.playlist_add_check_rounded,
                'Queue',
                close(a.addToQueue),
                tooltip: 'Add to Queue',
              ),
              _QuickAction(
                Icons.playlist_add_rounded,
                'Playlist',
                close(a.addToPlaylist),
                tooltip: 'Add to Playlist',
                color: CategoryPalette.of(context).playlist,
              ),
              if (t.onPhone)
                _QuickAction(
                  Icons.all_inclusive_rounded,
                  'Radio',
                  close(a.startRadio),
                  tooltip: 'Start Radio: similar tracks play on',
                ),
            ],
            groups: [
              if (a.select != null)
                _MenuGroup(Icons.checklist_rounded, 'Select', [
                  _MenuEntry(Icons.checklist_rounded, 'Select', a.select),
                ]),
              if (inPlaylist case final p?
                  when p.top != null || p.bottom != null)
                _MenuGroup(Icons.swap_vert_rounded, 'Move', [
                  _MenuEntry(
                    Icons.vertical_align_top_rounded,
                    'To the top',
                    p.top,
                  ),
                  _MenuEntry(
                    Icons.vertical_align_bottom_rounded,
                    'To the bottom',
                    p.bottom,
                  ),
                ]),
              if (playlistFrom != null)
                _MenuGroup(Icons.auto_awesome_rounded, 'New playlist', [
                  _MenuEntry(
                    Icons.auto_awesome_rounded,
                    'New playlist from this song',
                    playlistFrom,
                  ),
                ]),
              if (share.isNotEmpty)
                _MenuGroup(Icons.ios_share_rounded, 'Share', share),
              if (here.isNotEmpty)
                _MenuGroup(
                  Icons.smartphone_rounded,
                  'On this phone',
                  here,
                  summary: kept ? 'Always kept' : null,
                ),
              if (edit != null)
                _MenuGroup(Icons.edit_rounded, 'Edit', [
                  _MenuEntry(Icons.edit_rounded, 'Edit', edit),
                ]),
            ],
            close: close,
            last: switch (inPlaylist) {
              final p? when p.remove == null => null,
              final p? => MenuRow(
                icon: Icons.remove_circle_outline_rounded,
                title: 'Remove from this playlist',
                iconColor: red,
                titleColor: red,
                onTap: close(p.remove),
              ),
              null when a.deleteFromLibrary == null => null,
              null => MenuRow(
                icon: Icons.delete_outline_rounded,
                title: 'Delete from library',
                subtitle: 'Removes the song on every device',
                iconColor: red,
                titleColor: red,
                onTap: close(a.deleteFromLibrary),
              ),
            },
          ),
        ),
      );
    },
  );
  picked?.call();
}

class _MenuEntry {
  const _MenuEntry(
    this.icon,
    this.title,
    this.run, {
    this.subtitle,
    this.iconColor,
    this.choice,
  });
  final IconData icon;
  final String title;
  final VoidCallback? run;
  final String? subtitle;
  final Color? iconColor;

  /// What a tap takes, on a button at the end that opens the others.
  final BringAs? choice;
}

class _MenuGroup {
  const _MenuGroup(this.icon, this.title, this.entries, {this.summary});
  final IconData icon;
  final String title;
  final List<_MenuEntry> entries;

  /// The folded row's line; null lists the entries' titles.
  final String? summary;
}

class _QuickAction {
  const _QuickAction(
    this.icon,
    this.label,
    this.run, {
    this.tooltip,
    this.color,
  });
  final IconData icon;
  final String label;
  final VoidCallback? run;
  final String? tooltip;
  final Color? color;
}

/// The menu's body: one group open at a time.
class _TrackMenuBody extends StatefulWidget {
  const _TrackMenuBody({
    required this.card,
    required this.quick,
    required this.groups,
    required this.close,
    required this.last,
  });
  final Widget card;
  final List<_QuickAction> quick;
  final List<_MenuGroup> groups;
  final VoidCallback? Function(VoidCallback?) close;

  /// What takes the song away, on its own at the end.
  final Widget? last;

  @override
  State<_TrackMenuBody> createState() => _TrackMenuBodyState();
}

class _TrackMenuBodyState extends State<_TrackMenuBody> {
  String? _open;

  Widget _row(_MenuEntry e, {double indent = 0}) {
    final open = _open == e.title, choice = e.choice;
    final accent = context.palette.accent;
    // In big type the quality goes under the title, which needs the width.
    final big = MediaQuery.textScalerOf(context).scale(10) > 13;
    final row = Padding(
      padding: EdgeInsets.only(left: indent),
      child: MenuRow(
        icon: e.icon,
        title: e.title,
        subtitle: choice != null && big
            ? [choice.now.shortLabel, ?e.subtitle].join(' · ')
            : e.subtitle,
        iconColor: e.iconColor ?? accent,
        trailing: choice == null
            ? null
            : _ChoiceButton(
                label: big ? null : choice.now.shortLabel,
                open: open,
                onTap: () => setState(() => _open = open ? null : e.title),
              ),
        onTap: widget.close(e.run),
      ),
    );
    if (choice == null) return row;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        Reveal(
          child: open
              ? Padding(
                  padding: EdgeInsets.fromLTRB(indent + 16, 0, 16, 8),
                  child: _ChooseAs(
                    choice,
                    run: (f) => widget.close(() => choice.run(f))?.call(),
                  ),
                )
              : null,
        ),
      ],
    );
  }

  Widget _group(_MenuGroup g) {
    if (g.entries.length == 1) return _row(g.entries.single);
    final open = _open == g.title;
    final accent = context.palette.accent;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        QuietPress(
          child: AnimatedSize(
            // Its second line goes as it opens, without a jump.
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : Tokens.motionBase,
            curve: Tokens.curveIn,
            alignment: Alignment.topCenter,
            child: MenuRow(
              icon: g.icon,
              title: g.title,
              subtitle: open
                  ? null
                  : g.summary ??
                        [for (final e in g.entries) e.title.replaceAll('…', '')]
                            .join(' · '),
              iconColor: accent,
              trailing: ExpandChevron(expanded: open, accent: accent),
              onTap: () => setState(() => _open = open ? null : g.title),
            ),
          ),
        ),
        Reveal(
          child: open
              ? Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [for (final e in g.entries) _row(e, indent: 16)],
                )
              : null,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      widget.card,
      const SizedBox(height: 12),
      Row(
        children: [
          for (final (i, q) in widget.quick.indexed) ...[
            if (i > 0) const SizedBox(width: 8),
            Expanded(child: _QuickButton(q)),
          ],
        ],
      ),
      const SizedBox(height: 6),
      for (final g in widget.groups) _group(g),
      if (widget.last case final last?) ...[
        Divider(height: 9, color: context.tones.borderSubtle),
        last,
      ],
    ],
  );
}

/// The card of a download's quality, and the button that fetches it so.
class _ChooseAs extends StatefulWidget {
  const _ChooseAs(this.choice, {required this.run});
  final BringAs choice;
  final void Function(FormatProfile f) run;

  @override
  State<_ChooseAs> createState() => _ChooseAsState();
}

class _ChooseAsState extends State<_ChooseAs> {
  late FormatProfile _as = widget.choice.now;

  @override
  Widget build(BuildContext context) {
    final c = widget.choice;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FormatCard(
          value: _as,
          offers: c.offers,
          usual: c.usual,
          says: c.says,
          onPick: (f) => setState(() => _as = f!),
        ),
        const SizedBox(height: 4),
        FilledButton.icon(
          onPressed: () => widget.run(_as),
          icon: const Icon(Icons.download_rounded, size: 18),
          label: Text(
            _as == FormatProfile.original
                ? 'Download the original'
                : 'Download as ${_as.shortLabel}',
          ),
        ),
      ],
    );
  }
}

/// The dropdown at the end of a row: what a tap on the row takes.
class _ChoiceButton extends StatelessWidget {
  const _ChoiceButton({
    required this.label,
    required this.open,
    required this.onTap,
  });
  final String? label;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = context.palette.accent;
    return Semantics(
      button: true,
      expanded: open,
      label: 'Quality',
      child: Tooltip(
        message: 'Choose the quality',
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(Tokens.radiusControl),
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.only(left: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (label case final label?) ...[
                  Text(label, style: TextStyle(color: accent, fontSize: 13)),
                  const SizedBox(width: 4),
                ],
                ExpandChevron(expanded: open, accent: accent),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// One of the quick buttons: icon over a short label, in an outlined tile.
class _QuickButton extends StatelessWidget {
  const _QuickButton(this.q);
  final _QuickAction q;

  @override
  Widget build(BuildContext context) {
    final on = q.run != null;
    final color = q.color ?? context.palette.accent;
    final button = Opacity(
      opacity: on ? 1 : 0.38,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: q.run,
          borderRadius: BorderRadius.circular(Tokens.radiusControl),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 10),
            decoration: BoxDecoration(
              border: Border.all(color: context.tones.edge),
              borderRadius: BorderRadius.circular(Tokens.radiusControl),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(q.icon, color: color, size: 22),
                const SizedBox(height: 4),
                Text(
                  q.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: context.tones.text),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      enabled: on,
      child: q.tooltip == null
          ? button
          : Tooltip(message: q.tooltip!, child: button),
    );
  }
}

/// library.py `_build_context_menu_track_card`: art, title, "artist ·
/// album", and the format, duration and bitrate badges.
class TrackMenuCard extends StatelessWidget {
  const TrackMenuCard({super.key, required this.track});
  final Track track;

  @override
  Widget build(BuildContext context) {
    final t = track;
    final sub = TrackRow.subtitle(t);
    final bitrate = t.bitrate;
    return MediaMenuCard(
      child: Row(
        children: [
          Container(
            decoration: BoxDecoration(
              border: Border.all(color: context.tones.edge),
              borderRadius: BorderRadius.circular(10),
            ),
            // A streamed song has the small cover the library keeps.
            child: !t.onPhone
                ? SongCover(
                    path: t.playPath,
                    artist: t.artist,
                    album: t.album,
                    size: 54,
                    radius: 10,
                  )
                : FutureBuilder<String?>(
                    future: sidecarCover(t.path),
                    builder: (context, snap) => Artwork(
                      path: snap.data,
                      size: 54,
                      radius: 10,
                      placeholder: Icons.music_note_rounded,
                      placeholderSize: 26,
                      cacheWidth: 162,
                    ),
                  ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  t.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.tones.text,
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
                if (sub.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    sub,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.tones.dim, fontSize: 12),
                  ),
                ],
                const SizedBox(height: 3),
                Wrap(
                  spacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    FormatBadge(
                      label: t.formatBadge,
                      compact: true,
                      cloud: t.onPhone ? null : t.canGet,
                    ),
                    if (t.duration > 0)
                      Text(
                        t.durationLabel,
                        style: TextStyle(
                          fontSize: 11,
                          color: context.tones.textTertiary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                    if (bitrate != null && bitrate > 0)
                      Text(
                        '${bitrate.round()} kbps',
                        style: TextStyle(
                          fontSize: 10,
                          color: context.tones.dim,
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// The card's art: the first of library.py's sidecar names in the track's
/// folder, or null for the placeholder.
Future<String?> sidecarCover(String path) async {
  if (path.isEmpty) return null;
  final dir = File(path).parent.path;
  for (final name in const [
    'cover.jpg',
    'cover.png',
    'folder.jpg',
    'folder.png',
    'Artwork.jpg',
  ]) {
    final f = File('$dir${Platform.pathSeparator}$name');
    if (await f.exists()) return f.path;
  }
  return null;
}
