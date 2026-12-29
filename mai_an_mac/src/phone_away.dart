import 'home.dart';

/// Why the Mac can't reach the phone (REMOTE_PARITY_PLAN.md, A7).
///
/// The phone closes its live link with a reason when it lets go on
/// purpose (`background`, `idle`, `reachable-off:timer`, …; see the
/// phone's sync_manager). A link that ends with no close frame was lost:
/// no signal, the phone asleep, or Android stopped the app. What was said
/// last is kept across restarts of the Mac and cleared when the phone is
/// back.
class PhoneAway {
  PhoneAway(this.settings, {DateTime Function()? clock})
    : _now = clock ?? DateTime.now;

  final Settings settings;
  final DateTime Function() _now;

  /// `{device, why, at, via}`: [why] is the phone's reason, or `lost`.
  Map<String, Object?>? get last {
    final v = settings.get('phone_away');
    return v is Map ? v.map((k, v) => MapEntry('$k', v)) : null;
  }

  /// [device]'s live link ended: [code] and [reason] are its close frame
  /// (null when there was none), [via] `remote`, `usb` or the Wi-Fi
  /// address.
  void left(String device, String via, {int? code, String? reason}) {
    final said = code == 1000 && reason != null && reason.isNotEmpty;
    settings.set('phone_away', {
      'device': device,
      'why': said ? reason : 'lost',
      'at': _now().millisecondsSinceEpoch,
      'via': via,
    });
  }

  /// The phone is back.
  void back() {
    if (settings.get('phone_away') != null) settings.set('phone_away', null);
  }

  /// What the page says while the phone isn't connected: `{code, title,
  /// detail, at}`, or null when nothing is known.
  Map<String, Object?>? explain() {
    final a = last;
    if (a == null) return null;
    final why = '${a['why'] ?? ''}';
    final (code, title, detail) = describe(why);
    return {
      'code': code,
      'title': title,
      'detail': detail,
      'at': a['at'],
      'via': a['via'],
      'device': a['device'],
    };
  }

  /// The words for a phone's [why]: (code, title, detail). Codes: `off`
  /// (the phone let go on purpose), `lost`, `unpaired`, `closed` (a reason
  /// this Mac doesn't know).
  static (String, String, String) describe(String why) {
    const tile =
        "Turn Stay reachable on again from the phone's Quick "
        'Settings tile.';
    switch (why) {
      case 'background':
        return (
          'off',
          'Mai An is closed on the phone',
          'The phone can be reached while Mai An is open, while music '
              'plays on the home network, or while Stay reachable is on (its '
              'Quick Settings tile).',
        );
      case 'resting':
        return (
          'off',
          'The phone is saving its battery',
          'Music plays there away from home, and nothing needed the '
              'connection. It comes back when you do something here for the '
              'phone, or open Mai An on it.',
        );
      case 'reachable-off:timer':
        return (
          'off',
          'Stay reachable turned itself off',
          'Its timer ran out. $tile',
        );
      case 'reachable-off:battery':
        return (
          'off',
          'Stay reachable turned itself off',
          "The phone's battery ran low. $tile",
        );
      case 'reachable-off:saver':
        return (
          'off',
          'Stay reachable turned itself off',
          'Battery Saver came on. $tile',
        );
      case 'reachable-off:android':
        return (
          'off',
          'Android stopped Stay reachable',
          'The phone ended it to save power. $tile',
        );
      case 'idle':
        return (
          'off',
          'Companion Sync on the phone paused',
          'It pauses after 15 minutes without use, and wakes when Mai An '
              'opens or something here needs the phone.',
        );
      case 'sync-off':
        return (
          'off',
          'Companion Sync is off on the phone',
          'Turn it on in Hub → Devices & Sync.',
        );
      case 'unpaired':
        return (
          'unpaired',
          'The phone unpaired from this computer',
          'Pair it again from the phone.',
        );
      case 'moving':
        return (
          'lost',
          'The phone is changing how it connects',
          'It was moving between the cable, Wi-Fi and the remote link, and '
              'the new way didn\'t come up. It tries again on its own.',
        );
      case 'lost':
        return (
          'lost',
          'Lost touch with the phone',
          "It stopped answering without saying goodbye: no signal, the "
              'phone asleep, or Android stopped Mai An.',
        );
    }
    if (why.startsWith('reachable-off')) {
      return ('off', 'Stay reachable was turned off on the phone', tile);
    }
    return ('closed', 'The phone closed the link', '');
  }
}
