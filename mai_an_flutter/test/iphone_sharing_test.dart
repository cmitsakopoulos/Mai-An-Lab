import 'dart:io';
import 'dart:ui' show CheckedState;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing.dart';
import 'package:mai_an_lab/soulseek/iphone_sharing_page.dart';
import 'package:mai_an_lab/soulseek/iphone_soulseek_account.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_session.dart';
import 'package:mai_an_lab/soulseek/soulseek_shares.dart';
import 'package:mai_an_lab/sources/source_config.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'support/fake_soulseek_platform.dart';
import 'support/iphone_peer_engine.dart';

/// Records what the session publishes and answers `shareStatus` from the
/// last committed list, like the Direct engine.
class ShareEngine extends IPhonePeerEngine {
  final published = <List<Map<String, Object?>>>[];
  List<Map<String, Object?>> _pending = [];
  List<Map<String, Object?>> live = [];

  @override
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  }) async {
    for (final p in setup.shareParts) {
      _part(p);
    }
    await super.connect(
      username: username,
      password: password,
      listenPort: listenPort,
      networkId: networkId,
      setup: setup,
    );
  }

  void _part(Map<String, Object?> p) {
    if (p['part'] == 0) _pending = [];
    _pending.addAll((p['files']! as List).cast<Map<String, Object?>>());
    if (p['part'] == (p['parts']! as int) - 1) {
      live = _pending;
      published.add(live);
      // Like the Direct engine: a file the new list lacks stops uploading.
      final listed = {for (final f in live) f['virtualPath']};
      for (final e in [..._open.entries]) {
        if (!listed.contains(e.value.$1)) {
          upload(e.key, 'cancelled', bytes: e.value.$2, reason: 'revoked');
        }
      }
    }
  }

  final _open = <int, (String, int)>{};

  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    if (method == 'setShares') {
      _part(args);
      return const {};
    }
    if (method == 'shareStatus') {
      return {
        'files': live.length,
        'bytes': live.fold<int>(0, (n, f) => n + (f['size']! as int)),
        'folders': 1,
        'paused': false,
      };
    }
    return super.call(method, args);
  }

  void upload(
    int id,
    String state, {
    int bytes = 0,
    String? reason,
    String name = '01 - Song.flac',
    int size = 1000,
  }) {
    final file = '@@maian\\Music\\Artist\\Album\\$name';
    if (state == 'queued' || state == 'transferring') {
      _open[id] = (file, bytes);
    } else {
      _open.remove(id);
    }
    eventsCtl.add(
      EngineEvent('upload', {
        'id': id,
        'username': 'synthetic-peer',
        'filename': file,
        'size': size,
        'bytes': bytes,
        'state': state,
        'reason': ?reason,
      }),
    );
  }
}

class _Account extends IPhoneSoulseekAccount {
  _Account(this.name);
  String? name;
  @override
  Future<({String username, String password})?> read() async =>
      name == null ? null : (username: name!, password: 'synthetic');
}

Future<void> settle() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

/// A deterministic small file with a recognisable body.
void put(String path, [int size = 2048]) {
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(List.generate(size, (i) => i % 251));
}

class World {
  World._(this.tmp, this.docs, this.data, this.music);
  final Directory tmp;
  final Directory docs;
  final String data;
  final String music;
  final libraryPaths = <String>[];
  final ignored = <String>{};
  String account = 'synthetic-user';
  String container = 'container-a';
  String musicPath = '';

  static Future<World> make() async {
    final tmp = await Directory.systemTemp.createTemp('iphone-sharing-');
    final docs = Directory('${tmp.path}/Documents')..createSync();
    final data = Directory('${tmp.path}/data')..createSync();
    final music = Directory('${docs.path}/Music')..createSync();
    final w = World._(tmp, docs, data.path, music.path);
    w.musicPath = music.path;
    return w;
  }

  String lib(String relative, [int size = 2048]) {
    final p = '$music/$relative';
    put(p, size);
    libraryPaths.add(p);
    return p;
  }

