import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;

import '../core/notify.dart';
import '../core/progress_notify.dart' show shortEta;
import '../data/library_repository.dart';
import '../sync/coming.dart';
import '../sync/sync_manager.dart';
import '../ui/media_row.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'grey_actions.dart';
import 'song_cover.dart';
import 'track_row.dart';

/// At the end of a song this phone lacks: an arrow to download it, a ring that
/// fills while it comes, a tick when it is here, and Try again when it
/// couldn't be fetched. Its height is the row's.
class ComingButton extends StatelessWidget {
  const ComingButton({
    super.key,
    required this.state,
    this.part,
    required this.onTap,
    this.height,
    this.quiet = false,
  });

  final ComingState? state;

  /// Its cover shows how far the song is ([ArrivingCover]): only what a tap
  /// does is left to say.
  final bool quiet;

  /// How much of it is here, 0 to 1, while it comes.
  final double? part;

  /// Null: the row takes the tap.
  final VoidCallback? onTap;

  /// Of the button; the row's own when null.
  final double? height;

  static const width = 44.0;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final still = MediaQuery.disableAnimationsOf(context);
    final (String label, Widget face) = switch (state) {
      ComingState.waiting || ComingState.now when quiet => (
        'Cancel download',
        onTap == null
            ? const SizedBox.shrink()
            : Icon(
                Icons.close_rounded,
                key: const ValueKey('stop'),
                size: 18,
                color: context.tones.dim,
              ),
      ),
      ComingState.came when quiet => ('Downloaded', const SizedBox.shrink()),
      null => (
        'Download',
        Icon(
          Icons.download_rounded,
          key: const ValueKey('get'),
          size: 20,
          color: context.tones.dim,
        ),
      ),
      ComingState.waiting || ComingState.now => (
        'Cancel download',
        _Ring(
          key: const ValueKey('ring'),
          part: state == ComingState.now ? math.max(part ?? 0, .04) : 0,
          color: accent,
          track: context.tones.edge,
          now: state == ComingState.now,
        ),
      ),
      ComingState.came => (
        'Downloaded',
        Icon(
          Icons.check_circle_rounded,
          key: const ValueKey('came'),
          size: 22,
          color: context.success,
        ),
      ),
      ComingState.failed => (
        'Try again',
        Icon(
          Icons.refresh_rounded,
          key: const ValueKey('failed'),
          size: 22,
          color: context.danger,
        ),
      ),
    };
    // No tooltip: holding here holds the row.
    return Semantics(
      button: onTap != null,
      label: label,
      child: InkResponse(
        onTap: onTap,
        radius: 24,
        child: SizedBox(
          width: width,
          height: height ?? double.infinity,
          child: Align(
            alignment: Alignment.centerRight,
            child: AnimatedSwitcher(
              duration: still ? Duration.zero : Tokens.motionBase,
              switchInCurve: Curves.easeOutBack,
              switchOutCurve: Tokens.curveOut,
              transitionBuilder: (child, t) => ScaleTransition(
                scale: t,
                child: FadeTransition(opacity: t, child: child),
              ),
              child: face,
            ),
          ),
        ),
      ),
    );
  }
}

class _Ring extends StatelessWidget {
  const _Ring({
    super.key,
    required this.part,
    required this.color,
    required this.track,
    required this.now,
  });
  final double part;
  final Color color, track;
  final bool now;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: part),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Tokens.motionSlow,
    curve: Tokens.curveIn,
    builder: (context, part, child) =>
        CustomPaint(painter: _RingPainter(part, color, track), child: child),
    child: SizedBox.square(
      dimension: 22,
      child: Icon(
        Icons.arrow_downward_rounded,
        size: 12,
        color: now ? color : context.tones.dim,
      ),
    ),
  );
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.part, this.color, this.track);
  final double part;
  final Color color, track;

  @override
  void paint(Canvas canvas, Size size) {
    final at = Offset.zero & size;
    final pen = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.round;
    canvas.drawCircle(at.center, size.width / 2 - 1, pen..color = track);
    if (part <= 0) return;
    canvas.drawArc(
      at.deflate(1),
      -math.pi / 2,
      2 * math.pi * part,
      false,
      pen..color = color,
    );
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.part != part || old.color != color || old.track != track;
}

