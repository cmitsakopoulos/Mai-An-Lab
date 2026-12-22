import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show CheckedState;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/downloads/completion_pipeline.dart';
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

/// A valid minimal 16-bit mono PCM WAV file readable by TinyTag.
void putWav(String path, {int samples = 8000}) {
  final dataLen = samples * 2;
  final bytes = <int>[
    // RIFF header
    0x52, 0x49, 0x46, 0x46,
    ..._le32(36 + dataLen),
    0x57, 0x41, 0x56, 0x45,
    // fmt chunk
    0x66, 0x6d, 0x74, 0x20,
    ..._le32(16),
    1, 0, // PCM
    1, 0, // mono
    ..._le32(8000),
    ..._le32(16000),
    2, 0,
    16, 0,
    // data chunk
    0x64, 0x61, 0x74, 0x61,
    ..._le32(dataLen),
    ...List<int>.filled(dataLen, 0),
  ];
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(bytes);
}

List<int> _le32(int v) => [
  v & 0xff,
  (v >> 8) & 0xff,
  (v >> 16) & 0xff,
  (v >> 24) & 0xff,
];

class _PausedFolder extends IPhoneShareFolder {
  _PausedFolder(super.documents, super.dataDir);
  final saving = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<void> commitChange(
    String? consent, {
    required bool Function() stillCurrent,
  }) async {
    if (!saving.isCompleted) {
      saving.complete();
      await resume.future;
    }
    await super.commitChange(consent, stillCurrent: stillCurrent);
  }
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
  Future<void> Function()? beforeFacts;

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

  Future<IPhoneSharing> sharing({
    int ledgerMaxEntries = IPhoneDownloadLedger.defaultMaxEntries,
  }) async {
    final folder = IPhoneShareFolder(docs, data);
    await folder.load();
    final s = controller(folder, ledgerMaxEntries);
    await s.load();
    return s;
  }

  IPhoneSharing controller(
    IPhoneShareFolder folder, [
    int ledgerMaxEntries = IPhoneDownloadLedger.defaultMaxEntries,
  ]) => IPhoneSharing(
    documents: docs,
    folder: folder,
    libraryStore: IPhoneLibraryShareStore(data),
    ledger: IPhoneDownloadLedger(docs.path, data, maxEntries: ledgerMaxEntries),
    history: IPhoneUploadHistory(data),
    music: () => musicPath,
    libraryFacts: () async {
      await beforeFacts?.call();
      return LibraryFacts(paths: [...libraryPaths], ignored: {...ignored});
    },
    accountIdentity: () async => 'direct/fixture/$account',
    container: () async => container,
  );
}

