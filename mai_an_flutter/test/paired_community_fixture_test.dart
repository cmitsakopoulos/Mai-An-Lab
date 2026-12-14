import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/companion_lab_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_store.dart';
import 'package:mai_an_lab/sources/source_config.dart';

import 'support/fake_soulseek_platform.dart';

void main() {
  final cert = Platform.environment['MAIAN_LOCAL_PEER_CERT'];
  test(
    'paired public-route adapter exchanges community traffic with the controlled peer',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'paired-community-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final pairing = CompanionLabPairing(
        '127.0.0.1',
        base64Decode(cert!),
        pairedDeviceKey: Platform.environment['MAIAN_LOCAL_PEER_KEY'],
      );
      addTearDown(pairing.dispose);
      final engine = CompanionLabEngine(pairing, directory, live: true);
      final session = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(),
        engineFor: (_) => null,
        iphoneCompanion: IPhoneCompanionRoute(
          open: () async {},
          close: () async {},
        ),
        initialIPhoneMode: IPhoneSoulseekMode.companion,
        store: SoulseekStore('${directory.path}/chat'),
      );
      addTearDown(() async {
        await session.goOffline(OfflineReason.user);
        session.dispose();
      });
      await session.startCompanion(engine, publicNetwork: true);
      expect(session.communityAvailable, isTrue);
      final chat = session.chat;
      await chat.refreshRooms(force: true);
      await chat.joinRoom('controlled-fixture-room');
      await chat.sayInRoom('local room line');
      await chat.sendMessage('localtestpeer', 'local echo request');
      for (int i = 0; i < 150 && chat.store.unreadCount == 0; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(
        chat.store.thread('localtestpeer').map((m) => m.text),
        containsAll(['local echo request', 'local echo reply']),
      );
      await chat.leaveRoom();
      expect(chat.joinedRoom, isNull);
      expect(await chat.addWishlist('Original test melody'), isNull);
      expect(chat.store.wishlist, contains('Original test melody'));
      await chat.refreshPrivileges();
      expect(
        chat.privilegeDays,
        Platform.environment['MAIAN_LOCAL_WISHLIST'] == 'True' ? 1 : 0,
      );
      final info = await chat.userInfo('localtestpeer');
      expect(info.presence, 'online');
      final responses = await chat.browse('localtestpeer').toList();
      final file = responses
          .expand((r) => r.files)
          .firstWhere((f) => f.basename == 'Original test melody.wav');
      expect(await session.download('localtestpeer', file), isTrue);
      for (
        int i = 0;
        i < 200 && !session.transfers.single.state.isFinished;
        i++
      ) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(File(session.transfers.single.localPath!).lengthSync(), file.size);
      if (Platform.environment['MAIAN_LOCAL_WISHLIST'] == 'True') {
        for (
          int i = 0;
          i < 160 && chat.hitsFor('Original test melody').isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(seconds: 1));
        }
        expect(
          chat.hitsFor('Original test melody').map((hit) => hit.username),
          contains('localtestpeer'),
        );
      }
      await chat.removeWishlist('Original test melody');
      expect(chat.store.wishlist, isEmpty);
    },
    skip: cert == null,
    timeout: const Timeout(Duration(seconds: 210)),
  );
}
