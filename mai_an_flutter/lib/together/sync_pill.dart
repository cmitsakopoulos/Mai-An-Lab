import 'dart:async';

import 'package:flutter/material.dart';

import '../sync/p2p_link.dart' show p2pRelayed;
import '../sync/sync_manager.dart';
import '../ui/frost.dart' show showFrostedSheet;
import '../ui/tokens.dart';

/// Concise description of the phone's active link for the Hub's network pill
/// and its details sheet.
@immutable
class HubNetworkInfo {
  const HubNetworkInfo({
    required this.icon,
    required this.label,
    required this.detail,
    required this.reason,
    this.encrypted = false,
    this.warn = false,
  });

  final IconData icon;
  final String label;
  final String detail;
  final String reason;
  final bool encrypted;
  final bool warn;
}

/// Describes the current connection concisely for the left Hub pill.
HubNetworkInfo describeHubNetwork(CompanionSyncManager m) {
  if (m.captivePortal) {
    return const HubNetworkInfo(
      icon: Icons.warning_amber_rounded,
      label: 'Wi-Fi sign-in',
      detail: 'Captive portal detected — hidden and encrypted',
      reason: 'Sign in to this Wi-Fi in your browser if needed.',
      encrypted: true,
      warn: true,
    );
  }
  switch (m.currentVia) {
    case 'cable':
      return const HubNetworkInfo(
        icon: Icons.usb_rounded,
        label: 'USB cable',
        detail: 'Direct over USB cable',
        reason: 'Fast local transfer over the cable.',
      );
    case 'wifi':
      return HubNetworkInfo(
        icon: Icons.wifi_rounded,
        label: 'Private Wi-Fi',
        detail: 'Fast local link on this Wi-Fi',
        reason: m.lanCanTrust
            ? 'Matched a trusted private router.'
            : 'Connected directly on this local network.',
      );
    case 'remote':
      final relayed = p2pRelayed(m.remote?.status() ?? const {}) == true;
      final pathWord = relayed ? 'Relay' : 'Direct';
      final t = m.currentTransport;
      final label = switch (t) {
        'cell' => 'Mobile · $pathWord',
        'vpn' => 'VPN · $pathWord',
        _ =>
          m.lanTrusted
              ? 'Private Wi-Fi · $pathWord'
              : 'Public Wi-Fi · $pathWord',
      };
      final encWord = m.isPqEncrypted ? 'Post-quantum mTLS' : 'Encrypted mTLS';
      final detail = relayed ? '$encWord via relay' : '$encWord · direct';
      final reason = switch (t) {
        'cell' => 'Connected over mobile data.',
        'vpn' => 'Connected through a VPN.',
        _ =>
          m.onDirectPrivateLan
              ? 'Unrecognized router — hidden on this Wi-Fi.'
              : 'Away from your home network.',
      };
      return HubNetworkInfo(
        icon: t == 'vpn' ? Icons.vpn_lock_rounded : Icons.lock_rounded,
        label: label,
        detail: detail,
        reason: reason,
        encrypted: true,
      );
    default:
      if (m.trying != null) {
        return const HubNetworkInfo(
          icon: Icons.wifi_find_rounded,
          label: 'Connecting…',
          detail: 'Looking for your computer',
          reason: 'Connecting over the safest path available.',
        );
      }
      return const HubNetworkInfo(
        icon: Icons.cloud_off_rounded,
        label: 'Offline',
        detail: 'Not connected',
        reason: 'Tap Sync to try connecting again.',
      );
  }
}

/// Shortens sync progress / result strings so the right Sync pill stays
/// compact at the same height as the network pill.
String shortenSyncMessage(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return 'Sync';
  final low = s.toLowerCase();
  if (low.contains('up to date') || low.contains('nothing new')) {
    return 'Up to date';
  }
  if (low.contains('couldn’t') ||
      low.contains("couldn't") ||
      low.contains('failed') ||
      low.contains('error')) {
    return 'Failed';
  }
  if (low.contains('offline') ||
      low.contains('not connected') ||
      low.contains('unreachable')) {
    return 'Offline';
  }
  if (low.contains('asking') ||
      low.contains('reaching') ||
      low.contains('connecting')) {
    return 'Syncing…';
  }
  if (low.contains('sending') || low.contains('push')) return 'Sending…';
  if (low.contains('fetching') || low.contains('pull')) return 'Fetching…';
  if (low.contains('synced') || low.contains('done')) return 'Synced';
  if (low.startsWith('connected')) return 'Connected';
  return s.length <= 14 ? s : 'Syncing…';
}

/// Hub action bar under the stage: concise network/security pill on the left
/// and a matched-height "Sync" pill on the right, using the exact same single-
/// row vertical footprint as the original sync pill.
class SyncPill extends StatefulWidget {
  const SyncPill({super.key, required this.manager, this.onOpenDevices});
  final CompanionSyncManager manager;
  final VoidCallback? onOpenDevices;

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

  /// How long a brief sync outcome stays on the Sync pill.
  static const _tells = Duration(seconds: 4);

  String? _said;
  bool _failed = false;
  Timer? _tell, _minute;
  bool _asking = false;

  @override
  void initState() {
    super.initState();
    m.addListener(_changed);
    m.librarySync?.step.addListener(_changed);
    _minute = Timer.periodic(const Duration(seconds: 30), (_) => _changed());
  }

