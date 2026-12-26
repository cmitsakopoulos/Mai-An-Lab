// Isolated iOS Simulator smoke verification for Hub and Settings.
// Uses only an isolated temporary directory and generated synthetic fixtures.
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mai_an_core/catalogue.dart' show DeviceRole;
import 'package:mai_an_core/friends.dart';
import 'package:mai_an_lab/app_shell.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/player/player_controller.dart';
import 'package:mai_an_lab/search/landing_controller.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/friend_invite_preview.dart';
import 'package:mai_an_lab/settings/settings_page.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing_page.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_shares.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/sync/party_phone.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import '../test/support/fake_soulseek_platform.dart';

const _outDir = String.fromEnvironment('SMOKE_OUT');

class _FakeHost implements SyncHost {
  final prefs = <String, Object?>{};
  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool get inBackground => false;
  @override
  void snack(String text, {SyncIcon? icon, bool red = false}) {}
  @override
  void showPinPrompt(PinPrompt prompt) {}
  @override
  void dismissPinPrompt(PinPrompt prompt) {}
  @override
  void showTransferPrompt(TransferPrompt prompt) {}
  @override
  void dismissTransferPrompt(TransferPrompt prompt) {}
  @override
  TransferQueue? get queue => null;
}

class _CountingFriends extends PhoneFriends {
  _CountingFriends({
    required super.repository,
    required super.logins,
    required super.pref,
    required super.savePref,
  });

  int mutatingActs = 0;

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) {
    if (action != 'chats') mutatingActs++;
    return super.act(action, body);
  }
}

