import 'package:flutter/material.dart';

import '../data/library_repository.dart';
import 'sync_manager.dart';

/// Keep on (computer) (5.3 H4), what "Send to the Mac" became: the songs
/// are marked on the computer, which gets them itself on the stream path.
/// Menus ask [companionTarget] what to call it; the action is offered
/// unless the computer keeps every song, and [keepOnComputer] either marks
/// or says why it can't (not paired, not reachable).

/// send.py `CompanionTarget` for `kind == "mac"`.
class CompanionTarget {
  const CompanionTarget(this.name, {required this.paired});
  final String name;
  final bool paired;

  String get label => 'Keep on $name';
  IconData get icon => Icons.computer_rounded;
}

/// send.py `companion_target`: named as well as we know it, paired or not.
CompanionTarget companionTarget(CompanionSyncManager m) =>
    CompanionTarget(m.macName('computer'), paired: m.isPaired);

/// send.py `_reach_mac`: the phone isn't linked, so wake the link and try
/// the USB tunnel and the saved address once. A failure says what to do;
/// tapping Keep again retries.
Future<bool> _reachMac(CompanionSyncManager m, CompanionTarget target) async {
  if (!target.paired) {
    m.host.snack(
      'Not paired with a computer yet. Turn on Companion Server on the computer, then '
      'pair in Hub → Devices & Sync.',
      icon: SyncIcon.linkOff,
      red: true,
    );
    return false;
  }
  try {
    if (!m.enabled || m.isAsleep) await m.start();
    m.touch();
    await m.probeOnce();
  } catch (e) {
    debugPrint('reconnect before send failed: $e');
  }
  if (m.isConnected) return true;
  m.host.snack(
    "Can't reach ${target.name}. Check Companion Server is on and both "
    'devices are on the same Wi-Fi, then tap Keep again.',
    icon: SyncIcon.wifiOff,
    red: true,
  );
  return false;
}

/// Keep [tracks] (this phone's files) on the computer (5.3 H4): the
/// snack says how it went. Returns whether the computer was asked.
Future<bool> keepOnComputer(CompanionSyncManager m, List<Track> tracks) async {
  final paths = [
    for (final t in tracks)
      if (t.path.isNotEmpty) t.path,
  ];
  if (paths.isEmpty) return false;
  final target = companionTarget(m);
  if (!m.isConnected && !await _reachMac(m, target)) return false;
  m.host.snack(await m.keepOnComputer(paths), icon: SyncIcon.upload);
  return true;
}
