import 'dart:async';

import 'home.dart';
import 'shared.dart';

/// A Companion's way to the household's server from anywhere (5.3), as the
/// phone has it: an encrypted tunnel (maian_p2p) to the server's key, with a
/// local port that [Peers] sends its requests to when the server doesn't
/// answer on this network.
///
/// It dials with a key of its own, not the one this computer serves its
/// phone with: a relay takes one connection per key. The household knows it
/// from this computer's record, and the server lets in only computers that
/// also hold a device key there. One server, so one tunnel.
class PeerLink {
  PeerLink({required this.settings, required this.libraryCandidates, this.log});

  final Settings settings;
  final List<String> Function() libraryCandidates;
  final void Function(String)? log;

  /// How long a dial may take before the server counts as out of reach.
  static const patience = Duration(seconds: 12);

  P2pLib? _lib;
  bool _looked = false;
  P2pTunnel? _tunnel;
  String? _to;
  Future<void>? _busy;

  P2pLib? get _library {
    if (!_looked) {
      _looked = true;
      _lib = P2pLib.open(libraryCandidates());
    }
    return _lib;
  }

  /// The public key this computer dials with, made the first time; null
  /// when this build has no remote link.
  String? get id {
    final had = settings.get('link_id');
    if (had is String && settings.get('link_secret') is String) return had;
    final k = _library?.keygen();
    if (k == null || k['secret'] == null) return null;
    settings
      ..set('link_secret', k['secret'])
      ..set('link_id', k['id']);
    return k['id'] as String?;
  }

  Map<String, Object?> get _status => _tunnel?.status() ?? const {};

  /// What the link says of itself and the network; empty while it is down.
  Map<String, Object?> get status => _status;
  bool get connected => _status['connected'] == true;

  /// "direct · 24 ms" and the like, while connected.
  String? get path => connected ? p2pPathLabel(_status) : null;

  /// The local port that leads to the server with key [to], once connected;
  /// null when it can't be reached. [addrs]: where it was last, to go there
  /// straight; [relay]: its own relay, if it has one.
  Future<int?> open(
    String to, {
    String? relay,
    List<String> addrs = const [],
  }) async {
    int? port;
    await _serial(() async {
      final lib = _library;
      if (lib == null || id == null) return;
      final want = '$to $relay';
      if (_to != want) await _stop();
      try {
        final t = _tunnel ??= await lib.start({
          'secret': settings.get('link_secret'),
          'dial': to,
          'relay': ?relay,
          'addrs': addrs,
        });
        final fresh = _to == null;
        _to = want;
        if (!fresh && !connected) {
          t.setKnown(addrs);
          await t.networkChanged();
        }
        final late = DateTime.now().add(patience);
        while (!connected && DateTime.now().isBefore(late)) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
        if (connected) {
          if (fresh) log?.call('Household: reached the server from away');
          port = t.localPort;
        } else {
          await _stop();
        }
      } on P2pError catch (e) {
        log?.call('Household: the link to the server failed: ${e.message}');
        await _stop();
      }
    });
    return port;
  }

  /// Ends the tunnel once nothing flows through it.
  Future<void> closeIfIdle() async {
    if (_tunnel == null || _busy != null) return;
    if (((_status['streams_open'] as num?) ?? 0) > 0) return;
    await close();
  }

  Future<void> close() => _serial(_stop);

  Future<void> _stop() async {
    final t = _tunnel;
    _tunnel = null;
    _to = null;
    await t?.stop();
  }

  Future<void> _serial(Future<void> Function() f) {
    final prev = _busy ?? Future<void>.value();
    late final Future<void> mine;
    mine = prev.then((_) => f()).whenComplete(() {
      if (identical(_busy, mine)) _busy = null;
    });
    return _busy = mine;
  }
}
