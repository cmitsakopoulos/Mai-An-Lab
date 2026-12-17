import 'dart:async';

import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../search/search_messages.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'soulseek_chat_ui.dart';
import 'iphone_soulseek_account_dialog.dart';
import 'iphone_sharing.dart' show iphoneSharingOf;
import 'iphone_sharing_page.dart' show IPhoneSharingRow;
import 'soulseek_legal.dart';
import 'soulseek_models.dart';
import 'soulseek_results.dart';
import 'soulseek_session.dart';

/// One or two words describing what the Soulseek session is doing right now.
String soulseekShortStatus(SoulseekSession s) {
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

/// The Soulseek sheet: the session's state, its VPN, Stay online, and the
/// downloads.
Future<void> showSoulseekSheet(
  BuildContext context,
  SoulseekSession session, {
  VoidCallback? onOpenDownloads,
  int activeDownloads = 0,
}) => showFrostedSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (context) => _SoulseekSheet(
    session: session,
    onOpenDownloads: onOpenDownloads,
    activeDownloads: activeDownloads,
  ),
);

/// The single recovery action for a paused album, also while offline: it
/// starts the session (verifying the VPN) and resumes the pending tracks.
class ResumeDirectDownloads extends StatefulWidget {
  const ResumeDirectDownloads({super.key, required this.session});
  final SoulseekSession session;
  @override
  State<ResumeDirectDownloads> createState() => _ResumeDirectDownloadsState();
}

class _ResumeDirectDownloadsState extends State<ResumeDirectDownloads> {
  bool _busy = false;

  Future<void> _perform(Future<void> Function() command) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await command();
    } catch (e) {
      if (mounted) notifyText('Soulseek', '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    if (session.iphoneMode != IPhoneSoulseekMode.direct) {
      return const SizedBox.shrink();
    }
    final queue = session.directQueue;
    final running = queue?.running == true;
    final count = queue?.remaining ?? session.pausedCount;
    if (count == 0 || (!running && queue != null && !queue.paused)) {
      return const SizedBox.shrink();
    }
    final album = (queue?.items.length ?? count) > 1;
    // A cover image or booklet is part of the confirmed folder but not a
    // track: say so instead of counting it as one.
    final tracks = queue?.remainingTracks ?? count;
    final others = count - tracks;
    final what =
        '$tracks track${tracks == 1 ? '' : 's'}'
        '${others == 0 ? '' : ', $others other file${others == 1 ? '' : 's'}'}';
    final action = running ? 'Pause' : 'Resume';
    final label = album ? 'album' : 'download';
    final canAct = !_busy && session.phase != SoulseekPhase.connecting;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (queue?.message case final String message when !running)
          Text(message, style: const TextStyle(fontSize: 12)),
        if (running &&
            session.directSessionPolicy == DirectLeavePolicy.continueOverVpn &&
            session.directExecutionGranted == false)
          const Text(
            'Keep Mai An open. iOS has not granted extra time.',
            style: TextStyle(fontSize: 12),
          ),
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            TextButton.icon(
              icon: Icon(running ? Icons.pause : Icons.play_arrow),
              label: Text(
                !running && album ? 'Resume album ($what)' : '$action $label',
              ),
              onPressed: canAct
                  ? () => _perform(
                      running
                          ? session.pauseDirectQueue
                          : session.resumeDirectQueue,
                    )
                  : null,
            ),
            if (running && album)
              Text('$what left', style: const TextStyle(fontSize: 12)),
            if (session.connectedRoute != null && album)
              TextButton(
                onPressed: !canAct
                    ? null
                    : () async {
                        final yes = await showDialog<bool>(
                          context: context,
                          builder: (context) => AlertDialog(
                            title: const Text('Cancel remaining downloads?'),
                            content: const Text(
                              'Completed files will stay on this iPhone.',
                            ),
                            actions: [
                              TextButton(
                                onPressed: () => Navigator.pop(context),
                                child: const Text('Keep'),
                              ),
                              TextButton(
                                onPressed: () => Navigator.pop(context, true),
                                child: const Text('Cancel album'),
                              ),
                            ],
                          ),
                        );
                        if (mounted && yes == true) {
                          await _perform(session.cancelDirectQueue);
                        }
                      },
                child: const Text('Cancel album'),
              ),
          ],
        ),
      ],
    );
  }
}

class _DirectOptions extends StatefulWidget {
  const _DirectOptions(this.session);
  final SoulseekSession session;
  @override
  State<_DirectOptions> createState() => _DirectOptionsState();
}

