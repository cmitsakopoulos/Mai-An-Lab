import 'dart:async';

import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'soulseek_chat_ui.dart';
import 'iphone_soulseek_account_dialog.dart';
import 'soulseek_legal.dart';
import 'soulseek_models.dart';
import 'soulseek_results.dart';
import 'soulseek_session.dart';

/// Soulseek's colour everywhere (source pill, dock pill, cards).
const kSoulseekColor = Color(0xFFFFD60A);

/// D4's in-app half: a small capsule in the dock, above every tab, for as
/// long as a session is up (and once after it ends, saying why, until
/// tapped). Compact on purpose so it doesn't sit over results: the controls
/// (Go offline, Stay online, transfers) live in the sheet it opens. No
/// animation: a looping one would redraw the screen the whole session.
class SoulseekDockPill extends StatelessWidget {
  const SoulseekDockPill({
    super.key,
    required this.session,
    this.grouped = true,
  });

  final SoulseekSession session;
  final bool grouped;

  static bool isVisible(SoulseekSession? s) =>
      s != null && (s.phase != SoulseekPhase.offline || s.endedUnseen);

  /// One or two words: what the session is doing right now.
  static String shortStatus(SoulseekSession s) {
    final parts = <String>[
      if (s.activeCount > 0) '${s.activeCount} downloading',
      if (s.uploadingCount > 0) '${s.uploadingCount} uploading',
    ];
    return switch (s.phase) {
      SoulseekPhase.offline => 'Went offline',
      SoulseekPhase.connecting => 'Connecting…',
      SoulseekPhase.draining => 'Finishing ${s.activeCount}',
      SoulseekPhase.online => parts.isEmpty ? 'Online' : parts.join(' · '),
    };
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        if (!isVisible(session)) return const SizedBox.shrink();
        final s = session;
        final ended = s.phase == SoulseekPhase.offline;
        final color = ended ? Tokens.dim : context.decor(kSoulseekColor);
        final unread = s.chat.badgeCount;
        return Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Center(
            child: Tooltip(
              message: ended
                  ? (s.note ?? 'Soulseek went offline')
                  : 'Soulseek: ${s.statusLine}',
              child: GlassSurface(
                radius: 999,
                grouped: grouped,
                borderColor: color.withValues(alpha: 0.45),
                child: Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    customBorder: const StadiumBorder(),
                    onTap: () {
                      s.acknowledgeEnded();
                      unawaited(showSoulseekSheet(context, s));
                    },
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(10, 5, ended ? 4 : 12, 5),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Soulseek',
                            style: TextStyle(
                              color: ended ? Tokens.text : color,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Flexible(
                            child: Text(
                              shortStatus(s),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Tokens.dim,
                                fontSize: 12,
                              ),
                            ),
                          ),
                          if (!ended && unread > 0) ...[
                            const SizedBox(width: 6),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 1,
                              ),
                              decoration: BoxDecoration(
                                color: color.withValues(alpha: 0.2),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '$unread new',
                                style: TextStyle(
                                  color: color,
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ],
                          if (ended)
                            SizedBox(
                              width: 28,
                              height: 24,
                              child: IconButton(
                                icon: const Icon(Icons.close_rounded, size: 16),
                                color: Tokens.dim,
                                tooltip: 'Dismiss',
                                padding: EdgeInsets.zero,
                                onPressed: s.acknowledgeEnded,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// The Soulseek sheet: the session's state, its VPN, Stay online, and the
/// downloads.
Future<void> showSoulseekSheet(BuildContext context, SoulseekSession session) =>
    showFrostedSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => _SoulseekSheet(session: session),
    );

/// The single recovery action for a paused album, also while offline: it
/// starts the session (verifying the VPN) and resumes the pending tracks.
class ResumeDirectDownloads extends StatelessWidget {
  const ResumeDirectDownloads({super.key, required this.session});
  final SoulseekSession session;

  @override
  Widget build(BuildContext context) {
    final queue = session.directQueue;
    final count = queue == null || queue.running ? 0 : queue.remaining;
    if (count == 0 ||
        session.iphoneMode != IPhoneSoulseekMode.direct ||
        !session.appVisible) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (queue!.message case final why?)
          Text(why, style: Theme.of(context).textTheme.bodySmall),
        TextButton.icon(
          icon: const Icon(Icons.play_arrow),
          label: Text('Resume album ($count track${count == 1 ? "" : "s"})'),
          onPressed: () async {
            try {
              await session.resumeDirectQueue();
            } on SoulseekBlockedException catch (e) {
              notify('Soulseek', e.message, kind: NoticeKind.problem);
            } catch (e) {
              notify(
                'Soulseek',
                'Could not resume: $e',
                kind: NoticeKind.problem,
              );
            }
          },
        ),
      ],
    );
  }
}

class IPhoneSoulseekChoices extends StatelessWidget {
  const IPhoneSoulseekChoices({super.key, required this.session});
  final SoulseekSession session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session,
    builder: (context, _) => Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (session.isConnected || session.phase == SoulseekPhase.connecting)
            const Text('Changing modes ends the current session.'),
          for (final m in IPhoneSoulseekMode.values)
            ListTile(
              contentPadding: EdgeInsets.zero,
              enabled: session.canChooseMode && session.supportsMode(m),
              leading: Icon(
                session.iphoneMode == m
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text(
                m == IPhoneSoulseekMode.direct
                    ? 'On this iPhone'
                    : 'Via Mac Companion',
              ),
              subtitle: Text(
                m == IPhoneSoulseekMode.direct
                    ? 'Connects to public Soulseek over cellular or Wi-Fi. A VPN is optional. Peers may see the public IP address of your phone’s connection.'
                    : 'Uses your paired Mac and its VPN. Your Mac must be reachable.',
              ),
              onTap: () => unawaited(session.chooseIPhoneMode(m)),
            ),
          if (session.iphoneMode == IPhoneSoulseekMode.direct &&
              session.iphoneAccount != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.key),
              title: const Text('Soulseek account'),
              subtitle: const Text('Saved in the Keychain on this iPhone.'),
              enabled:
                  session.phase == SoulseekPhase.offline &&
                  session.canChooseMode,
              onTap: () async {
                final message = await showDialog<String>(
                  context: context,
                  builder: (_) => IPhoneSoulseekAccountDialog(
                    store: session.iphoneAccount!,
                  ),
                );
                if (message != null && context.mounted) {
                  notifyText('Soulseek', message);
                }
              },
            ),
          if (session.iphoneMode != null)
            TextButton(
              onPressed: session.canChooseMode
                  ? () => session.chooseIPhoneMode(null)
                  : null,
              child: const Text('Turn off Soulseek'),
            ),
          if (session.note case final note?
              when note.startsWith('Could not save'))
            Text(note),
        ],
      ),
    ),
  );
}

class _SoulseekSheet extends StatelessWidget {
  const _SoulseekSheet({required this.session});

