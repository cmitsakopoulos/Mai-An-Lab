import 'package:flutter/material.dart';

import '../library/library_dialogs.dart' show confirmDelete;
import '../sync/sync_manager.dart';

/// Whether this phone can forget the device [uid]: one of the household,
/// and not this phone.
bool canForget(CompanionSyncManager m, String uid) =>
    m.selfUid != null &&
    uid != m.selfUid &&
    m.household.any((d) => d.uid == uid);

/// Asks, then forgets the device [uid] on every device of the household.
/// True when it was done.
Future<bool> askForgetDevice(
  BuildContext context,
  CompanionSyncManager m, {
  required String uid,
  required String name,
}) async {
  final only = _onlyOn(m, uid);
  final paired = m.known.all.any((k) => k.uid == uid);
  final ok = await confirmDelete(
    context,
    title: 'Forget $name?',
    message: [
      'It leaves the Hub on all your devices and can’t connect until it is '
          'paired again.${paired ? ' This phone unpairs from it too.' : ''}',
      'Songs, playlists and plays stay in your library'
          '${switch (only) {
            0 => '',
            1 => ', but one song is only on it and won’t play from here',
            _ => ', but $only songs are only on it and won’t play from here',
          }}. '
          'Nothing is deleted on it.',
      if (!m.isConnected)
        'Your other devices hear of it when this phone next connects.',
    ].join('\n\n'),
    confirmLabel: 'Forget',
  );
  if (!ok) return false;
  final done = await m.forgetDevice(uid);
  m.host.snack(
    done ? 'Forgot $name.' : 'Could not forget $name.',
    icon: done ? SyncIcon.linkOff : SyncIcon.error,
  );
  return done;
}

/// How many songs only [uid] has, as the Hub last said.
int _onlyOn(CompanionSyncManager m, String uid) {
  final graph = m.graphMemory.net?['graph'];
  if (graph is! Map) return 0;
  for (final n in (graph['nodes'] as List?) ?? const []) {
    if (n is Map && n['uid'] == uid && n['only_here'] is num) {
      return (n['only_here'] as num).toInt();
    }
  }
  return 0;
}
