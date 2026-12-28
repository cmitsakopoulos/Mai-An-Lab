// What keeps a server's music safe: a drive that is away is not an empty
// library, a disk is never filled to the end, and a file that goes bad is
// noticed and put right.
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/disk_room.dart';
import '../src/file_check.dart';
import '../src/folder_away.dart';
import '../src/hasher.dart';
import '../src/os/os.dart';

/// Drives are mounted where [mounts] says.
class _Os extends HostOs {
  _Os(this.mounts);
  final Set<String> mounts;

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);

  @override
  String? mountOf(String path) => mountHolding(
    [
      for (final m in {'/', ...mounts}) '1 1 8:1 / $m rw - ext4 x rw',
    ].join('\n'),
    path,
  );
}

void main() {
  late Directory tmp;
  late Catalogue cat;
  late int loc;
  late String root;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('safe');
    root = '${tmp.path}/drive';
    Directory(root).createSync();
    cat = Catalogue(sqlite3.openInMemory());
    loc = cat.ensureLocation(
      uid: 'music',
      kind: 'folder',
      name: 'Music',
      root: root,
    );
  });
  tearDown(() {
    cat.db.close();
    tmp.deleteSync(recursive: true);
  });

  /// A file with [bytes], known to the catalogue as it is on disk.
  File song(String name, String bytes) {
    final f = File('$root/$name.flac')..writeAsStringSync(bytes);
    final st = f.statSync();
    cat.addFile(
      loc,
      '$name.flac',
      tags: {'title': name},
      facts: FileFacts(
        size: st.size,
        mtime: st.modified.millisecondsSinceEpoch / 1000,
      ),
    );
    return f;
  }

  group('a drive that is away', () {
    late _Os os;
    setUp(() => HostOs.current = os = _Os({root}));
    tearDown(() => HostOs.current = HostOs.detect());

    test('its folder left behind, empty', () {
      final f = song('a', 'a');
      expect(folderAway(cat.db, loc, mount: root), isFalse);
      // Unmounted: the folder stays, on the system's disk.
      f.deleteSync();
      os.mounts.clear();
      expect(folderAway(cat.db, loc, mount: root), isTrue);
      expect(folderAway(cat.db, loc, mount: root, writing: true), isTrue);
      // Something else was put there meanwhile: still not the drive.
      File('$root/other').writeAsStringSync('x');
      expect(folderAway(cat.db, loc, mount: root), isTrue);
      // The music was moved to this disk, to the same place.
      song('a', 'a');
      expect(folderAway(cat.db, loc, mount: root), isFalse);
    });

    test('a container\'s folder is a mount of its own, and empty', () {
      expect(folderAway(cat.db, loc), isFalse, reason: 'new');
      song('a', 'a').deleteSync();
      expect(folderAway(cat.db, loc, mount: root), isTrue);
      Directory('$root/lost+found').createSync();
      expect(folderAway(cat.db, loc, mount: root), isFalse);
    });

    test('a folder of this disk that was emptied or deleted is not away', () {
      os.mounts.clear();
      song('a', 'a').deleteSync();
      expect(folderAway(cat.db, loc, mount: '/'), isFalse);
      Directory(root).deleteSync();
      // Not there to scan; it can be made again to save into.
      expect(folderAway(cat.db, loc, mount: '/'), isTrue);
      expect(folderAway(cat.db, loc, mount: '/', writing: true), isFalse);
      // Never seen since drives are remembered: it may have been one.
      expect(folderAway(cat.db, loc, writing: true), isTrue);
    });

    test('a folder inside the drive', () {
      final db = cat.db;
      db.execute('UPDATE locations SET root = ?', ['$root/Mai An']);
      os.mounts.clear();
      expect(folderAway(db, loc, mount: root, writing: true), isTrue);
      os.mounts.add(root);
      expect(folderAway(db, loc, mount: root, writing: true), isFalse);
    });
  });

  test('room on a disk: 1 GB stays free, a tenth of a small one', () async {
    const gb = 1000 * 1000 * 1000;
    expect(DiskRoom.reserve(4000 * gb), gb);
    expect(DiskRoom.reserve(5 * gb), gb ~/ 2);
    var free = 2 * gb, asked = 0;
    var now = DateTime(2027);
    final r = DiskRoom((_) async {
      asked++;
      return (free: free, total: 1000 * gb);
    }, now: () => now);
    expect(await r.lacks('$root/not/there/yet', gb ~/ 2), isNull);
    expect(await r.lacks(root, gb ~/ 2), isNull);
    expect(asked, 1);
    // By the count it is full, but the disk is asked before a no.
    expect(await r.lacks(root, 1), isNull);
    expect(asked, 2);
    free = 900 * 1000 * 1000;
    expect(await r.lacks(root, gb), free);
    now = now.add(const Duration(minutes: 1));
    expect(DiskRoom.say((await r.lacks(root, 0))!), '900 MB');
    expect(await DiskRoom((_) async => null).lacks(root, gb), isNull);
  });

  group('files read again', () {
    late Map<String, Object?> kept;
    late DateTime now;
    late List<(int, bool)> news;
    late List<String> asked;
    var how = Mend.later;
    var away = false;

    FileCheck check({bool server = true}) => FileCheck(
      cat,
      get: (k) => kept[k],
      set: (k, v) => kept[k] = v,
      on: () => server,
      away: (_) => away,
      now: () => now,
      onNews: (n, {required bad}) => news.add((n, bad)),
      mend: (id, uid, path, sha) async {
        final name = path.split('/').last.split('.').first;
        asked.add(name);
        if (how == Mend.done) {
          File(path).writeAsStringSync('bytes of $name');
          cat.setFileRepaired(
            id,
            sha,
            File(path).statSync().modified.millisecondsSinceEpoch / 1000,
          );
        }
        return how;
      },
    );
    String? hashOf(String name) =>
        cat.db.select('SELECT sha256 FROM files WHERE path = ?', [
              '$name.flac',
            ]).single['sha256']
            as String?;

    /// Other bytes, the same size and time: what a bad disk does.
    void damage(File f) {
      final at = f.lastModifiedSync();
      final n = f.lengthSync();
      f.writeAsStringSync('x' * n);
      f.setLastModifiedSync(at);
    }

    late List<File> files;
    setUp(() async {
      kept = {};
      news = [];
      asked = [];
      how = Mend.later;
      away = false;
      now = DateTime(2027, 1, 1, 12);
      files = [for (var i = 0; i < 25; i++) song('s$i', 'bytes of s$i')];
      // Whole seconds, as [damage] can set them back.
      for (final f in files) {
        f.setLastModifiedSync(DateTime(2026));
      }
      cat.db.execute('UPDATE files SET mtime = ?', [
        DateTime(2026).millisecondsSinceEpoch / 1000,
      ]);
      await FileHasher(cat).tick();
      expect(hashOf('s24'), isNotNull);
    });

    Future<void> ticks(FileCheck c, [int n = 8]) async {
      for (var i = 0; i < n; i++) {
        await c.tick();
      }
    }

    test('at night, a few at a time; nothing wrong says nothing', () async {
      final c = check();
      await ticks(c);
      expect(c.toPage(), {'seen': 0, 'damaged': 0, 'lost': 0});
      now = DateTime(2027, 1, 1, 23);
      await ticks(c);
      expect(c.toPage()!['seen'], 0, reason: 'not night yet');
      now = DateTime(2027, 1, 2, 3);
      await ticks(c);
      expect(c.toPage(), {
        'at': now.millisecondsSinceEpoch,
        'seen': 25,
        'damaged': 0,
        'lost': 0,
      });
      expect(news, isEmpty);
      expect(asked, isEmpty);
      expect(check(server: false).toPage(), isNull);
    });

    test('a damaged file is no good copy until it is put right', () async {
      final c = check();
      await c.tick();
      final was = hashOf('s7');
      damage(files[7]);
      // Written by a program: other bytes and another time. The scan's.
      files[8].writeAsStringSync('new');
      now = now.add(const Duration(days: 2));
      await ticks(c);
      expect(c.toPage()!['damaged'], 1);
      expect(hashOf('s7'), isNull);
      expect(hashOf('s8'), isNotNull);
      expect(asked, ['s7'], reason: 'once a minute');
      // The hasher doesn't vouch for it.
      final id = c.damaged.single;
      await FileHasher(cat, skip: () => {id}).tick();
      expect(hashOf('s7'), isNull);

      // The device with it is back, and this one restarted meanwhile.
      how = Mend.done;
      await ticks(check());
      expect((hashOf('s7'), files[7].readAsStringSync()), (was, 'bytes of s7'));
      expect(c.toPage()!['damaged'], 0);
      expect(news, [(1, false)]);
    });

    test('no good copy anywhere is said once', () async {
      final c = check();
      await c.tick();
      damage(files[3]);
      how = Mend.none;
      now = now.add(const Duration(days: 2));
      await ticks(c);
      now = now.add(const Duration(minutes: 2));
      await ticks(c);
      expect(asked, ['s3', 's3']);
      expect(news, [(1, true)]);
      expect(c.toPage()!['lost'], 1);
      // Deleted by hand: nothing left to put right.
      cat.removePath(loc, 's3.flac');
      now = now.add(const Duration(minutes: 2));
      await ticks(c);
      expect(c.toPage()!['damaged'], 0);
    });

    test('a drive that is away is left for later', () async {
      final c = check();
      await c.tick();
      damage(files[3]);
      away = true;
      now = now.add(const Duration(days: 2));
      await ticks(c);
      expect(c.toPage()!['damaged'], 0);
      away = false;
      now = now.add(const Duration(days: 2));
      await ticks(c);
      expect(c.toPage()!['damaged'], 1);
    });
  });
}
