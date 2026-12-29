import 'package:sqlite3/sqlite3.dart';

/// The Mac companion's change log, until 4.5.
///
/// Before 4.5 the phone kept a log of what changed (`companion_changes`,
/// written by triggers) and sent the Mac snapshots and deltas from it. The
/// library sync (core's `sync_log`, link protocol 3) replaces all of it, so a
/// library that still has the log loses it when it opens: the triggers would
/// otherwise write a row for every change, for a reader that is gone.
///
/// [dropCompanionLog] is idempotent and a no-op on a library without one.
void dropCompanionLog(Database db) {
  final has = db
      .select(
        "SELECT name FROM sqlite_master WHERE (type = 'trigger' AND "
        "name LIKE 'trg_cc_%') OR (type = 'table' AND name IN "
        "('companion_changes', 'companion_meta'))",
      )
      .map((r) => r['name'] as String)
      .toList();
  if (has.isEmpty) return;
  db.execute('BEGIN IMMEDIATE');
  try {
    for (final t in has.where((n) => n.startsWith('trg_cc_'))) {
      db.execute('DROP TRIGGER IF EXISTS $t');
    }
    db.execute('DROP TABLE IF EXISTS companion_changes');
    db.execute('DROP TABLE IF EXISTS companion_meta');
    db.execute('COMMIT');
  } catch (_) {
    db.execute('ROLLBACK');
    rethrow;
  }
}
