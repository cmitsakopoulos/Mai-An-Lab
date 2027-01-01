// A6: the self-hosted relay's address, as the Mac sets it and the pairing
// code carries it. Pure parsing; no library, no network.
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';

void main() {
  test('relay addresses: http(s) and a host, trailing slashes dropped', () {
    expect(
      p2pRelayUrl('https://relay.example.com/'),
      'https://relay.example.com',
    );
    expect(p2pRelayUrl(' http://10.0.0.2:3340 '), 'http://10.0.0.2:3340');
    expect(
      p2pRelayUrl('https://example.com/iroh//'),
      'https://example.com/iroh',
    );
    for (final bad in [
      '',
      'relay.example.com',
      'ftp://relay.example.com',
      'http://relay.example.com',
      'https://',
      'https://relay.example.com/?x=1',
      'https://user:pw@relay.example.com',
    ]) {
      expect(p2pRelayUrl(bad), isNull, reason: bad);
    }
  });

  final base = 'maian://pair?v=1&id=${'a' * 64}&s=${'b' * 32}';

  test('a code without a relay means n0', () {
    expect(P2pPairCode.parse(base)!.relay, isNull);
    expect(P2pPairCode.parse('$base&r=')!.relay, isNull);
  });

  test('a code carries the relay', () {
    final u = Uri.encodeQueryComponent('https://relay.example.com/');
    expect(P2pPairCode.parse('$base&r=$u')!.relay, 'https://relay.example.com');
  });

  test("a code naming a relay that can't be used is refused", () {
    expect(P2pPairCode.parse('$base&r=nonsense'), isNull);
  });
}
