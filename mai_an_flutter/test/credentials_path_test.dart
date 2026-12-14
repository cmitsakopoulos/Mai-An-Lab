// 5.2 F4: the phone's provider login reaches a Companion over the USB cable
// or the encrypted remote link, never plain Wi-Fi, and a failure says what
// is missing.
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';

import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{
    'companion_sync_enabled': true,
    'companion_paired_token': 'tok',
  };
  final q = FakeTransferQueue();
  late CompanionSyncManager manager;

  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) => manager.pinPromptClosed(prompt);
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) =>
      manager.transferPromptClosed(prompt);
  @override
  TransferQueue? get queue => q;
  @override
  Future<Map<String, Object?>?> storedFeatures(String path) async => null;
}

void main() {
  late FakeMac mac;
  late CompanionSyncManager m;

  Future<void> connect(String at) async {
    mac = FakeMac()
      ..host = at
      ..uid = 'studio';
    final host = _Host()
      ..prefs['companion_paired_host'] = at
      ..prefs['companion_paired_port'] = mac.port
      ..prefs['companion_paired_name'] = mac.name;
    m = host.manager = CompanionSyncManager(
      host,
      clientFactory: (h, p, t, n) => FakeCompanionClient(mac, h, p, t),
      listenerFactory: (f) => FakeListener(f, []),
      localIp: () async => '192.168.1.20',
      sweep: (ip, port) async => const [],
      usbPort: mac.port,
    )..providerCredentials = (s) => s == 'deezer' ? {'arl': 'secret'} : null;
    addTearDown(() async {
      await m.stop();
      m.dispose();
    });
    await m.start();
    for (var i = 0; i < 300 && !m.isConnected; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(m.isConnected, isTrue);
  }

  test('over the USB cable the login goes straight to the Companion', () async {
    await connect('127.0.0.1');
    await m.shareDownloadCredentials('deezer', 'studio', computer: 'Studio');
    expect(mac.credentials['deezer'], {'arl': 'secret'});
  });

  test(
    'the cable to another computer is refused before anything is sent',
    () async {
      await connect('127.0.0.1');
      await expectLater(
        m.shareDownloadCredentials('deezer', 'attic', computer: 'Attic'),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('another computer'),
          ),
        ),
      );
      expect(mac.credentials, isEmpty);
    },
  );

  test('on Wi-Fi without the remote link it says what is missing', () async {
    await connect('192.168.1.7');
    await expectLater(
      m.shareDownloadCredentials('deezer', 'studio', computer: 'Studio'),
      throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          allOf(
            contains('Studio takes your deezer login only over the USB cable'),
            contains('turn on Remote access on Studio'),
          ),
        ),
      ),
    );
    expect(mac.credentials, isEmpty);
  });

  test('no login on this phone: it says so', () async {
    await connect('127.0.0.1');
    await expectLater(
      m.shareDownloadCredentials('qobuz', 'studio', computer: 'Studio'),
      throwsA(isA<StateError>()),
    );
    expect(mac.credentials, isEmpty);
  });
}
