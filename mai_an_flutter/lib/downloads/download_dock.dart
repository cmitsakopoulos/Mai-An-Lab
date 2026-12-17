import 'dart:io';
import 'package:flutter/material.dart';
import '../player/ui/artwork.dart';
import '../ui/dock_material.dart';
import '../soulseek/soulseek_models.dart' show TransferState;
import 'package:mai_an_core/download_jobs.dart' as remote;

import '../search/search_messages.dart';
import '../ui/tokens.dart';
import 'download_queue.dart';

/// Row widgets for the Downloads page (live on-phone queue + remote household
/// jobs). Both read the same [DownloadQueue], so they stay in sync.

(IconData, Color) _stateVisual(BuildContext context, JobState s, Color cyan) =>
    switch (s) {
      JobState.queued => (Icons.schedule_rounded, context.tones.dim),
      JobState.downloading => (Icons.arrow_circle_down_rounded, cyan),
      JobState.done => (Icons.check_circle_rounded, context.success),
      JobState.failed => (Icons.error_rounded, context.danger),
      JobState.cancelled => (Icons.remove_circle_rounded, context.tones.dim),
    };

double? _fraction(double pct) => pct >= 0 ? pct / 100 : null;

/// One summary for the dock and Downloads. Keep
/// failed and stopped jobs distinct from successful saves. In particular
/// an interrupted catalogue job is stored as failed with a recovery receipt.
class DownloadSummary {
  int queued = 0,
      downloading = 0,
      paused = 0,
      failed = 0,
      saved = 0,
      stopped = 0;

  // Queued work keeps the shortcut lit, but has no transfer progress yet.
  int get active => queued + downloading;

  DownloadSummary.of(DownloadQueue queue) {
    for (final job in queue.jobs) {
      switch (job.state) {
        case JobState.queued:
          queued++;
        case JobState.downloading:
          downloading++;
        case JobState.done:
          saved++;
        case JobState.cancelled:
          stopped++;
        case JobState.failed:
          if (job.status == 'Paused' || job.status == 'Unfinished') {
            paused++;
          } else {
            failed++;
          }
      }
    }
    for (final t in queue.soulseek?.transfers ?? const []) {
      switch (t.state) {
        case TransferState.paused:
          paused++;
        case TransferState.failed:
          failed++;
        case TransferState.cancelled:
          stopped++;
        case TransferState.completed:
          saved++;
        case TransferState.requested || TransferState.queuedRemotely:
          queued++;
        case TransferState.transferring:
          downloading++;
      }
    }
    for (final j in queue.household?.jobs ?? const <remote.DownloadJob>[]) {
      switch (j.phase) {
        case remote.DownloadJobPhase.pausedInUse:
          paused++;
        case remote.DownloadJobPhase.failed:
          failed++;
        case remote.DownloadJobPhase.cancelled:
          stopped++;
        case remote.DownloadJobPhase.done:
          saved++;
        case remote.DownloadJobPhase.queued ||
            remote.DownloadJobPhase.waitingForHandover:
          queued++;
        case remote.DownloadJobPhase.transferring:
          downloading++;
      }
    }
  }

  bool get needsAttention => failed + paused > 0;

  String get activeLabel => [
    if (downloading > 0) '$downloading downloading',
    if (queued > 0) '$queued queued',
  ].join(' · ');

  String get label {
    final parts = [
      if (active > 0) activeLabel,
      if (paused > 0) '$paused paused',
      if (failed > 0) '$failed failed',
      if (saved > 0) '$saved finished',
      if (stopped > 0) '$stopped stopped',
    ];
    return parts.isEmpty ? 'Nothing queued' : parts.join(' · ');
  }
}

class DownloadJobRow extends StatelessWidget {
  const DownloadJobRow({
    super.key,
    required this.job,
    required this.queue,
    required this.onSnack,
  });

  final DownloadJob job;
  final DownloadQueue queue;
  final void Function(String text) onSnack;