/// Tapping a [ComingButton]: downloads the song, cancels it, or tries again.
/// Null where a tap has nothing to do.
VoidCallback? comingTap(
  CompanionSyncManager? sync,
  Track t, {
  required void Function(String) say,
  BuildContext? ask,
}) {
  final uid = t.songUid, coming = sync?.coming;
  if (sync == null || coming == null || uid == null) return null;
  return switch (coming.of(uid)) {
    null =>
      t.canGet
          ? () => keepGrey(sync, [t], say: say, quiet: true, ask: ask)
          : null,
    // Every song comes under Mirror: there is no "not this one".
    ComingState.waiting ||
    ComingState.now => coming.all ? null : () => sync.stopComing([uid]),
    ComingState.failed => () => sync.resumeComing([uid]),
    ComingState.came => null,
  };
}

/// The songs coming to this phone, as one card: how far, which one, Cancel
/// and Try again; and under it [songs] that could come and don't yet, with one
/// button for all of them ([offer]). Each part unfolds when there is something
/// to say and folds away after.
class ComingCard extends StatelessWidget {
  const ComingCard({
    super.key,
    required this.sync,
    required this.songs,
    required this.say,
    this.offer = false,
    this.found = false,
    this.title,
    this.onOpen,
    this.listed = false,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 8),
  });

  final CompanionSyncManager sync;

  /// The songs this phone lacks, those the search left when [found].
  final List<Track> songs;
  final void Function(String) say;
  final bool offer, found;

  /// What the offer is called, in place of Download everything.
  final String? title;

  /// The songs are listed under it: it says how long, not which one.
  final bool listed;

  /// Opens the Downloads page.
  final VoidCallback? onOpen;
  final EdgeInsets margin;

  Future<void> _cancel() async {
    final gone = await sync.stopComing();
    if (gone.isEmpty) return;
    notify(
      'Library',
      gone.length == 1
          ? 'The download is cancelled.'
          : '${gone.length} downloads are cancelled.',
      undo: () => unawaited(sync.keepSongs(gone)),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([sync, sync.coming]),
    builder: (context, _) {
      final coming = sync.coming;
      final rest = <Track>[];
      var waiting = 0, failed = 0;
      Track? now;
      for (final t in songs) {
        switch (coming.of(t.songUid)) {
          case ComingState.now:
            now = t;
          case ComingState.waiting:
            waiting++;
          case ComingState.failed:
            failed++;
          case null when t.canGet && !coming.paused:
            rest.add(t);
          case _:
        }
      }
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Reveal(child: _way(context, coming, now, waiting)),
          Reveal(
            child: failed == 0
                ? null
                : _Card(
                    margin: margin,
                    color: context.danger,
                    icon: Icons.error_outline_rounded,
                    title: failed == 1
                        ? "1 song couldn't be downloaded"
                        : "$failed songs couldn't be downloaded",
                    detail: failed == 1
                        ? coming.failed.values.firstOrNull ?? ''
                        : 'The others go on without them',
                    onTap: onOpen,
                    action: ('Try again', () => sync.resumeComing()),
                  ),
          ),
          Reveal(child: !offer || rest.isEmpty ? null : _offer(context, rest)),
        ],
      );
    },
  );

  Widget? _way(
    BuildContext context,
    ComingSongs coming,
    Track? now,
    int waiting,
  ) {
    final accent = Theme.of(context).colorScheme.primary;
    if (coming.running) {
      return _Card(
        margin: margin,
        color: accent,
        icon: Icons.arrow_downward_rounded,
        title: 'Downloading ${coming.done + 1} of ${coming.total}',
        detail: !listed
            ? now?.title ?? ''
            : switch (coming.eta) {
                final s? => shortEta(s),
                null => 'Starting…',
              },
        fraction: coming.fraction ?? 0,
        onTap: onOpen,
        action: (coming.all ? 'Pause' : 'Cancel', _cancel),
      );
    }
    if (coming.full) {
      return _Card(
        margin: margin,
        color: context.warning,
        icon: Icons.sd_storage_rounded,
        title: 'This phone is full',
        detail: waiting == 1
            ? 'Make some room for 1 more song'
            : 'Make some room for $waiting more songs',
        onTap: onOpen,
        action: ('Try again', () => sync.resumeComing()),
      );
    }
    if (coming.paused) {
      return _Card(
        margin: margin,
        color: context.tones.dim,
        icon: Icons.pause_rounded,
        title: 'Downloads are paused',
        detail: songs.length == 1
            ? '1 song is not on this phone'
            : '${songs.length} songs are not on this phone',
        action: ('Go on', () => sync.resumeComing()),
      );
    }
    if (waiting == 0) return null;
    return _Card(
      margin: margin,
      color: accent,
      icon: Icons.schedule_rounded,
      title: waiting == 1 ? '1 song is waiting' : '$waiting songs are waiting',
      detail: switch (sync.keepWhen) {
        KeepWhen.inReach => 'Until ${sync.macName('the computer')} is in reach',
        KeepWhen.freePath => 'Until this phone is on Wi-Fi or the cable',
        KeepWhen.now => 'Starting soon',
      },
      onTap: onOpen,
      action: coming.all ? null : ('Cancel', _cancel),
    );
  }

  Widget _offer(BuildContext context, List<Track> rest) {
    final format = sync.keepHere.format, bytes = bytesHere(rest, format);
    final matters = qualityMatters(rest);
    final known = sync.keepHere.qualityPicked || !matters;
    return _Card(
      margin: margin,
      color: Theme.of(context).colorScheme.primary,
      icon: Icons.cloud_download_outlined,
      title: title != null
          ? title!
          : found
          ? 'Download what you found'
          : rest.length == songs.length
          ? 'Download everything'
          : 'Download the rest',
      detail: [
        rest.length == 1 ? '1 song' : '${rest.length} songs',
        // Until a quality was picked nobody knows how large they come: the
        // question that Download asks says it for each.
        if (known && bytes > 0) sizeLabel(bytes),
        if (known && format != FormatProfile.original) format.shortLabel,
      ].join(' · '),
      onTap: known && matters
          ? () => unawaited(pickQuality(context, sync, rest))
          : null,
      filled: true,
      action: (
        'Download',
        () => unawaited(
          keepGrey(sync, rest, say: say, quiet: true, ask: context),
        ),
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({
    required this.margin,
    required this.color,
    required this.icon,
    required this.title,
    required this.detail,
    this.fraction,
    this.filled = false,
    this.onTap,
    this.action,
  });

  final EdgeInsets margin;
  final Color color;
  final IconData icon;
  final String title, detail;
  final double? fraction;
  final bool filled;
  final VoidCallback? onTap;
  final (String, VoidCallback)? action;

  @override
  Widget build(BuildContext context) {
    final tones = context.tones;
    final still = MediaQuery.disableAnimationsOf(context);
    final fast = still ? Duration.zero : Tokens.motionFast;
    return Padding(
      padding: margin,
      child: Material(
        color: Color.alphaBlend(color.withValues(alpha: .10), tones.surface),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
          side: BorderSide(color: tones.tintEdge(color)),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                child: Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: color.withValues(alpha: .18),
                        borderRadius: BorderRadius.circular(
                          Tokens.tileRadius(36),
                        ),
                      ),
                      child: AnimatedSwitcher(
                        duration: fast,
                        child: Icon(
                          icon,
                          key: ValueKey(icon),
                          size: 20,
                          color: color,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: tones.text,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                              fontFeatures: const [
                                FontFeature.tabularFigures(),
                              ],
                            ),
                          ),
                          if (detail.isNotEmpty)
                            // One song's name gives way to the next.
                            AnimatedSwitcher(
                              duration: fast,
                              layoutBuilder: (now, before) => Stack(
                                alignment: Alignment.centerLeft,
                                children: [...before, ?now],
                              ),
                              child: Text(
                                detail,
                                key: ValueKey(detail),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: tones.dim,
                                  fontSize: 12,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (action case (final label, final run)) ...[
                      const SizedBox(width: 8),
                      filled
                          ? FilledButton(
                              onPressed: run,
                              style: FilledButton.styleFrom(
                                backgroundColor: color,
                                foregroundColor: Tokens.onAccent(color),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                ),
                              ),
                              child: Text(label),
                            )
                          : TextButton(
                              onPressed: run,
                              style: TextButton.styleFrom(
                                foregroundColor: tones.text,
                              ),
                              child: Text(label),
                            ),
                    ],
                  ],
                ),
              ),
              if (fraction case final f?)
                TweenAnimationBuilder<double>(
                  tween: Tween(end: f),
                  duration: still ? Duration.zero : Tokens.motionSlow,
                  curve: Tokens.curveIn,
                  builder: (context, f, _) => LinearProgressIndicator(
                    value: f,
                    minHeight: 3,
                    color: color,
                    backgroundColor: color.withValues(alpha: .15),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The cover of a song on its way: grey while it waits, its colours rise as
/// the song comes, and a tick when it is here.
class ArrivingCover extends StatelessWidget {
  const ArrivingCover({
    super.key,
    required this.track,
    required this.state,
    this.part = 0,
  });

  final Track track;
  final ComingState? state;

  /// How much of it is here, 0 to 1.
  final double part;

  static const size = 46.0;

  static const _grey = ColorFilter.matrix([
    .2126, .7152, .0722, 0, 0, //
    .2126, .7152, .0722, 0, 0,
    .2126, .7152, .0722, 0, 0,
    0, 0, 0, .4, 0,
  ]);

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    final came = state == ComingState.came;
    final cover = SongCover(
      path: track.path,
      artist: track.artist,
      album: track.album,
      size: size,
    );
    return SizedBox.square(
      dimension: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColorFiltered(colorFilter: _grey, child: cover),
          TweenAnimationBuilder<double>(
            tween: Tween(end: came ? 1 : part.clamp(0, 1)),
            duration: still ? Duration.zero : Tokens.motionSlow,
            curve: Tokens.curveIn,
            builder: (context, part, child) =>
                ClipRect(clipper: _Risen(part), child: child),
            child: cover,
          ),
          AnimatedOpacity(
            opacity: came ? 1 : 0,
            duration: still ? Duration.zero : Tokens.motionBase,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: Colors.black.withValues(alpha: .5),
                borderRadius: BorderRadius.circular(Tokens.tileRadius(size)),
              ),
              child: AnimatedScale(
                scale: came ? 1 : .5,
                duration: still ? Duration.zero : Tokens.motionSlow,
                curve: Curves.easeOutBack,
                child: const Icon(
                  Icons.check_rounded,
                  size: 24,
                  color: Tokens.accentGreen,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The lowest [part] of the box.
class _Risen extends CustomClipper<Rect> {
  const _Risen(this.part);
  final double part;

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(0, size.height * (1 - part), size.width, size.height);

  @override
  bool shouldReclip(_Risen old) => old.part != part;
}

/// One song on its way, on the Downloads page: its cover, its name, where it comes from
/// or why it didn't, and its [ComingButton].
class ComingRow extends StatelessWidget {
  const ComingRow({
    super.key,
    required this.sync,
    required this.track,
    required this.say,
  });
  final CompanionSyncManager sync;
  final Track track;
  final void Function(String) say;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sync.coming,
    builder: (context, _) {
      final coming = sync.coming, uid = track.songUid;
      final state = coming.of(uid);
      return SizedBox(
        height: MediaRow.heightFor(context, look: RowLook.search),
        child: MediaRow(
          look: RowLook.search,
          badge: track.formatBadge,
          leading: ArrivingCover(
            track: track,
            state: state,
            part: state == ComingState.now ? coming.part ?? 0 : 0,
          ),
          title: track.title,
          subtitle: coming.failed[uid] ?? TrackRow.placeSubtitle(track),
          trailing: ComingButton(
            state: state,
            quiet: true,
            onTap: comingTap(sync, track, say: say, ask: context),
          ),
        ),
      );
    },
  );
}

/// Downloads all of an album at once: an arrow while songs of it are missing,
/// a ring that fills as they come (a tap cancels), a tick when the last one
/// is here. Gone when there is nothing to do.
class ComingAll extends StatelessWidget {
  const ComingAll({
    super.key,
    required this.sync,
    required this.songs,
    required this.total,
    required this.say,
  });

  final CompanionSyncManager sync;

  /// Those this phone lacks, of [total].
  final List<Track> songs;
  final int total;
  final void Function(String) say;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: sync.coming,
    builder: (context, _) {
      final coming = sync.coming;
      final wanted = <String>[], failed = <String>[];
      var came = 0, can = false;
      var part = 0.0;
      for (final t in songs) {
        final uid = t.songUid;
        switch (coming.of(uid)) {
          case ComingState.now:
            wanted.add(uid!);
            part = coming.part ?? 0;
          case ComingState.waiting:
            wanted.add(uid!);
          case ComingState.failed:
            failed.add(uid!);
          case ComingState.came:
            came++;
          case null:
            can |= t.canGet;
        }
      }
      final (ComingState? state, VoidCallback? tap) = wanted.isNotEmpty
          ? (
              ComingState.now,
              coming.all ? null : () => unawaited(sync.stopComing(wanted)),
            )
          : failed.isNotEmpty
          ? (ComingState.failed, () => unawaited(sync.resumeComing(failed)))
          : can
          ? (
              null,
              () => unawaited(
                keepGrey(sync, songs, say: say, quiet: true, ask: context),
              ),
            )
          : (ComingState.came, null);
      if (state == ComingState.came && came == 0) {
        return const SizedBox.shrink();
      }
      return ComingButton(
        state: state,
        part: total == 0 ? 0 : (total - songs.length + came + part) / total,
        height: 44,
        onTap: tap,
      );
    },
  );
}
