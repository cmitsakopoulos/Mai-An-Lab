import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../data/library_repository.dart';
import '../player/player_controller.dart';
import '../sync/coming.dart';
import '../ui/sweep_select.dart';
import 'coming_ui.dart';
import 'selection.dart';
import 'track_row.dart';

/// A song in the Library's lists: a [TrackRow] that watches the player and
/// the selection by itself, and redraws only when its own song starts,
/// pauses or stops playing, or is ticked. The list around it needn't be built again.
class LiveTrackRow extends StatefulWidget {
  const LiveTrackRow({
    super.key,
    required this.track,
    required this.player,
    required this.selection,
    required this.onPlay,
    required this.onMenu,
    this.coming,
    this.onComing,
    this.offers = false,
    this.id,
    this.depth = 0,
    this.inAlbum = false,
  });

  /// What the list knows the row by ([SweepRow.id]); the song, when it is in
  /// the list once.
  final Object? id;
  final Track track;
  final ValueListenable<PlayerController?> player;
  final SelectionController selection;

  /// A tap on the song, and holding it.
  final VoidCallback onPlay, onMenu;

  /// The songs on their way here, for one this phone lacks, and what a tap
  /// on its download button does now.
  final ComingSongs? coming;
  final VoidCallback? Function(Track t)? onComing;

  /// A song this phone streams ends in a button to download it, where the
  /// list is of what to download. Else only one on its way shows how far.
  final bool offers;

  final int depth;
  final bool inAlbum;

  @override
  State<LiveTrackRow> createState() => _LiveTrackRowState();
}

class _LiveTrackRowState extends State<LiveTrackRow> {
  PlayerController? _player;
  late (bool playing, bool moves, bool? ticked, ComingState?, double?) _shown;

  @override
  void initState() {
    super.initState();
    _listen(widget);
    _shown = _now();
  }

  @override
  void didUpdateWidget(LiveTrackRow old) {
    super.didUpdateWidget(old);
    if (old.player != widget.player ||
        old.selection != widget.selection ||
        old.coming != widget.coming ||
        old.track.onPhone != widget.track.onPhone) {
      _leave(old);
      _listen(widget);
    }
    _shown = _now();
  }

  @override
  void dispose() {
    _leave(widget);
    super.dispose();
  }

  void _listen(LiveTrackRow w) {
    w.selection.addListener(_look);
    if (!w.track.onPhone) w.coming?.addListener(_look);
    w.player.addListener(_changePlayer);
    _player = w.player.value?..addListener(_look);
  }

  void _leave(LiveTrackRow w) {
    w.selection.removeListener(_look);
    w.coming?.removeListener(_look);
    w.player.removeListener(_changePlayer);
    _player?.removeListener(_look);
  }

  /// The player starts a moment after the app does.
  void _changePlayer() {
    _player?.removeListener(_look);
    _player = widget.player.value?..addListener(_look);
    _look();
  }

  void _look() {
    final now = _now();
    if (now != _shown) setState(() => _shown = now);
  }

  (bool, bool, bool?, ComingState?, double?) _now() {
    final t = widget.track, p = _player, s = widget.selection;
    final playing =
        p != null &&
        !p.stopped &&
        t.playPath.isNotEmpty &&
        p.nowPlaying?.path == t.playPath;
    final coming = t.onPhone ? null : widget.coming?.of(t.songUid);
    return (
      playing,
      playing && p.playing,
      s.active ? s.contains(SelectionController.keyOf(t)) : null,
      coming,
      coming == ComingState.now ? widget.coming!.part : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.track;
    final (playing, moves, ticked, coming, part) = _shown;
    return SweepRow(
      id: widget.id ?? SelectionController.keyOf(t),
      onHold: widget.onMenu,
      picked: ticked ?? false,
      builder: (context, onLongPress) => TrackRow(
        track: t,
        depth: widget.depth,
        inAlbum: widget.inAlbum,
        playing: playing,
        moves: moves,
        selected: ticked,
        bright: coming != null,
        trailing:
            widget.coming != null &&
                !t.onPhone &&
                (coming != null || widget.offers && t.canGet)
            ? ComingButton(
                state: coming,
                part: part,
                onTap: ticked == null ? widget.onComing?.call(t) : null,
              )
            : null,
        onTap: ticked != null
            ? () => widget.selection.toggle(t)
            : widget.onPlay,
        onLongPress: onLongPress,
      ),
    );
  }
}
