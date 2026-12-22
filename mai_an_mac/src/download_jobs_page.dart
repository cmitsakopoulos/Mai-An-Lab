import 'package:mai_an_core/download_jobs.dart';

/// Browser projection of a synced job. Its immutable requests, source paths,
/// and per-peer data stay in the catalogue.
Map<String, Object?> downloadJobPage(
  DownloadJob job,
  String deviceName, {
  bool resumed = false,
  bool waits = false,
}) {
  final items = job.progress.items;
  final done = items
      .where((item) => item.state == DownloadItemState.done)
      .length;
  final total = items.length;
  final bytes = items.fold(0, (sum, item) => sum + item.bytesReceived);
  final totalBytes = items.every((item) => item.bytesTotal != null)
      ? items.fold(0, (sum, item) => sum + item.bytesTotal!)
      : 0;
  final firstTitle = job.items.first.title.trim();
  final title = firstTitle.isEmpty ? 'Download' : firstTitle;
  final formats = <String>{
    for (final item in items)
      if (item.resultFormat case final format?) format,
  };
  final progress = job.progress;
  final phase = job.phase;
  final (line, tone) = switch (phase) {
    _ when waits && !phase.terminal => (
      'Waiting: low power is on for $deviceName'
          '${done > 0 ? ' — $done of $total done' : ''}',
      'waiting',
    ),
    DownloadJobPhase.queued => ('Queued on $deviceName', 'waiting'),
    DownloadJobPhase.waitingForHandover => (
      'Waiting for the phone to hand over to $deviceName',
      'waiting',
    ),
    DownloadJobPhase.transferring => (
      'Downloading on $deviceName — $done of $total',
      'working',
    ),
    DownloadJobPhase.pausedInUse => (
      progress.message ?? 'Paused on $deviceName',
      'waiting',
    ),
    DownloadJobPhase.done => (
      'Saved on $deviceName${formats.length == 1 ? ' · ${formats.single}' : ''}',
      'done',
    ),
    DownloadJobPhase.failed when job.waitsForResume && resumed => (
      'Resumed',
      'quiet',
    ),
    DownloadJobPhase.failed when job.waitsForResume => (
      progress.failureCode == 'kicked'
          ? 'Soulseek signed in elsewhere: this job is paused'
          : '${progress.message ?? 'Soulseek moved to another device'} · '
                'this job is paused',
      'problem',
    ),
    DownloadJobPhase.failed => (
      progress.message ??
          items
              .where((item) => item.message?.isNotEmpty == true)
              .firstOrNull
              ?.message ??
          '$deviceName couldn’t finish the download',
      'problem',
    ),
    DownloadJobPhase.cancelled => ('Stopped on $deviceName', 'quiet'),
  };
  final stopping = job.cancelRequested && !phase.terminal;
  return {
    'jobId': job.uid,
    'source': job.source,
    'title': total > 1 ? '$title and ${total - 1} more' : title,
    'onDevice': {'uid': job.targetDevice, 'name': deviceName},
    'phase': phase.wire,
    'done': done,
    'total': total,
    if (totalBytes > 0) 'percent': (bytes * 100 / totalBytes).round(),
    'cancelRequested': job.cancelRequested,
    'say': {
      'line': stopping ? 'Stop requested on $deviceName' : line,
      'tone': stopping ? 'waiting' : tone,
      if (!phase.terminal && !stopping) 'action': 'stop',
      if (!phase.terminal && !stopping) 'actionLabel': 'Stop',
      if (job.waitsForResume && !resumed) 'action': 'resume',
      if (job.waitsForResume && !resumed) 'actionLabel': 'Resume',
    },
  };
}