  @override
  Widget build(BuildContext context) {
    if (context.isIPhone) return _iPhoneRow(context);
    final cyan = Theme.of(context).colorScheme.primary;
    final tones = context.tones;
    final state = job.state;
    final (icon, tint) = _stateVisual(context, state, cyan);
    final downloading = state == JobState.downloading;
    final accent = context.source(job.source);
    final thumb = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: tones.surface2,
        borderRadius: BorderRadius.circular(Tokens.radiusThumb),
        border: Border.all(color: tones.edge),
      ),
      clipBehavior: Clip.antiAlias,
      child: job.image.startsWith('http')
          ? Image.network(
              job.image,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Icon(icon, color: tint, size: 22),
            )
          : Icon(icon, color: tint, size: 22),
    );
    Widget badge(String text, Color color, double alpha) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: alpha),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 9,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    // The same line as the notification and the Companion page (M4).
    final statusLine = jobMessage(job).line;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: downloading ? tint.withValues(alpha: 0.10) : tones.surface,
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(
          color: downloading ? tones.tintEdge(tint) : tones.edge,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              thumb,
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      job.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tones.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            job.artist,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: tones.dim, fontSize: 12),
                          ),
                        ),
                        const SizedBox(width: 6),
                        badge(job.source.toUpperCase(), accent, 0.15),
                        const SizedBox(width: 5),
                        badge(job.qualityLabel, tones.dim, 0.12),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      statusLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: tint,
                        fontSize: 10.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 2),
              if (state == JobState.failed || state == JobState.cancelled)
                IconButton(
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  color: cyan,
                  tooltip: 'Retry',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                  onPressed: () => queue.retry(job.id),
                ),
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                color: tones.dim,
                tooltip: state.terminal ? 'Dismiss' : 'Cancel',
                visualDensity: VisualDensity.compact,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
                onPressed: () => queue.remove(job.id),
              ),
            ],
          ),
          if (downloading) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: _fraction(job.percent),
                color: tint,
                backgroundColor: tones.surface2,
                minHeight: 3,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _iPhoneRow(BuildContext context) {
    final cyan = Theme.of(context).colorScheme.primary;
    final state = job.state;
    final large = MediaQuery.textScalerOf(context).scale(14) > 18;
    final (icon, statusColor) = _stateVisual(context, state, cyan);
    final tint = DockMaterial.legible(
      statusColor,
      context.tones.surface2,
      min: state == JobState.failed ? 7 : 4.5,
      ink: context.tones.text,
    );
    final downloading = state == JobState.downloading;
    final accent = context.source(job.source);
    final thumb = Container(
      width: 44,
      height: 44,
      decoration: BoxDecoration(
        color: context.tones.surface2,
        borderRadius: BorderRadius.circular(Tokens.radiusThumb),
        border: Border.all(color: context.tones.edge),
      ),
      clipBehavior: Clip.antiAlias,
      // Mac transfers carry no artwork URL; remote art comes with the
      // sources (phase 6).
      child:
          job.image.startsWith('http') &&
              !(Platform.isIOS && Artwork.needsProviderRoute(job.image))
          ? Image.network(
              job.image,
              fit: BoxFit.cover,
              errorBuilder: (_, _, _) => Icon(icon, color: tint, size: 22),
            )
          : Icon(icon, color: tint, size: 22),
    );
    Widget badge(String text, Color color, double alpha) => Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        color: color.withValues(alpha: alpha),
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: DockMaterial.legible(
            color,
            Color.alphaBlend(
              color.withValues(alpha: alpha),
              context.tones.surface2,
            ),
            min: 4.5,
            ink: context.tones.text,
          ),
          fontSize: 11,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    // The same line as the notification and the Companion page (M4).
    final statusLine =
        state == JobState.failed &&
            (job.status == 'Paused' || job.status == 'Unfinished')
        ? [job.status, if (job.detail.isNotEmpty) job.detail].join(' · ')
        : jobMessage(job).line;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      decoration: BoxDecoration(
        color: downloading
            ? tint.withValues(alpha: 0.10)
            : context.tones.surface2,
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(
          color: downloading
              ? context.tones.tintEdge(tint)
              : context.tones.edge,
        ),
      ),
      child: Column(
        children: [
          Row(
            children: [
              if (!large) ...[thumb, const SizedBox(width: 10)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      job.title,
                      maxLines: large ? 3 : 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    if (job.artist.isNotEmpty)
                      Text(
                        job.artist,
                        maxLines: large ? 2 : 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.dimOnTint,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
              ),
              if (state == JobState.failed || state == JobState.cancelled)
                IconButton(
                  icon: const Icon(Icons.refresh_rounded),
                  color: cyan,
                  iconSize: 18,
                  tooltip: 'Retry',
                  onPressed: () => queue.retry(job.id),
                ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                color: context.tones.dimOnTint,
                iconSize: 18,
                tooltip: state.terminal ? 'Dismiss' : 'Cancel',
                onPressed: () => queue.remove(job.id),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Align(
            alignment: Alignment.centerLeft,
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                badge(job.source.toUpperCase(), accent, .15),
                if (job.qualityLabel.isNotEmpty && state != JobState.done)
                  badge(job.qualityLabel, context.tones.dimOnTint, .10),
                Text(
                  statusLine,
                  style: TextStyle(
                    color: tint,
                    fontSize: 13,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ),
          ),
          if (downloading) const SizedBox(height: 6),
          if (downloading)
            LinearProgressIndicator(
              value: _fraction(job.percent),
              color: tint,
              backgroundColor: context.tones.surface2,
              minHeight: 3,
            )
          else
            const SizedBox(height: 3),
        ],
      ),
    );
  }
}

class RemoteDownloadJobRow extends StatelessWidget {
  const RemoteDownloadJobRow(this.queue, this.job, {super.key});
  final DownloadQueue queue;
  final remote.DownloadJob job;

  Future<void> _local(BuildContext context) async {
    try {
      await queue.runAddressedHere(job.uid);
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Couldn’t start the download on this phone. $e'),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final household = queue.household!;
    final tones = context.tones;
    final accent = Theme.of(context).colorScheme.primary;
    final failed = job.phase == remote.DownloadJobPhase.failed;
    final transferring = job.phase == remote.DownloadJobPhase.transferring;
    final srcColor = context.source(job.source);
    final tint = failed ? context.warning : (transferring ? accent : tones.dim);
    final total = job.items.length;
    final done = job.progress.items
        .where((i) => i.state == remote.DownloadItemState.done)
        .length;
    final fraction = transferring && total > 0
        ? (done / total).clamp(0.0, 1.0)
        : null;

    final actions = <Widget>[
      if (job.requestedBy == household.self && job.otherPeerFiles().isNotEmpty)
        TextButton(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          ),
          onPressed: () async {
            try {
              await household.tryOtherPeer(job.uid);
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(
                    content: Text(
                      'Queued on ${household.name(job.targetDevice)}.',
                    ),
                  ),
                );
              }
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text('$e')));
              }
            }
          },
          child: const Text('Try someone else'),
        ),
      if ((failed || household.waiting(job)) &&
          job.source != 'library' &&
          job.requestedBy == household.self)
        if (queue.localDownloadBlock(job.source) case final String why)
          Text(why)
        else
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            ),
            onPressed: () => _local(context),
            child: const Text('Download on this phone instead'),
          ),
      if (job.phase == remote.DownloadJobPhase.pausedInUse &&
          job.requestedBy == household.self &&
          !job.cancelRequested)
        TextButton(
          style: TextButton.styleFrom(
            visualDensity: VisualDensity.compact,
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          ),
          onPressed: () async {
            try {
              await household.resume(job);
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(
                  context,
                ).showSnackBar(SnackBar(content: Text('$e')));
              }
            }
          },
          child: const Text('Hand back to computer'),
        ),
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: failed
            ? context.warning.withValues(alpha: 0.08)
            : (transferring ? accent.withValues(alpha: 0.08) : tones.surface),
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(
          color: failed
              ? tones.tintEdge(context.warning)
              : (transferring ? tones.tintEdge(accent) : tones.edge),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                failed ? Icons.error_outline_rounded : Icons.devices_rounded,
                size: 20,
                color: tint,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            job.items.first.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: tones.text,
                              fontSize: 14,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1,
                          ),
                          decoration: BoxDecoration(
                            color: srcColor.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(4),
                          ),
                          child: Text(
                            job.source.toUpperCase(),
                            style: TextStyle(
                              color: srcColor,
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      household.line(job),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: failed ? context.warning : tones.dim,
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              if (!job.phase.terminal && !job.cancelRequested) ...[
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Stop',
                  icon: const Icon(Icons.stop_rounded, size: 19),
                  color: tones.dim,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                  onPressed: () => household.stop(job.uid),
                ),
              ],
            ],
          ),
          if (transferring) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: fraction,
                color: accent,
                backgroundColor: tones.surface2,
                minHeight: 3,
              ),
            ),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: 4),
            Wrap(spacing: 4, runSpacing: 2, children: actions),
          ],
        ],
      ),
    );
  }
}
