import 'dart:async';

import 'package:flutter/material.dart';

import '../sync/sync_manager.dart';
import '../ui/tokens.dart';

/// "Sync now" under the Hub's stage: when the library last synced, and with a
/// tap (or the page pulled down) a sync at once. It says what goes on
/// meanwhile, and for a moment how it went.
class SyncPill extends StatefulWidget {
  const SyncPill({super.key, required this.manager});
  final CompanionSyncManager manager;

  @override
  State<SyncPill> createState() => SyncPillState();
}

class SyncPillState extends State<SyncPill>
    with SingleTickerProviderStateMixin {
  CompanionSyncManager get m => widget.manager;

  late final _turn = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  );

  /// How long how it went is shown.
  static const _tells = Duration(seconds: 5);

  /// How the last one went, until [_tell] runs out.
  String? _said;
  Timer? _tell, _minute;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    m.librarySync?.step.addListener(_changed);
    // "2 min ago" stays true.
    _minute = Timer.periodic(const Duration(seconds: 30), (_) => _changed());
  }

  @override
  void didUpdateWidget(SyncPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.manager, m)) return;
    oldWidget.manager.librarySync?.step.removeListener(_changed);
    m.librarySync?.step.addListener(_changed);
  }

  @override
  void dispose() {
    m.librarySync?.step.removeListener(_changed);
    _tell?.cancel();
    _minute?.cancel();
    _turn.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Syncs now; ends when it is over.
  Future<void> sync() async {
    if (_asking) return;
    _tell?.cancel();
    setState(() {
      _asking = true;
      _said = null;
    });
    String said;
    try {
      said = await m.syncNow();
    } catch (e) {
      debugPrint('sync now: $e');
      said = 'Couldn’t sync with ${m.macName()}';
    }
    if (!mounted) return;
    setState(() {
      _asking = false;
      _said = said;
    });
    _tell = Timer(_tells, () => setState(() => _said = null));
  }

  static String _ago(DateTime t) => switch (DateTime.now().difference(t)) {
    final d when d.inMinutes < 1 => 'Synced just now',
    final d when d.inHours < 1 => 'Synced ${d.inMinutes} min ago',
    final d when d.inDays < 1 => 'Synced ${d.inHours} h ago',
    final d => 'Synced ${d.inDays} d ago',
  };

  @override
  Widget build(BuildContext context) {
    final step = m.librarySync?.step.value;
    final on = _asking || step != null;
    final still = MediaQuery.disableAnimationsOf(context);
    if (on && !still) {
      if (!_turn.isAnimating) unawaited(_turn.repeat());
    } else {
      _turn.stop();
    }
    final accent = Theme.of(context).colorScheme.primary;
    final at = m.librarySync?.lastAt;
    final line = switch ((step, _asking, _said)) {
      (final s?, _, _) => s.said,
      (_, true, _) =>
        m.isConnected ? 'Asking ${m.macName()}…' : 'Reaching ${m.macName()}…',
      (_, _, final said?) => said,
      _ => at == null ? null : _ago(at),
    };
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.6,
      child: Semantics(
        button: true,
        liveRegion: on || _said != null,
        child: Material(
          color: context.tones.surface,
          shape: StadiumBorder(
            side: BorderSide(
              color: on ? context.tones.tintEdge(accent) : context.tones.edge,
              width: Tokens.edgeWidth,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: on ? null : () => unawaited(sync()),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 14, 9),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  RotationTransition(
                    turns: _turn,
                    child: Icon(Icons.sync_rounded, size: 18, color: accent),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          if (!on && _said == null)
                            const TextSpan(
                              text: 'Sync now',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                          if (line != null)
                            TextSpan(
                              text: !on && _said == null ? '  ·  $line' : line,
                              style: !on && _said == null
                                  ? TextStyle(color: context.tones.dim)
                                  : null,
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: context.tones.text, fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
