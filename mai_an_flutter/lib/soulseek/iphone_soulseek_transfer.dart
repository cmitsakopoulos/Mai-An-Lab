import 'dart:io';

import 'package:flutter/material.dart';

import 'package:mai_an_core/formats.dart';
import 'package:mai_an_core/soulseek/messages.dart' show transferSize;
import '../downloads/quality_selector.dart';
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
                Text(transferSize(files.single.size)),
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

/// Use the same quality sheet as regular Search, retaining the original
/// session and selected file while the confirmation and picker are open.
Future<void> downloadIPhoneResult(
  BuildContext context,
  SoulseekSession session,
  Map<String, Object?> item,
  String? defaultQuality,
) async {
  final file = item['slsk_file'] as SoulseekFile;
  final peer = item['username'] as String;
  final route = session.connectedRoute;
  if (route == null ||
      !await confirmSoulseekDownload(context, session, [file], peer) ||
      !context.mounted ||
      route != session.connectedRoute) {
    return;
  }
  Future<void> submit([String? tier]) async {
    if (!context.mounted || route != session.connectedRoute) return;
    try {
      await session.download(
        peer,
        file,
        requestedTier: FormatProfile.tryParseTier(tier),
      );
    } catch (error) {
      if (context.mounted) notifyText('Soulseek', 'Download ended: $error');
    }
  }

  if (!indexesSoulseekFile(file)) return submit();
  await showQualitySelectorBatch(
    context,
    records: [
      {...item, 'source': 'soulseek'},
    ],
    defaultQuality: defaultQuality,
    queue: null,
    submit: submit,
    onSnack: (message, {icon}) => notifyText('Soulseek', message),
  );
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
    listenable: Listenable.merge([session.listenable, library]),
    builder: (context, _) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ResumeDirectDownloads(session: session),
        for (final t in session.transfers.take(5))
          if (t.hasOriginal ||
              t.switchingPeer ||
              t.state == TransferState.failed ||
              (t.state.isWaiting && t.queueState != 'pending'))
            SoulseekDownloadRow(transfer: t, session: session)
          else
            ListTile(
              title: Text(
                t.file.basename,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              trailing:
                  t.state == TransferState.paused &&
                      session.iphoneMode == IPhoneSoulseekMode.companion
                  ? Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        TextButton(
                          onPressed:
                              session.connectedRoute != null &&
                                  session.activeCount + session.waitingCount ==
                                      0
                              ? () => session.resume(t)
                              : null,
                          child: const Text('Retry'),
                        ),
                        IconButton(
                          tooltip: 'Cancel download',
                          icon: const Icon(Icons.close),
                          onPressed: () => session.cancel(t),
                        ),
                      ],
                    )
                  : !t.state.isFinished &&
                        (t.state != TransferState.paused ||
                            session.connectedRoute != null)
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
                        LinearProgressIndicator(
                          value: t.file.size > 0 ? t.progress : null,
                        ),
                        Text(
                          t.bytes <= 0
                              ? 'Starting download…'
                              : t.file.size > 0
                              ? '${transferSize(t.bytes)} of ${transferSize(t.file.size)}'
                              : '${transferSize(t.bytes)} received',
                        ),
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