void main() {
  late World w;
  setUp(() async => w = await World.make());
  tearDown(() => w.tmp.delete(recursive: true));

  group('library scope', () {
    test('conservative classification: verified manual vs unknown origin vs '
        'known downloads vs ineligible', () {
      final manual = w.lib('Artist/Album/01 - Verified Manual.flac', 3000);
      final preManual = w.lib('Artist/Album/02 - PreUpgrade Manual.mp3', 1000);
      final preDl = w.lib('Artist/Album/03 - Older Untracked Dl.mp3', 1200);
      w.lib('Soulseek/peer/Album/04 - Slsk.mp3');
      w.lib('Soulseek-1a2b/05 - Mac.mp3');
      final ledgered = w.lib('Artist/Album/06 - Recorded Dl.m4a');
      w.lib('.hidden/07.mp3');
      w.lib('Artist/Album/cover.jpg');
      w.lib('Artist/Album/08 - Empty.mp3', 0);
      final deleted = w.lib('Artist/Album/09 - Deleted.flac');
      // A link to a file outside Music, and a linked folder.
      final outside = '${w.tmp.path}/outside.mp3';
      put(outside);
      Link('${w.music}/Artist/Album/10 - Link.mp3').createSync(outside);
      w.libraryPaths.add('${w.music}/Artist/Album/10 - Link.mp3');
      Directory('${w.tmp.path}/elsewhere').createSync();
      put('${w.tmp.path}/elsewhere/11.mp3');
      Link('${w.music}/Linked').createSync('${w.tmp.path}/elsewhere');
      w.libraryPaths.add('${w.music}/Linked/11.mp3');
      // Not indexed by the library, and outside Music.
      put('${w.music}/Artist/Album/12 - Unindexed.mp3');
      w.libraryPaths.add('${w.docs.path}/Other/13.mp3');
      w.libraryPaths.add('${w.music}/Artist/../../escape.mp3');

      final conservative = evaluateLibraryScope(
        LibraryScopeInput(
          root: w.music,
          facts: LibraryFacts(
            paths: w.libraryPaths,
            ignored: {deleted},
            details: {manual: (215, 1000)},
          ),
          downloaded: {ledgered},
          verifiedManual: {manual},
        ),
      );
      expect(conservative.entries.map((e) => e.path), [manual]);
      expect(conservative.files, 1);
      expect(conservative.bytes, 3000);
      expect(conservative.downloadsLeftOut, 3);
      expect(
        conservative.unknownOrigin.map((e) => e.path),
        [preManual, preDl]..sort(),
      );
      expect(conservative.unknownOriginLeftOut, 2);
      // hidden, cover, empty, deleted, link, linked folder, traversal
      expect(conservative.otherLeftOut, 7);
      final one = conservative.entries.single;
      expect(
        one.virtualPath,
        r'@@maian\Artist\Album\01 - Verified Manual.flac',
      );
      expect(one.length, 215);
      expect(conservative.folders.first, ('Artist', 1));

      // Deliberately including unknown origin (preview mode) includes the two
      // ambiguous pre-upgrade files, while still excluding known downloads.
      final withUnknown = evaluateLibraryScope(
        LibraryScopeInput(
          root: w.music,
          facts: LibraryFacts(paths: w.libraryPaths, ignored: {deleted}),
          downloaded: {ledgered},
          verifiedManual: {manual},
          includeUnknownOrigin: true,
        ),
      );
      expect(withUnknown.files, 3);
      expect(withUnknown.unknownOriginLeftOut, 0);
      expect(withUnknown.downloadsLeftOut, 3);

      // Enforced approvedUnknown map only includes the exact approved content
      // identity (size + sha256).
      final approvedPreManual = withUnknown
          .approvedUnknownMap()['Artist/Album/02 - PreUpgrade Manual.mp3']!;
      final enforced = evaluateLibraryScope(
        LibraryScopeInput(
          root: w.music,
          facts: LibraryFacts(paths: w.libraryPaths, ignored: {deleted}),
          downloaded: {ledgered},
          verifiedManual: {manual},
          includeUnknownOrigin: true,
          approvedUnknown: {
            'Artist/Album/02 - PreUpgrade Manual.mp3': approvedPreManual,
          },
        ),
      );
      expect(enforced.entries.map((e) => e.path), [manual, preManual]..sort());
      expect(enforced.unknownOriginLeftOut, 1);
      // Verified manual entry is NOT content-pinned; reviewed unknown entry IS.
      expect(
        enforced.entries.firstWhere((e) => e.path == manual).sha256,
        isNull,
      );
      expect(
        enforced.entries.firstWhere((e) => e.path == preManual).sha256,
        approvedPreManual.sha256,
      );

      // Including both downloads and unknown origin shares all 6 valid files.
      final withAll = evaluateLibraryScope(
        LibraryScopeInput(
          root: w.music,
          facts: LibraryFacts(paths: w.libraryPaths, ignored: {deleted}),
          downloaded: {ledgered},
          verifiedManual: {manual},
          includeDownloads: true,
          includeUnknownOrigin: true,
        ),
      );
      expect(withAll.files, 6);
      expect(withAll.downloadsLeftOut, 0);
      expect(withAll.unknownOriginLeftOut, 0);
    });
  });

  group('choices, provenance and consent', () {
    for (final original in ['', 'Mine/A']) {
      test(
        'binds inherited "$original" across warm and cold marker swaps',
        () async {
          final marker = File('${w.data}/iphone-soulseek-share');
          final state = File('${marker.path}.state');
          final a = '${w.docs.path}/Mine/A/one.wav';
          final b = '${w.docs.path}/Mine/B/one.wav';
          putWav(a);
          putWav(b);
          File(b).writeAsBytesSync(File(b).readAsBytesSync()..last = 1);
          marker.writeAsStringSync(original);
          final expected = original.isEmpty ? <String>[] : [a];
          for (var i = 0; i < 2; i++) {
            final s = await w.sharing();
            expect((await s.shares.current()).map((e) => e.path), expected);
            expect(s.error, isNull);
            expect(s.libraryStore.enabled, isFalse);
          }
          final warm = await w.sharing();
          await warm.rescan();
          marker.writeAsStringSync('Mine/B');
          // Check a cold opener before the warm one can remediate anything.
          final cold = await w.sharing();
          expect(await cold.shares.rescan(), isEmpty);
          expect(cold.root, isEmpty);
          expect(cold.error, isNotNull);
          expect(await warm.shares.current(), isEmpty);
          expect(warm.shares.fileCount, 0);
          expect(warm.root, isEmpty);
          expect(
            state.readAsStringSync(),
            original.isEmpty ? 'off' : 'folder:Mine/A',
          );
          expect(marker.readAsStringSync(), 'Mine/B');
          // Explicitly reselecting B is the only way to publish B.
          await cold.chooseFolder('${w.docs.path}/Mine/B');
          final confirmed = await w.sharing();
          expect((await confirmed.shares.rescan()).single.path, b);
          Directory(confirmed.root).deleteSync(recursive: true);
          await confirmed.rescan();
          expect(confirmed.error, isNotNull);
          expect(confirmed.fileCount, 0);
          expect(Directory('${w.docs.path}/Mine/B').existsSync(), isFalse);
        },
      );
    }

    test(
      'an exact pre-existing choice stays relative after a container move',
      () async {
        final marker = File('${w.data}/iphone-soulseek-share')
          ..writeAsStringSync('Album/A');
        File('${marker.path}.state').writeAsStringSync('folder:Album/A');
        putWav('${w.docs.path}/Album/A/one.wav');
        putWav('${w.docs.path}/Album/B/one.wav');
        expect(
          (await (await w.sharing()).shares.current()).single.path,
          '${w.docs.path}/Album/A/one.wav',
        );
        final moved = await World.make();
        addTearDown(() => moved.tmp.delete(recursive: true));
        moved.container = 'container-b';
        moved.account = 'second';
        Directory(w.data).renameSync(moved.data);
        Directory(
          '${w.docs.path}/Album',
        ).renameSync('${moved.docs.path}/Album');
        final s = await moved.sharing();
        expect(
          (await s.shares.current()).single.path,
          '${moved.docs.path}/Album/A/one.wav',
        );
        expect(s.libraryStore.enabled, isFalse);
      },
    );

    for (final problem in [
      'missing',
      'legacy',
      'invalid',
      'partial',
      'unavailable',
      'conflict',
      'lost',
      'interrupted',
    ]) {
      test(
        'unverified choice stays closed ($problem) until confirmed',
        () async {
          final marker = File('${w.data}/iphone-soulseek-share');
          final state = File('${marker.path}.state');
          putWav('${w.docs.path}/Soulseek Share/one.wav');
          putWav('${w.docs.path}/A/one.wav');
          putWav('${w.docs.path}/B/one.wav');
          if (problem != 'missing') marker.writeAsStringSync('A');
          switch (problem) {
            case 'legacy':
              state.writeAsStringSync('legacy');
            case 'invalid':
              marker.writeAsBytesSync([255]);
            case 'conflict':
              File(
                '${w.data}/iphone-soulseek-library-share.json.tmp',
              ).writeAsStringSync('{');
            case 'unavailable':
              Directory(state.path).createSync();
            case 'partial':
              File('${state.path}.tmp').writeAsStringSync('folder:A');
            case 'lost':
              final bound = await w.sharing();
              expect(
                (await bound.shares.rescan()).single.path,
                '${w.docs.path}/A/one.wav',
              );
              state.deleteSync();
            case 'interrupted':
              Directory('${state.path}.tmp').createSync();
          }
          final first = await w.sharing();
          expect(await first.shares.rescan(), isEmpty);
          expect(first.root, isEmpty);
          expect(first.error, isNotNull);
          if (problem == 'conflict') {
            File(
              '${w.data}/iphone-soulseek-library-share.json.tmp',
            ).deleteSync();
          }
          if (problem == 'unavailable') Directory(state.path).deleteSync();
          if (problem == 'interrupted') {
            Directory('${state.path}.tmp').deleteSync();
          }
          marker.writeAsStringSync('B');
          final restart = await w.sharing();
          expect(await restart.shares.rescan(), isEmpty);
          expect(restart.error, isNotNull);
          await restart.stopSharing();
          final off = await w.sharing();
          expect(off.root, isEmpty);
          expect(off.error, isNull);
          expect(marker.readAsStringSync(), isEmpty);
          expect(state.readAsStringSync(), 'off');
        },
      );
    }

    for (final action in ['replace', 'select', 'stop']) {
      test('inheritance cannot publish during a concurrent $action', () async {
        final marker = File('${w.data}/iphone-soulseek-share')
          ..writeAsStringSync('A');
        putWav('${w.docs.path}/A/song.wav');
        final b = '${w.docs.path}/B';
        putWav('$b/song.wav');
        final folder = _PausedFolder(w.docs, w.data);
        await folder.load();
        final s = w.controller(folder);
        final loading = s.load();
        await folder.saving.future;
        expect(s.root, isEmpty);
        expect(await s.shares.current(), isEmpty);
        Future<void>? change;
        switch (action) {
          case 'replace':
            marker.writeAsStringSync('B');
          case 'select':
            change = s.chooseFolder(b);
          case 'stop':
            change = s.stopSharing();
        }
        folder.resume.complete();
        await loading;
        expect(
          File('${marker.path}.state').readAsStringSync(),
          isNot('folder:A'),
        );
        await change;
        for (final current in [s, await w.sharing()]) {
          final entries = await current.shares.current();
          expect(
            entries.map((e) => e.path),
            action == 'select' ? ['$b/song.wav'] : <String>[],
          );
          expect(current.error != null, action == 'replace');
        }
      });
    }

    test(
      'both files gone or an unfinished library save requires a new choice',
      () async {
        final marker = File('${w.data}/iphone-soulseek-share')
          ..writeAsStringSync('');
        final state = File('${marker.path}.state');
        putWav('${w.docs.path}/Soulseek Share/one.wav');
        final initial = await w.sharing();
        expect(initial.error, isNull);
        marker.deleteSync();
        state.deleteSync();
        final missing = await w.sharing();
        expect(await missing.shares.current(), isEmpty);
        expect(missing.error, isNotNull);
        await missing.chooseDedicatedFolder();
        expect(
          (await (await w.sharing()).shares.current()).single.path,
          '${w.docs.path}/Soulseek Share/one.wav',
        );
        final tmp = File('${w.data}/iphone-soulseek-library-share.json.tmp')
          ..writeAsStringSync('{');
        expect(await missing.shares.current(), isEmpty);
        expect((await w.sharing()).root, isEmpty);
        tmp.deleteSync();
      },
    );

    test('equal-length A->B replacement (atomic rename and in-place rewrite '
        'with preserved mtime) never inherits unknown-origin consent across '
        'preview, rescan, restart, or evicted download at old path', () async {
      final pathA = '${w.music}/Artist/Album/01 - EqualLen.wav';
      putWav(pathA, samples: 70000);
      final bytesA = File(pathA).readAsBytesSync();
      final bytesB = [...bytesA]..last = 99;
      final fixedMtime = DateTime.utc(2026, 1, 1, 12, 0, 0);

      void writeWithMtime(String p, List<int> bytes) {
        final f = File(p)..parent.createSync(recursive: true);
        f.writeAsBytesSync(bytes, flush: true);
        f.setLastModifiedSync(fixedMtime);
      }

      void atomicReplace(String target, List<int> bytes) {
        final staged = '${w.tmp.path}/staged-${bytes.first}.wav';
        writeWithMtime(staged, bytes);
        File(staged).renameSync(target);
      }

      void inPlaceRewrite(String target, List<int> bytes) {
        final raf = File(target).openSync(mode: FileMode.writeOnly);
        raf.writeFromSync(bytes);
        raf.flushSync();
        raf.closeSync();
        File(target).setLastModifiedSync(fixedMtime);
      }

      writeWithMtime(pathA, bytesA);
      w.libraryPaths.add(pathA);

      final s = await w.sharing(ledgerMaxEntries: 2);

      // 1. Replacement during preview: atomic rename with preserved mtime.
      final previewAtomic = await s.previewLibrary(includeUnknownOrigin: true);
      final shaA = previewAtomic.entries.single.sha256!;
      atomicReplace(pathA, bytesB);
      await expectLater(
        s.enableLibrary(
          previewAtomic,
          includeDownloads: false,
          includeUnknownOrigin: true,
        ),
        throwsA(isA<LibraryPreviewChangedException>()),
      );
      expect(s.libraryStore.enabled, isFalse);

      // 2. Replacement during preview: in-place rewrite with preserved mtime.
      writeWithMtime(pathA, bytesA);
      final previewInPlace = await s.previewLibrary(includeUnknownOrigin: true);
      inPlaceRewrite(pathA, bytesB);
      await expectLater(
        s.enableLibrary(
          previewInPlace,
          includeDownloads: false,
          includeUnknownOrigin: true,
        ),
        throwsA(isA<LibraryPreviewChangedException>()),
      );
      expect(s.libraryStore.enabled, isFalse);

      // 3. Control: approve unchanged A cleanly.
      writeWithMtime(pathA, bytesA);
      final previewA = await s.previewLibrary(includeUnknownOrigin: true);
      await s.enableLibrary(
        previewA,
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      expect(s.fileCount, 1);
      expect(s.shares.entries!.single.sha256, shaA);
      expect(shaA, sha256.convert(bytesA).toString());
      expect(s.shares.entries!.single.toJson()['sha256'], shaA);

      // 4. After approval: atomic rename A->B (equal length, preserved mtime)
      //    must be excluded on rescan and restart.
      atomicReplace(pathA, bytesB);
      await s.rescan();
      expect(s.fileCount, 0);
      expect(s.libraryScope!.unknownOriginLeftOut, 1);
      var restarted = await w.sharing(ledgerMaxEntries: 2);
      await restarted.rescan();
      expect(restarted.fileCount, 0);
      expect(restarted.libraryScope!.unknownOriginLeftOut, 1);

      // 5. After approval: in-place rewrite A->B (equal length, preserved mtime)
      //    must be excluded on rescan and restart.
      writeWithMtime(pathA, bytesA);
      await restarted.rescan();
      expect(restarted.fileCount, 1); // Control: unchanged A qualifies again.
      inPlaceRewrite(pathA, bytesB);
      await restarted.rescan();
      expect(restarted.fileCount, 0);
      expect(restarted.libraryScope!.unknownOriginLeftOut, 1);
      restarted = await w.sharing(ledgerMaxEntries: 2);
      await restarted.rescan();
      expect(restarted.fileCount, 0);

      // 6. Newly recorded download using A's old path with equal-length B,
      //    followed by eviction of that download record: B STILL stays private!
      writeWithMtime(pathA, bytesA);
      await restarted.rescan();
      expect(restarted.fileCount, 1);
      await restarted.recordDownloads([pathA]);
      atomicReplace(pathA, bytesB);
      await restarted.rescan();
      expect(restarted.fileCount, 0);
      expect(restarted.libraryScope!.downloadsLeftOut, 1);
      final dl2 = w.lib('Artist/Album/02 - Dl2.wav', 4096);
      final dl3 = w.lib('Artist/Album/03 - Dl3.wav', 4096);
      await restarted.recordDownloads([dl2, dl3]); // evicts pathA!
      expect(restarted.ledger.downloadsEvicted, isTrue);
      expect(restarted.ledger.paths.contains(pathA), isFalse);
      await restarted.recordLibraryAdditions([pathA]);
      await restarted.rescan();
      expect(restarted.fileCount, 0);
      expect(restarted.libraryScope!.unknownOriginLeftOut, 1);
      final afterEvictRestart = await w.sharing(ledgerMaxEntries: 2);
      await afterEvictRestart.rescan();
      expect(afterEvictRestart.fileCount, 0);
      expect(afterEvictRestart.libraryScope!.unknownOriginLeftOut, 1);

      // 7. Control: deliberately reviewing B makes B available with sha256(B).
      final previewB = await afterEvictRestart.previewLibrary(
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      expect(previewB.files, 1);
      final shaB = previewB.entries.single.sha256!;
      expect(shaB, isNot(shaA));
      expect(shaB, sha256.convert(bytesB).toString());
      await afterEvictRestart.enableLibrary(
        previewB,
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      expect(afterEvictRestart.fileCount, 1);
      expect(afterEvictRestart.shares.entries!.single.sha256, shaB);
      final approvedB = await w.sharing(ledgerMaxEntries: 2);
      await approvedB.rescan();
      expect(approvedB.shares.entries!.single.sha256, shaB);

      // A truncated digest must hold sharing instead of falling back to size.
      final saved = File('${w.data}/iphone-soulseek-library-share.json');
      saved.writeAsStringSync(
        saved.readAsStringSync().replaceFirst(shaB, 'bad'),
      );
      final corrupt = await w.sharing(ledgerMaxEntries: 2);
      await corrupt.rescan();
      expect(corrupt.reviewReason, isNotNull);
      expect(corrupt.fileCount, 0);
    });

    test(
      'v2 consent with no unknown files keeps future manual additions dynamic',
      () async {
        final session = await w.sharing();
        await session.enableLibrary(
          await session.previewLibrary(),
          includeDownloads: false,
        );
        final saved = File('${w.data}/iphone-soulseek-library-share.json');
        final old =
            jsonDecode(saved.readAsStringSync()) as Map<String, dynamic>;
        old['version'] = 2;
        saved.writeAsStringSync(jsonEncode(old));
        final restored = await w.sharing();
        expect(restored.reviewReason, isNull);
        final path = w.lib('New/Track.wav');
        await restored.recordLibraryAdditions([path]);
        await restored.rescan();
        expect(restored.shares.entries!.single.path, path);
        expect(
          restored.shares.entries!.single.toJson().containsKey('sha256'),
          isFalse,
        );
      },
    );

    test('older untracked download mixed with manual files stays private by '
        'default; preview and effective set agree on consent, rescan, import '
        'and restart', () async {
      final oldManual = w.lib('Artist/Album/01 - Old Manual.flac', 1500);
      final oldDl = w.lib('Artist/Album/02 - Old Companion Dl.flac', 1800);
      w.lib('Soulseek/peer/03 - Slsk.flac', 900);
      // Pre-existing file on disk not yet indexed in SQLite before opt-in.
      final unindexedPre = '${w.music}/Artist/Album/04 - Unindexed Pre.flac';
      put(unindexedPre, 700);

      final s = await w.sharing();
      final previewDefault = await s.previewLibrary();
      // Conservative default: neither pre-upgrade file is auto-shared.
      expect(previewDefault.files, 0);
      expect(previewDefault.downloadsLeftOut, 1);
      expect(previewDefault.unknownOriginLeftOut, 2);
      expect(
        previewDefault.unknownOrigin.map((e) => e.path),
        [oldManual, oldDl]..sort(),
      );

      // Opt in with unknown origin OFF: 0 shared now, eligible new music follows.
      await s.enableLibrary(
        previewDefault,
        includeDownloads: false,
        includeUnknownOrigin: false,
      );
      expect(s.source, IPhoneShareSource.library);
      expect(File('${w.data}/iphone-soulseek-share').readAsStringSync(), '');
      expect(s.fileCount, 0);

      // Even if the unindexed pre-upgrade file is later scanned, it was on disk
      // at opt-in and stays private (unknown origin).
      w.libraryPaths.add(unindexedPre);
      await s.recordLibraryAdditions([unindexedPre]);
      await s.rescan();
      expect(s.fileCount, 0);

      // A genuinely new manual file added AFTER opt-in is shared automatically.
      final newManual = w.lib('Artist/Album/05 - New Manual.flac', 500);
      await s.recordLibraryAdditions([newManual]);
      await s.rescan();
      expect((s.fileCount, s.totalBytes), (1, 500));
      expect(s.shares.entries!.map((e) => e.path), [newManual]);

      // Restart preserves the exact effective set.
      final restarted = await w.sharing();
      await restarted.rescan();
      expect(restarted.source, IPhoneShareSource.library);
      expect(restarted.reviewReason, isNull);
      expect((restarted.fileCount, restarted.totalBytes), (1, 500));
      expect(restarted.shares.entries!.map((e) => e.path), [newManual]);

      // Now deliberately include reviewed unknown-origin files.
      final previewWithUnknown = await restarted.previewLibrary(
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      expect(previewWithUnknown.files, 4); // newManual + 3 unknown-origin
      expect(previewWithUnknown.downloadsLeftOut, 1);
      await restarted.enableLibrary(
        previewWithUnknown,
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      expect(
        restarted.shares.entries!.map((e) => e.path).toList(),
        previewWithUnknown.entries.map((e) => e.path).toList(),
      );

      // Rescan and restart match the confirmed preview identically.
      await restarted.rescan();
      expect(
        restarted.shares.entries!.map((e) => e.path).toList(),
        previewWithUnknown.entries.map((e) => e.path).toList(),
      );
      final restarted2 = await w.sharing();
      await restarted2.rescan();
      expect(
        restarted2.shares.entries!.map((e) => e.path).toList(),
        previewWithUnknown.entries.map((e) => e.path).toList(),
      );
    });

    test('fails closed on account, folder, container, legacy v1 consent or '
        'corrupt consent file', () async {
      final s = await w.sharing();
      final p = await s.previewLibrary();
      await s.enableLibrary(p, includeDownloads: false);
      final newTrack = w.lib('Artist/01 - New.flac', 600);
      await s.recordLibraryAdditions([newTrack]);
      await s.rescan();
      expect(s.fileCount, 1);

      // Another account: on hold, nothing shared.
      w.account = 'someone-else';
      await s.rescan();
      expect(s.reviewReason, contains('account'));
      expect(s.root, '');
      expect(s.fileCount, 0);
      w.account = 'synthetic-user';
      await s.rescan();
      expect(s.reviewReason, isNull);
      expect(s.fileCount, 1);

      // Restore into a new container.
      w.container = 'container-b';
      await s.rescan();
      expect(s.reviewReason, contains('restored'));
      expect(s.fileCount, 0);
      w.container = 'container-a';

      // Library folder moved.
      final other = Directory('${w.docs.path}/Elsewhere')..createSync();
      w.musicPath = other.path;
      await s.rescan();
      expect(s.reviewReason, contains('folder'));
      expect(s.fileCount, 0);
      w.musicPath = w.music;

      // Legacy v1 and v2 consents hold sharing (no silent fallback).
      File('${w.data}/iphone-soulseek-library-share.json').writeAsStringSync(
        '{"version":1,"scope":"Music","includeDownloads":false,'
        '"account":"x","container":"y","confirmedAtMs":1,"files":1,"bytes":10}',
      );
      final legacy = await w.sharing();
      expect(legacy.source, IPhoneShareSource.library);
      expect(legacy.reviewReason, contains('updated'));
      expect(legacy.root, '');

      File('${w.data}/iphone-soulseek-library-share.json').writeAsStringSync(
        '{"version":2,"scope":"Music","includeDownloads":false,'
        '"includeUnknownOrigin":true,"approvedUnknown":{"Artist/01.flac":600},'
        '"account":"x","container":"y","confirmedAtMs":1,"files":1,"bytes":600}',
      );
      final legacyV2 = await w.sharing();
      expect(legacyV2.source, IPhoneShareSource.library);
      expect(legacyV2.reviewReason, contains('updated'));
      expect(legacyV2.root, '');

      // Corrupt consent file holds sharing (never falls back).
      File(
        '${w.data}/iphone-soulseek-library-share.json',
      ).writeAsStringSync('{not json');
      final corrupt = await w.sharing();
      expect(corrupt.source, IPhoneShareSource.library);
      expect(corrupt.reviewReason, isNotNull);
      expect(corrupt.root, '');
    });

    test('evicting oldest download record when ledger fills NEVER makes that '
        'prior download automatically shareable', () async {
      final preReviewed = w.lib('Artist/01 - PreReviewed.flac', 1000);
      final s = await w.sharing(ledgerMaxEntries: 2);
      // Even when the user deliberately included pre-existing unknown-origin
      // music, a later download whose record is evicted MUST stay private!
      final preview = await s.previewLibrary(
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      await s.enableLibrary(
        preview,
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      expect(s.shares.entries!.map((e) => e.path), [preReviewed]);

      // Download outside a recognized Soulseek folder.
      final evictedDl = w.lib('Artist/02 - FirstDownload.flac', 1100);
      await s.recordDownloads([evictedDl]);
      await s.rescan();
      expect(s.shares.entries!.map((e) => e.path), [preReviewed]);
      expect(s.libraryScope!.downloadsLeftOut, 1);

      // Fill and exceed the 2-entry cap so FirstDownload.flac is evicted.
      final dl2 = w.lib('Artist/03 - SecondDownload.flac', 1200);
      final dl3 = w.lib('Artist/04 - ThirdDownload.flac', 1300);
      await s.recordDownloads([dl2, dl3]);
      expect(s.ledger.downloadsEvicted, isTrue);
      expect(s.ledger.paths.contains(evictedDl), isFalse);

      // Even after eviction, rescan, scan-addition attempt, and full restart,
      // FirstDownload.flac stays private (unknown origin), NEVER shareable.
      await s.recordLibraryAdditions([evictedDl]);
      await s.rescan();
      expect(s.shares.entries!.map((e) => e.path), [preReviewed]);
      expect(s.libraryScope!.unknownOriginLeftOut, 1);
      expect(s.libraryScope!.provenanceIncomplete, isTrue);

      final restarted = await w.sharing(ledgerMaxEntries: 2);
      await restarted.rescan();
      expect(restarted.ledger.downloadsEvicted, isTrue);
      expect(restarted.shares.entries!.map((e) => e.path), [preReviewed]);
      expect(restarted.libraryScope!.unknownOriginLeftOut, 1);
    });

    test('missing, partially written and corrupt provenance hold sharing and '
        'never expose prior downloads', () async {
      final priorDl = w.lib('Artist/01 - PriorDl.flac', 1000);
      final s = await w.sharing();
      await s.recordDownloads([priorDl]);
      final preview = await s.previewLibrary();
      await s.enableLibrary(preview, includeDownloads: false);
      final newManual = w.lib('Artist/02 - NewManual.flac', 1500);
      await s.recordLibraryAdditions([newManual]);
      await s.rescan();
      expect(s.shares.entries!.map((e) => e.path), [newManual]);

      final ledgerFile = File('${w.data}/iphone-downloaded-files.json');

      // 1. Missing provenance file -> fails closed to review, 0 shared.
      ledgerFile.deleteSync();
      var reloaded = await w.sharing();
      await reloaded.rescan();
      expect(reloaded.reviewReason, contains('missing'));
      expect(reloaded.root, '');
      expect(reloaded.fileCount, 0);
      var p = await reloaded.previewLibrary();
      expect(p.files, 0);
      expect(p.unknownOrigin.map((e) => e.path), contains(priorDl));

      // 2. Partially written (truncated JSON) -> fails closed, unreadable.
      ledgerFile.writeAsStringSync(
        '{"version":2,"downloads":["Music/Artist/01 - Prior',
      );
      reloaded = await w.sharing();
      await reloaded.rescan();
      expect(reloaded.ledger.unreadable, isTrue);
      expect(reloaded.reviewReason, contains('could not be read'));
      expect(reloaded.root, '');
      expect(reloaded.fileCount, 0);
      p = await reloaded.previewLibrary();
      expect(p.provenanceUnreadable, isTrue);
      expect(p.files, 0);
      expect(p.unknownOrigin.map((e) => e.path), contains(priorDl));

      // 3. Empty 0-byte truncated file -> fails closed, unreadable.
      ledgerFile.writeAsStringSync('');
      reloaded = await w.sharing();
      expect(reloaded.ledger.unreadable, isTrue);
      expect(reloaded.reviewReason, contains('could not be read'));
      expect(reloaded.root, '');

      // 4. Orphaned .tmp file with no committed main file -> interrupted write.
      ledgerFile.deleteSync();
      File('${ledgerFile.path}.tmp').writeAsStringSync('{"version":2');
      reloaded = await w.sharing();
      expect(reloaded.ledger.unreadable, isTrue);
      expect(reloaded.reviewReason, contains('could not be read'));
      File('${ledgerFile.path}.tmp').deleteSync();

      // 5. Corrupt schema -> fails closed, unreadable.
      ledgerFile.writeAsStringSync('{"version":2,"downloads":"not-a-list"}');
      reloaded = await w.sharing();
      expect(reloaded.ledger.unreadable, isTrue);
      expect(reloaded.reviewReason, contains('could not be read'));
      expect(reloaded.root, '');
    });

    test('change while preview is open rejects stale confirmation without '
        'saving or publishing', () async {
      w.lib('Artist/01 - Initial.flac', 1000);
      final s = await w.sharing();
      final preview = await s.previewLibrary(
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      expect(preview.files, 1);

      // 1. Account changes while preview is open.
      w.account = 'other-account';
      await expectLater(
        s.enableLibrary(
          preview,
          includeDownloads: false,
          includeUnknownOrigin: true,
        ),
        throwsA(isA<LibraryPreviewChangedException>()),
      );
      expect(s.libraryStore.enabled, isFalse);
      w.account = 'synthetic-user';

      // 2. A new file arrives while preview is open.
      w.lib('Artist/02 - ArrivedMidPreview.flac', 2000);
      await expectLater(
        s.enableLibrary(
          preview,
          includeDownloads: false,
          includeUnknownOrigin: true,
        ),
        throwsA(isA<LibraryPreviewChangedException>()),
      );
      expect(s.libraryStore.enabled, isFalse);

      // 3. A file is resized while preview is open.
      final fresh = await s.previewLibrary(
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      put('${w.music}/Artist/01 - Initial.flac', 4000);
      await expectLater(
        s.enableLibrary(
          fresh,
          includeDownloads: false,
          includeUnknownOrigin: true,
        ),
        throwsA(isA<LibraryPreviewChangedException>()),
      );
      expect(s.libraryStore.enabled, isFalse);
    });

    test(
      'interrupted approval withdraws the previous folder before saving',
      () async {
        final marker = File('${w.data}/iphone-soulseek-share');
        final consent = File('${w.data}/iphone-soulseek-library-share.json');
        final selected = '${w.docs.path}/Chosen';
        put('$selected/file.flac', 700);
        put('${w.docs.path}/Soulseek Share/default.flac', 702);
        marker.writeAsStringSync('Chosen');
        w.lib('Artist/song.wav');
        final initial = await w.sharing();
        await initial.rescan();
        expect(initial.fileCount, 1);
        final preview = await initial.previewLibrary(
          includeUnknownOrigin: true,
        );
        final blocked = Directory('${marker.path}.tmp')..createSync();
        await expectLater(
          initial.enableLibrary(
            preview,
            includeDownloads: false,
            includeUnknownOrigin: true,
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(consent.existsSync(), isFalse);
        expect(initial.libraryStore.enabled, isFalse);
        expect(initial.root, isEmpty);
        expect(initial.fileCount, 0);
        expect(marker.readAsStringSync(), isEmpty);
        blocked.deleteSync();
        for (final stale in ['Chosen', null]) {
          if (stale == null) {
            marker.deleteSync();
          } else {
            marker.writeAsStringSync(stale);
          }
          final restart = await w.sharing();
          await restart.rescan();
          expect(restart.root, isEmpty);
          expect(restart.fileCount, 0);
        }
      },
    );

    test(
      'missing and stale marker after library, Off and folder changes',
      () async {
        final marker = File('${w.data}/iphone-soulseek-share');
        final consent = File('${w.data}/iphone-soulseek-library-share.json');
        put('${w.docs.path}/Soulseek Share/default.wav', 400);
        put('${w.docs.path}/Chosen/song.wav', 500);
        put('${w.docs.path}/Other/song.wav', 600);
        w.lib('Artist/song.wav');
        var s = await w.sharing();
        await s.rescan();
        expect(s.fileCount, 0); // No marker proves this folder was selected.
        await s.chooseDedicatedFolder();
        expect(
          s.shares.entries!.single.path,
          '${w.docs.path}/Soulseek Share/default.wav',
        );
        await s.enableLibrary(
          await s.previewLibrary(includeUnknownOrigin: true),
          includeDownloads: false,
          includeUnknownOrigin: true,
        );
        expect(s.fileCount, 1);
        final saved = consent.readAsStringSync();
        for (final stale in [null, 'Chosen']) {
          if (stale == null) {
            marker.deleteSync();
          } else {
            marker.writeAsStringSync(stale);
          }
          s = await w.sharing();
          await s.rescan();
          expect(s.root, isEmpty);
          expect(s.fileCount, 0);
          expect(s.reviewReason, isNotNull);
        }
        await s.stopSharing();
        expect(marker.readAsStringSync(), isEmpty);
        expect(consent.existsSync(), isFalse);
        marker.deleteSync();
        s = await w.sharing();
        await s.rescan();
        expect(s.source, IPhoneShareSource.off);
        expect(s.fileCount, 0);
        marker.writeAsStringSync('Chosen');
        s = await w.sharing();
        expect(s.root, isEmpty);
        marker.writeAsStringSync('');
        consent.writeAsStringSync(saved);
        s = await w.sharing();
        await s.rescan();
        expect(s.root, isEmpty);
        expect(s.fileCount, 0);
        await s.chooseFolder('${w.docs.path}/Chosen');
        expect(consent.existsSync(), isFalse);
        expect(marker.readAsStringSync(), 'Chosen');
        s = await w.sharing();
        await s.rescan();
        expect(s.source, IPhoneShareSource.folder);
        expect(s.fileCount, 1);
        expect(s.totalBytes, 500);
        marker.writeAsStringSync('Other');
        s = await w.sharing();
        await s.rescan();
        expect(s.root, isEmpty);
        expect(s.fileCount, 0);
        marker.deleteSync();
        expect((await w.sharing()).root, isEmpty);
      },
    );

    test(
      'failed consent write or withdrawal cannot reactivate either source',
      () async {
        final marker = File('${w.data}/iphone-soulseek-share');
        final consent = File('${w.data}/iphone-soulseek-library-share.json');
        put('${w.docs.path}/Chosen/file.flac', 700);
        marker.writeAsStringSync('Chosen');
        w.lib('Artist/song.wav');
        var s = await w.sharing();
        final blocked = Directory('${consent.path}.tmp')..createSync();
        await expectLater(
          s.enableLibrary(await s.previewLibrary(), includeDownloads: false),
          throwsA(isA<FileSystemException>()),
        );
        expect(marker.readAsStringSync(), isEmpty);
        blocked.deleteSync();
        expect((await w.sharing()).root, isEmpty);
        await s.enableLibrary(
          await s.previewLibrary(includeUnknownOrigin: true),
          includeDownloads: false,
          includeUnknownOrigin: true,
        );
        final saved = consent.readAsStringSync();
        consent.deleteSync();
        Directory(consent.path).createSync();
        await expectLater(
          s.chooseFolder('${w.docs.path}/Chosen'),
          throwsA(isA<FileSystemException>()),
        );
        expect(marker.readAsStringSync(), isEmpty);
        expect(s.root, isEmpty);
        Directory(consent.path).deleteSync();
        consent.writeAsStringSync(saved);
        s = await w.sharing();
        await s.rescan();
        expect(s.root, isEmpty);
        expect(s.fileCount, 0);
        await s.stopSharing();
        expect((await w.sharing()).source, IPhoneShareSource.off);
      },
    );

    test(
      'partly saved choices and corrupt state hold through cold restart',
      () async {
        final marker = File('${w.data}/iphone-soulseek-share');
        final consent = File('${w.data}/iphone-soulseek-library-share.json');
        put('${w.docs.path}/Soulseek Share/default.flac', 900);
        w.lib('Artist/song.wav');
        final initial = await w.sharing();
        await initial.enableLibrary(
          await initial.previewLibrary(includeUnknownOrigin: true),
          includeDownloads: false,
          includeUnknownOrigin: true,
        );
        final saved = consent.readAsStringSync();
        final state = File('${marker.path}.state');
        for (final text in ['pending', '', 'library:bad']) {
          state.writeAsStringSync(text);
          final s = await w.sharing();
          await s.rescan();
          expect(s.fileCount, 0);
          expect(s.root, isEmpty);
        }
        state.deleteSync();
        marker.deleteSync();
        consent.writeAsStringSync(saved);
        expect((await w.sharing()).root, isEmpty);
        consent.deleteSync();
        File('${consent.path}.tmp').writeAsStringSync('{');
        expect((await w.sharing()).root, isEmpty);
      },
    );

    test('stop sharing clears both choices', () async {
      w.lib('A/01.flac');
      final s = await w.sharing();
      await s.enableLibrary(
        await s.previewLibrary(includeUnknownOrigin: true),
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      await s.stopSharing();
      expect(s.source, IPhoneShareSource.off);
      expect(
        File('${w.data}/iphone-soulseek-library-share.json').existsSync(),
        isFalse,
      );
      expect((await w.sharing()).source, IPhoneShareSource.off);
    });
  });

  group('live session, no brief publication and revoked access', () {
    late ShareEngine engine;
    late SoulseekSession phone;
    late IPhoneSharing s;
    Future<void> Function()? afterSetup;
    setUp(() async {
      afterSetup = null;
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
        setup: (_) async {
          final setup = EngineSetup(
            shareParts: s.root.isEmpty
                ? const []
                : shareParts(s.root, await s.shares.rescan()),
          );
          await afterSetup?.call();
          return setup;
        },
      );
      s.attach(phone);
    });
    tearDown(() => phone.dispose());

    test('Stop invalidates a login holding a previous setup list', () async {
      putWav('${w.docs.path}/A/one.wav');
      await s.chooseFolder('${w.docs.path}/A');
      afterSetup = () async {
        expect(s.shares.entries!.single.path, '${w.docs.path}/A/one.wav');
        await s.stopSharing();
      };
      await expectLater(
        phone.goOnline(explicitStart: true),
        throwsA(isA<SoulseekBlockedException>()),
      );
      expect(phone.phase, SoulseekPhase.offline);
      expect(engine.published, isEmpty);
      expect((await w.sharing()).root, isEmpty);
    });

    test('a warm marker mismatch withdraws cached and live offers', () async {
      final a = '${w.docs.path}/A';
      final b = '${w.docs.path}/B';
      putWav('$a/song.wav');
      putWav('$b/song.wav');
      await s.chooseFolder(a);
      await phone.goOnline(explicitStart: true);
      await settle();
      expect(engine.live.single['path'], '$a/song.wav');
      engine.published.clear();
      File('${w.data}/iphone-soulseek-share').writeAsStringSync('B');
      expect(await s.shares.current(), isEmpty);
      expect(engine.live, isEmpty);
      expect(s.shares.fileCount, 0);
      expect(s.state, IPhoneShareState.error);
      await Future.wait([s.chooseFolder(b), s.stopSharing()]);
      expect(engine.published.expand((p) => p), isEmpty);
      expect((await w.sharing()).root, isEmpty);
      await s.chooseFolder(b);
      expect(engine.live.single['path'], '$b/song.wav');
    });

    test(
      'a failing Stop withdraws live and cached offers and survives restart',
      () async {
        final marker = File('${w.data}/iphone-soulseek-share');
        put('${w.docs.path}/Selected/file.flac', 700);
        await s.chooseFolder('${w.docs.path}/Selected');
        await phone.goOnline(explicitStart: true);
        await settle();
        expect(engine.live, hasLength(1));
        final blocked = Directory('${marker.path}.tmp')..createSync();
        await expectLater(s.stopSharing(), throwsA(isA<FileSystemException>()));
        expect(engine.live, isEmpty);
        expect(s.liveFiles, 0);
        expect(s.fileCount, 0);
        expect(s.state, IPhoneShareState.error);
        expect(sharingSummary(s), contains('Not sharing'));
        expect(await s.shares.current(), isEmpty);
        blocked.deleteSync();
        expect((await w.sharing()).root, isEmpty);
        await s.stopSharing();
        expect(s.state, IPhoneShareState.disabled);
        expect(marker.readAsStringSync(), '');
      },
    );

    test(
      'a missing marker or withdrawn grant during a scan drops live shares',
      () async {
        w.lib('Song.flac');
        await phone.goOnline(explicitStart: true);
        for (final name in [
          'iphone-soulseek-share',
          'iphone-soulseek-library-share.json',
        ]) {
          await s.enableLibrary(
            await s.previewLibrary(includeUnknownOrigin: true),
            includeDownloads: false,
            includeUnknownOrigin: true,
          );
          expect(engine.live, hasLength(1));
          w.beforeFacts = () async => File('${w.data}/$name').deleteSync();
          await s.rescan();
          w.beforeFacts = null;
          expect(s.state, IPhoneShareState.review);
          expect(s.fileCount, 0);
          expect(s.liveFiles, 0);
          expect(engine.live, isEmpty);
          expect((await w.sharing()).root, isEmpty);
        }
      },
    );

    test(
      'a concurrent Stop supersedes an approval rechecking the preview',
      () async {
        w.lib('Song.flac');
        final preview = await s.previewLibrary(includeUnknownOrigin: true);
        w.beforeFacts = () => s.stopSharing();
        await expectLater(
          s.enableLibrary(
            preview,
            includeDownloads: false,
            includeUnknownOrigin: true,
          ),
          throwsA(isA<LibraryPreviewChangedException>()),
        );
        expect(s.source, IPhoneShareSource.off);
        expect((await w.sharing()).root, isEmpty);
      },
    );

    test(
      'blocked normal and emergency writes keep the old marker quarantined',
      () async {
        final selected = '${w.docs.path}/Selected';
        put('$selected/file.flac', 700);
        await s.chooseFolder(selected);
        final marker = File('${w.data}/iphone-soulseek-share');
        for (final suffix in ['tmp', 'off']) {
          Directory('${marker.path}.$suffix').createSync();
        }
        await expectLater(s.stopSharing(), throwsA(isA<FileSystemException>()));
        expect(marker.readAsStringSync(), 'Selected'); // 41 would share it!
        expect(s.state, IPhoneShareState.error);
        final restored = await w.sharing();
        await restored.rescan();
        expect(restored.root, isEmpty);
        expect(restored.fileCount, 0);
      },
    );

    test('states, live counts, revoke-first publishing, mid-scan account '
        'recheck and stop', () async {
      put('${w.docs.path}/Soulseek Share/A/01.flac', 700);
      put('${w.docs.path}/Soulseek Share/A/notes.txt', 50);
      await s.chooseDedicatedFolder();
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
      await s.enableLibrary(
        await s.previewLibrary(includeUnknownOrigin: true),
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      expect(engine.published.map((l) => l.length), [0, 2]);
      expect(s.liveFiles, 2);
      expect(
        engine.live.every((f) => (f['path']! as String).startsWith(w.music)),
        isTrue,
      );

      // Account changes DURING scan/publish: rechecked before publishing, so
      // live shares are withdrawn rather than publishing stale files.
      w.beforeFacts = () async {
        w.account = 'mid-scan-other';
      };
      await s.rescan();
      w.beforeFacts = null;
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

    test('no brief publication before a new download is classified, including '
        'via DownloadCompletionPipeline and automatic refresh', () async {
      final manual = w.lib('Artist/01 - Mine.flac', 500);
      await s.enableLibrary(
        await s.previewLibrary(includeUnknownOrigin: true),
        includeDownloads: false,
        includeUnknownOrigin: true,
      );
      await phone.goOnline(explicitStart: true);
      await settle();
      expect(engine.live.map((f) => f['path']), [manual]);
      engine.published.clear();

      // Run a real DownloadCompletionPipeline into Music/Artist with a valid
      // WAV file. Verify onBeforeFile classifies it BEFORE renameSync and
      // catalogueInsert, and an immediate refresh NEVER publishes it!
      final staging = Directory('${w.tmp.path}/dl-stage')..createSync();
      final src = '${staging.path}/02 - FreshCompanion.wav';
      putWav(src);
      var classifiedBeforeRename = false;
      final pipe = DownloadCompletionPipeline(
        isPhone: true,
        onBeforeFile: (finalPath) async {
          expect(File(finalPath).existsSync(), isFalse);
          await s.recordDownloads([finalPath]);
          classifiedBeforeRename = true;
        },
        catalogueInsert: (tracks) async {
          // Simulate catalogueTracks: recordDownloads runs before DB insert,
          // then an immediate rescan / automatic refresh runs.
          await s.recordDownloads([for (final t in tracks) t.path]);
          for (final t in tracks) {
            w.libraryPaths.add(t.path);
          }
          await s.rescan();
          return true;
        },
      );
      final result = await pipe.complete(
        DownloadCompletionRequest(
          sourcePath: src,
          source: 'companion',
          targetDir: '${w.music}/Artist',
        ),
      );
      expect(classifiedBeforeRename, isTrue);
      expect(result.catalogued, isTrue);
      // Also trigger another automatic refresh.
      await s.recordLibraryAdditions([result.finalPath]);
      await s.rescan();
      // Every single published list across the entire download + refresh cycle
      // must contain ONLY the manual file — never the new download!
      for (final snapshot in engine.published) {
        expect(
          snapshot.any((f) => f['path'] == result.finalPath),
          isFalse,
          reason: 'New download must never be briefly published',
        );
      }
      expect(engine.live.map((f) => f['path']), [manual]);
      expect(s.libraryScope!.downloadsLeftOut, 1);
    });

    test(
      'revoked access on folder and library withdraws live shares',
      () async {
        // 1. Folder mode: chmod 000 revokes read access -> error & empty live.
        final sharedDir = Directory('${w.docs.path}/MyShare')..createSync();
        put('${sharedDir.path}/01.flac', 800);
        await s.chooseFolder(sharedDir.path);
        await phone.goOnline(explicitStart: true);
        await settle();
        expect(engine.live.length, 1);

        Process.runSync('chmod', ['000', sharedDir.path]);
        addTearDown(() => Process.runSync('chmod', ['755', sharedDir.path]));
        await s.rescan();
        expect(s.state, IPhoneShareState.error);
        expect(engine.live, isEmpty);
        Process.runSync('chmod', ['755', sharedDir.path]);

        // 2. Library mode: chmod 000 on Music -> review hold & empty live.
        w.lib('Artist/01.flac', 900);
        await s.enableLibrary(
          await s.previewLibrary(includeUnknownOrigin: true),
          includeDownloads: false,
          includeUnknownOrigin: true,
        );
        expect(engine.live.length, 1);

        Process.runSync('chmod', ['000', w.music]);
        addTearDown(() => Process.runSync('chmod', ['755', w.music]));
        await s.rescan();
        expect(s.state, IPhoneShareState.review);
        expect(engine.live, isEmpty);
        Process.runSync('chmod', ['755', w.music]);
      },
    );

    test(
      'upload progress, cancel, revoke, bounded history and log privacy',
      () async {
        final logs = <String>[];
        final origPrint = debugPrint;
        debugPrint = (String? message, {int? wrapWidth}) {
          if (message != null) logs.add(message);
        };
        addTearDown(() => debugPrint = origPrint);

        put('${w.docs.path}/Soulseek Share/A/01.flac', 700);
        await s.chooseDedicatedFolder();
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

        // Logs must not leak user paths or peer names.
        for (final line in logs) {
          expect(line, isNot(contains(w.tmp.path)));
          expect(line, isNot(contains('synthetic-peer')));
        }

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
      },
    );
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
          theme: Tokens.theme(
            brightness: brightness,
          ).copyWith(platform: TargetPlatform.iOS),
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

    testWidgets('recover sharing explicitly or stay off, including at 2x', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final s = (await tester.runAsync(w.sharing))!;
      final phone = direct(ShareEngine());
      addTearDown(phone.dispose);
      s.attach(phone);
      final dir = Directory('${w.docs.path}/Soulseek Share');
      final use = find.text('Use Soulseek Share');
      Future<void> show(Finder item) async {
        await tester.scrollUntilVisible(
          item,
          180,
          scrollable: find.byType(Scrollable).first,
        );
        await Scrollable.ensureVisible(tester.element(item), alignment: 0.5);
        await tester.pumpAndSettle();
        expect(item.hitTestable(), findsOneWidget);
      }

      Future<void> waitFor(bool Function() until) async {
        for (var i = 0; i < 150 && !until(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        await tester.pumpAndSettle();
        expect(until(), isTrue);
      }

      for (final b in Brightness.values) {
        await pump(tester, s, brightness: b, width: 320, scale: 2);
        expect(find.textContaining('couldn’t verify'), findsOneWidget);
        expect(sharingSummary(s), contains('Not sharing'));
        await show(use);
        await tester.tap(use);
        await tester.pumpAndSettle();
        expect(
          find.textContaining('including files you add later'),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        expect(dir.existsSync(), isFalse);
        expect(s.root, isEmpty);
        await pump(tester, s, brightness: b);
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      }
      await show(find.text('Stay off'));
      await tester.tap(find.text('Stay off'));
      await waitFor(
        () =>
            s.state == IPhoneShareState.disabled &&
            tester
                    .widget<OutlinedButton>(
                      find.widgetWithText(OutlinedButton, 'Use Soulseek Share'),
                    )
                    .onPressed !=
                null,
      );
      expect(sharingSummary(s), 'Not sharing');
      expect(File('${w.data}/iphone-soulseek-share').readAsStringSync(), '');
      await show(use);
      await tester.tap(use);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Share folder'));
      await waitFor(() => s.state == IPhoneShareState.offline);
      expect(s.root, dir.path);
      expect(dir.existsSync(), isTrue);
      expect(s.libraryStore.enabled, isFalse);
      semantics.dispose();
    });

    testWidgets('scrolled uploads and controls at 2x in both themes: no '
        'overflow, accessible targets and contrast', (tester) async {
      final semantics = tester.ensureSemantics();
      final engine = ShareEngine();
      final s = await tester.runAsync(() async {
        put('${w.docs.path}/Soulseek Share/A/01.flac', 700);
        File(
          '${w.data}/iphone-soulseek-share',
        ).writeAsStringSync('Soulseek Share');
        final s = await w.sharing();
        await s.rescan();
        return s;
      });
      final phone = direct(engine);
      addTearDown(phone.dispose);
      s!.attach(phone);
      await tester.runAsync(() async {
        await phone.goOnline(explicitStart: true);
        engine.upload(
          1,
          'transferring',
          bytes: 400,
          size: 1000,
          name: '01 - Alpha Tone.flac',
        );
        engine.upload(2, 'queued', size: 2000, name: '02 - Waiting Tone.flac');
        engine.upload(
          3,
          'completed',
          bytes: 1000,
          size: 1000,
          name: '03 - Finished Tone.flac',
        );
        await settle();
      });
      for (final b in Brightness.values) {
        for (final (width, scale) in [(320.0, 2.0), (390.0, 1.0)]) {
          await pump(tester, s, brightness: b, width: width, scale: scale);
          expect(tester.takeException(), isNull);
          // Scroll to uploads and history controls and verify no overflow.
          await tester.scrollUntilVisible(
            find.text('Uploads now'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.textContaining('Alpha Tone'), findsOneWidget);
          expect(
            find.textContaining('Waiting for a free upload slot'),
            findsOneWidget,
          );
          await tester.scrollUntilVisible(
            find.text('Clear history'),
            200,
            scrollable: find.byType(Scrollable).first,
          );
          expect(find.text('Clear history'), findsOneWidget);
          expect(tester.takeException(), isNull);
        }
      }
      for (final b in Brightness.values) {
        await pump(tester, s, brightness: b);
        await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      }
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

    testWidgets('consent shows unknown-origin review off by default, wraps '
        'folder names at 2x, shows local song list, and rejects mid-preview '
        'changes', (tester) async {
      final s = await tester.runAsync(() async {
        w.lib('Synthetic Artist/Album/01 - Old Manual.flac', 1500);
        w.lib('Fixture Ensemble/Suite/02 - Old Untracked.flac', 2200);
        w.lib('Soulseek/x/03 - Slsk.flac', 1200);
        return w.sharing();
      });
      final phone = direct(ShareEngine());
      addTearDown(phone.dispose);
      s!.attach(phone);

      Future<void> reveal(
        Finder target,
        Finder scrollable, {
        double delta = 150,
      }) async {
        if (target.evaluate().isEmpty) {
          await tester.scrollUntilVisible(
            target,
            delta,
            scrollable: scrollable,
          );
        }
        await tester.runAsync(
          () =>
              Scrollable.ensureVisible(tester.element(target), alignment: 0.5),
        );
        await tester.pumpAndSettle();
      }

      Future<void> waitLoaded() async {
        // Pump between the sequential filesystem operations in a source
        // change. Keep the same one-second real-time budget.
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          if (find.byType(CircularProgressIndicator).evaluate().isEmpty &&
              find.text('Checking library…').evaluate().isEmpty) {
            break;
          }
        }
        await tester.pumpAndSettle();
      }

      for (final b in Brightness.values) {
        await pump(tester, s, brightness: b, width: 390, scale: 2.0);
        await reveal(find.text('Library music'), find.byType(Scrollable).first);
        await tester.tap(find.text('Library music'));
        await tester.pump();
        await waitLoaded();

        expect(find.text('Share your library?'), findsOneWidget);
        // Conservative default: 0 songs selected, 2 unknown-origin left out.
        expect(find.text('0 songs selected'), findsOneWidget);
        expect(
          find.textContaining('Known downloads left out: 1 file.'),
          findsOneWidget,
        );
        expect(
          find.textContaining(
            'Existing music with unknown origin left out: 2 songs.',
          ),
          findsOneWidget,
        );
        // No blanket overpromise about "other downloads saved in Music".
        expect(
          find.textContaining('other downloads saved in Music'),
          findsNothing,
        );
        expect(tester.takeException(), isNull);

        // Open the local review sheet to inspect unknown-origin songs.
        final seeBtn = find.text('See 2 songs with unknown origin');
        await reveal(seeBtn, find.byType(Scrollable).last);
        await tester.tap(seeBtn);
        await tester.pumpAndSettle();
        expect(find.text('Existing music with unknown origin'), findsOneWidget);
        expect(find.text('01 - Old Manual.flac'), findsOneWidget);
        expect(find.text('02 - Old Untracked.flac'), findsOneWidget);
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();

        // Opt into unknown origin -> folder rows wrap without ellipsis!
        final unknownToggle = find.text(
          'Also share existing music with unknown origin',
        );
        await reveal(unknownToggle, find.byType(Scrollable).last, delta: -150);
        await tester.tap(unknownToggle);
        await tester.pump();
        await waitLoaded();

        final folderFinder = find.text('Synthetic Artist · 1 song');
        await reveal(folderFinder, find.byType(Scrollable).last, delta: -150);
        final folderText = tester.widget<Text>(folderFinder);
        expect(folderText.overflow, isNot(TextOverflow.ellipsis));
        expect(folderText.maxLines, isNull);

        // Check scrolled consent controls at 2x in both themes (no overflow).
        final cancelBtn = find.text('Cancel');
        await reveal(cancelBtn, find.byType(Scrollable).last);
        expect(tester.takeException(), isNull);
        await tester.tap(cancelBtn);
        await tester.pumpAndSettle();
      }

      // Now test mid-preview change in the consent sheet!
      await pump(
        tester,
        s,
        brightness: Brightness.dark,
        width: 390,
        scale: 1.0,
      );
      await reveal(find.text('Library music'), find.byType(Scrollable).first);
      await tester.tap(find.text('Library music'));
      await tester.pump();
      await waitLoaded();

      // The first preview is reviewable even before ticking the option.
      // A silent reload here would turn the original choice into consent for B.
      await tester.runAsync(() async {
        final file = File(w.libraryPaths.first);
        final modified = file.lastModifiedSync();
        file.writeAsBytesSync(file.readAsBytesSync()..last = 77);
        file.setLastModifiedSync(modified);
      });
      final optIn = find.text('Also share existing music with unknown origin');
      await reveal(optIn, find.byType(Scrollable).last);
      await tester.tap(optIn);
      await tester.pump();
      await waitLoaded();
      expect(
        find.textContaining('Your library changed while the preview was open'),
        findsOneWidget,
      );
      expect(find.text('0 songs selected'), findsOneWidget);
      expect(s.libraryStore.enabled, isFalse);
      await reveal(
        find.text('Also share existing music with unknown origin'),
        find.byType(Scrollable).last,
      );
      await tester.tap(
        find.text('Also share existing music with unknown origin'),
      );
      await tester.pump();
      await waitLoaded();

      final rights = find.text('I have the right to share this music');
      final confirm = find.widgetWithText(FilledButton, 'Share 2 songs');
      await reveal(confirm, find.byType(Scrollable).last);
      expect(tester.widget<FilledButton>(confirm).onPressed, isNull);
      await reveal(rights, find.byType(Scrollable).last, delta: -150);
      await tester.tap(rights);
      await tester.pump();
      expect(tester.widget<FilledButton>(confirm).onPressed, isNotNull);

      // Mutate the library while the preview is open!
      await tester.runAsync(() async {
        w.lib('Third Band/Album/04 - Sneaky.flac', 3000);
      });
      await reveal(confirm, find.byType(Scrollable).last);
      await tester.tap(confirm);
      await tester.pump();
      await waitLoaded();

      // A stale preview also clears the unknown-origin choice. Deliberate
      // review of the three current files still permits opting back in.
      expect(s.libraryStore.enabled, isFalse);
      final warning = find.textContaining(
        'Your library changed while the preview was open',
      );
      await reveal(warning, find.byType(Scrollable).last, delta: -150);
      expect(warning, findsOneWidget);
      expect(find.text('0 songs selected'), findsOneWidget);
      await reveal(optIn, find.byType(Scrollable).last);
      expect(find.text('See 3 songs with unknown origin'), findsOneWidget);
      bool checked(Finder title) => tester
          .widget<CheckboxListTile>(
            find.ancestor(of: title, matching: find.byType(CheckboxListTile)),
          )
          .value!;
      expect(checked(optIn), isFalse);
      expect(checked(rights), isFalse);
      expect(checked(find.text('Also share downloaded music')), isFalse);
      await tester.tap(optIn);
      await tester.pump();
      await waitLoaded();
      final previewList = find.text('See 3 songs to share');
      await reveal(previewList, find.byType(Scrollable).last, delta: -150);
      await tester.tap(previewList);
      await tester.pumpAndSettle();
      expect(find.text('Songs to share'), findsOneWidget);
      expect(find.text('01 - Old Manual.flac'), findsOneWidget);
      expect(find.text('02 - Old Untracked.flac'), findsOneWidget);
      expect(find.text('04 - Sneaky.flac'), findsOneWidget);
      expect(find.text('03 - Slsk.flac'), findsNothing);
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();
      final refreshedConfirm = find.widgetWithText(
        FilledButton,
        'Share 3 songs',
      );
      await reveal(refreshedConfirm, find.byType(Scrollable).last);
      expect(refreshedConfirm, findsOneWidget);
      expect(tester.widget<FilledButton>(refreshedConfirm).onPressed, isNull);
      await reveal(rights, find.byType(Scrollable).last, delta: -150);
      await tester.tap(rights);
      await tester.pump();
      await reveal(refreshedConfirm, find.byType(Scrollable).last);
      await tester.tap(refreshedConfirm);
      await tester.pump();
      await waitLoaded();
      expect(s.libraryStore.enabled, isTrue);
      expect(s.libraryStore.consent!.includeDownloads, isFalse);
      expect(s.libraryStore.consent!.includeUnknownOrigin, isTrue);
      expect(s.totalBytes, 1500 + 2200 + 3000);
      expect(find.text('3 songs ready'), findsOneWidget);
      expect(
        find.text('Source: library (Music), known downloads left out'),
        findsOneWidget,
      );
      final reviewed = {
        'Synthetic Artist/Album/01 - Old Manual.flac',
        'Fixture Ensemble/Suite/02 - Old Untracked.flac',
        'Third Band/Album/04 - Sneaky.flac',
      };
      expect(
        s.libraryStore.consent!.approvedUnknown.keys,
        unorderedEquals(reviewed),
      );
      expect(
        s.shares.entries!.map((e) => e.path),
        unorderedEquals([for (final rel in reviewed) '${w.music}/$rel']),
      );
      await tester.runAsync(() async {
        final restored = await w.sharing();
        await restored.rescan();
        for (final rel in reviewed) {
          final path = '${w.music}/$rel';
          final digest = sha256
              .convert(File(path).readAsBytesSync())
              .toString();
          expect(
            restored.libraryStore.consent!.approvedUnknown[rel]!.sha256,
            digest,
          );
          expect(
            restored.shares.entries!.singleWhere((e) => e.path == path).sha256,
            digest,
          );
        }
        expect(restored.fileCount, reviewed.length);
      });
      // A new review starts unchecked. Previously approved music stays
      // available until the user confirms a change or stops sharing.
      await reveal(find.text('Review'), find.byType(Scrollable).first);
      await tester.tap(find.text('Review'));
      await tester.pump();
      await waitLoaded();
      expect(find.text('0 songs selected'), findsOneWidget);
      expect(
        find.text('This preview does not change what peers can see.'),
        findsOneWidget,
      );
      expect(s.fileCount, reviewed.length);
      expect(tester.takeException(), isNull);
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
