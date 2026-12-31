import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  test('songs, gaps and what only one device holds', () {
    final cat = Catalogue(sqlite3.openInMemory());
    addTearDown(cat.db.close);
    SyncEngine.attach(cat, deviceName: 'Server', deviceKind: 'mac');
    // Two folders of one device are one place; the phone is another.
    final music = cat.ensureLocation(uid: 'm', kind: 'folder', name: 'Music');
    final drive = cat.ensureLocation(uid: 'd', kind: 'drive', name: 'Drive');
    final phone = cat.ensureLocation(uid: 'p', kind: 'phone', name: 'Phone');
    cat.db.execute("UPDATE locations SET device = 'server' WHERE id <> ?", [
      phone,
    ]);
    cat.db.execute("UPDATE locations SET device = 'phone' WHERE id = ?", [
      phone,
    ]);

    int song(String title, List<(int, String)> files) {
      cat.db.execute(
        'INSERT INTO songs (uid, title, artist, match_key, created, updated) '
        "VALUES (?1, ?1, 'A', ?1, 0, 0)",
        [title],
      );
      final id = cat.db.lastInsertRowId;
      for (final (at, codec) in files) {
        cat.db.execute(
          'INSERT INTO files (song_id, location_id, path, codec, size, added) '
          'VALUES (?, ?, ?, ?, 10, 0)',
          [id, at, '$title.$codec', codec],
        );
      }
      return id;
    }

    song('both', [(music, 'FLAC'), (phone, 'FLAC')]);
    song('small on the phone', [(music, 'FLAC'), (phone, 'M4A')]);
    song('twice on one device', [(music, 'FLAC'), (drive, 'FLAC')]);
    song('phone only', [(phone, 'MP3')]);
    song('no file', const []);

    final h = LibraryHealth.of(cat);
    expect(h.songs, 5);
    expect(h.nowhere, 1);
    expect(h.gaps['artist'], 0);
    expect(h.gaps['year'], 5);
    final server = h.devices['server']!, pixel = h.devices['phone']!;
    expect((server.songs, server.files, server.bytes), (3, 4, 40));
    expect((server.lossless, server.onlyLossless, server.only), (3, 2, 1));
    expect((pixel.songs, pixel.lossless), (3, 1));
    expect((pixel.onlyLossless, pixel.only), (0, 1));
  });
}
