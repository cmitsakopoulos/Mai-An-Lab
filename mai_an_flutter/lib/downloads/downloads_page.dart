import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_core/download_jobs.dart' as remote;

import '../data/library_repository.dart' show Track;
import '../library/browse_controller.dart' show LibraryView;
import '../library/coming_ui.dart';
import '../library/library_controller.dart';
import '../soulseek/soulseek_ui.dart'
    show SoulseekDownloadRow, ResumeDirectDownloads;
import '../sync/coming.dart';
import '../sync/sync_manager.dart' show CompanionSyncManager;
import '../ui/anchored_menu.dart';
import '../ui/iphone_sides.dart';
import '../ui/page_header.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'download_dock.dart' show DownloadJobRow, RemoteDownloadJobRow;
import 'download_queue.dart';
import 'household_downloads.dart' show HouseholdDownloads;
import 'quality_selector.dart';

/// Opens the pushed Downloads page (D1, C1).
Future<void> openDownloadsPage(
  BuildContext context, {
  required DownloadQueue queue,
  required void Function(String text) onSnack,
  void Function(LibraryView view, String name)? onOpenInLibrary,
  void Function(String query, String source)? onSearchAgain,
  CompanionSyncManager? sync,
  LibraryController? library,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => DownloadsPage(
      queue: queue,
      onSnack: onSnack,
      onOpenInLibrary: onOpenInLibrary,
      onSearchAgain: onSearchAgain,
      sync: sync,
      library: library,
    ),
  ),
);

/// Full-screen Downloads page: **Between your devices**, the library's songs on
/// their way here, while there are any; then **Now** (live queue, Soulseek
/// transfers, household jobs) and **History** (household-wide synced records,
/// newest first, grouped by day).
class DownloadsPage extends StatefulWidget {
  const DownloadsPage({
    super.key,
    required this.queue,
    required this.onSnack,
    this.onOpenInLibrary,
    this.onSearchAgain,
    this.sync,
    this.library,
  });

  /// For the songs on their way here from the household's other devices, over
  /// the rest.
  final CompanionSyncManager? sync;
  final LibraryController? library;

  final DownloadQueue queue;
  final void Function(String text) onSnack;
  final void Function(LibraryView view, String name)? onOpenInLibrary;
  final void Function(String query, String source)? onSearchAgain;

  @override
  State<DownloadsPage> createState() => _DownloadsPageState();
}

class _DownloadsPageState extends State<DownloadsPage> {
  final Set<String> _removingIds = {};
  final _now = RevealRows();

  /// The history already shown; what comes to it later unfolds.
  Set<String>? _known;