String _hexBytes(int n) {
  final r = Random.secure();
  return hex(List.generate(n, (_) => r.nextInt(256)));
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('iPhone 5.3 catch-up isolated simulator smoke check', (t) async {
    if (!Platform.isIOS) {
      throw StateError('Run on iOS Simulator');
    }
    final dir = Directory.systemTemp.createTempSync('maian_53_smoke_');
    addTearDown(() => dir.deleteSync(recursive: true));
    final out = _outDir.isEmpty
        ? Directory('${dir.path}/shots')
        : Directory(_outDir);
    out.createSync(recursive: true);

    Future<void> shot(String name) async {
      await t.pumpAndSettle();
      await t.pump(const Duration(milliseconds: 300));
      final bytes = await binding.takeScreenshot(name);
      File('${out.path}/$name.png').writeAsBytesSync(bytes);
    }

    final repo = await LibraryRepository.open(
      '${dir.path}/library.db',
      writable: true,
    );
    addTearDown(repo.close);

    final cfg = await ConfigController.load(
      ConfigStore(dir.path, template: () async => ''),
    );
    final library = LibraryController(() async => repo);
    await library.load();
    addTearDown(library.dispose);
    final browse = BrowseController(library, views: LibraryView.values);
    addTearDown(browse.dispose);
    final landing = LandingController(library);
    addTearDown(landing.dispose);
    final player = ValueNotifier<PlayerController?>(null);
    addTearDown(player.dispose);

    final host = _FakeHost();
    final logins = HouseholdLoginBridge(
      repository: () => repo,
      settings: cfg,
      pref: host.pref,
      savePref: host.savePref,
    );
    final friends = _CountingFriends(
      repository: () => repo,
      logins: logins,
      pref: host.pref,
      savePref: host.savePref,
    );
    addTearDown(friends.dispose);
    final party = PhoneParty(
      repository: () => repo,
      deviceName: () async => 'Fixture iPhone',
    );
    addTearDown(party.dispose);
    final sync = CompanionSyncManager(host)
      ..friends = friends
      ..party = party;
    addTearDown(() async {
      await sync.stop();
      sync.dispose();
    });

    final phoneSlsk = SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(),
      engineFor: (_) => null,
      initialIPhoneMode: IPhoneSoulseekMode.direct,
    );
    addTearDown(phoneSlsk.dispose);
    final folder = IPhoneShareFolder(dir, dir.path);
    final sharing = IPhoneSharing(
      documents: dir,
      folder: folder,
      libraryStore: IPhoneLibraryShareStore(dir.path),
      ledger: IPhoneDownloadLedger(dir.path, dir.path),
      history: IPhoneUploadHistory(dir.path),
      music: () => '${dir.path}/Music',
      libraryFacts: () async => const LibraryFacts(paths: []),
      accountIdentity: () async => null,
    )..pickFolder = (_) async => null;
    await folder.load();
    await sharing.load();
    sharing.attach(phoneSlsk);
    addTearDown(sharing.dispose);

    final haptics = Haptics(const HapticsConfig());

    // Verify native iOS haptics channel responds cleanly.
    await haptics.play(HapticPattern.byId('double')!, strength: 0.8);

    await t.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: Tokens.theme(),
        home: AppShell(
          library: library,
          browse: browse,
          landing: landing,
          player: player,
          haptics: haptics,
          startTab: AppTab.together,
          settings: SettingsDeps(
            dataDir: dir.path,
            config: cfg,
            library: library,
            player: player,
            haptics: haptics,
            sync: sync,
            soulseekShares: sharing.shares,
            iphoneSoulseek: phoneSlsk,
            iphoneSharing: sharing,
          ),
        ),
      ),
    );
    await t.pumpAndSettle();

    // 1. Hub tab: Friends, Messages, Party, foreground copy, zero keys minted.
    expect(find.text('Hub'), findsWidgets);
    expect(find.text('Friends'), findsOneWidget);
    expect(find.text('Messages'), findsOneWidget);
    expect(find.byTooltip('Add a friend'), findsOneWidget);
    expect(host.prefs, isEmpty);
    await shot('01-hub');

    // 2. Hub → Messages (Together).
    await t.tap(find.text('Messages'));
    await t.pumpAndSettle();
    expect(find.text('No messages yet'), findsOneWidget);
    await shot('02-together-messages');
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    // 3. Hub → Friends (setup + Paste a link).
    await t.tap(find.text('Friends'));
    await t.pumpAndSettle();
    expect(find.text('Paste a link'), findsOneWidget);
    expect(find.text('NAME YOUR HOUSEHOLD'), findsOneWidget);
    await shot('03-hub-friends');
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    // 4. Settings regroup & Soulseek Sharing = OFF default.
    await t.tap(find.byTooltip('Settings'));
    await t.pumpAndSettle();
    expect(find.text('LISTENING'), findsOneWidget);
    expect(find.text('LIBRARY'), findsOneWidget);
    expect(find.text('SERVICES'), findsOneWidget);
    await t.ensureVisible(find.text('Soulseek'));
    await t.tap(find.text('Soulseek'));
    await t.pumpAndSettle();
    await t.scrollUntilVisible(find.text('Sharing'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Sharing'), findsOneWidget);
    await shot('04-settings-regroup');

    await t.tap(find.text('Sharing'));
    await t.pumpAndSettle();
    expect(find.byType(IPhoneSharingPage), findsOneWidget);
    expect(sharing.source, IPhoneShareSource.off);
    expect(sharing.libraryStore.enabled, isFalse);
    await shot('05-soulseek-sharing-off');
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    // 5. Settings → Haptic Feedback (5.3 per-action patterns on iOS).
    await t.tap(find.text('Haptic Feedback'));
    await t.pumpAndSettle();
    expect(find.text('Strength'), findsOneWidget);
    expect(find.text('Long press'), findsOneWidget);
    await shot('06-settings-haptics-ios');
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();
    await t.tap(find.byTooltip('Back'));
    await t.pumpAndSettle();

    // 6. Generated fixture maian://friend preview & Cancel = zero requests.
    final devKey = _hexBytes(32);
    final roster = await Roster.sign(
      await FriendIdentity.generate(),
      name: 'Fixture Studio',
      version: 1,
      devices: [RosterDevice(key: devKey, role: DeviceRole.companion)],
    );
    final fixtureLink = FriendInvite(
      roster: roster,
      token: _hexBytes(12),
      device: devKey,
    ).toUri();

    final navCtx = t.element(find.byType(AppShell));
    final preview = showFriendInvitePreview(navCtx, friends, fixtureLink);
    await t.pumpAndSettle();
    expect(find.text('Fixture Studio'), findsWidgets);
    expect(find.text('Send request'), findsOneWidget);
    expect(find.text('Cancel'), findsOneWidget);
    await shot('07-friend-preview');

    await t.tap(find.text('Cancel'));
    await preview;
    await t.pumpAndSettle();
    expect(friends.mutatingActs, 0);
    expect(host.prefs, isEmpty);
    expect(friends.state['friends'], isEmpty);

    File('${out.path}/smoke-summary.txt').writeAsStringSync(
      'PASS: Hub, Together/Messages, Hub->Friends, Settings regroup, '
      'Soulseek Sharing=OFF default, iOS Haptics per-action page + native play, '
      'maian://friend fixture preview & Cancel (0 mutating acts, 0 keys).\n',
    );
  });
}
