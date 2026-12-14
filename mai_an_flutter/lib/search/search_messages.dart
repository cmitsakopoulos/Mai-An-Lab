import 'package:mai_an_core/soulseek/messages.dart';

import '../downloads/download_queue.dart';

export 'package:mai_an_core/soulseek/messages.dart';

/// The phone's own line: its Qobuz/Deezer jobs. The rest moved to
/// mai_an_core in 5.2 F8.
/// A Qobuz/Deezer download's line and action (M4): the same words in the
/// downloads list, the notification and on the Companion page.
SearchMessage jobMessage(DownloadJob j) {
  final detail = j.detail.trim();
  final status = j.status.trim();
  switch (j.state) {
    case JobState.queued:
      return const SearchMessage(
        'Waiting to start',
        MessageTone.waiting,
        MessageAction.stop,
      );
    case JobState.downloading:
      final line = [
        if (status.isNotEmpty) status else 'Downloading',
        if (detail.isNotEmpty) detail,
      ].join(' · ');
      return SearchMessage(line, MessageTone.working, MessageAction.stop);
    case JobState.done:
      return SearchMessage(
        j.qualityLabel.isEmpty ? 'Saved' : 'Saved · ${j.qualityLabel}',
        MessageTone.done,
      );
    case JobState.failed:
      final why = detail.isNotEmpty ? detail : status;
      return SearchMessage(
        why.isEmpty || why == 'Failed'
            ? "Couldn't download it"
            : "Couldn't download it: $why",
        MessageTone.problem,
        MessageAction.getAgain,
      );
    case JobState.cancelled:
      return const SearchMessage(
        'Stopped',
        MessageTone.quiet,
        MessageAction.getAgain,
      );
  }
}
