// A cable alone carries nothing on an iPhone: Personal Hotspot does. The
// texts outside Sync's own page that named the cable (5.3) give an iPhone a
// way that works there; Android's stay word for word.
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/library/grey_actions.dart' show keepWhenLabel;
import 'package:mai_an_lab/sync/file_range_rpc.dart' show fillWaitsForWifi;
import 'package:mai_an_lab/sync/p2p_link.dart';
import 'package:mai_an_lab/sync/remote_link.dart';
import 'package:mai_an_lab/sync/sync_manager.dart' show KeepWhen;

/// A tunnel that runs and reaches nobody. Nothing is opened.
class _Tunnel implements P2pTunnel {
  _Tunnel(this.error);
  final String error;
  @override
  int? get localPort => 1;
  @override
  Map<String, Object?> status() => {'connected': false, 'last_error': error};
  @override
  Stream<Map<String, Object?>> events() => const Stream.empty();
  @override
  Future<void> stop() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Lib implements P2pLib {
  _Lib(this.error);
  final String error;
  @override
  Map<String, Object?> keygen() => {'secret': '5' * 64, 'id': '1' * 64};
  @override
  Future<int> stopAll() async => 0;
  @override
  Future<P2pTunnel> start(Map<String, Object?> config) async => _Tunnel(error);
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  final iphone = TargetPlatformVariant.mobile();
  bool ios() => defaultTargetPlatform == TargetPlatform.iOS;

  /// What Sync says of a link whose tunnel fails with [error], on a relay
  /// that doesn't answer.
  Future<String?> trouble(String error) async {
    var now = DateTime(2026);
    final prefs = <String, Object?>{
      'companion_p2p_mac': 'a' * 64,
      'companion_p2p_relay': 'https://relay.example',
    };
    final link = RemoteLink(
      lib: _Lib(error),
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      relayProbe: (_) async => throw Exception('no answer'),
      clock: () => now,
    );
    expect(await link.ensureRunning(), 1);
    now = now.add(const Duration(minutes: 5));
    await link.maybeCheckRelay();
    final said = link.trouble;
    await link.stop();
    return said;
  }

  testWidgets('a computer that forgot this phone: how to pair again', (
    tester,
  ) async {
    final said = await trouble('not paired');
    expect(said, RemoteLink.notKnown);
    expect(
      said,
      ios()
          ? "The computer doesn't know this phone any more. Connect at home "
                "or with the computer on this phone's Personal Hotspot, or "
                'scan its QR code, to pair again.'
          : "The computer doesn't know this phone any more. Connect at home "
                'or over the cable, or scan its QR code, to pair again.',
    );
  }, variant: iphone);

  testWidgets('a relay that is down, away from home: what still works', (
    tester,
  ) async {
    expect(
      await trouble('no route'),
      ios()
          ? "The relay at https://relay.example doesn't answer, so the "
                "computer can't be reached from away. Wi-Fi at home and the "
                "computer on this phone's Personal Hotspot still work."
          : "The relay at https://relay.example doesn't answer, so the "
                "computer can't be reached from away. Wi-Fi at home and the "
                'cable still work.',
    );
  }, variant: iphone);

  testWidgets('a song kept on mobile data: when it comes', (tester) async {
    expect(
      keepWhenLabel(KeepWhen.freePath),
      ios()
          ? 'Comes on Wi-Fi or your Personal Hotspot, streams until then'
          : 'Comes on Wi-Fi or the cable, streams until then',
    );
    expect(keepWhenLabel(KeepWhen.now), 'Comes now');
    expect(
      keepWhenLabel(KeepWhen.inReach),
      'Comes when the computer is in reach',
    );
  }, variant: iphone);

  testWidgets("the computer's copies on mobile data: what the computer is "
      'told', (tester) async {
    expect(
      fillWaitsForWifi,
      ios()
          ? 'The phone is on mobile data: songs are copied to the computer on '
                "Wi-Fi, or with the computer on the phone's Personal Hotspot."
          : 'The phone is on mobile data: songs are copied to the computer on '
                'Wi-Fi or the cable.',
    );
  }, variant: iphone);
}