  @override
  void didUpdateWidget(SyncPill oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.manager, m)) return;
    oldWidget.manager.removeListener(_changed);
    oldWidget.manager.librarySync?.step.removeListener(_changed);
    m.addListener(_changed);
    m.librarySync?.step.addListener(_changed);
  }

  @override
  void dispose() {
    m.removeListener(_changed);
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
      _failed = false;
    });
    String said;
    var failed = false;
    try {
      said = await m.syncNow();
      final low = said.toLowerCase();
      failed =
          low.contains('couldn’t') ||
          low.contains("couldn't") ||
          low.contains('failed') ||
          low.contains('offline') ||
          low.contains('not connected');
    } catch (e) {
      debugPrint('sync now: $e');
      said = 'Failed';
      failed = true;
    }
    if (!mounted) return;
    setState(() {
      _asking = false;
      _said = shortenSyncMessage(said);
      _failed = failed;
    });
    _tell = Timer(_tells, () {
      if (mounted) setState(() => _said = null);
    });
  }

  static String _ago(DateTime t) => switch (DateTime.now().difference(t)) {
    final d when d.inMinutes < 1 => 'Synced just now',
    final d when d.inHours < 1 => 'Synced ${d.inMinutes} min ago',
    final d when d.inDays < 1 => 'Synced ${d.inHours} h ago',
    final d => 'Synced ${d.inDays} d ago',
  };

  void _openNetworkSheet() {
    unawaited(
      showFrostedSheet<void>(
        context: context,
        showDragHandle: true,
        dismissOnHandleTap: true,
        builder: (ctx) => _NetworkTrustSheet(
          manager: m,
          ago: _ago,
          onOpenDevices: widget.onOpenDevices,
        ),
      ),
    );
  }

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
    final net = describeHubNetwork(m);
    final syncLabel = switch ((step, _asking, _said)) {
      (final s?, _, _) => shortenSyncMessage(s.said),
      (_, true, _) => 'Syncing…',
      (_, _, final said?) => said,
      _ => 'Sync',
    };
    final syncEdge = on
        ? context.tones.tintEdge(accent)
        : _said != null
        ? context.tones.tintEdge(_failed ? context.warning : context.success)
        : context.tones.edge;
    final netEdge = net.warn
        ? context.tones.tintEdge(context.warning)
        : context.tones.edge;
    final netIconColor = net.warn
        ? context.warning
        : net.encrypted
        ? accent
        : context.tones.dim;

    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.6,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: Semantics(
              button: true,
              label: '${net.label}. ${net.detail}',
              child: Material(
                color: context.tones.surface,
                shape: StadiumBorder(
                  side: BorderSide(color: netEdge, width: Tokens.edgeWidth),
                ),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: _openNetworkSheet,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 9, 13, 9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(net.icon, size: 18, color: netIconColor),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            net.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.tones.text,
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Semantics(
            button: true,
            liveRegion: on || _said != null,
            child: Material(
              color: context.tones.surface,
              shape: StadiumBorder(
                side: BorderSide(color: syncEdge, width: Tokens.edgeWidth),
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
                        child: Icon(
                          Icons.sync_rounded,
                          size: 18,
                          color: _said != null && _failed
                              ? context.warning
                              : accent,
                        ),
                      ),
                      const SizedBox(width: 7),
                      Text(
                        syncLabel,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NetworkTrustSheet extends StatefulWidget {
  const _NetworkTrustSheet({
    required this.manager,
    required this.ago,
    this.onOpenDevices,
  });
  final CompanionSyncManager manager;
  final String Function(DateTime) ago;
  final VoidCallback? onOpenDevices;

  @override
  State<_NetworkTrustSheet> createState() => _NetworkTrustSheetState();
}

class _NetworkTrustSheetState extends State<_NetworkTrustSheet> {
  bool _busy = false;
  String? _error;

  Future<void> _toggleTrust(bool trusted) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final ok = await widget.manager.setCurrentNetworkTrusted(trusted);
      if (!mounted) return;
      if (ok) {
        Navigator.of(context).pop();
      } else {
        setState(() {
          _busy = false;
          _error = 'Could not read the router address right now.';
        });
      }
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = 'Could not update this network setting.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.manager;
    final net = describeHubNetwork(m);
    final at = m.librarySync?.lastAt;
    final accent = Theme.of(context).colorScheme.primary;
    final canToggle = m.canToggleNetworkTrust;
    final isPrivate = m.lanTrusted;

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  net.icon,
                  size: 22,
                  color: net.warn
                      ? context.warning
                      : net.encrypted
                      ? accent
                      : context.tones.text,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    net.label,
                    style: TextStyle(
                      color: context.tones.text,
                      fontSize: 17,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              net.detail,
              style: TextStyle(color: context.tones.text, fontSize: 14),
            ),
            const SizedBox(height: 4),
            Text(
              net.reason,
              style: TextStyle(color: context.tones.dim, fontSize: 13),
            ),
            if (at != null) ...[
              const SizedBox(height: 10),
              Text(
                widget.ago(at),
                style: TextStyle(color: context.tones.dim, fontSize: 12.5),
              ),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(
                _error!,
                style: TextStyle(color: context.warning, fontSize: 13),
              ),
            ],
            if (canToggle) ...[
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                child: FilledButton.tonalIcon(
                  onPressed: _busy ? null : () => _toggleTrust(!isPrivate),
                  icon: _busy
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Icon(
                          isPrivate ? Icons.lock_rounded : Icons.wifi_rounded,
                          size: 18,
                        ),
                  label: Text(
                    isPrivate
                        ? 'Use encrypted link on this Wi-Fi'
                        : 'Mark as private Wi-Fi',
                  ),
                ),
              ),
              const SizedBox(height: 6),
              Text(
                isPrivate
                    ? 'Hides your computer from this Wi-Fi and routes through post-quantum mTLS.'
                    : 'Remembers this router for faster local transfers. Only use on Wi-Fi you own.',
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            ],
            if (widget.onOpenDevices case final open?) ...[
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: TextButton(
                  onPressed: () {
                    Navigator.of(context).pop();
                    open();
                  },
                  child: const Text('Devices & Sync'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
