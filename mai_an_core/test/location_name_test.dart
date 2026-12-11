import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

/// "This phone" is what a phone calls itself; everywhere else it goes by its
/// device's name.
void main() {
  String nameOf(Database db, String uid) =>
      db.select(
            'SELECT ${Catalogue.locationName} AS n FROM locations l WHERE l.uid = ?',
            [uid],
          ).first['n']
          as String;

  test('a phone is "This phone" only on itself', () {
    final db = sqlite3.openInMemory();
    final cat = Catalogue(db, random: Random(1));
    db.execute(
      "INSERT INTO devices (uid, name, kind, created) VALUES "
      "('px', 'Pixel 8', 'phone', 0), ('mb', 'MacBook Air', 'mac', 0)",
    );
    cat.ensureLocation(
      uid: 'p1',
      kind: 'phone',
      name: 'This phone',
      device: 'px',
    );
    cat.ensureLocation(
      uid: 'f1',
      kind: 'folder',
      name: 'Music',
      root: '/m',
      device: 'mb',
    );
    cat.ensureLocation(
      uid: 'p2',
      kind: 'phone',
      name: 'This phone',
      device: 'gone',
    );
    // On a computer: the phone by its device's name, folders by theirs, and
    // a phone with no device record keeps what it was called.
    expect(nameOf(db, 'p1'), 'Pixel 8');
    expect(nameOf(db, 'f1'), 'Music');
    expect(nameOf(db, 'p2'), 'This phone');
    // On the Pixel itself, its own location is still "This phone".
    db.execute(
      "INSERT INTO catalogue_meta (key, value) VALUES ('self_location', 'p1')",
    );
    expect(nameOf(db, 'p1'), 'This phone');
    db.close();
  });
}
