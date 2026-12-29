import 'package:sqlite3/common.dart';

/// One write to the catalogue, all of it or none.
///
/// It asks for the right to write at once (`BEGIN IMMEDIATE`). One that
/// reads first and writes later is refused on the spot when another
/// connection wrote in between (SQLITE_BUSY_SNAPSHOT), however long it was
/// told to wait: a folder's scan died that way whenever the app wrote
/// meanwhile. Inside another transaction it is a savepoint.
class WriteTx {
  WriteTx(this.db) : _outer = db.autocommit {
    db.execute(_outer ? 'BEGIN IMMEDIATE' : 'SAVEPOINT write_tx');
  }

  final CommonDatabase db;
  final bool _outer;

  void commit() => db.execute(_outer ? 'COMMIT' : 'RELEASE write_tx');

  void rollback() {
    if (_outer) {
      // Some errors (a full disk) have rolled it back already.
      if (!db.autocommit) db.execute('ROLLBACK');
    } else {
      db.execute('ROLLBACK TO write_tx');
      db.execute('RELEASE write_tx');
    }
  }
}

/// [body] in one [WriteTx]; what it throws undoes it.
T writeTx<T>(CommonDatabase db, T Function() body) {
  final tx = WriteTx(db);
  try {
    final r = body();
    tx.commit();
    return r;
  } catch (_) {
    tx.rollback();
    rethrow;
  }
}
