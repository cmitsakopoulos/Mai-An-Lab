import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/link_journal.dart';

/// The computer's side of the link journal (PLAN_5.1_NETWORK.md, N0).
///
/// Records what this computer sees: phones' live links coming and going
/// (and how they ended), the remote tunnel's path (direct or relayed, and
/// its delay), this computer's own network changing, and this computer
/// having slept (the clock jumped). Phones send their own events to
/// `POST /api/v1/link/journal`; both land in one [journal], so the page
/// shows each drop from both sides.
class LinkWatch {
  LinkWatch(
    this.journal, {
    required this.tunnelStatus,
    this.every = const Duration(seconds: 2),
    Future<List<NetworkInterface>> Function()? interfaces,
  }) : _interfaces = interfaces ?? (() => NetworkInterface.list());

  final LinkJournal journal;

  /// The remote tunnel's status (P2pHost.status): `connected`, `path`.
  final Map<String, Object?> Function() tunnelStatus;
  final Duration every;
  final Future<List<NetworkInterface>> Function() _interfaces;

  Timer? _timer;
  DateTime? _lastTick;
  String? _pathKey;
  String? _netKey;
  int _ticks = 0;

  /// The tunnel reports its own paths (5.1 N1): no need to look.
  bool _evented = false;

  /// This computer's network changed, or it woke from sleep (not the first
  /// look): [online] while it has an address besides loopback. The friend
  /// endpoint re-checks its paths then (PLAN_FRIENDS P0).
  void Function({required bool online})? onNetwork;

  void start() {
    journal.add('app.start', {'os': Platform.operatingSystem});
    _timer ??= Timer.periodic(every, (_) => unawaited(tick()));
    unawaited(tick());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  /// One look (the timer's; tests call it directly with [now]).
  Future<void> tick([DateTime? now]) async {
    final t = now ?? DateTime.now();
    final last = _lastTick;
    _lastTick = t;
    // A tick far later than asked: the computer slept (or was frozen).
    var moved = false;
    if (last != null) {
      final gap = t.difference(last);
      if (gap > every * 5 && gap > const Duration(seconds: 10)) {
        journal.add('sleep', {'gap_ms': gap.inMilliseconds});
        moved = true;
      }
    }
    if (!_evented) _path();
    // The network list costs a system call: every fifth look is enough.
    if (_ticks++ % 5 == 0 && await _net()) moved = true;
    if (moved) onNetwork?.call(online: _netKey?.isNotEmpty ?? true);
  }

  void _path() {
    final s = tunnelStatus();
    final path = s['path'];
    final sel = path is Map ? path['selected'] : null;
    final connected = s['connected'] == true;
    final kind = !connected
        ? 'none'
        : sel is Map
        ? (sel['kind'] == 'relay' ? 'relay' : 'direct')
        : 'connecting';
    if (kind == _pathKey) return;
    final was = _pathKey;
    _pathKey = kind;
    if (was == null && kind == 'none') return;
    journal.add('path', {
      'link': 'remote',
      'kind': kind,
      'was': ?was,
      if (sel is Map && sel['rtt_ms'] is num) 'rtt_ms': sel['rtt_ms'],
      if (sel is Map && sel['addr'] != null) 'addr': '${sel['addr']}',
    });
  }

  /// Looks at the network list; true when it changed since an earlier
  /// look.
  Future<bool> _net() async {
    List<NetworkInterface> list;
    try {
      list = await _interfaces();
    } catch (_) {
      return false;
    }
    final ifs = <String>[
      for (final i in list)
        for (final a in i.addresses)
          if (!a.isLoopback && a.type == InternetAddressType.IPv4)
            '${i.name} ${a.address}',
    ]..sort();
    final key = ifs.join(', ');
    if (key == _netKey) return false;
    final first = _netKey == null;
    _netKey = key;
    journal.add('net', {'ifaces': ifs, if (first) 'first': true});
    return !first;
  }

  /// One of the remote tunnel's events (maian_p2p `paths.rs`): the path
  /// as it changes, to the millisecond, instead of every [every].
  void tunnelEvent(Map<String, Object?> e) {
    _evented = true;
    final kind = '${e['kind']}';
    if (kind == 'path.lagged') return;
    final peer = e['peer'];
    journal.add('p2p.$kind', {
      if (peer is String && peer.length > 10) 'peer': peer.substring(0, 10),
      for (final k in const [
        'path',
        'addr',
        'rtt_ms',
        'why',
        'connects',
        // 5.3 direct first: time to direct, and the dial's known addresses.
        'after_ms',
        'from',
        'waited_ms',
        'late',
        'known',
        'ms',
        // Router port mapping (no address: the journal never holds the
        // public one).
        'mapped',
        'protocol',
        'upnp',
        'pcp',
        'nat_pmp',
      ])
        if (e[k] != null) k: e[k],
    });
  }

  /// A phone's live link came up: [via] as the page names it (`remote`,
  /// `127.0.0.1` for the cable, else its Wi-Fi address).
  void liveUp(String device, String via, {bool replaced = false}) =>
      journal.add('link.up', {
        'peer': device,
        'via': viaKind(via),
        'addr': via,
        if (replaced) 'replaced': true,
      });

  /// A phone's live link ended, with the WebSocket's close code and reason
  /// (1000 + the phone's reason; anything else is a lost connection).
  void liveDown(String device, String via, int? code, String? reason) =>
      journal.add('link.down', {
        'peer': device,
        'via': viaKind(via),
        'code': ?code,
        if (reason != null && reason.isNotEmpty) 'reason': reason,
      });

  static String viaKind(String via) => via == 'remote'
      ? 'remote'
      : (via == '127.0.0.1' || via == '::1')
      ? 'cable'
      : 'wifi';
}
