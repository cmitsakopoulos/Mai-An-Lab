import 'dart:async';

import 'package:flutter/material.dart';

import '../../library/playlist_actions.dart';
import '../../ui/frost.dart';
import '../../ui/sliding_segmented.dart';
import '../../ui/tokens.dart';
import '../autoplay.dart';
import '../playback_backend.dart';
import '../player_controller.dart';
import '../queue_entry.dart';
import 'queue_roadmap.dart';
import 'play_mode.dart';
import 'player_transport.dart';

enum _QueueViewMode { list, roadmap }

/// ui/player/queue_sheet.py: "Playing Next". The playing row and every row
/// after it in play order, reorderable outside shuffle, with an alternative
/// live Roadmap view for visual steering.
class QueueSheet extends StatefulWidget {
  const QueueSheet({super.key, required this.player});

  final PlayerController player;

  /// How long a removal can be taken back.
  @visibleForTesting
  static Duration undoFor = const Duration(seconds: 8);

  static Future<void> open(BuildContext context, PlayerController player) =>
      showFrostedSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(Tokens.radiusSheet),
          ),
        ),
        builder: (_) => QueueSheet(player: player),
      );

  @override
  State<QueueSheet> createState() => _QueueSheetState();
}

class _QueueSheetState extends State<QueueSheet> {
  PlayerController get player => widget.player;
  _QueueViewMode _mode = _QueueViewMode.list;

  /// The removal the bar at the bottom offers to take back.
  QueueUndo? _undo;
  Timer? _undoTimer;

  @override
  void dispose() {
    _undoTimer?.cancel();
    super.dispose();
  }

  void _clear() {
    final undo = player.clearNext();
    if (undo == null) return;
    setState(() => _undo = undo);
    _undoTimer?.cancel();
    // Reaching the bar with a screen reader takes longer than any timer.
    if (MediaQuery.accessibleNavigationOf(context)) return;
    _undoTimer = Timer(QueueSheet.undoFor, _dropUndo);
  }

  void _dropUndo() {
    _undoTimer?.cancel();
    if (mounted) setState(() => _undo = null);
  }