  Future<IPhoneSharing> sharing() async {
    final folder = IPhoneShareFolder(docs, data);
    await folder.load();
    final s = IPhoneSharing(
      documents: docs,
      folder: folder,
      libraryStore: IPhoneLibraryShareStore(data),
      ledger: IPhoneDownloadLedger(docs.path, data),
      history: IPhoneUploadHistory(data),
      music: () => musicPath,
      libraryFacts: () async =>
          LibraryFacts(paths: [...libraryPaths], ignored: {...ignored}),
      accountIdentity: () async => 'direct/fixture/$account',
      container: () async => container,
    );
    await s.load();
    return s;
  }
}

void main() {
  late World w;
  setUp(() async => w = await World.make());
  tearDown(() => w.tmp.delete(recursive: true));

  group('library scope', () {
    test('only eligible library audio: downloads and others left out', () {
      final keep1 = w.lib('Artist/Album/01 - One.flac', 3000);
      final keep2 = w.lib('Top.mp3', 1000);
      w.lib('Soulseek/peer/Album/02 - Dl.mp3');
      w.lib('Soulseek-1a2b/03 - Mac.mp3');
      final ledgered = w.lib('Artist/Album/04 - Downloaded.m4a');
      w.lib('.hidden/05.mp3');
      w.lib('Artist/Album/cover.jpg');
      w.lib('Artist/Album/06 - Empty.mp3', 0);
      final deleted = w.lib('Artist/Album/07 - Deleted.flac');
      // A link to a file outside Music, and a linked folder.
      final outside = '${w.tmp.path}/outside.mp3';
      put(outside);
      Link('${w.music}/Artist/Album/08 - Link.mp3').createSync(outside);
      w.libraryPaths.add('${w.music}/Artist/Album/08 - Link.mp3');
      Directory('${w.tmp.path}/elsewhere').createSync();
      put('${w.tmp.path}/elsewhere/09.mp3');
      Link('${w.music}/Linked').createSync('${w.tmp.path}/elsewhere');
      w.libraryPaths.add('${w.music}/Linked/09.mp3');
      // Not indexed by the library, and outside Music.
      put('${w.music}/Artist/Album/10 - Unindexed.mp3');
      w.libraryPaths.add('${w.docs.path}/Other/11.mp3');
      w.libraryPaths.add('${w.music}/Artist/../../escape.mp3');

      final scope = evaluateLibraryScope(
        LibraryScopeInput(
          root: w.music,
          facts: LibraryFacts(
            paths: w.libraryPaths,
            ignored: {deleted},
            details: {keep1: (215, 1000)},
          ),
          downloaded: {ledgered},
        ),
      );
      expect(scope.entries.map((e) => e.path), [keep1, keep2]..sort());
      expect(scope.files, 2);
      expect(scope.bytes, 4000);
      expect(scope.downloadsLeftOut, 3);
      // hidden, cover, empty, deleted, link, linked folder, traversal
      expect(scope.otherLeftOut, 7);
      final one = scope.entries.firstWhere((e) => e.path == keep1);
      expect(one.virtualPath, r'@@maian\Artist\Album\01 - One.flac');
      expect(one.length, 215);
      expect(scope.folders.first, ('Artist', 1));

      final withDownloads = evaluateLibraryScope(
        LibraryScopeInput(
          root: w.music,
          facts: LibraryFacts(paths: w.libraryPaths, ignored: {deleted}),
          downloaded: {ledgered},
          includeDownloads: true,
        ),
      );
      expect(withDownloads.files, 5);
      expect(withDownloads.downloadsLeftOut, 0);
    });
  });

  group('choices and consent', () {
    test('upgrade keeps build 27 default, explicit folder and off', () async {
      var s = await w.sharing();
      expect(s.source, IPhoneShareSource.folder);
      expect(s.root, '${w.docs.path}/Soulseek Share');

      File('${w.data}/iphone-soulseek-share').writeAsStringSync('');
      s = await w.sharing();
      expect(s.source, IPhoneShareSource.off);
      expect(s.root, '');

      Directory('${w.docs.path}/Mine').createSync();
      File('${w.data}/iphone-soulseek-share').writeAsStringSync('Mine');
      s = await w.sharing();
      expect(s.source, IPhoneShareSource.folder);
      expect(s.root, '${w.docs.path}/Mine');
      // Library sharing is off by default.
      expect(s.libraryStore.enabled, isFalse);
    });

    test('library opt-in shares existing and future music; fails closed '
        'when the account, folder or install changes', () async {
      w.lib('Artist/Album/01.flac', 1500);
      w.lib('Soulseek/peer/02.flac');
      final s = await w.sharing();
      final preview = await s.previewLibrary();
      expect(
        (preview.files, preview.bytes, preview.downloadsLeftOut),
        (1, 1500, 1),
      );
      await s.enableLibrary(preview, includeDownloads: false);
      expect(s.source, IPhoneShareSource.library);
      expect(File('${w.data}/iphone-soulseek-share').readAsStringSync(), '');
      expect(s.root, w.music);
      expect(s.fileCount, 1);
      expect(s.totalBytes, 1500);

      // Music added later is shared on the next rescan.
      w.lib('Artist/Album/03 - New.flac', 500);
      await s.rescan();
      expect((s.fileCount, s.totalBytes), (2, 2000));

      // Another account: on hold, nothing shared.
      w.account = 'someone-else';
      await s.rescan();
      expect(s.reviewReason, contains('account'));
      expect(s.root, '');
      expect(s.fileCount, 0);
      // Back to the confirmed account resumes.
      w.account = 'synthetic-user';
      await s.rescan();
      expect(s.reviewReason, isNull);
      expect(s.fileCount, 2);

      // A restore into a new container.
      w.container = 'container-b';
      await s.rescan();
      expect(s.reviewReason, contains('restored'));
      expect(s.fileCount, 0);
      w.container = 'container-a';

      // The library folder moved.
      final other = Directory('${w.docs.path}/Elsewhere')..createSync();
      w.musicPath = other.path;
      await s.rescan();
      expect(s.reviewReason, contains('folder'));
      expect(s.fileCount, 0);
      w.musicPath = w.music;

      // Reloaded from disk with the same identity: still on.
      final again = await w.sharing();
      expect(again.source, IPhoneShareSource.library);
      expect(again.reviewReason, isNull);
    });

    test(
      'an unreadable consent file holds sharing (never falls back)',
      () async {
        File(
          '${w.data}/iphone-soulseek-library-share.json',
        ).writeAsStringSync('{not json');
        final s = await w.sharing();
        expect(s.source, IPhoneShareSource.library);
        expect(s.reviewReason, isNotNull);
        expect(s.root, '');
      },
    );

    test('stop sharing clears both choices', () async {
      w.lib('A/01.flac');
      final s = await w.sharing();
      await s.enableLibrary(await s.previewLibrary(), includeDownloads: false);
      await s.stopSharing();
      expect(s.source, IPhoneShareSource.off);
      expect(
        File('${w.data}/iphone-soulseek-library-share.json').existsSync(),
        isFalse,
      );
      expect((await w.sharing()).source, IPhoneShareSource.off);
    });

    test('downloads recorded by the library stay out', () async {
      final dl = w.lib('Artist/Album/Downloaded.flac');
      w.lib('Artist/Album/Mine.flac');
      final s = await w.sharing();
      await s.ledger.record([dl, '/elsewhere/x.flac']);
      final again = await w.sharing();
      final preview = await again.previewLibrary();
      expect(preview.files, 1);
      expect(preview.downloadsLeftOut, 1);
      expect((await again.previewLibrary(includeDownloads: true)).files, 2);
    });
  });

  group('live session', () {
    late ShareEngine engine;
    late SoulseekSession phone;
    late IPhoneSharing s;
    setUp(() async {
      engine = ShareEngine();
      s = await w.sharing();
      phone = SoulseekSession(
        platform: FakePlatform(),
        config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
        engineFor: (_) => null,
        iphoneCompanion: IPhoneCompanionRoute(
          open: () async {},
          close: () async {},
        ),
        initialIPhoneMode: IPhoneSoulseekMode.direct,
        iphoneAccount: _Account('synthetic-user'),
        iphoneDirectEngine: () => engine,
        setup: (_) async => EngineSetup(
          shareParts: s.root.isEmpty
              ? const []
              : shareParts(s.root, await s.shares.rescan()),
        ),
      );
      s.attach(phone);
    });
    tearDown(() => phone.dispose());

    test('states, live counts, revoke-first publishing and stop', () async {
      put('${w.docs.path}/Soulseek Share/A/01.flac', 700);
      put('${w.docs.path}/Soulseek Share/A/notes.txt', 50);
      await s.rescan();
      expect(s.state, IPhoneShareState.offline);
      expect((s.fileCount, s.totalBytes), (1, 700));

      await phone.goOnline(explicitStart: true);
      await settle();
      expect(s.state, IPhoneShareState.available);
      expect(engine.live.length, 1);
      expect((s.liveFiles, s.liveBytes), (1, 700));

      // Switching to the library withdraws the folder first.
      w.lib('Artist/01.flac', 300);
      w.lib('Artist/02.flac', 300);
      engine.published.clear();
      await s.enableLibrary(await s.previewLibrary(), includeDownloads: false);
      expect(engine.published.map((l) => l.length), [0, 2]);
      expect(s.liveFiles, 2);
      expect(
        engine.live.every((f) => (f['path']! as String).startsWith(w.music)),
        isTrue,
      );

      // A changed account while online: withdrawn on the next update.
      w.account = 'someone-else';
      await s.rescan();
      expect(s.state, IPhoneShareState.review);
      expect(engine.live, isEmpty);

      w.account = 'synthetic-user';
      await s.rescan();
      expect(engine.live.length, 2);

      engine.published.clear();
      await s.stopSharing();
      expect(engine.published.map((l) => l.length), [0, 0]);
      expect(s.state, IPhoneShareState.disabled);
      expect(s.liveFiles, 0);
    });

    test('upload progress, cancel, revoke and session end make a bounded '
        'history without peer names', () async {
      await phone.goOnline(explicitStart: true);
      await settle();
      engine.upload(1, 'queued');
      engine.upload(1, 'transferring', bytes: 400);
      await settle();
      expect(phone.uploads.single.progress, 0.4);
      await s.cancelUpload(phone.uploads.single);
      expect(engine.engineCalls.last.$1, 'cancelUpload');
      expect(engine.engineCalls.last.$2, {'id': 1});
      engine.upload(1, 'cancelled', bytes: 400);
      engine.upload(1, 'cancelled', bytes: 400); // duplicate
      engine.upload(2, 'transferring', bytes: 100);
      engine.upload(2, 'cancelled', bytes: 100, reason: 'revoked');
      engine.upload(3, 'completed', bytes: 1000);
      engine.upload(4, 'failed', bytes: 10);
      engine.upload(5, 'transferring', bytes: 50);
      await settle();
      await phone.goOffline(OfflineReason.user);
      await settle();
      final statuses = s.history.records.map((r) => r.status).toList();
      expect(statuses, [
        'interrupted',
        'failed',
        'completed',
        'stopped',
        'cancelled',
      ]);
      expect(s.history.records[2].sent, 1000);
      await s.history.saved;
      final saved = File(
        '${w.data}/iphone-soulseek-upload-history.json',
      ).readAsStringSync();
      expect(saved, isNot(contains('synthetic-peer')));
      expect(saved, isNot(contains('@@maian')));
      expect(saved, contains('01 - Song.flac'));

      final reloaded = IPhoneUploadHistory(w.data);
      await reloaded.load();
      expect(reloaded.records.length, 5);
      for (var i = 0; i < 60; i++) {
        reloaded.onUpload(
          SoulseekUpload(
            id: 100 + i,
            username: 'p',
            filename: r'@@maian\A\x.flac',
            size: 1,
            state: UploadState.completed,
          ),
        );
      }
      expect(reloaded.records.length, IPhoneUploadHistory.maxEntries);
      await reloaded.clear();
      final cleared = IPhoneUploadHistory(w.data);
      await cleared.load();
      expect(cleared.records, isEmpty);
    });
  });

  group('page', () {
    Future<void> pump(
      WidgetTester tester,
      IPhoneSharing s, {
      Brightness brightness = Brightness.dark,
      double width = 390,
      double scale = 1,
    }) async {
      tester.view.physicalSize = Size(width * 3, 844 * 3);
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: Tokens.theme(brightness: brightness),
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 844),
              textScaler: TextScaler.linear(scale),
              padding: const EdgeInsets.only(top: 47, bottom: 34),
              viewPadding: const EdgeInsets.only(top: 47, bottom: 34),
            ),
            child: IPhoneSharingPage(
              key: UniqueKey(),
              sharing: s,
              pickFolder: (_) async => null,
            ),
          ),
        ),
      );
      await tester.pump();
    }

    SoulseekSession direct(ShareEngine engine) => SoulseekSession(
      platform: FakePlatform(),
      config: () => const SoulseekConfig(enabled: true, listenPort: 50300),
      engineFor: (_) => null,
      initialIPhoneMode: IPhoneSoulseekMode.direct,
      iphoneAccount: _Account('synthetic-user'),
      iphoneDirectEngine: () => engine,
    );

    testWidgets('narrow, large text, both themes: no overflow; accessible', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final s = await tester.runAsync(() async {
        put('${w.docs.path}/Soulseek Share/A/01.flac', 700);
        final s = await w.sharing();
        await s.rescan();
        return s;
      });
      final phone = direct(ShareEngine());
      addTearDown(phone.dispose);
      s!.attach(phone);
      for (final b in Brightness.values) {
        for (final (width, scale) in [(320.0, 2.0), (390.0, 1.0)]) {
          await pump(tester, s, brightness: b, width: width, scale: scale);
          expect(tester.takeException(), isNull);
          expect(find.text('1 song ready'), findsOneWidget);
          await tester.scrollUntilVisible(
            find.text('Stop sharing'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(tester.takeException(), isNull);
        }
      }
      await pump(tester, s);
      await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await pump(tester, s, brightness: Brightness.light);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      final folder = tester.getSemantics(find.text('One folder'));
      expect(folder.flagsCollection.isChecked, CheckedState.isTrue);
      expect(
        tester
            .getSemantics(find.text('What peers can see'))
            .flagsCollection
            .isHeader,
        isTrue,
      );
      semantics.dispose();
    });

    testWidgets('consent needs the rights box and shows count and size', (
      tester,
    ) async {
      final s = await tester.runAsync(() async {
        w.lib('Artist/Album/01.flac', 1500);
        w.lib('Soulseek/x/02.flac');
        return w.sharing();
      });
      final phone = direct(ShareEngine());
      addTearDown(phone.dispose);
      s!.attach(phone);
      await pump(tester, s);
      await tester.tap(find.text('Library music'));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 300)),
      );
      await tester.pump();
      expect(find.text('Share your library?'), findsOneWidget);
      expect(find.textContaining('1 song ·'), findsOneWidget);
      expect(
        find.textContaining('Left out: 1 downloaded file'),
        findsOneWidget,
      );
      final confirm = find.widgetWithText(FilledButton, 'Share 1 song');
      await tester.scrollUntilVisible(
        confirm,
        120,
        scrollable: find.byType(Scrollable).last,
      );
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await tester.ensureVisible(
        find.text('I have the right to share this music'),
      );
      await tester.pump();
      await tester.tap(find.text('I have the right to share this music'));
      await tester.pump();
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);
      expect(s.libraryStore.enabled, isFalse);
    });

    testWidgets('Mac Companion and off states say nothing is shared here', (
      tester,
    ) async {
      final s = await tester.runAsync(() => w.sharing());
      await pump(tester, s!);
      expect(find.text('Soulseek is off'), findsOneWidget);
      expect(find.text('What peers can see'), findsNothing);
      expect(find.text('Downloads, Library and Sharing'), findsOneWidget);
    });
  });
}
