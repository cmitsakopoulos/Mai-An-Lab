// Disposable simulator only. The host fixture supplies generated upstream
// invites, controls a loopback peer and delivers the cold and warm URLs.
import 'dart:io';
import 'dart:convert';

// Same AES-GCM dependency used by the shared household core.
// ignore: depend_on_referenced_packages
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/friend_invitation.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/sync/friend_link.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';
import 'package:mai_an_lab/sync/remote_link.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _Disconnected extends Fake implements SyncHost {
  @override
  Object? pref(String key) => false;
}

const _dir = String.fromEnvironment('FRIENDS_FIXTURE');
const _relay = 'http://127.0.0.1:38453';

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'isolated iOS invitation, mock storage and real friend transport',
    (t) async {
      if (!Platform.isIOS ||
          !_dir.startsWith('/private/tmp/maian-f53.') ||
          !Platform.resolvedExecutable.contains(
            '/CoreSimulator/Devices/${File("$_dir/simulator").readAsStringSync().trim()}/',
          )) {
        throw StateError(
          'Requires the disposable simulator and generated peer',
        );
      }
      File file(String name) => File('$_dir/$name');
      void mark(String label) => file(label).writeAsStringSync('ok');
      void check(bool ok, String label) {
        if (!ok) throw StateError(label);
      }

      Future<void> until(bool Function() ok, String label) async {
        for (int n = 0; n < 400; n++) {
          if (ok()) return;
          await t.pump(const Duration(milliseconds: 100));
        }
        throw StateError(label);
      }

      Future<void> shot(String id) async {
        await t.pumpAndSettle();
        await t.pump(const Duration(milliseconds: 300));
        file('$id.png').writeAsBytesSync(await binding.takeScreenshot(id));
      }

      Future<void> tap(String text) async {
        final target = find.text(text);
        await Scrollable.ensureVisible(t.element(target), alignment: 0.55);
        await t.pump(const Duration(milliseconds: 100));
        await t.tap(target);
        await t.pump(const Duration(milliseconds: 500));
        await t.pump(const Duration(milliseconds: 100));
      }

      mark('started');
      try {
        final p2p = P2pLib.platform()!;
        check(FriendLib.of(p2p) != null, 'symbols');
        // Unsigned simulator builds lack Keychain entitlements (-34018).
        // Mock secure storage and the clipboard. Keep all protocol checks.
        final aes = AesGcm.with256bits();
        final slots = {
          for (final k in ['Secret', 'Friend', 'Household'])
            k: await aes.newSecretKey(),
        };
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          const MethodChannel('mai_an/app'),
          (call) async {
            if (!call.method.startsWith('open') &&
                !call.method.startsWith('seal')) {
              return null;
            }
            final slot = call.method.substring(4);
            final key = slots[slot]!;
            final value = call.arguments as String;
            if (call.method.startsWith('seal')) {
              return base64Url.encode(
                (await aes.encrypt(
                  utf8.encode(value),
                  secretKey: key,
                )).concatenation(),
              );
            }
            final box = SecretBox.fromConcatenation(
              base64Url.decode(value),
              nonceLength: aes.nonceLength,
              macLength: aes.macAlgorithm.macLength,
            );
            try {
              return utf8.decode(await aes.decrypt(box, secretKey: key));
            } on SecretBoxAuthenticationError {
              return null;
            }
          },
        );
        final remote = p2p.keygen()['secret'] as String;
        const tunnel = MobileSecretVault();
        final saved = await tunnel.seal(remote);
        final local = Directory.systemTemp.createTempSync('f53-sim-');
        final config = await ConfigController.load(
          ConfigStore(local.path, template: () async => ''),
        );
        final library = LibraryController(
          () => LibraryRepository.open(
            '${local.path}/library.db',
            writable: true,
          ),
        );
        await library.load();
        final prefs = <String, Object?>{};
        Future<void> save(String k, Object? v) async => prefs[k] = v;
        final logins = HouseholdLoginBridge(
          repository: () => library.repository,
          settings: config,
          pref: (k) => prefs[k],
          savePref: save,
          vault: const MobileSecretVault.household(),
        );
        final phone = PhoneFriends(
          repository: () => library.repository,
          logins: logins,
          pref: (k) => prefs[k],
          savePref: save,
          vault: const MobileSecretVault.friend(),
          relay: () => _relay,
        );
        final manager = CompanionSyncManager(_Disconnected())..friends = phone;
        await phone.tick();
        final deps = SettingsDeps(
          dataDir: local.path,
          config: config,
          library: library,
          player: ValueNotifier<PlayerController?>(null),
          haptics: Haptics(const HapticsConfig(enabled: false)),
          sync: manager,
        );
        final nav = GlobalKey<NavigatorState>();
        final scale = ValueNotifier(1.0);
        await t.pumpWidget(
          MaterialApp(
            navigatorKey: nav,
            debugShowCheckedModeBanner: false,
            theme: Tokens.theme(),
            builder: (context, page) => ValueListenableBuilder(
              valueListenable: scale,
              builder: (context, value, _) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(value)),
                child: page!,
              ),
            ),
            home: SettingsScreen(deps: deps),
          ),
        );
        await t.pumpAndSettle();
        final links = FriendLinks();
        final context = nav.currentState!.overlay!.context;
        if (!context.mounted) throw StateError("No host");
        await links.start(context, phone);
        mark('connected');
        bool preview() => find.text('Send request').evaluate().isNotEmpty;
        await until(preview, 'cold preview');
        await shot('01-cold-preview');
        await tap('Cancel');
        check(
          prefs.isEmpty && ((await phone.inspect())['friends'] as List).isEmpty,
          'cold cancel',
        );
        mark('cold');
        await t.scrollUntilVisible(
          find.text('Friends'),
          175,
          scrollable: find.byType(Scrollable).first,
        );
        await t.pumpAndSettle();
        await Scrollable.ensureVisible(
          t.element(find.text('Friends')),
          alignment: 0.55,
        );
        await shot('02-settings');
        await tap('Friends');
        await shot('03-friends');
        var reads = 0;
        var clipboard = '';
        binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async {
            if (call.method == 'Clipboard.getData') {
              reads++;
              return {'text': clipboard};
            }
            return null;
          },
        );
        await tap('Paste a link');
        await shot('04-paste');
        check(reads == 0, 'automatic clipboard access');
        final url = file('url').readAsStringSync();
        final closed = file('closed').readAsStringSync();
        for (final value in [url, closed]) {
          final invite = await verifiedInvitation(value);
          check(
            invite != null &&
                invite.roster.devices.every((d) => d.relay == _relay),
            'fixture only',
          );
        }
        clipboard = url.replaceFirst('v=1', 'v=2');
        await tap('Paste');
        await tap('Preview');
        check(!preview(), 'invalid version');
        clipboard = url;
        await tap('Paste');
        await tap('Preview');
        await until(preview, 'paste preview');
        scale.value = 2;
        await shot('05-large-preview');
        await t.ensureVisible(find.text('Send request'));
        await shot('06-large-send');
        await tap('Cancel');
        check(
          prefs.isEmpty && ((await phone.inspect())['friends'] as List).isEmpty,
          'paste cancel',
        );
        mark('cancelled');
        await until(() => file('peer-cancel').existsSync(), 'cancel contact');
        scale.value = 1;
        await t.pumpAndSettle();
        await tap('Paste a link');
        clipboard = closed;
        await tap('Paste');
        check(reads == 3, 'unexpected clipboard access');
        await tap('Preview');
        await until(preview, 'closed preview');
        await t.enterText(find.byKey(const ValueKey('friend-name')), '•••••');
        FocusManager.instance.primaryFocus?.unfocus();
        await t.pump(const Duration(milliseconds: 500));
        await tap('Send request');
        await until(
          () => find.textContaining('run out').evaluate().isNotEmpty,
          'closed request',
        );
        await shot('07-closed');
        check(
          ((await phone.inspect())['friends'] as List).isEmpty,
          'failed add persisted',
        );
        await tap('Done');
        mark('warm');
        await until(preview, 'warm preview');
        await shot('08-running-preview');
        await tap('Send request');
        await until(
          () => find.text('Request sent').evaluate().isNotEmpty,
          'send',
        );
        await shot('09-request');
        await tap('Done');
        await phone.tick();
        check(
          (phone.state['friends'] as List).single['state'] == 'pendingOut',
          'pending',
        );
        mark('pending');
        await until(() => file('peer-pending').existsSync(), 'peer pending');
        mark('accept');
        await until(() => file('peer-accepted').existsSync(), 'peer accept');
        await phone.tick();
        final friend = (phone.state['friends'] as List).single as Map;
        check(
          friend['state'] == 'friend' && phone.state['relay_only'] == true,
          'friend',
        );
        final grants = friend['grants'] as Map;
        check(
          grants.length == 5 &&
              grants.entries.every((e) => e.value == (e.key == 'cards')),
          'grants',
        );
        check(await tunnel.open(saved) == remote, 'tunnel retained');
        final friendHandle = prefs[PhoneFriends.secretPref] as String;
        final homeHandle = prefs[HouseholdLoginBridge.keyPref] as String;
        final friendKey = await const MobileSecretVault.friend().open(
          friendHandle,
        );
        check(
          friendKey != null &&
              friendKey != remote &&
              friendKey != friendHandle &&
              await tunnel.open(friendHandle) == null,
          'key separation',
        );
        check(
          await const MobileSecretVault.household().open(homeHandle) ==
              (await logins.key())!.encode(),
          'household retained',
        );
        await t.pumpAndSettle();
        await shot('10-accepted');
        mark('duplicate');
        await until(
          () => find.textContaining('Already listed').evaluate().isNotEmpty,
          'duplicate',
        );
        await shot('11-duplicate');
        await tap('Done');
        check(file('requests').readAsStringSync() == '2', 'repeat contact');
        check(
          !prefs.values.any((v) => v is String && v.contains('maian://')),
          'link persisted',
        );
        links.dispose();
        await phone.stop();
        await library.repository!.close();
        mark('finish');
      } catch (e, st) {
        file('failure').writeAsStringSync('${e.runtimeType}\n$st');
        rethrow;
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
