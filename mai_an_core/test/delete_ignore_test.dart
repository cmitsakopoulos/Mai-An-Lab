// Delete from library (4.5): a song deleted on one device must not come back
// when another device scans its own file of that song again.
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

void main() {
  late Dev phone, mac;
  late Directory tmp;
  late int folder;

  setUp(() {
    phone = Dev('a', seed: 1);
    mac = Dev('b', seed: 2);
    tmp = Directory.systemTemp.createTempSync('ignore');
    folder = mac.cat.ensureLocation(
      uid: 'mac-music',
      kind: 'folder',
      name: 'Music',
      root: tmp.path,
      device: mac.uid,
    );
    File('test/fixtures/tagged.flac').copySync('${tmp.path}/song.flac');
  });
  tearDown(() {
    phone.close();
    mac.close();
    tmp.deleteSync(recursive: true);
  });

  int songs(Dev d) =>
      d.db.select('SELECT COUNT(*) n FROM songs').first['n'] as int;

  /// The Mac's song, scanned in and known to the phone (grey there).
  String scannedAndShared() {
    expect(scanLocation(mac.cat, folder).outcomes['new-song'], 1);
    settle([phone, mac]);
    final uid = mac.db.select('SELECT uid FROM songs').single['uid'] as String;
    expect(phone.songId(uid), isNotNull);
    return uid;
  }

  test('a song deleted on the phone stays deleted when the Mac scans', () {
    final uid = scannedAndShared();
    phone.setNow(5000);
    phone.cat.removeSong(phone.songId(uid)!, forget: true);
    settle([phone, mac]);
    expect(mac.songId(uid), isNull);
    expect(mac.cat.ignoredAt(folder).keys, ['song.flac']);

    final r = scanLocation(mac.cat, folder);
    expect(r.ignored, 1);
    expect(r.read, 0);
    expect(songs(mac), 0, reason: 'the file did not come back as a song');
    settle([phone, mac]);
    expect(songs(phone), 0);
    expect(
      File('${tmp.path}/song.flac').existsSync(),
      isTrue,
      reason: 'the Mac\'s file is not touched',
    );
  });

  test('a file that changes after its song was deleted is a new song', () {
    final uid = scannedAndShared();
    phone.cat.removeSong(phone.songId(uid)!, forget: true);
    settle([phone, mac]);
    File(
      '${tmp.path}/song.flac',
    ).setLastModifiedSync(DateTime.now().add(const Duration(hours: 1)));
    final r = scanLocation(mac.cat, folder);
    expect(r.ignored, 0);
    expect(r.outcomes['new-song'], 1);
    expect(mac.cat.ignoredAt(folder), isEmpty);
  });

  test('a file that leaves is no longer on the list', () {
    final uid = scannedAndShared();
    phone.cat.removeSong(phone.songId(uid)!, forget: true);
    settle([phone, mac]);
    File('${tmp.path}/song.flac').deleteSync();
    scanLocation(mac.cat, folder);
    expect(mac.cat.ignoredAt(folder), isEmpty);
  });

  test('a cleared library (no forget) scans the files in again', () {
    final uid = scannedAndShared();
    phone.cat.removeSong(phone.songId(uid)!);
    settle([phone, mac]);
    expect(mac.songId(uid), isNull);
    expect(mac.cat.ignoredAt(folder), isEmpty);
    expect(scanLocation(mac.cat, folder).outcomes['new-song'], 1);
  });

  test('deleted on the Mac: its own other copies are passed over too', () {
    File('test/fixtures/tagged.flac').copySync('${tmp.path}/copy.flac');
    final uid = scannedAndShared();
    expect(
      mac.db.select('SELECT COUNT(*) n FROM files').first['n'],
      2,
      reason: 'two copies, one song',
    );
    mac.cat.removeSong(mac.songId(uid)!, forget: true);
    expect(mac.cat.ignoredAt(folder).keys.toSet(), {'copy.flac', 'song.flac'});
    expect(scanLocation(mac.cat, folder).ignored, 2);
    expect(songs(mac), 0);
    settle([phone, mac]);
    expect(phone.songId(uid), isNull);
    // Only this device's own files are listed, never another's mirror rows.
    expect(phone.cat.ignoredAt(phone.loc), isEmpty);
  });

  test('clearIgnored lets every file in again (Wipe DB)', () {
    final uid = scannedAndShared();
    phone.cat.removeSong(phone.songId(uid)!, forget: true);
    settle([phone, mac]);
    mac.cat.clearIgnored();
    expect(scanLocation(mac.cat, folder).outcomes['new-song'], 1);
  });
}