  Future<void> _confirmClear(BuildContext context) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clear download history?'),
        content: const Text(
          'This removes every entry from every device in the household.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await widget.queue.household?.clearHistory();
    }
  }

  Future<void> _confirmRemove(BuildContext context, DownloadRecord rec) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove from history?'),
        content: Text(
          'Remove "${rec.title}" from every device in the household?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final noMotion = MediaQuery.disableAnimationsOf(this.context);
    if (!noMotion) {
      setState(() => _removingIds.add(rec.id));
      await Future<void>.delayed(Tokens.motionFast);
    }
    await widget.queue.household?.removeHistory(rec.id);
    if (mounted) setState(() => _removingIds.remove(rec.id));
  }

  void _retry(BuildContext context, DownloadRecord rec) {
    final req = rec.request;
    if (req == null || rec.source == 'soulseek') {
      if (widget.onSearchAgain != null) {
        Navigator.of(context).pop();
        widget.onSearchAgain!(rec.title, rec.source);
      } else {
        widget.onSnack('Search for "${rec.title}" again to retry.');
      }
      return;
    }
    final record = <String, Object?>{
      ...req,
      'source': rec.source,
      'media_type': rec.kind == 'folder' ? 'album' : rec.kind,
      'name': rec.title,
      'ui_title': rec.title,
      'artist': rec.artist,
    };
    unawaited(
      showQualitySelectorBatch(
        context,
        records: [record],
        queue: widget.queue,
        defaultQuality: rec.tier,
        onSnack: (msg, {icon}) => widget.onSnack(msg),
      ),
    );
  }

  String _dayLabel(DateTime dt, DateTime now) {
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(dt.year, dt.month, dt.day);
    final diff = today.difference(day).inDays;
    if (diff == 0) return 'Today';
    if (diff == 1) return 'Yesterday';
    const months = [
      'Jan',
      'Feb',
      'Mar',
      'Apr',
      'May',
      'Jun',
      'Jul',
      'Aug',
      'Sep',
      'Oct',
      'Nov',
      'Dec',
    ];
    return '${dt.day} ${months[dt.month - 1]}${dt.year == now.year ? '' : ' ${dt.year}'}';
  }

  @override
  Widget build(BuildContext context) => IPhoneSides(child: _page(context));

  Widget _page(BuildContext context) {
    final hPad = Tokens.pagePad(context);
    return Scaffold(
      backgroundColor: context.tones.bg,
      body: ListenableBuilder(
        listenable: Listenable.merge([
          widget.queue,
          widget.queue.household,
          widget.sync?.coming,
        ]),
        builder: (context, _) {
          final jobs = widget.queue.jobs;
          final transfers = widget.queue.soulseek?.transfers ?? const [];
          final addressed =
              widget.queue.household?.jobs ?? const <remote.DownloadJob>[];
          final history =
              widget.queue.household?.history ?? const <DownloadRecord>[];
          final hasNow =
              jobs.isNotEmpty || transfers.isNotEmpty || addressed.isNotEmpty;
          final fromDevices =
              widget.library?.grey.any(
                (t) => widget.sync?.coming.of(t.songUid) != null,
              ) ??
              false;
          final now = DateTime.now();

          final known = _known ??= {for (final rec in history) rec.id};
          final historyWidgets = <Widget>[];
          String? lastDay;
          for (final rec in history) {
            final dt = DateTime.fromMillisecondsSinceEpoch(rec.sortTime);
            final day = _dayLabel(dt, now);
            if (day != lastDay) {
              lastDay = day;
              historyWidgets.add(
                Padding(
                  key: ValueKey('day-$day'),
                  padding: const EdgeInsets.only(top: 12, bottom: 6),
                  child: Text(
                    day.toUpperCase(),
                    style: TextStyle(
                      color: context.tones.dim,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
              );
            }
            final removing = _removingIds.contains(rec.id);
            historyWidgets.add(
              Reveal(
                key: ValueKey('hist-${rec.id}'),
                arrives: known.add(rec.id),
                duration: Tokens.motionFast,
                child: removing
                    ? null
                    : Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _HistoryRow(
                          record: rec,
                          onOpen:
                              rec.outcome == DownloadOutcome.done &&
                                  rec.kind != HouseholdDownloads.fromDevices &&
                                  widget.onOpenInLibrary != null
                              ? () {
                                  Navigator.of(context).pop();
                                  widget.onOpenInLibrary!(
                                    rec.kind == 'track'
                                        ? LibraryView.tracks
                                        : LibraryView.albums,
                                    rec.title,
                                  );
                                }
                              : null,
                          onRetry: rec.outcome == DownloadOutcome.failed
                              ? () => _retry(context, rec)
                              : null,
                          onSearchAgain:
                              widget.onSearchAgain == null ||
                                  rec.kind == HouseholdDownloads.fromDevices
                              ? null
                              : () {
                                  Navigator.of(context).pop();
                                  widget.onSearchAgain!(rec.title, rec.source);
                                },
                          onRemove: widget.queue.household == null
                              ? null
                              : () => unawaited(_confirmRemove(context, rec)),
                        ),
                      ),
              ),
            );
          }

          return PageHeader(
            title: 'Downloads',
            leading: HeaderAction(
              icon: Icons.arrow_back_rounded,
              tooltip: 'Back',
              onPressed: () => Navigator.of(context).maybePop(),
            ),
            actions: [
              if (history.isNotEmpty && widget.queue.household != null)
                TextButton(
                  onPressed: () => unawaited(_confirmClear(context)),
                  child: const Text('Clear history'),
                ),
            ],
            child: Builder(
              builder: (context) {
                final top = HeaderInsets.topOf(context);
                return ListView(
                  padding: EdgeInsets.fromLTRB(hPad, top + 8, hPad, 32),
                  children: [
                    if ((widget.sync, widget.library) case (
                      final sync?,
                      final library?,
                    ))
                      _FromDevices(
                        sync: sync,
                        library: library,
                        say: widget.onSnack,
                      ),
                    if (hasNow || !fromDevices) const _SectionTitle('Now'),
                    if (widget.queue.soulseek case final s? when s.isIPhone)
                      ResumeDirectDownloads(session: s),
                    ..._now.of(changed: () => setState(() {}), [
                      if (!hasNow && !fromDevices)
                        Padding(
                          key: const ValueKey('nothing'),
                          padding: const EdgeInsets.symmetric(vertical: 12),
                          child: Text(
                            'Nothing downloading',
                            style: TextStyle(
                              color: context.tones.dim,
                              fontSize: 13,
                            ),
                          ),
                        ),
                      for (final job in addressed)
                        Padding(
                          key: ValueKey('remote-${job.uid}'),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: RemoteDownloadJobRow(widget.queue, job),
                        ),
                      for (final t in transfers)
                        Padding(
                          key: ValueKey('slsk-${t.id}'),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: SoulseekDownloadRow(
                            transfer: t,
                            session: widget.queue.soulseek!,
                          ),
                        ),
                      for (final job in jobs)
                        Padding(
                          key: ValueKey('job-${job.id}'),
                          padding: const EdgeInsets.only(bottom: 8),
                          child: DownloadJobRow(
                            job: job,
                            queue: widget.queue,
                            onSnack: widget.onSnack,
                          ),
                        ),
                    ]),
                    const SizedBox(height: 12),
                    const _SectionTitle('History'),
                    if (history.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          'Finished and failed downloads from every device in '
                          'your household appear here.',
                          style: TextStyle(
                            color: context.tones.dim,
                            fontSize: 13,
                          ),
                        ),
                      )
                    else
                      ...historyWidgets,
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }
}

/// The library's songs coming to this phone from the household's other
/// devices: how far they are, those that failed first, the one that just came,
/// the one under way, and the next few.
class _FromDevices extends StatefulWidget {
  const _FromDevices({
    required this.sync,
    required this.library,
    required this.say,
  });
  final CompanionSyncManager sync;
  final LibraryController library;
  final void Function(String) say;

  @override
  State<_FromDevices> createState() => _FromDevicesState();
}

class _FromDevicesState extends State<_FromDevices> {
  static const _shown = 30;
  final _rows = RevealRows();

  CompanionSyncManager get sync => widget.sync;
  LibraryController get library => widget.library;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([sync.coming, library]),
    builder: (context, _) {
      final by = <ComingState, List<Track>>{};
      for (final t in library.grey) {
        final s = sync.coming.of(t.songUid);
        // Of those that came only the last: its tick stays until the next.
        if (s == null ||
            s == ComingState.came && t.songUid != sync.coming.last) {
          continue;
        }
        (by[s] ??= []).add(t);
      }
      final songs = [
        for (final s in [
          ComingState.failed,
          ComingState.came,
          ComingState.now,
          ComingState.waiting,
        ])
          ...?by[s],
      ];
      final more = songs.length - _shown;
      return Reveal(
        child: songs.isEmpty && !sync.coming.paused
            ? null
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const _SectionTitle('Between your devices'),
                  ComingCard(
                    sync: sync,
                    songs: library.grey,
                    say: widget.say,
                    listed: true,
                    margin: const EdgeInsets.only(bottom: 8),
                  ),
                  ..._rows.of(changed: () => setState(() {}), [
                    for (final t in songs.take(_shown))
                      ComingRow(
                        key: ValueKey('coming-${t.songUid}'),
                        sync: sync,
                        track: t,
                        say: widget.say,
                      ),
                  ]),
                  if (more > 0)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 10),
                      child: Text(
                        'and $more more',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                ],
              ),
      );
    },
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: TextStyle(
        color: context.tones.text,
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _HistoryRow extends StatelessWidget {
  const _HistoryRow({
    required this.record,
    this.onOpen,
    this.onRetry,
    this.onSearchAgain,
    this.onRemove,
  });

  final DownloadRecord record;
  final VoidCallback? onOpen;
  final VoidCallback? onRetry;
  final VoidCallback? onSearchAgain;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final failed = record.outcome == DownloadOutcome.failed;
    final devices = record.kind == HouseholdDownloads.fromDevices;
    final srcColor = context.source(record.source);
    final meta = <String>[
      if (record.artist.isNotEmpty) record.artist,
      if (record.trackCount > 1 && !devices) '${record.trackCount} tracks',
      if (record.format != null && record.format!.isNotEmpty) record.format!,
      if (record.deviceName != null && record.deviceName!.isNotEmpty)
        record.deviceName!,
    ].join(' · ');

    return Material(
      color: failed
          ? context.warning.withValues(alpha: 0.08)
          : context.tones.surface,
      borderRadius: BorderRadius.circular(Tokens.radiusCard),
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        onTap: onOpen,
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 6, 10),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(Tokens.radiusCard),
            border: Border.all(
              color: failed
                  ? context.tones.tintEdge(context.warning)
                  : context.tones.edge,
            ),
          ),
          child: Row(
            children: [
              Icon(
                failed
                    ? Icons.error_outline_rounded
                    : Icons.check_circle_rounded,
                size: 20,
                color: failed ? context.warning : context.success,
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
                            record.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.tones.text,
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
                            devices ? 'DEVICES' : record.source.toUpperCase(),
                            style: TextStyle(
                              color: srcColor,
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    if (meta.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 12,
                        ),
                      ),
                    ],
                    if (failed &&
                        record.reason != null &&
                        record.reason!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        record.reason!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.warning,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: 2),
              if (onRetry != null)
                IconButton(
                  tooltip: 'Retry',
                  icon: const Icon(Icons.refresh_rounded, size: 19),
                  color: context.warning,
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                  onPressed: onRetry,
                ),
              if (onSearchAgain != null || onRemove != null)
                AnchoredMenuButton<String>(
                  tooltip: 'More',
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                  icon: const Icon(Icons.more_vert_rounded, size: 18),
                  onSelected: (v) {
                    if (v == 'search') onSearchAgain?.call();
                    if (v == 'remove') onRemove?.call();
                  },
                  items: () => [
                    if (onSearchAgain != null)
                      const AnchoredMenuItem(
                        value: 'search',
                        label: 'Search again',
                        leading: Icon(Icons.search_rounded, size: 20),
                      ),
                    if (onRemove != null)
                      AnchoredMenuItem(
                        value: 'remove',
                        label: 'Remove',
                        leading: Icon(
                          Icons.delete_outline_rounded,
                          size: 20,
                          color: context.danger,
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      ),
    );
  }
}
