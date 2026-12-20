import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/soulseek_shares.dart';

/// What Mai-An shares (M3): the names peers see, the setShares parts and
/// the folder scan. The engine's ShareIndex checks the same rules again.
void main() {
  const root = '/storage/emulated/0/Music/Soulseek Share';

  test(
    'Direct login shares only an explicit, consistent iPhone folder',
    () async {
      final home = Directory.systemTemp.createTempSync('share-consent');
      addTearDown(() => home.deleteSync(recursive: true));
      final docs = Directory('${home.path}/Documents')..createSync();
      final folder = Directory('${docs.path}/Soulseek Share')..createSync();
      File('${folder.path}/private.mp3').writeAsBytesSync([1]);
      final choice = IPhoneShareFolder(docs, home.path);
      final marker = File('${home.path}/iphone-soulseek-share');
      final state = File('${marker.path}.state');
      await choice.load();
      expect(choice.path, isEmpty);
      expect(await choice.scan(folder.path), isEmpty);
      marker.writeAsStringSync('Soulseek Share');
      await choice.load();
      expect(choice.path, folder.path);
      File('${marker.path}.seen').createSync();
      for (final value in ['off', 'pending', 'library:old', 'folder:Other']) {
        state.writeAsStringSync(value);
        await choice.load();
        expect(choice.path, isEmpty);
        expect(await choice.scan(folder.path), isEmpty);
      }
      state.writeAsStringSync('folder:Soulseek Share');
      await choice.load();
      expect(await choice.scan(folder.path), hasLength(1));
      state.deleteSync();
      expect(await choice.scan(folder.path), isEmpty);
      await choice.load();
      expect(choice.path, isEmpty);
      await choice.select(folder.path);
      await choice.load();
      expect(choice.path, folder.path);
      await choice.clear();
      await choice.load();
      expect(choice.path, isEmpty);
    },
  );

  test(
    'direct share selection survives relaunch and rejects substituted roots and links',
    () async {
      final tmp = Directory.systemTemp.createTempSync('iphone-share');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final docs = Directory('${tmp.path}/Documents')..createSync();
      final selected = Directory('${docs.path}/Chosen')..createSync();
      final other = Directory('${tmp.path}/Other')..createSync();
      File('${selected.path}/mine.mp3').writeAsBytesSync([1]);
      File('${other.path}/outside.mp3').writeAsBytesSync([1]);
      final choice = IPhoneShareFolder(docs, tmp.path);
      expect(await choice.scan(choice.path), isEmpty);
      await choice.select(selected.path);
      final reload = IPhoneShareFolder(docs, tmp.path);
      await reload.load();
      expect(reload.path, selected.path);
      expect(
        (await reload.scan(reload.path)).single.virtualPath,
        endsWith('mine.mp3'),
      );
      await expectLater(
        reload.select(other.path),
        throwsA(isA<FileSystemException>()),
      );
      selected.renameSync('${docs.path}/Moved');
      Link(selected.path).createSync(other.path);
      expect(await reload.scan(reload.path), isEmpty);
      expect(reload.path, selected.path);
      await reload.clear();
      await choice.load();
      expect(choice.path, isEmpty);
      expect(await choice.scan(choice.path), isEmpty);
    },
  );

  group('virtual paths', () {
    test('folders become backslashes under @@maian', () {
      expect(
        virtualPathFor(root, '$root/Artist/Album/01 - One.flac'),
        r'@@maian\Artist\Album\01 - One.flac',
      );
    });

    test('a file straight in the folder goes in one named after it', () {
      expect(
        virtualPathFor(root, '$root/loose.mp3'),
        r'@@maian\Soulseek Share\loose.mp3',
      );
    });

    test('outside the folder, or a sibling with the same prefix: none', () {
      expect(virtualPathFor(root, '/storage/emulated/0/Music/x.flac'), null);
      expect(virtualPathFor(root, '$root 2/A/x.flac'), null);
    });

    test('names the network would split or choke on: none', () {
      expect(virtualPathFor(root, '$root/A\\B/x.flac'), null);
      expect(virtualPathFor(root, '$root/A/x\u0007.flac'), null);
      expect(virtualPathFor(root, '$root/A/${'x' * 1100}.flac'), null);
    });
  });

  group('setShares parts', () {
    ShareEntry e(int i) => ShareEntry(
      virtualPath: '@@maian\\Artist $i\\Album\\${'Track name ' * 4}$i.flac',
      path: '$root/Artist $i/Album/${'Track name ' * 4}$i.flac',
      size: 30000000,
      length: 215,
      bitRate: 1000,
      sampleRate: 44100,
      bitDepth: 16,
    );

    test('empty share: one part with no files', () {
      final parts = shareParts(root, const []);
      expect(parts, [
        {'part': 0, 'parts': 1, 'root': root, 'files': <Object>[]},
      ]);
    });

    test('every part stays under 60 KB, in order, nothing lost', () {
      final entries = [for (var i = 0; i < 2000; i++) e(i)];
      final parts = shareParts(root, entries);
      expect(parts.length, greaterThan(1));
      var n = 0;
      for (var i = 0; i < parts.length; i++) {
        final p = parts[i];
        expect(p['part'], i);
        expect(p['parts'], parts.length);
        expect(p['root'], root);
        expect(
          utf8.encode(jsonEncode(p)).length,
          lessThanOrEqualTo(kSharePartBytes),
        );
        for (final f in p['files']! as List) {
          expect((f as Map)['virtualPath'], entries[n++].virtualPath);
        }
      }
      expect(n, entries.length);
    });

    test('missing tags are left out, not sent as null', () {
      const bare = ShareEntry(
        virtualPath: r'@@maian\A\B\x.flac',
        path: '$root/A/B/x.flac',
        size: 1,
      );
      expect(bare.toJson().keys, ['virtualPath', 'path', 'size']);
    });
  });

  group('scanning the folder', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('share_test'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('audio only, no symlinks, no empty files', () async {
      final r = tmp.path;
      Directory('$r/Artist/Album').createSync(recursive: true);
      File('$r/Artist/Album/01 - One.flac').writeAsBytesSync([1, 2, 3]);
      File('$r/Artist/Album/cover.jpg').writeAsBytesSync([1]);
      File('$r/Artist/Album/empty.mp3').createSync();
      final secret = File('${Directory.systemTemp.path}/share_secret.flac')
        ..writeAsBytesSync([9, 9]);
      addTearDown(() => secret.existsSync() ? secret.deleteSync() : null);
      Link('$r/Artist/Album/link.flac').createSync(secret.path);

      final list = await scanShareFolder(r);
      expect(list.map((e) => e.virtualPath), [
        r'@@maian\Artist\Album\01 - One.flac',
      ]);
      expect(list.single.size, 3);
      expect(list.single.path, '$r/Artist/Album/01 - One.flac');
    });

    test('a folder that is not there shares nothing', () async {
      expect(await scanShareFolder('${tmp.path}/nope'), isEmpty);
    });
  });

  test('ShareLibrary: scans once per folder, rescans on demand', () async {
    var folder = '/a';
    final scanned = <String>[];
    final lib = ShareLibrary(
      folder: () => folder,
      scan: (root) async {
        scanned.add(root);
        return const [];
      },
    );
    await lib.current();
    await lib.current();
    expect(scanned, ['/a']);
    folder = '/b';
    await lib.current();
    await lib.rescan();
    expect(scanned, ['/a', '/b', '/b']);
    expect(lib.scanning, isFalse);
  });
}