  final SoulseekSession session;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session,
      builder: (context, _) {
        final s = session;
        final connected = s.isConnected;
        final transfers = s.transfers;
        final maxH = MediaQuery.sizeOf(context).height * 0.8;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: ListView(
            shrinkWrap: true,
            padding: EdgeInsets.fromLTRB(
              20,
              8,
              20,
              20 + MediaQuery.paddingOf(context).bottom,
            ),
            children: [
              Row(
                children: [
                  Icon(
                    connected
                        ? Icons.cloud_done_rounded
                        : Icons.cloud_off_rounded,
                    color: connected
                        ? context.decor(kSoulseekColor)
                        : Tokens.dim,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Soulseek',
                      style: const TextStyle(
                        color: Tokens.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                s.statusLine,
                style: TextStyle(
                  color: connected ? context.decor(kSoulseekColor) : Tokens.dim,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (s.note case final note? when !connected) ...[
                const SizedBox(height: 8),
                Text(
                  note,
                  style: const TextStyle(color: Tokens.text, fontSize: 13),
                ),
              ],
              const SizedBox(height: 14),
              if (s.isIPhone) ...[
                IPhoneSoulseekChoices(session: s),
                if (s.iphoneMode == IPhoneSoulseekMode.direct)
                  const Text(
                    SoulseekLegal.directNotice,
                    style: TextStyle(fontSize: 12),
                  ),
              ] else
                _VpnLine(session: s),
              const SizedBox(height: 14),
              SizedBox(
                width: double.infinity,
                child: connected || s.phase == SoulseekPhase.connecting
                    ? OutlinedButton.icon(
                        icon: const Icon(Icons.power_settings_new_rounded),
                        label: const Text('Go offline'),
                        onPressed: () =>
                            unawaited(s.goOffline(OfflineReason.user)),
                      )
                    : FilledButton.icon(
                        style: FilledButton.styleFrom(
                          backgroundColor: context.decor(kSoulseekColor),
                          foregroundColor: Colors.black,
                        ),
                        icon: Icon(
                          s.isIPhone
                              ? Icons.play_arrow
                              : Icons.vpn_lock_rounded,
                        ),
                        label: Text(
                          s.iphoneMode == IPhoneSoulseekMode.companion
                              ? 'Open Mac Companion'
                              : !s.isIPhone && s.pausedCount > 0
                              ? 'Go online and resume ${s.pausedCount}'
                              : s.isIPhone
                              ? 'Start session'
                              : 'Go online',
                        ),
                        onPressed:
                            s.isIPhone &&
                                (s.iphoneMode == null || !s.canChooseMode)
                            ? null
                            : () => _goOnline(context, s),
                      ),
              ),
              if (connected &&
                  s.iphoneMode == IPhoneSoulseekMode.direct &&
                  s.openDirectSearch != null)
                FilledButton.icon(
                  onPressed: s.openDirectSearch,
                  icon: const Icon(Icons.search),
                  label: const Text('Search public Soulseek'),
                ),
              if (connected && s.iphoneMode == IPhoneSoulseekMode.companion)
                TextButton(
                  onPressed: () => _goOnline(context, s),
                  child: const Text('Open Mac Companion'),
                ),
              if (connected && !s.isIPhone) ...[
                const SizedBox(height: 6),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: s.stayOnline,
                  onChanged: s.setStayOnline,
                  activeThumbColor: context.decor(kSoulseekColor),
                  title: const Text(
                    'Stay online when I leave',
                    style: TextStyle(color: Tokens.text, fontSize: 14),
                  ),
                  subtitle: Text(
                    s.stayOnline
                        ? 'On until ${_clock(s.stayOnlineUntil!)}. '
                              'You get a reminder every 15 minutes.'
                        : 'Off: leaving Mai-An disconnects as soon as the '
                              'files that are moving finish.',
                    style: const TextStyle(color: Tokens.dim, fontSize: 12),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              Row(
                children: [
                  Text(
                    'Downloads (${transfers.length})',
                    style: const TextStyle(
                      color: Tokens.text,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const Spacer(),
                  if (transfers.any((t) => t.state.isFinished))
                    TextButton(
                      onPressed: s.clearFinished,
                      child: const Text('Clear finished'),
                    ),
                ],
              ),
              ResumeDirectDownloads(session: s),
              if (transfers.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                    'Nothing yet. Pick Soulseek in Search and tap download '
                    'on a file or folder.',
                    style: TextStyle(color: Tokens.dim, fontSize: 12),
                  ),
                ),
              for (final t in transfers)
                _TransferRow(
                  transfer: t,
                  onCancel: () => s.cancel(t),
                  onResume:
                      t.state == TransferState.paused &&
                          s.connectedRoute != null &&
                          s.iphoneMode == IPhoneSoulseekMode.direct
                      ? () => s.resume(t)
                      : null,
                ),
              // Only when someone is downloading from us: no empty
              // section for a feature most sessions never see.
              if (s.uploads case final uploads when uploads.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text(
                      'Uploads (${uploads.length})',
                      style: const TextStyle(
                        color: Tokens.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const Spacer(),
                    if (uploads.any((u) => u.state.isFinished))
                      TextButton(
                        onPressed: s.clearFinishedUploads,
                        child: const Text('Clear finished'),
                      ),
                  ],
                ),
                for (final u in uploads)
                  _UploadRow(
                    upload: u,
                    onCancel: () => unawaited(s.cancelUpload(u)),
                  ),
              ],
              if (s.communityAvailable) SoulseekChatSection(session: s),
              if (connected &&
                  s.iphoneMode == IPhoneSoulseekMode.direct &&
                  !s.communityAvailable)
                const Text(
                  'Update the iPhone app to use community features with this engine.',
                ),
              if (connected &&
                  s.iphoneMode == IPhoneSoulseekMode.companion &&
                  !s.communityAvailable)
                Text(
                  s.publicCompanion
                      ? 'Update the Mac helper to use rooms, messages, browsing and wishlist.'
                      : 'The local test network supports search and transfers.',
                ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _goOnline(BuildContext context, SoulseekSession s) async {
    try {
      await s.goOnline(explicitStart: true);
    } on SoulseekBlockedException catch (e) {
      if (e.block == SoulseekBlock.notifications) {
        // A notification couldn't be seen: straight to the setting instead.
        unawaited(s.platform.openNotificationSettings());
        return;
      }
      final install = s.installEngine;
      notify(
        'Soulseek',
        e.message,
        kind: NoticeKind.problem,
        press: e.block == SoulseekBlock.engineMissing && install != null
            ? ('Install', install)
            : null,
      );
    }
  }

  static String _clock(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';
}

class _VpnLine extends StatelessWidget {
  const _VpnLine({required this.session});

  final SoulseekSession session;

  @override
  Widget build(BuildContext context) {
    final net = session.lastNetwork;
    final ok = net.isVpnUp;
    final text = !net.known
        ? 'VPN: checked when you go online'
        : ok
        ? 'VPN: on${net.validated ? '' : ' (not validated yet)'}'
        : 'VPN: off. Soulseek will not connect without it.';
    return Row(
      children: [
        Icon(
          ok
              ? Icons.vpn_lock_rounded
              : Icons.no_encryption_gmailerrorred_rounded,
          size: 18,
          color: ok ? context.success : Tokens.dim,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(color: Tokens.text, fontSize: 13),
          ),
        ),
      ],
    );
  }
}

class _TransferRow extends StatelessWidget {
  const _TransferRow({
    required this.transfer,
    required this.onCancel,
    this.onResume,
  });
  final VoidCallback? onResume;

  final SoulseekTransfer transfer;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final t = transfer;
    final state = switch (t.state) {
      TransferState.requested => 'Asking ${t.username}…',
      TransferState.queuedRemotely =>
        'In ${t.username}’s queue${t.queuePosition == null ? '' : ' (#${t.queuePosition})'}',
      TransferState.transferring =>
        '${(t.progress * 100).toStringAsFixed(0)}% of '
            '${SoulseekResultSet.formatSize(t.file.size)}',
      TransferState.completed => 'Done',
      TransferState.failed => 'Failed: ${t.message ?? 'unknown'}',
      TransferState.cancelled => 'Cancelled',
      TransferState.paused =>
        t.message ?? 'Paused: asked for again next session',
    };
    final color = switch (t.state) {
      TransferState.transferring => context.decor(kSoulseekColor),
      TransferState.completed => context.success,
      TransferState.failed => context.status(const Color(0xFFFF453A)),
      _ => Tokens.dim,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  SoulseekResultSet.titleFromFilename(t.file.basename),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Tokens.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  state,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11),
                ),
                if (t.state == TransferState.transferring) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: t.progress,
                    minHeight: 3,
                    color: context.decor(kSoulseekColor),
                    backgroundColor: context
                        .decor(kSoulseekColor)
                        .withValues(alpha: 0.15),
                  ),
                ],
              ],
            ),
          ),
          if (onResume != null)
            TextButton(onPressed: onResume, child: const Text('Resume')),
          if (!t.state.isFinished &&
              (t.state != TransferState.paused || onResume != null))
            IconButton(
              icon: const Icon(Icons.close_rounded, size: 18),
              color: Tokens.dim,
              tooltip: 'Cancel',
              onPressed: onCancel,
            ),
        ],
      ),
    );
  }
}

class _UploadRow extends StatelessWidget {
  const _UploadRow({required this.upload, required this.onCancel});

  final SoulseekUpload upload;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final u = upload;
    final state = switch (u.state) {
      UploadState.queued => 'Waiting for a free slot',
      UploadState.transferring =>
        '${(u.progress * 100).toStringAsFixed(0)}% of '
            '${SoulseekResultSet.formatSize(u.size)}',
      UploadState.completed => 'Sent',
      UploadState.failed => 'Failed: ${u.message ?? 'unknown'}',
      UploadState.cancelled => 'Cancelled',
    };
    final color = switch (u.state) {
      UploadState.transferring => context.decor(kSoulseekColor),
      UploadState.completed => context.success,
      UploadState.failed => context.status(const Color(0xFFFF453A)),
      _ => Tokens.dim,
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  SoulseekResultSet.titleFromFilename(u.basename),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Tokens.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'To ${u.username} · $state',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 11),
                ),
                if (u.state == UploadState.transferring) ...[
                  const SizedBox(height: 4),
                  LinearProgressIndicator(
                    value: u.progress,
                    minHeight: 3,
                    color: context.decor(kSoulseekColor),
                    backgroundColor: context
                        .decor(kSoulseekColor)
                        .withValues(alpha: 0.15),
                  ),
                ],
              ],
            ),
          ),
          if (!u.state.isFinished)
            IconButton(
              icon: const Icon(Icons.close_rounded, size: 18),
              color: Tokens.dim,
              tooltip: 'Stop sending',
              onPressed: onCancel,
            ),
        ],
      ),
    );
  }
}
