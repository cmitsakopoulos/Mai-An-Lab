import 'dart:isolate';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';

/// [Catalogue.matchAcrossDevices] on its own connection to the catalogue at
/// [path], in an isolate of its own, so a first sync of a large library
/// doesn't hold the Mac's pages and link while songs are compared.
///
/// The connection attaches the sync engine (its state is in the database,
/// so the merges and reviews it makes are logged as this Mac's, the same as
/// on the main connection). Matches run one at a time: two phones syncing
/// at once never compare the same songs twice.
class Matcher {
  Matcher(this.path);

  final String path;
  Future<void> _last = Future.value();

  Future<({int merged, int reviews})> run() {
    // Only the path goes to the isolate (this object holds a future).
    final at = path;
    final next = _last.then((_) => Isolate.run(() => _match(at)));
    _last = next.then((_) {}, onError: (_) {});
    return next;
  }
}

({int merged, int reviews}) _match(String path) {
  final db = sqlite3.open(path);
  try {
    db.execute('PRAGMA busy_timeout = 10000');
    final cat = Catalogue(db);
    SyncEngine.attach(cat, deviceKind: 'mac');
    return cat.matchAcrossDevices();
  } finally {
    db.close();
  }
}
