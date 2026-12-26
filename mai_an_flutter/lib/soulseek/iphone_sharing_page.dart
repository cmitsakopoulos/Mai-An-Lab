import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../ui/frost.dart';
import '../ui/iphone_sides.dart';
import '../ui/page_header.dart';
import '../ui/tokens.dart';
import 'iphone_sharing.dart';
import 'soulseek_models.dart';
import 'soulseek_results.dart';
import 'soulseek_session.dart';
import 'soulseek_shares.dart' show ShareEntry;

String _size(int bytes) => bytes <= 0
    ? '0 bytes'
    : bytes < 1024
    ? '$bytes bytes'
    : SoulseekResultSet.formatSize(bytes);

String _songs(int n) => '${_count(n)} song${n == 1 ? '' : 's'}';

String _count(int n) {
  final s = '$n';
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

String _lastPart(String path) => path.substring(path.lastIndexOf('/') + 1);

/// Opens Sharing as its own page.
Future<void> showIPhoneSharing(
  BuildContext context,
  IPhoneSharing sharing, {
  required ShareFolderPicker pickFolder,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => IPhoneSharingPage(sharing: sharing, pickFolder: pickFolder),
  ),
);

/// A one-line summary of sharing, for Settings and the Soulseek sheet.
String sharingSummary(IPhoneSharing s) => switch (s.state) {
  IPhoneShareState.notDirect =>
    s.session?.iphoneMode == IPhoneSoulseekMode.companion
        ? 'Mac Companion shares its own folder'
        : 'Not sharing',
  IPhoneShareState.disabled => 'Not sharing',
  IPhoneShareState.indexing => 'Counting songs…',
  IPhoneShareState.review => 'On hold: review library sharing',
  IPhoneShareState.error => 'Not sharing: needs attention',
  IPhoneShareState.offline =>
    '${_songs(s.fileCount)} ready · visible when online',
  IPhoneShareState.available =>
    'Peers can see ${_songs(s.liveFiles ?? s.fileCount)}'
        '${(s.session?.uploadingCount ?? 0) > 0 ? ' · ${s.session!.uploadingCount} uploading' : ''}',
};

class IPhoneSharingPage extends StatefulWidget {
  const IPhoneSharingPage({
    super.key,
    required this.sharing,
    required this.pickFolder,
  });
  final IPhoneSharing sharing;
  final ShareFolderPicker pickFolder;

  @override
  State<IPhoneSharingPage> createState() => _IPhoneSharingPageState();
}

class _IPhoneSharingPageState extends State<IPhoneSharingPage> {
  IPhoneSharing get _s => widget.sharing;
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action();
    } on FileSystemException catch (e) {
      if (mounted) notifyText('Sharing', e.message);
    } catch (e) {
      if (mounted) notifyText('Sharing', 'Could not change sharing.');
      debugPrint('Sharing: ${e.runtimeType}');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chooseFolder() async {
    final path = await widget.pickFolder(context);
    if (path == null || !mounted) return;
    if (_s.source == IPhoneShareSource.library) {
      final ok = await _confirm(
        title: 'Share a folder instead?',
        body: 'Library sharing stops. Peers will see only ${_lastPart(path)}.',
        action: 'Share folder',
      );
      if (!ok) return;
    }
    await _run(() => _s.chooseFolder(path));
  }

  Future<void> _dedicatedFolder() async {
    final ok = await _confirm(
      title: 'Share this folder?',
      body:
          'Peers can browse and download audio in Files › Mai An › '
          'Soulseek Share, including files you add later. '
          'Mai An will create this folder if it’s missing.',
      action: 'Share folder',
    );
    if (ok && mounted) await _run(_s.chooseDedicatedFolder);
  }

  Future<void> _library() async {
    await showLibrarySharingConsent(context, _s);
  }

  Future<void> _stop() async {
    final ok = await _confirm(
      title: 'Stop sharing?',
      body:
          'Peers can no longer browse or download anything from this iPhone. '
          'Uploads in progress or waiting stop now.',
      action: 'Stop sharing',
      destructive: true,
    );
    if (ok) await _run(_s.stopSharing);
  }

  Future<bool> _confirm({
    required String title,
    required String body,
    required String action,
    bool destructive = false,
  }) async =>
      await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Cancel'),
            ),
            TextButton(
              style: destructive
                  ? TextButton.styleFrom(
                      foregroundColor: c.status(Tokens.accentRed),
                    )
                  : null,
              onPressed: () => Navigator.pop(c, true),
              child: Text(action),
            ),
          ],
        ),
      ) ==
      true;

  @override
  Widget build(BuildContext context) => IPhoneSides(child: _page(context));

  Widget _page(BuildContext context) {
    final session = _s.session;
    return ListenableBuilder(
      listenable: Listenable.merge([_s, _s.history, ?session?.listenable]),
      builder: (context, _) {
        final h = Tokens.pagePad(context);
        final bottom =
            [
              ShellInsets.bottomOf(context),
              MediaQuery.viewPaddingOf(context).bottom,
              MediaQuery.viewInsetsOf(context).bottom,
            ].reduce((a, b) => a > b ? a : b) +
            32;
        final direct = session?.iphoneMode == IPhoneSoulseekMode.direct;
        return Scaffold(
          backgroundColor: context.tones.bg,
          body: PageHeader(
            title: 'Sharing',
            leading: HeaderBackButton(
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            child: Builder(
              builder: (context) => ListView(
                padding: EdgeInsets.fromLTRB(
                  h,
                  HeaderInsets.topOf(context) + 4,
                  h,
                  bottom,
                ),
                children: [
                  _StatusCard(sharing: _s),
                  if (direct) ...[
                    const SizedBox(height: 22),
                    _Heading('What peers can see'),
                    _SourceChoice(
                      sharing: _s,
                      busy: _busy,
                      onNothing: _s.source != IPhoneShareSource.off
                          ? _stop
                          : _s.error != null
                          ? () => _run(_s.stopSharing)
                          : null,
                      onFolder: _chooseFolder,
                      onLibrary: _library,
                    ),
                    if (_s.source == IPhoneShareSource.off)
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _dedicatedFolder,
                        icon: const Icon(Icons.folder_outlined),
                        label: const Text('Use Soulseek Share'),
                      ),
                    _SourceDetails(
                      sharing: _s,
                      busy: _busy,
                      onChangeFolder: _chooseFolder,
                      onReview: _library,
                      onRescan: () => _run(_s.rescan),
                    ),
                    if (_s.source != IPhoneShareSource.off) ...[
                      const SizedBox(height: 12),
                      _StopButton(onPressed: _busy ? null : _stop),
                    ],
                    const SizedBox(height: 22),
                    _Uploads(sharing: _s),
                  ],
                  const SizedBox(height: 22),
                  const _Explainer(),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.trailing});
  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final header = Semantics(
      header: true,
      child: Text(
        text,
        style: TextStyle(
          color: context.tones.text,
          fontSize: 17,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
    final stacked =
        trailing != null && MediaQuery.textScalerOf(context).scale(1) > 1.3;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: stacked
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [header, trailing!],
            )
          : Row(
              children: [
                Expanded(child: header),
                ?trailing,
              ],
            ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child, this.border});
  final Widget child;
  final Color? border;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: context.tones.surface,
      borderRadius: BorderRadius.circular(Tokens.radiusCard),
      border: Border.all(
        color: border ?? context.tones.surface2,
        width: Tokens.edgeWidth,
      ),
    ),
    child: child,
  );
}

class _StatusCard extends StatelessWidget {
  const _StatusCard({required this.sharing});
  final IPhoneSharing sharing;

  @override
  Widget build(BuildContext context) {
    final s = sharing;
    final accent = context.source('soulseek');
    final warn = context.status(Tokens.amber);
    final bad = context.status(Tokens.accentRed);
    final files = s.liveFiles ?? s.fileCount;
    final bytes = s.liveBytes ?? s.totalBytes;
    final companion = s.session?.iphoneMode == IPhoneSoulseekMode.companion;
    final (
      IconData icon,
      Color color,
      String title,
      String body,
    ) = switch (s.state) {
      IPhoneShareState.notDirect => (
        companion ? Icons.computer_rounded : Icons.cloud_off_rounded,
        context.tones.dim,
        companion ? 'Shared by your Mac' : 'Soulseek is off',
        companion
            ? 'Mac Companion shares the folder you chose on the Mac. '
                  'Nothing on this iPhone is shared.'
            : 'Choose On this iPhone in Soulseek to share from here. '
                  'Nothing is shared now.',
      ),
      IPhoneShareState.disabled => (
        Icons.block_rounded,
        context.tones.dim,
        'Not sharing',
        'Peers can’t see any files on this iPhone. Choose a folder or '
            'your library below to share.',
      ),
      IPhoneShareState.indexing => (
        Icons.hourglass_top_rounded,
        accent,
        'Counting songs…',
        'Checking which files can be shared.',
      ),
      IPhoneShareState.review => (
        Icons.pause_circle_outline_rounded,
        warn,
        'Library sharing on hold',
        '${s.reviewReason ?? ''} Nothing is shared until you review it.',
      ),
      IPhoneShareState.error => (
        Icons.error_outline_rounded,
        bad,
        'Not sharing',
        s.error ?? 'Something went wrong.',
      ),
      IPhoneShareState.offline => (
        Icons.cloud_queue_rounded,
        context.tones.text,
        files == 0 ? 'Nothing to share yet' : '${_songs(files)} ready',
        files == 0
            ? _emptyGuidance(s)
            : '${_size(bytes)}. Peers can browse and download these only '
                  'while a session on this iPhone is online. Nothing is '
                  'visible now.',
      ),
      IPhoneShareState.available => (
        Icons.cloud_done_rounded,
        accent,
        files == 0 ? 'Online · nothing shared' : 'Sharing ${_songs(files)}',
        files == 0
            ? _emptyGuidance(s)
            : '${_size(bytes)}. Peers can browse and download these now, '
                  'and only these.',
      ),
    };
    final sourceLine = switch (s.source) {
      IPhoneShareSource.off => null,
      IPhoneShareSource.folder => 'Source: folder ${_lastPart(s.folder.path)}',
      IPhoneShareSource.library =>
        'Source: library (Music)'
            '${s.libraryStore.consent?.includeDownloads == true
                ? ', with downloads'
                : s.libraryStore.consent?.includeUnknownOrigin == true
                ? ', known downloads left out'
                : ', downloads and unreviewed files left out'}',
    };
    return Semantics(
      container: true,
      liveRegion: true,
      child: _Card(
        border: color == context.tones.dim || color == context.tones.text
            ? null
            : color.withValues(alpha: 0.5),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ExcludeSemantics(child: Icon(icon, color: color, size: 28)),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      body,
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 14,
                        height: 1.3,
                      ),
                    ),
                    if (sourceLine != null &&
                        s.state != IPhoneShareState.notDirect) ...[
                      const SizedBox(height: 8),
                      Text(
                        sourceLine,
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 13,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static String _emptyGuidance(IPhoneSharing s) =>
      s.source == IPhoneShareSource.library
      ? 'No library songs are shared right now. Add new music in '
            'Files › Mai An › Music, or tap Review to check existing songs '
            'with unknown origin.'
      : 'Add MP3, FLAC, M4A, WAV, OGG, Opus or AAC files to '
            'Files › On My iPhone › Mai An › ${_lastPart(s.folder.path)}, '
            'then tap Rescan.';
}

class _SourceChoice extends StatelessWidget {
  const _SourceChoice({
    required this.sharing,
    required this.busy,
    required this.onNothing,
    required this.onFolder,
    required this.onLibrary,
  });
  final IPhoneSharing sharing;
  final bool busy;
  final VoidCallback? onNothing;
  final VoidCallback onFolder;
  final VoidCallback onLibrary;

  @override
  Widget build(BuildContext context) {
    final source = sharing.source;
    Widget option(
      IPhoneShareSource value,
      String title,
      String subtitle,
      VoidCallback? onTap,
    ) {
      final selected = source == value;
      return MergeSemantics(
        child: Semantics(
          inMutuallyExclusiveGroup: true,
          checked: selected,
          selected: selected,
          child: ListTile(
            minTileHeight: 56,
            enabled: !busy,
            leading: Icon(
              selected
                  ? Icons.radio_button_checked_rounded
                  : Icons.radio_button_unchecked_rounded,
              color: selected ? context.source('soulseek') : context.tones.dim,
            ),
            title: Text(
              title,
              style: TextStyle(
                color: context.tones.text,
                fontSize: 16,
                fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
            subtitle: Text(
              subtitle,
              style: TextStyle(color: context.tones.dim, fontSize: 13),
            ),
            onTap: onTap,
          ),
        ),
      );
    }

    return _Card(
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            option(
              IPhoneShareSource.off,
              source == IPhoneShareSource.off && sharing.error != null
                  ? 'Stay off'
                  : 'Nothing',
              'Share no files.',
              onNothing,
            ),
            option(
              IPhoneShareSource.folder,
              'One folder',
              'Only a folder you choose in Files › Mai An.',
              onFolder,
            ),
            option(
              IPhoneShareSource.library,
              'Library music',
              'Music in your library, including songs you add later. '
                  'Asks first.',
              onLibrary,
            ),
          ],
        ),
      ),
    );
  }
}

class _SourceDetails extends StatelessWidget {
  const _SourceDetails({
    required this.sharing,
    required this.busy,
    required this.onChangeFolder,
    required this.onReview,
    required this.onRescan,
  });
  final IPhoneSharing sharing;
  final bool busy;
  final VoidCallback onChangeFolder;
  final VoidCallback onReview;
  final VoidCallback onRescan;

  @override
  Widget build(BuildContext context) {
    final s = sharing;
    if (s.source == IPhoneShareSource.off) return const SizedBox.shrink();
    final scanning = s.state == IPhoneShareState.indexing;
    final counted = s.scanned
        ? '${_songs(s.fileCount)} · ${_size(s.totalBytes)}'
              '${s.shares.scannedAt == null ? '' : ' · checked ${TimeOfDay.fromDateTime(s.shares.scannedAt!).format(context)}'}'
        : 'Not counted yet';
    final consent = s.libraryStore.consent;
    final scope = s.libraryScope;
    final rows = <Widget>[
      if (s.source == IPhoneShareSource.folder)
        _Row(
          icon: Icons.folder_shared_rounded,
          title: 'Folder',
          subtitle: 'Files › Mai An › ${_lastPart(s.folder.path)}',
          action: 'Change',
          onTap: busy ? null : onChangeFolder,
        ),
      if (s.source == IPhoneShareSource.library) ...[
        _Row(
          icon: Icons.library_music_rounded,
          title: s.reviewReason == null
              ? 'Library: Files › Mai An › Music'
              : 'Library sharing needs review',
          subtitle:
              s.reviewReason ??
              [
                consent?.includeDownloads == true
                    ? 'Known downloads included'
                    : scope != null && scope.downloadsLeftOut > 0
                    ? 'Known downloads left out (${_count(scope.downloadsLeftOut)})'
                    : 'Known downloads left out',
                if (scope != null && scope.unknownOriginLeftOut > 0)
                  '${_count(scope.unknownOriginLeftOut)} unknown-origin left out',
                'eligible new music is shared automatically',
              ].join(' · '),
          action: 'Review',
          onTap: busy ? null : onReview,
        ),
      ],
      _Row(
        icon: Icons.refresh_rounded,
        title: scanning ? 'Counting…' : 'Rescan',
        subtitle: counted,
        onTap: busy || scanning ? null : onRescan,
      ),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: _Card(
        child: Material(
          type: MaterialType.transparency,
          child: Column(children: rows),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({
    required this.icon,
    required this.title,
    required this.subtitle,
    this.action,
    this.onTap,
  });
  final IconData icon;
  final String title;
  final String subtitle;
  final String? action;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final actionText = action == null
        ? null
        : Text(
            action!,
            style: TextStyle(
              color: onTap == null
                  ? context.tones.dim
                  : Tokens.legibleAccent(context.source('soulseek')),
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          );
    // Large text: the action goes under the subtitle, so the path keeps the
    // row's width.
    final stacked = MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final sub = Text(
      subtitle,
      style: TextStyle(color: context.tones.dim, fontSize: 13),
    );
    return ListTile(
      minTileHeight: 56,
      enabled: onTap != null,
      leading: Icon(icon, color: context.tones.dim),
      title: Text(
        title,
        style: TextStyle(color: context.tones.text, fontSize: 16),
      ),
      subtitle: stacked && actionText != null
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [sub, const SizedBox(height: 4), actionText],
            )
          : sub,
      trailing: stacked ? null : actionText,
      onTap: onTap,
    );
  }
}

class _StopButton extends StatelessWidget {
  const _StopButton({required this.onPressed});
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final red = context.status(Tokens.accentRed);
    return SizedBox(
      width: double.infinity,
      child: OutlinedButton.icon(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size.fromHeight(48),
          foregroundColor: red,
          side: BorderSide(color: red.withValues(alpha: 0.6)),
        ),
        icon: const Icon(Icons.stop_circle_outlined),
        label: const Text('Stop sharing'),
        onPressed: onPressed,
      ),
    );
  }
}

class _Uploads extends StatelessWidget {
  const _Uploads({required this.sharing});
  final IPhoneSharing sharing;

  @override
  Widget build(BuildContext context) {
    final session = sharing.session;
    // Moving first, then waiting; newest first within each.
    final active = [
      for (final u in session?.uploads ?? const <SoulseekUpload>[])
        if (u.state == UploadState.transferring) u,
      for (final u in session?.uploads ?? const <SoulseekUpload>[])
        if (u.state == UploadState.queued) u,
    ];
    final history = sharing.history.records;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading('Uploads now'),
        _Card(
          child: active.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    session?.isConnected == true
                        ? 'No one is downloading from you right now.'
                        : 'Uploads happen only while a session on this iPhone '
                              'is online.',
                    style: TextStyle(color: context.tones.dim, fontSize: 14),
                  ),
                )
              : Column(
                  children: [
                    for (final u in active)
                      _ActiveUpload(
                        upload: u,
                        onCancel: () => unawaited(sharing.cancelUpload(u)),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: 22),
        _Heading(
          'Recent uploads',
          trailing: history.isEmpty
              ? null
              : TextButton(
                  style: TextButton.styleFrom(minimumSize: const Size(48, 44)),
                  onPressed: () => unawaited(sharing.history.clear()),
                  child: const Text('Clear history'),
                ),
        ),
        _Card(
          child: history.isEmpty
              ? Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    'Finished uploads appear here. The last '
                    '${IPhoneUploadHistory.maxEntries} are kept on this '
                    'iPhone, without user names.',
                    style: TextStyle(color: context.tones.dim, fontSize: 14),
                  ),
                )
              : Column(
                  children: [for (final r in history) _HistoryRow(record: r)],
                ),
        ),
      ],
    );
  }
}

class _ActiveUpload extends StatelessWidget {
  const _ActiveUpload({required this.upload, required this.onCancel});
  final SoulseekUpload upload;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final u = upload;
    final accent = context.source('soulseek');
    final moving = u.state == UploadState.transferring;
    final what = moving
        ? '${_size(u.bytes)} of ${_size(u.size)} '
              '(${(u.progress * 100).toStringAsFixed(0)}%)'
        : 'Waiting for a free upload slot';
    final title = SoulseekResultSet.titleFromFilename(u.basename);
    return Semantics(
      container: true,
      label: '$title, to ${u.username}, $what',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
        child: Row(
          children: [
            Expanded(
              child: ExcludeSemantics(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'To ${u.username} · $what',
                      style: TextStyle(color: context.tones.dim, fontSize: 13),
                    ),
                    if (moving) ...[
                      const SizedBox(height: 6),
                      LinearProgressIndicator(
                        value: u.progress,
                        minHeight: 4,
                        color: accent,
                        backgroundColor: accent.withValues(alpha: 0.18),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            IconButton(
              constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
              icon: const Icon(Icons.close_rounded),
              color: context.tones.dim,
              tooltip: 'Stop sending $title',
              onPressed: onCancel,
            ),
          ],
        ),
      ),
    );
  }
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({required this.record});
  final UploadRecord record;

  @override
  Widget build(BuildContext context) {
    final r = record;
    final (label, color) = switch (r.status) {
      'completed' => ('Sent', context.success),
      'cancelled' => ('Cancelled', context.tones.dim),
      'stopped' => ('Stopped: no longer shared', context.tones.dim),
      'interrupted' => ('Stopped: session ended', context.tones.dim),
      _ => ('Failed', context.status(Tokens.accentRed)),
    };
    final amount = r.status == 'completed'
        ? _size(r.size)
        : '${_size(r.sent)} of ${_size(r.size)}';
    final when = MaterialLocalizations.of(context);
    final day = DateUtils.isSameDay(r.at, DateTime.now())
        ? TimeOfDay.fromDateTime(r.at).format(context)
        : when.formatShortMonthDay(r.at);
    final title = SoulseekResultSet.titleFromFilename(r.name);
    return Semantics(
      container: true,
      label: '$title, $label, $amount, $day',
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: context.tones.text, fontSize: 15),
                    ),
                    const SizedBox(height: 2),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: label,
                            style: TextStyle(
                              color: color,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          TextSpan(text: ' · $amount · $day'),
                        ],
                      ),
                      style: TextStyle(color: context.tones.dim, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Explainer extends StatelessWidget {
  const _Explainer();

  @override
  Widget build(BuildContext context) {
    Widget item(IconData icon, String title, String body) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(child: Icon(icon, color: context.tones.dim)),
          const SizedBox(width: 12),
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: '$title  ',
                    style: TextStyle(
                      color: context.tones.text,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  TextSpan(text: body),
                ],
              ),
              style: TextStyle(
                color: context.tones.dim,
                fontSize: 14,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Heading('Downloads, Library and Sharing'),
        _Card(
          child: Column(
            children: [
              item(
                Icons.download_rounded,
                'Downloads',
                'Files downloaded in Mai An (such as Music › Soulseek). '
                    'Known downloads and existing music with unknown origin '
                    'stay private unless you include them.',
              ),
              item(
                Icons.library_music_outlined,
                'Library',
                'All the music Mai An plays on this iPhone.',
              ),
              item(
                Icons.ios_share_rounded,
                'Sharing',
                'Only what you choose here, and only while a session on this '
                    'iPhone is online. Mac Companion shares its own folder.',
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// The informed opt-in: what will be visible, how much, local review of
/// unknown-origin files, and that eligible new music follows. Returns true
/// when library sharing was confirmed and applied, or null/false on cancel.
Future<bool?> showLibrarySharingConsent(
  BuildContext context,
  IPhoneSharing sharing,
) => showFrostedSheet<bool>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  showDragHandle: true,
  builder: (_) => _LibraryConsent(sharing: sharing),
);

class _LibraryConsent extends StatefulWidget {
  const _LibraryConsent({required this.sharing});
  final IPhoneSharing sharing;

  @override
  State<_LibraryConsent> createState() => _LibraryConsentState();
}

class _LibraryConsentState extends State<_LibraryConsent> {
  late bool _downloads =
      widget.sharing.libraryStore.consent?.includeDownloads ?? false;
  bool _includeUnknown = false;
  bool _rights = false;
  bool _confirming = false;
  LibraryShareScope? _scope;
  String? _error;
  String? _notice;
  int _request = 0;
  String? _previewedUnknown;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final mine = ++_request;
    setState(() {
      _scope = null;
      _error = null;
    });
    try {
      final scope = await widget.sharing.previewLibrary(
        includeDownloads: _downloads,
        includeUnknownOrigin: _includeUnknown,
      );
      if (!mounted || mine != _request) return;
      // A change of options must not silently replace the list that was
      // already available for inspection in the open consent sheet.
      final previous = _previewedUnknown;
      _previewedUnknown = scope.unknownFingerprint;
      if (previous != null && previous != scope.unknownFingerprint) {
        setState(() {
          _rights = false;
          _includeUnknown = false;
          _notice ??=
              'Your library changed while the preview was open. Review the updated list.';
        });
        if (scope.includeUnknownOrigin) {
          await _load();
          return;
        }
      }
      setState(() => _scope = scope);
    } on FileSystemException catch (e) {
      if (mounted && mine == _request) setState(() => _error = e.message);
    } catch (e) {
      if (mounted && mine == _request) {
        setState(() => _error = 'Could not read the library.');
      }
    }
  }

  Future<void> _confirm(LibraryShareScope scope) async {
    if (_confirming) return;
    setState(() {
      _confirming = true;
      _notice = null;
      _error = null;
    });
    try {
      await widget.sharing.enableLibrary(
        scope,
        includeDownloads: _downloads,
        includeUnknownOrigin: _includeUnknown,
      );
      if (mounted) Navigator.pop(context, true);
    } on LibraryPreviewChangedException catch (e) {
      if (!mounted) return;
      setState(() {
        _confirming = false;
        _rights = false;
        _notice = e.message;
      });
      unawaited(_load());
    } on FileSystemException catch (e) {
      if (!mounted) return;
      setState(() {
        _confirming = false;
        _rights = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      debugPrint('Sharing confirm: ${e.runtimeType}');
      setState(() {
        _confirming = false;
        _rights = false;
        _notice = 'Could not update sharing. Review the list and try again.';
      });
      unawaited(_load());
    }
  }

  Future<void> _showSongs({
    required String title,
    required String subtitle,
    required String root,
    required List<ShareEntry> items,
  }) => showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    builder: (_) => _LocalSongsSheet(
      title: title,
      subtitle: subtitle,
      root: root,
      items: items,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final scope = _scope;
    final review = widget.sharing.reviewReason;
    final reviewing = widget.sharing.source == IPhoneShareSource.library;
    final h = Tokens.pagePad(context);
    final warn = context.status(Tokens.amber);
    final text = TextStyle(
      color: context.tones.text,
      fontSize: 15,
      height: 1.3,
    );
    final dim = TextStyle(color: context.tones.dim, fontSize: 14, height: 1.3);
    Widget bullet(String s) => Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('•  ', style: text),
          Expanded(child: Text(s, style: text)),
        ],
      ),
    );
    final canConfirm = scope != null && _rights && !_confirming;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.88,
      ),
      child: ListView(
        shrinkWrap: true,
        padding: EdgeInsets.fromLTRB(
          h,
          0,
          h,
          24 + MediaQuery.viewPaddingOf(context).bottom,
        ),
        children: [
          Semantics(
            header: true,
            child: Text(
              reviewing ? 'Review library sharing' : 'Share your library?',
              style: TextStyle(
                color: context.tones.text,
                fontSize: 22,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (review != null) ...[
            const SizedBox(height: 6),
            Text('$review Confirm again to resume sharing.', style: text),
          ],
          if (_notice != null) ...[
            const SizedBox(height: 10),
            _Card(
              border: warn.withValues(alpha: 0.6),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(_notice!, style: text),
              ),
            ),
          ],
          const SizedBox(height: 12),
          Text(
            'If you confirm, Soulseek users can browse and download these '
            'songs during an online session on this iPhone.',
            style: text,
          ),
          const SizedBox(height: 10),
          Semantics(
            liveRegion: true,
            child: _Card(
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: switch ((scope, _error)) {
                  (_, final String e) => Text(e, style: text),
                  (null, _) => Row(
                    children: [
                      const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text('Counting eligible songs…', style: text),
                      ),
                    ],
                  ),
                  (final LibraryShareScope s, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        s.files == 0
                            ? '0 songs selected'
                            : '${_songs(s.files)} · ${_size(s.bytes)}',
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text('From Files › Mai An › Music', style: dim),
                      if (reviewing) ...[
                        const SizedBox(height: 4),
                        Text(
                          'This preview does not change what peers can see.',
                          style: dim,
                        ),
                      ] else if (s.files == 0 &&
                          (s.unknownOrigin.isNotEmpty ||
                              s.downloadsLeftOut > 0)) ...[
                        const SizedBox(height: 4),
                        Text(
                          'Existing downloads and unreviewed files stay '
                          'private unless included below.',
                          style: dim,
                        ),
                      ],
                      for (final (name, n) in s.folders.take(4))
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            '${name.isEmpty ? 'Music (top level)' : name} · ${_songs(n)}',
                            softWrap: true,
                            style: dim,
                          ),
                        ),
                      if (s.folders.length > 4)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            'and ${_count(s.folders.length - 4)} more folders',
                            softWrap: true,
                            style: dim,
                          ),
                        ),
                      if (s.entries.isNotEmpty) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton.icon(
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 48),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                                vertical: 8,
                              ),
                              foregroundColor: Tokens.legibleAccent(
                                context.source('soulseek'),
                              ),
                            ),
                            icon: const Icon(Icons.list_alt_rounded, size: 18),
                            label: Text('See ${_songs(s.files)} to share'),
                            onPressed: () => unawaited(
                              _showSongs(
                                title: 'Songs to share',
                                subtitle:
                                    'These ${_songs(s.files)} (${_size(s.bytes)}) '
                                    'will be visible to Soulseek peers while '
                                    'online.',
                                root: s.root,
                                items: s.entries,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                },
              ),
            ),
          ),
          if (scope != null &&
              (scope.provenanceUnreadable || scope.provenanceIncomplete)) ...[
            const SizedBox(height: 10),
            _Card(
              border: warn.withValues(alpha: 0.6),
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Text(
                  scope.provenanceUnreadable
                      ? 'Download history could not be read, so existing files '
                            'outside Soulseek folders are treated as unknown '
                            'origin and kept private unless you include them.'
                      : 'Older download records are no longer kept, so '
                            'unrecorded files stay private as unknown origin '
                            'unless you review and include them.',
                  style: text,
                ),
              ),
            ),
          ],
          const SizedBox(height: 8),
          bullet(
            'New music you add to Music (outside downloads) is shared '
            'automatically.',
          ),
          if (scope != null)
            bullet(
              [
                _downloads
                    ? 'Known downloads are included.'
                    : 'Known downloads left out: '
                          '${_count(scope.downloadsLeftOut)} '
                          'file${scope.downloadsLeftOut == 1 ? '' : 's'}.',
                if (scope.unknownOrigin.isNotEmpty)
                  _includeUnknown
                      ? 'Including ${_count(scope.unknownOrigin.length)} '
                            'reviewed existing '
                            'song${scope.unknownOrigin.length == 1 ? '' : 's'} '
                            'with unknown origin.'
                      : 'Existing music with unknown origin left out: '
                            '${_count(scope.unknownOriginLeftOut)} '
                            'song${scope.unknownOriginLeftOut == 1 ? '' : 's'}.',
                if (scope.otherLeftOut > 0)
                  '${_count(scope.otherLeftOut)} other '
                      'file${scope.otherLeftOut == 1 ? ' is' : 's are'} not '
                      'eligible (hidden, partial, linked, unsupported or '
                      'deleted).',
              ].join(' '),
            ),
          bullet('Nothing outside Music, and nothing while you are offline.'),
          bullet('Turn it off any time: active and waiting uploads stop.'),
          const SizedBox(height: 8),
          Material(
            type: MaterialType.transparency,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (scope != null && scope.unknownOrigin.isNotEmpty) ...[
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: _includeUnknown,
                    onChanged: _confirming
                        ? null
                        : (v) {
                            setState(() => _includeUnknown = v ?? false);
                            unawaited(_load());
                          },
                    title: Text(
                      'Also share existing music with unknown origin',
                      style: text,
                    ),
                    subtitle: Text(
                      'Off by default. Mai An can’t tell if these '
                      '${_songs(scope.unknownOrigin.length)} '
                      '(${_size(scope.unknownOriginBytes)}) were added by you '
                      'or downloaded earlier.',
                      style: dim,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size.fromHeight(48),
                        foregroundColor: context.tones.text,
                        side: BorderSide(color: context.tones.surface2),
                      ),
                      icon: const Icon(Icons.visibility_outlined),
                      label: Text(
                        'See ${_songs(scope.unknownOrigin.length)} with '
                        'unknown origin',
                      ),
                      onPressed: () => unawaited(
                        _showSongs(
                          title: 'Existing music with unknown origin',
                          subtitle:
                              'Mai An has no reliable record of how these '
                              '${_songs(scope.unknownOrigin.length)} '
                              '(${_size(scope.unknownOriginBytes)}) entered '
                              'Music. They stay private unless you include '
                              'them.',
                          root: scope.root,
                          items: scope.unknownOrigin,
                        ),
                      ),
                    ),
                  ),
                ],
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _downloads,
                  onChanged: _confirming
                      ? null
                      : (v) {
                          setState(() => _downloads = v ?? false);
                          unawaited(_load());
                        },
                  title: Text('Also share downloaded music', style: text),
                  subtitle: Text(
                    'Off: Soulseek folders and recorded downloads stay '
                    'private.',
                    style: dim,
                  ),
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  value: _rights,
                  onChanged: _confirming
                      ? null
                      : (v) => setState(() => _rights = v ?? false),
                  title: Text(
                    'I have the right to share this music',
                    style: text,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                backgroundColor: context.source('soulseek'),
                foregroundColor: Tokens.onAccent(context.source('soulseek')),
              ),
              onPressed: canConfirm ? () => unawaited(_confirm(scope)) : null,
              child: Text(
                _confirming
                    ? 'Checking library…'
                    : scope == null
                    ? 'Share library'
                    : scope.files > 0
                    ? 'Share ${_songs(scope.files)}'
                    : 'Share new music only',
              ),
            ),
          ),
          const SizedBox(height: 6),
          SizedBox(
            width: double.infinity,
            child: TextButton(
              style: TextButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
              ),
              onPressed: _confirming ? null : () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Local read-only list of affected songs so the user can see exact files
/// before consenting. Everything wraps naturally with zero ellipses.
class _LocalSongsSheet extends StatelessWidget {
  const _LocalSongsSheet({
    required this.title,
    required this.subtitle,
    required this.root,
    required this.items,
  });
  final String title;
  final String subtitle;
  final String root;
  final List<ShareEntry> items;

  String _relativeFolder(String path) {
    final rel = path.startsWith('$root/')
        ? path.substring(root.length + 1)
        : path;
    final cut = rel.lastIndexOf('/');
    return cut <= 0 ? 'Music (top level)' : rel.substring(0, cut);
  }

  @override
  Widget build(BuildContext context) {
    final h = Tokens.pagePad(context);
    final bottom = 24 + MediaQuery.viewPaddingOf(context).bottom;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(h, 0, h, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    title,
                    style: TextStyle(
                      color: context.tones.text,
                      fontSize: 20,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  subtitle,
                  style: TextStyle(
                    color: context.tones.dim,
                    fontSize: 14,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: EdgeInsets.fromLTRB(h, 4, h, 12),
              itemCount: items.length,
              separatorBuilder: (_, _) =>
                  Divider(height: 1, color: context.tones.surface2),
              itemBuilder: (context, i) {
                final e = items[i];
                final name = _lastPart(e.path);
                final folder = _relativeFolder(e.path);
                final size = _size(e.size);
                return Semantics(
                  container: true,
                  label: '$name, in $folder, $size',
                  child: ExcludeSemantics(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            name,
                            softWrap: true,
                            style: TextStyle(
                              color: context.tones.text,
                              fontSize: 15,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            '$folder · $size',
                            softWrap: true,
                            style: TextStyle(
                              color: context.tones.dim,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(h, 8, h, bottom),
            child: FilledButton(
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(48),
                backgroundColor: context.source('soulseek'),
                foregroundColor: Tokens.onAccent(context.source('soulseek')),
              ),
              onPressed: () => Navigator.pop(context),
              child: const Text('Done'),
            ),
          ),
        ],
      ),
    );
  }
}

/// Settings' and the Soulseek sheet's row into Sharing.
class IPhoneSharingRow extends StatelessWidget {
  const IPhoneSharingRow({
    super.key,
    required this.sharing,
    required this.pickFolder,
    this.dense = false,
  });
  final IPhoneSharing sharing;
  final ShareFolderPicker pickFolder;
  final bool dense;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([sharing, ?sharing.session?.listenable]),
    builder: (context, _) => ListTile(
      contentPadding: dense ? EdgeInsets.zero : null,
      minTileHeight: 52,
      leading: Icon(Icons.ios_share_rounded, color: context.tones.dim),
      title: Text(
        'Sharing',
        style: TextStyle(color: context.tones.text, fontSize: dense ? 14 : 16),
      ),
      subtitle: Text(
        sharingSummary(sharing),
        style: TextStyle(color: context.tones.dim, fontSize: dense ? 12 : 13),
      ),
      trailing: Icon(Icons.chevron_right_rounded, color: context.tones.dim),
      onTap: () => showIPhoneSharing(context, sharing, pickFolder: pickFolder),
    ),
  );
}
