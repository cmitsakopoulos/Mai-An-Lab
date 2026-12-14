import 'package:test/test.dart';

import '../src/mac_online_search_rpc.dart';

void main() {
  group('this Mac searches Qobuz and Deezer itself (5.2 F11)', () {
    String? why;
    var vpn = false;
    final logins = <String, Map<String, Object?>>{};
    late MacOnlineSearchRpc rpc;
    setUp(() {
      why = null;
      vpn = false;
      logins.clear();
      rpc = MacOnlineSearchRpc(
        login: (s) => logins[s],
        blocked: () => why,
        vpnUp: () async => vpn,
        emit: (_, _) {},
      );
    });
    tearDown(() => rpc.close());

    test('state says which services have a login', () {
      expect(rpc.state(), containsPair('available', true));
      expect(rpc.state(), containsPair('qobuz', false));
      logins['deezer'] = const {'arl': 'fixture-arl'};
      expect(rpc.state(), containsPair('deezer', true));
      why = 'This computer is the server';
      expect(rpc.state(), containsPair('available', false));
      expect(rpc.state(), containsPair('unavailable', why));
    });

    test('refuses on the server, without a login, or without the VPN', () async {
      final params = {'query': 'x', 'source': 'deezer'};
      why = 'This computer is the server';
      var r = await rpc.call('search.online', params);
      expect(r.error, why);
      why = null;
      r = await rpc.call('search.online', params);
      expect(r.error, contains('Add the Deezer login'));
      logins['deezer'] = const {'arl': 'fixture-arl'};
      r = await rpc.call('search.online', params);
      expect(r.error, MacOnlineSearchRpc.vpnMessage);
      expect((await rpc.call('search.vpn', const {})).data, {
        'known': true,
        'vpnUp': false,
      });
    });

    test('covers come only from the services\' image hosts', () {
      expect(isReleaseCoverHost(Uri.parse('https://evil.example/x.jpg')), isFalse);
    });
  });
}
