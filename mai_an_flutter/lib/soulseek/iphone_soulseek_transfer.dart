import 'dart:io';

import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../library/library_controller.dart';
import 'soulseek_models.dart';
import 'iphone_file_destination.dart';
import 'soulseek_session.dart';
import 'soulseek_ui.dart';

void setAskBeforeSoulseekDownload(
  BuildContext context,
  SoulseekSession session,
  bool ask,
) {
  try {
    session.setAskBeforeDownloading(ask);
  } on FileSystemException {
    notify(
      'Soulseek',
      'Could not save this download setting.',
      kind: NoticeKind.problem,
    );
  }
}

Future<bool> confirmSoulseekDownload(
  BuildContext context,
  SoulseekSession session,
  List<SoulseekFile> files,
  String peers,
) async {
  if (!session.askBeforeDownloading) return true;
  var dontAskAgain = false;
  final name = files.length == 1
      ? files.single.basename
      : '${files.length} files';
  return await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Download from Soulseek?'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Confirm you have permission to download $name from $peers.',
              ),
              if (files.length == 1) ...[
                const SizedBox(height: 12),
                SelectableText(files.single.filename),
                Text('${files.single.size} bytes'),
              ],
              StatefulBuilder(
                builder: (context, setState) => CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: const Text('Don’t ask again'),
                  value: dontAskAgain,
                  onChanged: (checked) =>
                      setState(() => dontAskAgain = checked == true),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (dontAskAgain) {
                  setAskBeforeSoulseekDownload(ctx, session, false);
                }
                Navigator.pop(ctx, true);
              },
              child: const Text('Download'),
            ),
          ],
        ),
      ) ??
      false;
}

/// Only offer playback once the imported file is present in the library.
class IPhoneSoulseekTransfers extends StatelessWidget {
  const IPhoneSoulseekTransfers({
    super.key,
    required this.session,
    required this.library,
    required this.play,
  });
  final SoulseekSession session;
  final LibraryController library;
  final ValueChanged<String> play;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([session, library]),
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResumeDirectDownloads(session: session),
        for (final t in session.transfers.take(5))
          ListTile(
            title: Text(
              t.file.basename,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            trailing: t.state == TransferState.paused
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TextButton(
                        onPressed:
                            session.connectedRoute != null &&
                                (session.iphoneMode ==
                                        IPhoneSoulseekMode.direct ||
                                    session.activeCount +
                                            session.waitingCount ==
                                        0)
                            ? () => session.resume(t)
                            : null,
                        child: Text(
                          session.iphoneMode == IPhoneSoulseekMode.companion
                              ? 'Retry'
                              : 'Resume',
                        ),
                      ),
                      IconButton(
                        tooltip: 'Cancel download',
                        icon: const Icon(Icons.close),
                        onPressed: () => session.cancel(t),
                      ),
                    ],
                  )
                : !t.state.isFinished && t.state != TransferState.paused
                ? IconButton(
                    tooltip: 'Cancel download',
                    icon: const Icon(Icons.close),
                    onPressed: () => session.cancel(t),
                  )
                : null,
            subtitle: t.state == TransferState.completed
                ? indexesSoulseekFile(t.file) &&
                          library.allTracks.any(
                            (track) => track.path == t.localPath,
                          )
                      ? TextButton.icon(
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('Play imported track'),
                          onPressed: () => play(t.localPath!),
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              indexesSoulseekFile(t.file)
                                  ? (t.message ?? 'Indexing in Music…')
                                  : 'Saved in Files · Mai An / Downloads',
                            ),
                            TextButton.icon(
                              onPressed: t.localPath == null
                                  ? null
                                  : () async {
                                      try {
                                        await shareSavedFile(t.localPath!);
                                      } catch (_) {
                                        notify(
                                          'Soulseek',
                                          'Could not open the saved file.',
                                          kind: NoticeKind.problem,
                                        );
                                      }
                                    },
                              icon: const Icon(Icons.ios_share),
                              label: const Text('Share or save file'),
                            ),
                          ],
                        )
                : t.state == TransferState.transferring
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      LinearProgressIndicator(value: t.progress),
                      Text('${t.bytes} / ${t.file.size} bytes'),
                      if (t.message != null) Text(t.message!),
                    ],
                  )
                : Text(
                    t.message ??
                        (t.state == TransferState.queuedRemotely
                            ? 'Queued by ${t.username}'
                            : t.state.name),
                  ),
          ),
        if (session.transfers.length > 5)
          TextButton(
            onPressed: () => showSoulseekSheet(context, session),
            child: Text('View all ${session.transfers.length} downloads'),
          ),
      ],
    ),
  );
}