class _DirectOptionsState extends State<_DirectOptions> {
  bool _checking = false;

  Future<void> _check() async {
    setState(() => _checking = true);
    try {
      final report = await widget.session.checkDirectVpnRoute();
      if (!mounted) return;
      final proof = report.evidence;
      notifyText(
        'VPN route',
        report.verified && proof != null
            ? 'Verified via ${proof.interface} at ${TimeOfDay.fromDateTime(proof.verifiedAt.toLocal()).format(context)}. DNS uses the same tunnel.'
            : report.reason ??
                  'Route unverified. Direct connections are blocked.',
      );
    } catch (_) {
      if (mounted) notifyText('VPN route', 'Unable to verify the VPN route.');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    final keep = session.directLeavePolicy == DirectLeavePolicy.continueOverVpn;
    final next =
        session.directSessionPolicy != null &&
        session.directSessionPolicy != session.directLeavePolicy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: const Text('Continue downloads when I leave'),
          subtitle: Text(
            [
              keep
                  ? 'One track at a time while iOS allows. Pauses if the VPN changes or iOS stops the task.'
                  : 'Saves partial files and disconnects when you leave.',
              if (next) 'This change applies to your next session.',
            ].join(' '),
          ),
          value: keep,
          onChanged: (v) {
            try {
              session.setDirectLeavePolicy(
                v
                    ? DirectLeavePolicy.continueOverVpn
                    : DirectLeavePolicy.disconnect,
              );
            } catch (_) {
              notifyText('Soulseek', 'Could not save the setting.');
            }
          },
        ),
        TextButton.icon(
          icon: const Icon(Icons.vpn_lock_outlined),
          onPressed: _checking ? null : _check,
          label: Text(_checking ? 'Checking VPN…' : 'Check VPN route'),
        ),
      ],
    );
  }
}

class IPhoneSoulseekChoices extends StatelessWidget {
  const IPhoneSoulseekChoices({
    super.key,
    required this.session,
    this.showLeaveOptions = true,
  });
  final bool showLeaveOptions;
  final SoulseekSession session;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: session.listenable,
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
                    ? 'Requires a verified VPN route and protected DNS. Peers may see the public IP address of your VPN.'
                    : 'Uses your paired Mac and its VPN. Your Mac must be reachable.',
              ),
              onTap: () => unawaited(session.chooseIPhoneMode(m)),
            ),
          if (showLeaveOptions &&
              session.iphoneMode == IPhoneSoulseekMode.direct)
            _DirectOptions(session),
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
  const _SoulseekSheet({
    required this.session,
    this.onOpenDownloads,
    this.activeDownloads = 0,
  });

  final SoulseekSession session;
  final VoidCallback? onOpenDownloads;
  final int activeDownloads;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: session.listenable,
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
                        ? context.source('soulseek')
                        : context.tones.dim,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'Soulseek',
                      style: TextStyle(
                        color: context.tones.text,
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
                  color: connected
                      ? context.source('soulseek')
                      : context.tones.dim,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (s.note case final note? when !connected) ...[
                const SizedBox(height: 8),
                Text(
                  note,
                  style: TextStyle(color: context.tones.text, fontSize: 13),
                ),
              ],
              const SizedBox(height: 14),
              if (s.isIPhone) ...[
                IPhoneSoulseekChoices(session: s, showLeaveOptions: false),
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
                          backgroundColor: context.source('soulseek'),
                          foregroundColor: Tokens.onAccent(
                            context.source('soulseek'),
                          ),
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
                  activeThumbColor: context.source('soulseek'),
                  title: Text(
                    'Stay online when I leave',
                    style: TextStyle(color: context.tones.text, fontSize: 14),
                  ),
                  subtitle: Text(
                    s.stayOnline
                        ? 'On until ${_clock(s.stayOnlineUntil!)}. '
                              'You get a reminder every 15 minutes.'
                        : 'Off: leaving Mai-An disconnects as soon as the '
                              'files that are moving finish.',
                    style: TextStyle(color: context.tones.dim, fontSize: 12),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              if (s.isIPhone) ...[
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Downloads (${transfers.length})',
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (transfers.any((t) => t.state.isFinished))
                      TextButton(
                        onPressed: s.clearFinished,
                        child: const Text('Clear finished'),
                      ),
                  ],
                ),
                ResumeDirectDownloads(session: s),
                if (transfers.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'Nothing yet. Pick Soulseek in Search and tap download '
                      'on a file or folder.',
                      style: TextStyle(color: context.tones.dim, fontSize: 12),
                    ),
                  ),
                for (final t in transfers)
                  SoulseekDownloadRow(transfer: t, session: s),
              ],
              // iPhone: sharing, uploads and their history have one place.
              if (iphoneSharingOf[s] case final sharing?
                  when sharing.pickFolder != null) ...[
                const SizedBox(height: 6),
                IPhoneSharingRow(
                  sharing: sharing,
                  pickFolder: sharing.pickFolder!,
                  dense: true,
                ),
              ]
              // Only when someone is downloading from us: no empty
              // section for a feature most sessions never see.
              else if (s.uploads case final uploads
                  when uploads.isNotEmpty) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Text(
                      'Uploads (${uploads.length})',
                      style: TextStyle(
                        color: context.tones.text,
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
              if (s.communityAvailable)
                SoulseekChatSection(
                  session: s,
                  onOpenDownloads: onOpenDownloads,
                  activeDownloads: activeDownloads,
                ),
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

  Future<void> _goOnline(
    BuildContext context,
    SoulseekSession s, {
    bool takeOver = false,
  }) async {
    try {
      await s.goOnline(explicitStart: true, resume: true, takeOver: takeOver);
    } on SoulseekBlockedException catch (e) {
      if (e.block == SoulseekBlock.inUseElsewhere && !takeOver) {
        // D22: one login per account. Searches already go through the
        // computer while it is online, so "use it there" is just closing.
        if (!context.mounted) return;
        final take = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: const Text('Soulseek is online elsewhere'),
            content: Text(
              '${e.message} Taking over waits 30 s after it logs out, so '
              'the server sees one login at a time.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('Use it there'),
              ),
              TextButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('Take over'),
              ),
            ],
          ),
        );
        if (take == true && context.mounted) {
          notify('Soulseek', 'Taking over: logging in here in about 30 s');
          return _goOnline(context, s, takeOver: true);
        }
        if (take == false && context.mounted) {
          Navigator.of(context).maybePop();
        }
        return;
      }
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
          color: ok ? context.success : context.tones.dim,
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(color: context.tones.text, fontSize: 13),
          ),
        ),
      ],
    );
  }
}

