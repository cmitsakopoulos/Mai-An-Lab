import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';

/// 5.3 R2: why a link stays on the relay, from iroh's network check.
void main() {
  test('the relay check asks the name its certificate has', () {
    // iroh writes its own relays with the DNS root dot.
    expect(
      '${p2pRelayPing('https://use1-1.relay.n0.iroh.link./')}',
      'https://use1-1.relay.n0.iroh.link/ping',
    );
    expect(
      '${p2pRelayPing('http://10.0.0.2:3340/r')}',
      'http://10.0.0.2:3340/r/ping',
    );
  });

  test('the network check names what stands in the way', () {
    expect(p2pWhyRelayed(const {}), isNull, reason: 'no check yet');
    expect(
      p2pWhyRelayed(const {
        'net': {'udp_v4': true, 'symmetric': false},
      }),
      isNull,
    );
    expect(
      p2pWhyRelayed(const {
        'net': {'udp_v4': false, 'udp_v6': false},
      }),
      contains('blocks UDP'),
    );
    expect(
      p2pWhyRelayed(const {
        'net': {'udp_v4': true, 'symmetric': true},
      }),
      contains('symmetric NAT'),
    );
    expect(
      p2pWhyRelayed(const {
        'net': {'udp_v4': true, 'captive_portal': true},
      }),
      contains('sign-in'),
    );
    expect(
      p2pWhyRelayed(const {
        'net': {'udp_v4': true, 'global_v4': '46.193.1.23:48945'},
        'peer_addrs': ['10.188.4.2:51000', '46.193.1.23:61022'],
      }),
      contains('client isolation'),
      reason: 'same public address, still relayed',
    );
    expect(
      p2pWhyRelayed(const {
        'net': {'udp_v4': true, 'global_v4': '46.193.1.23:48945'},
        'peer_addrs': ['81.2.3.4:61022', '[2a01::1]:5000'],
      }),
      isNull,
    );
  });

  test('what gets past a relay, by what stands in the way', () {
    String? tip(
      Map<String, Object?> net, {
      List<String> at = const [],
      Map<String, Object?>? peer,
      String kind = 'relay',
    }) => p2pRelayTip(
      {
        'connected': true,
        'path': {
          'selected': {'kind': kind},
        },
        'net': net,
        'peer_addrs': at,
      },
      name: 'Studio Mac',
      peer: peer,
    )?.title;
    const open = {'udp_v4': true, 'global_v4': '203.0.113.5:48945'};
    const same = ['203.0.113.5:61022'];
    expect(tip(open, at: same), contains('keeps your devices apart'));
    expect(tip(open, at: same, kind: 'direct'), isNull);
    expect(tip({...open, 'captive_portal': true}), contains('sign in'));
    expect(tip({'udp_v4': false}), 'This network blocks direct links');
    expect(tip(open), isNull, reason: 'the computer has not said');
    expect(
      tip(open, peer: {'v4': false, 'v6': false}),
      "Studio Mac's network blocks direct links",
    );
    expect(
      tip(open, peer: {'v4': true, 'opened': false}),
      "Studio Mac's router doesn't let this phone in",
    );
    expect(tip(open, peer: {'v4': true, 'opened': true}), isNull);
  });

  test('path history per network (5.3 R2)', () {
    Map<String, Object?> st(String ip, String kind, int connects) => {
      'connected': true,
      'connects': connects,
      'path': {
        'selected': {'kind': kind},
      },
      'net': {'global_v4': '$ip:48945'},
    };
    final now = DateTime(2026, 12, 21);
    var h = const PathHistory([]);
    PathHistory step(Map<String, Object?> s, {String? kind}) =>
        h = h.note(s, kind: kind, now: now) ?? h;

    expect(h.note(const {'connected': false}, now: now), isNull);
    step(st('1.1.1.1', 'relay', 1), kind: 'Wi-Fi');
    expect(h.line(st('1.1.1.1', 'relay', 1)), isNull, reason: 'one link');
    expect(h.note(st('1.1.1.1', 'relay', 1), now: now), isNull);
    step(st('1.1.1.1', 'relay', 2));
    expect(
      h.line(st('1.1.1.1', 'relay', 2)),
      'never direct from this network (2 links)',
    );
    expect(h.entries.single['kind'], 'Wi-Fi');
    // A second network, also relayed: never direct anywhere.
    step(st('2.2.2.2', 'relay', 3), kind: 'mobile data');
    expect(h.line(st('2.2.2.2', 'relay', 3)), contains('any of 2 networks'));
    // Direct on the first: remembered, and said while relayed there again.
    step(st('1.1.1.1', 'direct', 4));
    expect(h.line(st('1.1.1.1', 'direct', 4)), isNull, reason: 'direct now');
    expect(
      h.line(st('1.1.1.1', 'relay', 5)),
      'direct from this network before',
    );
    expect(PathHistory.parse(h.encode()).entries.first['net'], '1.1.1.1');
    expect(PathHistory.parse('nonsense').entries, isEmpty);
  });

  test('came in from outside (5.3 R3)', () {
    Map<String, Object?> st(String kind, String addr) => {
      'connected': true,
      'path': {
        'selected': {'kind': kind, 'addr': addr},
      },
    };
    expect(
      p2pOutsideAddr(st('direct', 'Ip(46.193.1.23:61022)')),
      '46.193.1.23',
    );
    expect(
      p2pOutsideAddr(st('direct', 'Ip([2a01:e0a::1]:5000)')),
      '2a01:e0a::1',
    );
    for (final a in [
      'Ip(192.168.1.7:4000)',
      'Ip(10.0.0.2:1)',
      'Ip(172.20.1.1:1)',
      'Ip(100.70.1.1:1)',
      'Ip([fe80::1]:1)',
      'Ip([fd00::1]:1)',
    ]) {
      expect(p2pOutsideAddr(st('direct', a)), isNull, reason: a);
    }
    expect(p2pOutsideAddr(st('relay', 'Relay(https://euc1)')), isNull);
    expect(p2pOutsideAddr(const {'connected': false}), isNull);
  });

  group('the dial, said plainly (5.3 direct first)', () {
    Map<String, Object?> st(
      String kind,
      String addr, {
      Map<String, Object?>? net,
      Map<String, Object?>? portmap,
    }) => {
      'connected': true,
      'path': {
        'selected': {'kind': kind, 'addr': addr},
      },
      'net': ?net,
      'portmap': ?portmap,
    };
    const natV4 = {'udp_v4': true, 'udp_v6': false, 'symmetric': false};

    test('facts, never an address', () {
      final r = p2pReach(
        st(
          'direct',
          'Ip(1.2.3.4:5)',
          net: {...natV4, 'global_v4': '46.193.1.23:48945'},
          portmap: {
            'probed': true,
            'mapped': true,
            'external': '46.193.1.23:48945',
          },
        ),
      )!;
      expect(r, {'v4': true, 'v6': false, 'strict': false, 'opened': true});
      expect('$r', isNot(contains('46.')));
      expect(p2pReach(const {}), isNull, reason: 'no check yet');
      expect(
        p2pReach(st('relay', 'x', net: natV4, portmap: {'probed': false})),
        isNot(contains('opened')),
        reason: 'the router not asked yet',
      );
      expect(p2pReachWords(r), 'router opened its port, IPv4 only');
      expect(
        p2pReachWords(const {'v4': true, 'v6': true, 'strict': true}),
        'strict NAT, IPv4 and IPv6',
      );
      expect(p2pReachWords(const {'v4': false, 'v6': false}), 'UDP blocked');
    });

    test('direct: where it reached', () {
      expect(
        p2pDialLine(st('direct', 'Ip(46.193.1.23:48945)'), name: 'Studio'),
        'Reached Studio directly at its home address',
      );
      expect(
        p2pDialLine(st('direct', 'Ip(192.168.1.5:48945)'), name: 'Studio'),
        'Reached Studio directly on the same network',
      );
      expect(
        p2pDialLine(st('direct', 'Ip([2a01:e0a::1]:48945)'), name: 'Studio'),
        'Reached Studio directly at its home address over IPv6',
      );
      expect(
        p2pDialLine(
          st('direct', 'Ip(46.193.1.23:5)'),
          name: 'Pixel',
          far: 'across the internet',
        ),
        'Reached Pixel directly across the internet',
      );
      expect(
        p2pDialLine(
          st('direct', 'Ip(46.193.1.23:48945)'),
          name: 'Studio',
          weak: true,
        ),
        'Reached Studio directly at its home address, but the connection is '
        'weak',
      );
      expect(p2pDialLine(const {'connected': false}, name: 'x'), isNull);
    });

    test('through the relay: why, with both ends\' facts', () {
      final relayed = st('relay', 'Relay(https://euc1)', net: natV4);
      expect(
        p2pDialLine(
          relayed,
          name: 'Studio',
          peer: const {'v4': true, 'v6': true, 'strict': false},
        ),
        "Through the relay: Studio's router didn't let us in (this phone: "
        'NAT, IPv4 only; Studio: NAT, IPv4 and IPv6)',
      );
      expect(
        p2pDialLine(
          st('relay', 'r', net: {...natV4, 'symmetric': true}),
          name: 'Studio',
          peer: const {'v4': true, 'strict': true},
        ),
        startsWith('Through the relay: both sides are behind strict NAT'),
      );
      expect(
        p2pDialLine(
          relayed,
          name: 'Studio',
          peer: const {'v4': true, 'strict': true, 'opened': false},
        ),
        startsWith(
          "Through the relay: Studio's router gives every connection a new "
          'port',
        ),
      );
      expect(
        p2pDialLine(
          relayed,
          name: 'Studio',
          peer: const {'v4': false, 'v6': false},
        ),
        startsWith("Through the relay: Studio's network blocks UDP"),
      );
      // This side's own reason comes first.
      expect(
        p2pDialLine(
          st('relay', 'r', net: {'udp_v4': false, 'udp_v6': false}),
          name: 'Studio',
          peer: const {'v4': true, 'opened': true},
        ),
        startsWith('Through the relay: this network blocks UDP'),
      );
      // An older computer that says nothing: no reason guessed.
      expect(
        p2pDialLine(relayed, name: 'Studio'),
        'Through the relay: no direct path yet (this phone: NAT, IPv4 only)',
      );
    });
  });
}