  void _takeBack() {
    if (_undo case final undo?) player.undoRemoval(undo);
    _dropUndo();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height,
      child: Column(
        children: [
          Expanded(
            child: ListenableBuilder(
              listenable: Listenable.merge([
                player,
                ?player.computer,
                ?player.autoplay,
              ]),
              builder: (context, _) {
                final q = player.queue;
                final transport = PlayerTransport(player);
                final current = transport.currentIndex;
                final rows = transport.upcoming.toList();
                // The first is the playing one, unless the computer is playing
                // something this queue doesn't hold.
                final remaining = rows.length - (current == null ? 0 : 1);
                final notice = _notice(player);
                // Auto-play, Apple Music style: above the first recommendation, or
                // at the end while the next block is on its way.
                final ap = player.autoplay;
                int? header;
                var pending = false;
                if (ap != null && ap.enabled && rows.isNotEmpty) {
                  final first = [
                    for (var p = 1; p < rows.length; p++)
                      if (rows[p].$2.autoplay) p,
                  ].firstOrNull;
                  header = first ?? rows.length;
                  pending = first == null;
                }
                int toTrack(int c) => header != null && header < c ? c - 1 : c;
                final large = MediaQuery.textScalerOf(context).scale(13) > 17;
                final title = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _mode == _QueueViewMode.list
                          ? 'Playing Next'
                          : 'Queue Roadmap',
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      q.isEmpty
                          ? 'Nothing queued'
                          : remaining == 0
                          ? 'Nothing after this song'
                          : '$remaining track${remaining == 1 ? '' : 's'} remaining',
                      style: TextStyle(
                        color: context.tones.dim,
                        fontSize: 12,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                );
                final actions = <Widget>[
                  if (PlaylistActions.current case final pl?
                      when pl.canSaveQueue)
                    IconButton(
                      icon: const Icon(Icons.playlist_add_rounded),
                      color: context.tones.dim,
                      iconSize: 20,
                      tooltip: 'Save as playlist',
                      onPressed: () => pl.saveQueue(context, openAfter: false),
                    ),
                  if (player.canClearNext)
                    TextButton(
                      onPressed: _clear,
                      child: Text(
                        'Clear',
                        style: TextStyle(
                          color: accent,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded),
                    tooltip: 'Close queue',
                    color: context.tones.dim,
                    iconSize: 18,
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ];
                final heading = Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(top: 10, bottom: 6),
                      child: Container(
                        width: 36,
                        height: 5,
                        decoration: BoxDecoration(
                          color: context.tones.surfaceElevated,
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(20, 4, 14, 6),
                      child: large
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                title,
                                Wrap(
                                  alignment: WrapAlignment.end,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: actions,
                                ),
                              ],
                            )
                          : Row(
                              children: [
                                Expanded(child: title),
                                ...actions,
                              ],
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 2, 16, 10),
                      child: large
                          ? Wrap(
                              spacing: 12,
                              runSpacing: 4,
                              alignment: WrapAlignment.spaceEvenly,
                              children: [
                                for (final mode in _QueueViewMode.values)
                                  Semantics(
                                    selected: _mode == mode,
                                    child: TextButton.icon(
                                      onPressed: () =>
                                          setState(() => _mode = mode),
                                      icon: Icon(
                                        mode == _QueueViewMode.list
                                            ? Icons.format_list_bulleted_rounded
                                            : Icons.hub_rounded,
                                      ),
                                      label: Text(
                                        mode == _QueueViewMode.list
                                            ? 'List'
                                            : 'Roadmap',
                                      ),
                                      style: TextButton.styleFrom(
                                        backgroundColor: _mode == mode
                                            ? accent.withValues(alpha: .22)
                                            : null,
                                      ),
                                    ),
                                  ),
                              ],
                            )
                          : SlidingSegmented<_QueueViewMode>(
                              selected: _mode,
                              accent: accent,
                              height: 36,
                              iconSize: 16,
                              onSelect: (m) => setState(() => _mode = m),
                              segments: const [
                                Segment(
                                  value: _QueueViewMode.list,
                                  label: 'List',
                                  icon: Icons.format_list_bulleted_rounded,
                                ),
                                Segment(
                                  value: _QueueViewMode.roadmap,
                                  label: 'Roadmap',
                                  icon: Icons.hub_rounded,
                                ),
                              ],
                            ),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                      child: Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.end,
                        spacing: 20,
                        children: [
                          PlayModeSwitch(
                            player: player,
                            autoplay: ap,
                            accent: accent,
                          ),
                          IconButton(
                            icon: Icon(
                              player.repeat == Repeat.one
                                  ? Icons.repeat_one_rounded
                                  : Icons.repeat_rounded,
                            ),
                            iconSize: 22,
                            color: player.repeat == Repeat.none
                                ? context.tones.dim
                                : accent,
                            tooltip: 'Repeat',
                            onPressed: player.cycleRepeat,
                          ),
                        ],
                      ),
                    ),
                    Divider(color: context.tones.borderSubtle, height: 1),
                    if (_mode == _QueueViewMode.list && notice != null)
                      Container(
                        margin: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        padding: const EdgeInsets.symmetric(
                          vertical: 8,
                          horizontal: 12,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.1),
                          border: Border.all(
                            color: context.tones.tintEdge(accent),
                          ),
                          borderRadius: BorderRadius.circular(
                            Tokens.radiusCard,
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(notice.$1, color: accent, size: 16),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                notice.$2,
                                style: TextStyle(
                                  color: accent,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                );
                // Let the heading and playback notice scroll with the rows when
                // they could otherwise consume the entire list viewport.
                return LayoutBuilder(
                  builder: (context, box) {
                    final scrollHeader = large || box.maxHeight < 500;
                    Widget withHeading(Widget child) => scrollHeader
                        ? ListView(
                            children: [
                              heading,
                              SizedBox(height: box.maxHeight, child: child),
                            ],
                          )
                        : Column(
                            children: [
                              heading,
                              Expanded(child: child),
                            ],
                          );
                    if (_mode == _QueueViewMode.roadmap) {
                      return withHeading(QueueRoadmap(player: player));
                    }
                    if (rows.isEmpty) {
                      return withHeading(
                        Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.queue_music_rounded,
                                color: context.tones.dim,
                                size: 48,
                              ),
                              SizedBox(height: 8),
                              Text(
                                'Queue is empty',
                                style: TextStyle(
                                  color: context.tones.dim,
                                  fontSize: 14,
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }
                    final list = ReorderableListView.builder(
                      header: scrollHeader ? heading : null,
                      buildDefaultDragHandles: false,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      itemCount: rows.length + (header == null ? 0 : 1),
                      onReorder: (a, b) {
                        if (a == header) return;
                        _reorder(rows, toTrack(a), toTrack(b));
                      },
                      itemBuilder: (context, c) {
                        if (c == header) {
                          return _AutoPlayHeader(
                            key: const ValueKey('q_autoplay_header'),
                            autoplay: ap!,
                            pending: pending,
                          );
                        }
                        final pos = header != null && header < c ? c - 1 : c;
                        final (i, row) = rows[pos];
                        return _QueueRow(
                          key: ObjectKey(row),
                          player: player,
                          row: row,
                          position: pos,
                          dragIndex: c,
                          active: i == current,
                        );
                      },
                    );
                    return scrollHeader
                        ? list
                        : Column(
                            children: [
                              heading,
                              Expanded(child: list),
                            ],
                          );
                  },
                );
              },
            ),
          ),
          ListenableBuilder(
            listenable: player,
            builder: (context, _) {
              final undo = _undo;
              return _UndoBar(
                message: undo == null || !player.canUndo(undo)
                    ? null
                    : 'Cleared ${undo.length} song${undo.length == 1 ? '' : 's'}',
                onUndo: _takeBack,
              );
            },
          ),
        ],
      ),
    );
  }

  /// `_handle_queue_reorder`: the playing row neither moves nor is moved
  /// past; rows are found again by identity, not position.
  void _reorder(List<(int, QueueEntry)> rows, int oldPos, int newPos) {
    if (newPos > oldPos) newPos -= 1;
    if (oldPos == 0 || newPos == 0 || oldPos == newPos) return;
    if (newPos >= rows.length) return;
    final from = player.queue.indexOfRow(rows[oldPos].$2);
    final to = player.queue.indexOfRow(rows[newPos].$2);
    if (from == null || to == null) return;
    final cur = player.queue.currentIndex;
    if (from == cur || to == cur) return;
    player.moveRow(from, to);
  }

  static (IconData, String)? _notice(PlayerController p) {
    final all = p.repeat == Repeat.all;
    if (p.repeat == Repeat.one) {
      return (
        Icons.repeat_one_rounded,
        'Repeat Current Song is active. Normal queue progression is paused.',
      );
    }
    if (p.shuffle && all) {
      return (
        Icons.shuffle_rounded,
        'Shuffle & Repeat Queue is active. Tracks will play in a randomized loop indefinitely.',
      );
    }
    if (p.shuffle) {
      return (
        Icons.shuffle_rounded,
        'Shuffle Play is active. Tracks will play in a randomized order.',
      );
    }
    if (all) {
      return (
        Icons.repeat_rounded,
        'Repeat Queue is active. The queue will loop back to the beginning after the last song.',
      );
    }
    return null;
  }
}

/// What was just removed, and the way back. The app's own messages appear
/// behind an open sheet, where they can be seen but not tapped.
class _UndoBar extends StatelessWidget {
  const _UndoBar({required this.message, required this.onUndo});

  /// Null while there is nothing to take back.
  final String? message;
  final VoidCallback onUndo;

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final accent = Theme.of(context).colorScheme.primary;
    final text = message;
    return AnimatedSize(
      duration: still ? Duration.zero : Tokens.motionBase,
      curve: Tokens.curveIn,
      alignment: Alignment.topCenter,
      child: text == null
          ? const SizedBox(width: double.infinity)
          : SafeArea(
              top: false,
              child: Container(
                margin: const EdgeInsets.fromLTRB(12, 6, 12, 10),
                padding: const EdgeInsets.fromLTRB(16, 2, 6, 2),
                decoration: BoxDecoration(
                  color: context.tones.surfaceElevated,
                  borderRadius: BorderRadius.circular(Tokens.radiusCard),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          text,
                          style: TextStyle(
                            color: context.tones.text,
                            fontSize: 13,
                          ),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: onUndo,
                      child: Text(
                        'Undo',
                        style: TextStyle(
                          color: accent,
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
    );
  }
}

class _QueueRow extends StatelessWidget {
  const _QueueRow({
    super.key,
    required this.player,
    required this.row,
    required this.position,
    required this.dragIndex,
    required this.active,
  });

  final PlayerController player;
  final QueueEntry row;
  final int position;

  /// The row's index among the list's children (the header included).
  final int dragIndex;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final curArtist = PlayerTransport(player).artist ?? '';
    final sameArtist =
        !active && curArtist.isNotEmpty && row.artist == curArtist;
    final sameArtistAccent = CategoryPalette.of(context).track;
    final showArtist =
        row.artist.trim().toLowerCase() != row.title.trim().toLowerCase();
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Opacity(
        opacity: player.repeat == Repeat.one ? 0.4 : 1,
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.fromLTRB(8, 4, 6, 4),
          decoration: BoxDecoration(
            color: active
                ? accent.withValues(alpha: 0.12)
                : sameArtist
                ? sameArtistAccent.withValues(alpha: 0.06)
                : context.tones.surface2,
            border: Border.all(
              color: active
                  ? context.tones.tintEdge(accent)
                  : context.tones.edge,
            ),
            borderRadius: BorderRadius.circular(Tokens.radiusCard),
          ),
          child: LayoutBuilder(
            builder: (context, box) {
              final number = SizedBox(
                width: MediaQuery.textScalerOf(context).scale(12) * (28 / 12),
                child: Center(
                  child: active
                      ? Icon(Icons.play_arrow_rounded, color: accent, size: 16)
                      : Text(
                          '$position',
                          style: TextStyle(
                            color: context.tones.dim,
                            fontSize: 12,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                ),
              );
              final song = InkWell(
                onTap: () {
                  final index = player.queue.indexOfRow(row);
                  if (index != null) player.selectQueueRow(index);
                },
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      row.title,
                      style: TextStyle(
                        color: active ? accent : context.tones.text,
                        fontSize: 13,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      showArtist ? row.artist : '',
                      style: TextStyle(
                        color: active
                            ? accent
                            : sameArtist
                            ? sameArtistAccent
                            : context.tones.dim,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              );
              final actions = <Widget>[
                if (!active && !player.shuffle)
                  ReorderableDragStartListener(
                    index: dragIndex,
                    child: Padding(
                      padding: EdgeInsets.all(8),
                      child: Icon(
                        Icons.reorder_rounded,
                        color: context.tones.dim,
                        size: 18,
                      ),
                    ),
                  ),
                IconButton(
                  icon: const Icon(Icons.remove_circle_outline_rounded),
                  tooltip: 'Remove from queue',
                  color: context.danger,
                  iconSize: 16,
                  onPressed: () => player.removeRow(row),
                ),
              ];
              // Give metadata the full width rather than breaking long titles
              // into just a few characters between the index and drag handle.
              if (box.maxWidth <
                  200 + MediaQuery.textScalerOf(context).scale(13) * 7) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    song,
                    Row(children: [number, const Spacer(), ...actions]),
                  ],
                );
              }
              return Row(
                children: [
                  number,
                  const SizedBox(width: 8),
                  Expanded(child: song),
                  ...actions,
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Auto-play divider in the queue list: where the recommendations start.
/// The Roadmap is reached from the List/Roadmap switch above.
class _AutoPlayHeader extends StatelessWidget {
  const _AutoPlayHeader({
    super.key,
    required this.autoplay,
    required this.pending,
  });

  final AutoPlay autoplay;
  final bool pending;

  @override
  Widget build(BuildContext context) {
    final cyan = Theme.of(context).colorScheme.primary;
    final label = anchorLabel(autoplay);
    final detail = pending
        ? 'finding similar songs…'
        : (label.isNotEmpty ? 'from $label' : 'similar songs');
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 12, 6, 6),
      child: Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Icon(Icons.all_inclusive_rounded, color: cyan, size: 14),
          const SizedBox(width: 6),
          Text(
            'AUTO-PLAY',
            style: TextStyle(
              color: cyan,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 6),
          Text(
            detail,
            style: TextStyle(color: context.tones.dim, fontSize: 12),
          ),
        ],
      ),
    );
  }
}

/// "Title — Artist" of the track the station is playing from, or "".
String anchorLabel(AutoPlay autoplay) {
  final path = autoplay.anchor;
  if (path.isEmpty) return '';
  for (final t in autoplay.player.queue.entries) {
    if (t.path == path) {
      final artist = t.data['artist_name']?.toString() ?? '';
      return artist.isNotEmpty ? '${t.title} — $artist' : t.title;
    }
  }
  final base = path.split('/').last;
  final dot = base.lastIndexOf('.');
  return dot > 0 ? base.substring(0, dot) : base;
}