class SoulseekDownloadRow extends StatelessWidget {
  const SoulseekDownloadRow({
    super.key,
    required this.transfer,
    required this.session,
  });

  final SoulseekTransfer transfer;
  final SoulseekSession session;

  @override
  Widget build(BuildContext context) {
    final t = transfer;
    // One line and one action per state (5.2 M1, search_messages.dart).
    final m = transferMessage(
      t,
      now: session.now(),
      lastBytesAt: t.lastBytesAt,
    );
    final color = switch (m.tone) {
      MessageTone.working => context.source('soulseek'),
      MessageTone.done => context.success,
      MessageTone.problem => context.status(const Color(0xFFFF453A)),
      _ => context.tones.dim,
    };
    if (session.isIPhone) {
      final VoidCallback? run =
          session.isIPhone && t.state == TransferState.paused
          ? null
          : switch (m.action) {
              MessageAction.stop => () => session.cancel(t),
              MessageAction.getAgain => () => unawaited(session.retry(t)),
              MessageAction.goOnline => () => unawaited(
                session.goOnline(resume: true),
              ),
              MessageAction.dismiss => () => session.dismiss(t),
              // A file still waiting behind the album's active one has not
              // asked anyone yet: there is no one else to try.
              MessageAction.trySomeoneElse
                  when session.trySomeoneElse == null ||
                      t.queueState == 'pending' =>
                null,
              MessageAction.trySomeoneElse => () => session.trySomeoneElse!(t),
              _ => null,
            };
      final inline =
          session.isIPhone && m.action == MessageAction.trySomeoneElse;
      final action = run == null || t.hasOriginal || t.switchingPeer
          ? null
          : TextButton(
              style: TextButton.styleFrom(minimumSize: const Size(44, 44)),
              onPressed: run,
              child: Text(m.action.label),
            );
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Soulseek · ${SoulseekResultSet.titleFromFilename(t.file.basename)}',
                    maxLines: session.isIPhone ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.tones.text,
                      fontSize: session.isIPhone ? 15 : 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    session.isIPhone && t.message != null ? t.message! : m.line,
                    maxLines: session.isIPhone ? null : 2,
                    overflow: session.isIPhone
                        ? TextOverflow.clip
                        : TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontSize: session.isIPhone ? 13 : 11,
                    ),
                  ),
                  if (session.isIPhone && t.sourceNote != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        t.sourceNote!,
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 14,
                        ),
                      ),
                    ),
                  if (inline && action != null) action,
                  if (session.isIPhone &&
                      t.hasOriginal &&
                      session.connectedRoute != null)
                    TextButton.icon(
                      onPressed: () => session.cancel(t, by: 'restore'),
                      icon: const Icon(Icons.undo_rounded),
                      label: const Text('Return to original'),
                    ),
                  if (t.state == TransferState.transferring) ...[
                    const SizedBox(height: 4),
                    LinearProgressIndicator(
                      value: t.file.size > 0 ? t.progress : null,
                      minHeight: 3,
                      color: context.source('soulseek'),
                      backgroundColor: context
                          .source('soulseek')
                          .withValues(alpha: 0.15),
                    ),
                  ],
                ],
              ),
            ),
            if (run != null && !inline && !t.hasOriginal)
              m.action == MessageAction.stop
                  ? IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      color: context.tones.dim,
                      tooltip: 'Stop',
                      onPressed: run,
                    )
                  : action ?? const SizedBox.shrink(),
            if (t.state.isFinished && m.action != MessageAction.dismiss)
              IconButton(
                tooltip: 'Dismiss',
                onPressed: () => session.dismiss(t),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
            // Waiting rows can still be stopped while they offer another way.
            if (!t.hasOriginal &&
                m.action != MessageAction.stop &&
                !t.state.isFinished &&
                (t.state != TransferState.paused || session.isIPhone))
              IconButton(
                icon: const Icon(Icons.close_rounded, size: 18),
                color: context.tones.dim,
                tooltip: 'Stop',
                onPressed: () => session.cancel(t),
              ),
          ],
        ),
      );
    }
    final VoidCallback? run = switch (m.action) {
      MessageAction.stop => () => session.cancel(t),
      MessageAction.getAgain => () => unawaited(session.retry(t)),
      MessageAction.goOnline => () => unawaited(session.goOnline(resume: true)),
      MessageAction.dismiss => () => session.dismiss(t),
      MessageAction.trySomeoneElse =>
        session.trySomeoneElse == null
            ? null
            : () => session.trySomeoneElse!(t),
      _ => null,
    };
    final transferring = t.state == TransferState.transferring;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: transferring
            ? color.withValues(alpha: 0.08)
            : context.tones.surface,
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(
          color: transferring
              ? context.tones.tintEdge(color)
              : context.tones.edge,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Soulseek · ${SoulseekResultSet.titleFromFilename(t.file.basename)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      m.line,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: color,
                        fontSize: 11.5,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              if (run != null)
                m.action == MessageAction.stop
                    ? IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        color: context.tones.dim,
                        tooltip: 'Stop',
                        visualDensity: VisualDensity.compact,
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 36,
                          minHeight: 36,
                        ),
                        onPressed: run,
                      )
                    : TextButton(
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                        ),
                        onPressed: run,
                        child: Text(m.action.label),
                      ),
              if (t.state.isFinished && m.action != MessageAction.dismiss)
                IconButton(
                  tooltip: 'Dismiss',
                  color: context.tones.dim,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                  onPressed: () => session.dismiss(t),
                  icon: const Icon(Icons.close_rounded, size: 18),
                ),
              // Waiting rows can still be stopped while they offer another way.
              if (m.action != MessageAction.stop &&
                  !t.state.isFinished &&
                  t.state != TransferState.paused)
                IconButton(
                  icon: const Icon(Icons.close_rounded, size: 18),
                  color: context.tones.dim,
                  tooltip: 'Stop',
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                  onPressed: () => session.cancel(t),
                ),
            ],
          ),
          if (transferring) ...[
            const SizedBox(height: 6),
            ClipRRect(
              borderRadius: BorderRadius.circular(2),
              child: LinearProgressIndicator(
                value: t.progress,
                minHeight: 3,
                color: context.source('soulseek'),
                backgroundColor: context.tones.surface2,
              ),
            ),
          ],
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
      UploadState.transferring => context.source('soulseek'),
      UploadState.completed => context.success,
      UploadState.failed => context.status(const Color(0xFFFF453A)),
      _ => context.tones.dim,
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
                  style: TextStyle(
                    color: context.tones.text,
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
                    color: context.source('soulseek'),
                    backgroundColor: context
                        .source('soulseek')
                        .withValues(alpha: 0.15),
                  ),
                ],
              ],
            ),
          ),
          if (!u.state.isFinished)
            IconButton(
              icon: const Icon(Icons.close_rounded, size: 18),
              color: context.tones.dim,
              tooltip: 'Stop sending',
              onPressed: onCancel,
            ),
        ],
      ),
    );
  }
}
