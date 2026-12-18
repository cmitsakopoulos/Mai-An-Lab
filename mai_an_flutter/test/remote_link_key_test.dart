// The remote link's secret key at rest: sealed by the vault (Android
// Keystore on the phone), migrated from the plain pref of earlier builds,
// and replaced by a new identity when the sealed one no longer opens.
// Needs the built library (maian_p2p/build.sh --mac); no network.
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/companion_client.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';
import 'package:mai_an_lab/sync/remote_link.dart';

import 'support/p2p_test_library.dart';

/// Reversible and device-bound, like Keystore: [lost] is a new device.
class FakeVault implements SecretVault {
  bool lost = false;
  bool broken = false;
  @override
  Future<String> seal(String plain) async {
    if (broken) throw StateError('no keystore');
    return 'sealed:${plain.split('').reversed.join()}';
  }

  @override
  Future<String?> open(String sealed) async {
    if (lost || !sealed.startsWith('sealed:')) return null;
    return sealed.substring(7).split('').reversed.join();
  }
}

void main() {
  final skip = p2pTestSkip();
  late Map<String, Object?> prefs;
  late FakeVault vault;
  RemoteLink link({bool requireSecureStorage = false}) => RemoteLink(
    requireSecureStorage: requireSecureStorage,
    lib: P2pLib.open([p2pTestLibrary]),
    pref: (k) => prefs[k],
    savePref: (k, v) async => prefs[k] = v,
    vault: vault,
  );
  final hub = {
    'p2p': <String, Object?>{'id': 'a' * 64},
  };

  setUp(() {
    prefs = {};
    vault = FakeVault();
  });

  // enrollIfNeeded makes the key before it talks to the Mac; nothing
  // answers on port 1, so it stops there.
  Future<void> touch(RemoteLink r) =>
      r.enrollIfNeeded(CompanionClient('127.0.0.1', port: 1), hub);

  test('a new key is kept only sealed', () async {
    await touch(link());
    expect(prefs['companion_p2p_secret_sealed'], startsWith('sealed:'));
    expect(prefs['companion_p2p_secret'], anyOf(isNull, ''));
    expect(prefs['companion_p2p_id'], matches(RegExp(r'^[0-9a-f]{64}$')));
    final id = prefs['companion_p2p_id'];
    await touch(link());
    expect(prefs['companion_p2p_id'], id);
  }, skip: skip);

  test('a plain key from before is sealed and wiped; same identity', () async {
    final k = P2pLib.open([p2pTestLibrary])!.keygen();
    prefs['companion_p2p_secret'] = k['secret'];
    prefs['companion_p2p_id'] = k['id'];
    await touch(link());
    expect(prefs['companion_p2p_secret'], '');
    expect(
      await vault.open(prefs['companion_p2p_secret_sealed']! as String),
      k['secret'],
    );
    expect(prefs['companion_p2p_id'], k['id']);
  }, skip: skip);

  test("a sealed key that won't open means a new identity", () async {
    await touch(link());
    final id = prefs['companion_p2p_id'];
    vault.lost = true;
    await touch(link());
    expect(prefs['companion_p2p_id'], isNot(id));
  }, skip: skip);

  test('no Keystore: the key still works, kept plain', () async {
    vault.broken = true;
    await touch(link());
    expect(prefs['companion_p2p_secret'], hasLength(64));
  }, skip: skip);

  test('a required vault failure keeps a new identity out of prefs', () async {
    vault.broken = true;
    await touch(link(requireSecureStorage: true));
    expect(prefs.containsKey('companion_p2p_secret'), isFalse);
    expect(prefs.containsKey('companion_p2p_id'), isFalse);
    vault.broken = false;
    await touch(link(requireSecureStorage: true));
    expect(prefs['companion_p2p_secret_sealed'], startsWith('sealed:'));
  }, skip: skip);

  test('each kind of secret has its own native vault slot', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('mai_an/app');
    final calls = <String>[];
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return '${call.method}:${call.arguments}';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    // The default slot stays the pairing identity's (and Android's).
    expect(await const MobileSecretVault().seal('p'), 'sealSecret:p');
    expect(await const MobileSecretVault().open('h'), 'openSecret:h');
    // iOS keeps the household key and the friend identity apart from it.
    expect(
      await const MobileSecretVault.household().seal('k'),
      'sealHousehold:k',
    );
    expect(
      await const MobileSecretVault.household().open('h'),
      'openHousehold:h',
    );
    expect(await const MobileSecretVault.friend().seal('f'), 'sealFriend:f');
    expect(await const MobileSecretVault.friend().open('h'), 'openFriend:h');
    expect(calls, hasLength(6));
  });

  group('relay (A6)', () {
    test('the ping names the relay; an old Mac means n0', () async {
      final r = link();
      await r.relayFromPing({
        'p2p': {'id': 'a' * 64, 'relay': 'https://relay.example.com/'},
      }, restart: true);
      expect(r.relay, 'https://relay.example.com');
      await r.relayFromPing({
        'p2p': {'id': 'a' * 64},
      }, restart: true);
      expect(r.relay, isNull);
      expect(prefs['companion_p2p_relay'], '');
    }, skip: skip);

    test('no remote link on the Mac, or a bad URL: nothing changes', () async {
      final r = link();
      await r.useRelay('https://relay.example.com', restart: false);
      await r.relayFromPing({'status': 'ok'}, restart: true);
      expect(r.relay, 'https://relay.example.com');
      await r.useRelay('not a url', restart: true);
      expect(r.relay, 'https://relay.example.com');
    }, skip: skip);
  });
}
