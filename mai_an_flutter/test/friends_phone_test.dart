// PLAN_FRIENDS F1: the phone's friends run on the library's database
// isolate; this side keeps the friend key and the household key.
import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/friends.dart' show FriendActionRefused;
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/core/db_worker.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/settings/friends_page.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/sync/p2p_link.dart';

import 'support/p2p_test_library.dart';

void main() {
  test('a database job may wait, and its error comes back', () async {
    final dir = Directory.systemTemp.createTempSync('db_async');
    addTearDown(() => dir.deleteSync(recursive: true));
    final w = await DbWorker.open('${dir.path}/x.db', readOnly: false);
    addTearDown(w.close);
    final v = await w.runAsync((db) async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return db.select('SELECT 41 + 1 AS v').first['v'] as int;
    });
    expect(v, 42);
    await expectLater(
      w.runAsync<int>((db) async => throw StateError('no')),
      throwsA(isA<DbWorkerException>()),
    );
    // A plain job still runs after them.
    expect(await w.run((db) => 7), 7);
  });

  test('a write made between jobs is told at once', () async {
    final dir = Directory.systemTemp.createTempSync('db_tell');
    addTearDown(() => dir.deleteSync(recursive: true));
    final w = await DbWorker.open(
      '${dir.path}/x.db',
      readOnly: false,
      watch: 'cat_',
    );
    addTearDown(w.close);
    await w.run((db) => db.execute('CREATE TABLE cat_x (v INTEGER)'));
    final told = w.changed.first;
    // Answered at once; the write comes later, as a friend's message does.
    await w.run((db) {
      Timer(
        const Duration(milliseconds: 50),
        () => db.execute('INSERT INTO cat_x VALUES (1)'),
      );
      return 0;
    });
    await told.timeout(const Duration(seconds: 2));
  });

  group('PhoneFriends', () {
    late Directory dir;
    late LibraryRepository repo;
    late Map<String, Object?> prefs;
    late HouseholdLoginBridge logins;

    setUp(() async {
      dir = Directory.systemTemp.createTempSync('phone_friends');
      repo = await LibraryRepository.open(
        '${dir.path}/library.db',
        writable: true,
      );
      prefs = {};
      logins = HouseholdLoginBridge(
        repository: () => repo,
        settings: await ConfigController.load(
          ConfigStore(dir.path, template: () async => ''),
        ),
        pref: (k) => prefs[k],
        savePref: (k, v) async => prefs[k] = v,
      );
    });
    tearDown(() async {
      await repo.close();
      dir.deleteSync(recursive: true);
    });

    PhoneFriends make({P2pLib? Function()? lib}) => PhoneFriends(
      repository: () => repo,
      logins: logins,
      pref: (k) => prefs[k],
      savePref: (k, v) async => prefs[k] = v,
      lib: lib ?? () => P2pLib.open([p2pTestLibrary]),
    );

    test('while it may rest, the upkeep runs once a minute', () {
      fakeAsync((async) {
        var rounds = 0;
        String? standIn;
        var spare = false;
        final f =
            PhoneFriends(
                repository: () {
                  rounds++;
                  return null;
                },
                logins: logins,
                pref: (k) => prefs[k],
                savePref: (k, v) async => prefs[k] = v,
                lib: () => null,
              )
              ..standIn = (() => standIn)
              ..sparing = (() => spare);
        f.begin();
        async.elapse(const Duration(minutes: 2));
        expect(rounds, 9);
        standIn = 'mac';
        rounds = 0;
        async.elapse(const Duration(seconds: 15));
        expect(rounds, 1, reason: 'the endpoint rests at once');
        async.elapse(const Duration(minutes: 4));
        expect(rounds, 5);
        standIn = null;
        rounds = 0;
        async.elapse(const Duration(minutes: 1));
        expect(rounds, 4);
        // On mobile data and out of sight, too.
        spare = true;
        rounds = 0;
        async.elapse(const Duration(minutes: 4));
        expect(rounds, 4);
        unawaited(f.stop());
        async.flushMicrotasks();
      });
    });

    test('no link library: the page says so', () async {
      final f = make(lib: () => null);
      await f.tick();
      expect(f.state['available'], isFalse);
    });

    test(
      'naming makes the household key; the secret stays in prefs',
      () async {
        final f = make();
        await f.tick();
        expect(f.state['available'], isNot(false));
        expect(f.state['name'], isNull);
        expect(f.state['can_sign'], isTrue);
        expect(await logins.key(), isNull);
        final secret = prefs[PhoneFriends.secretPref] as String;
        expect(f.state.toString(), isNot(contains(secret)));

        await f.act('name', {'name': '  The Mitsas '});
        expect(await logins.key(), isNotNull);
        expect(f.state['name'], 'The Mitsas');
        expect(f.state['identity'], isA<String>());
        expect(f.state['devices'], 1);
        expect(f.state['running'], isFalse, reason: 'no friends, no invite');

        await expectLater(
          f.act('add', {'link': 'maian://friend?nonsense'}),
          throwsA(isA<FriendActionRefused>()),
        );
        // Song cards (F2): a path the library doesn't hold is refused.
        await expectLater(
          f.act('send', {
            'path': '/nope.flac',
            'to': ['x'],
          }),
          throwsA(
            isA<FriendActionRefused>().having(
              (e) => e.message,
              'message',
              contains('no longer in the library'),
            ),
          ),
        );
        expect((await f.act('inbox'))['inbox'], isEmpty);
        expect(f.state.containsKey('inbox'), isFalse);
        // Shared playlists (F3): empty lists; a missing path is refused.
        final shared = await f.act('shared');
        expect(shared['incoming'], isEmpty);
        expect(shared['outgoing'], isEmpty);
        expect(f.state['shared_new'], 0);
        expect(f.state['can_add_shared'], isFalse);
        await expectLater(
          f.act('shared/edit', {
            'key': 'nope',
            'change': {'op': 'add', 'path': '/nope.flac'},
          }),
          throwsA(
            isA<FriendActionRefused>().having(
              (e) => e.message,
              'message',
              contains('no longer in the library'),
            ),
          ),
        );
        await expectLater(
          f.act('share/get', {'playlist': 999999}),
          throwsA(isA<FriendActionRefused>()),
        );
        // Now playing and listening along (F4): nothing to report to
        // without friends; refusals in words.
        expect(f.state['listen_on'], isFalse);
        expect(f.state['now'], isEmpty);
        expect((f.state['listen']! as Map)['following'], isNull);
        var reported = 0;
        f.playerNow = () {
          reported++;
          return (
            path: '',
            songUid: null,
            posMs: 0,
            playing: false,
            stopped: false,
          );
        };
        await f.report();
        expect(reported, 0, reason: 'listen_on is off');
        await expectLater(
          f.act('listen/join', {'friend': 'nobody'}),
          throwsA(
            isA<FriendActionRefused>().having(
              (e) => e.message,
              'message',
              'Not a friend',
            ),
          ),
        );
        // Playing on a computer: refused before anything is asked.
        f.cantFollow = () => 'On your computer';
        await expectLater(
          f.act('listen/join', {'friend': 'nobody'}),
          throwsA(
            isA<FriendActionRefused>().having(
              (e) => e.message,
              'message',
              'On your computer',
            ),
          ),
        );
        // The same friend key after a restart.
        final again = make();
        await again.tick();
        expect(prefs[PhoneFriends.secretPref], secret);
        await f.stop();
      },
      skip: p2pTestSkip(),
    );

    test(
      'a network change reaches the live endpoint on the database isolate',
      () async {
        final f = make();
        await f.act('name', {'name': 'Ana'});
        // Before anything runs: nothing to tell, nothing started.
        await f.networkChanged();
        expect(f.state['running'], isFalse);
        await f.act('invite');
        expect(f.state['running'], isTrue);
        await f.networkChanged(online: false);
        await f.networkChanged();
        expect(f.state['running'], isTrue);
        expect(f.state['inviting'], isTrue);
        await f.stop();
      },
      skip: p2pTestSkip(),
    );

    test(
      'coming on screen runs one upkeep; shows meanwhile share it',
      () async {
        final f = make();
        final first = f.resumed();
        expect(identical(f.resumed(), first), isTrue);
        await first;
        expect(f.state['available'], isNot(false));
        expect(f.state.containsKey('starting'), isFalse);
        // Done: the next show runs again.
        expect(identical(f.resumed(), first), isFalse);
        await f.stop();
      },
      skip: p2pTestSkip(),
    );

    test('coming on screen without a library never throws', () async {
      await make(lib: () => null).resumed();
    });

    test(
      'adding before this phone has the household key is a refusal',
      () async {
        // Another household shows a real invite.
        final inviter = make();
        await inviter.act('name', {'name': 'Ana'});
        final link = (await inviter.act('invite'))['link'] as String;
        await inviter.stop();

        // A second phone, its own library, no household key yet.
        final other = Directory.systemTemp.createTempSync('phone_friends_b');
        final otherRepo = await LibraryRepository.open(
          '${other.path}/library.db',
          writable: true,
        );
        addTearDown(() async {
          await otherRepo.close();
          other.deleteSync(recursive: true);
        });
        final otherPrefs = <String, Object?>{};
        final otherLogins = HouseholdLoginBridge(
          repository: () => otherRepo,
          settings: await ConfigController.load(
            ConfigStore(other.path, template: () async => ''),
          ),
          pref: (k) => otherPrefs[k],
          savePref: (k, v) async => otherPrefs[k] = v,
        );
        final f = PhoneFriends(
          repository: () => otherRepo,
          logins: otherLogins,
          pref: (k) => otherPrefs[k],
          savePref: (k, v) async => otherPrefs[k] = v,
          lib: () => P2pLib.open([p2pTestLibrary]),
        );
        expect(await otherLogins.key(), isNull);
        // Refused on the database isolate: it crosses as the page's words,
        // not as a DbWorkerException, and no friend or key is made.
        await expectLater(
          f.act('add', {'link': link}),
          throwsA(isA<FriendActionRefused>()),
        );
        expect(await otherLogins.key(), isNull);
        expect(f.state['friends'] ?? const [], isEmpty);
        await f.stop();
      },
      skip: p2pTestSkip(),
    );
  });

  test('the QR code is drawn from maian_p2p\'s SVG', () async {
    final lib = P2pLib.open([p2pTestLibrary]);
    if (lib == null) return;
    final svg = lib.qrSvg('maian://friend?v=1&t=abc');
    expect(QrSvg(svg), isNotNull);
    expect(RegExp(r'M(\d+) (\d+)h(\d+)').allMatches(svg), isNotEmpty);
  }, skip: p2pTestSkip());
}
