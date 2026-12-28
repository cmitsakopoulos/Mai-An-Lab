import 'dart:io';

import 'package:mai_an_core/catalogue.dart' show safePathAt;
import 'package:sqlite3/sqlite3.dart';

import 'os/os.dart';

/// Whether the drive with the folder of location [id] is away. Its folder is
/// missing, or it is only what was left where the drive was mounted: on
/// Linux that stays, empty, on the system's own disk. Taking it for the
/// drive would read every song as gone, and fill the wrong disk.
///
/// [mount] is where the drive was mounted when the folder was last scanned
/// (null: not known). Any known file there means it is not away. [writing]
/// asks whether something may be saved there: a folder that is missing, but
/// was never on a drive, can simply be made again.
bool folderAway(Database db, int id, {String? mount, bool writing = false}) {
  final l = db.select('SELECT kind, root FROM locations WHERE id = ?', [id]);
  if (l.isEmpty) return false;
  final root = l.first['root'] as String?;
  if (root == null || l.first['kind'] == 'phone') return false;
  final drive = l.first['kind'] == 'drive';
  var at = Directory(root);
  final missing = !at.existsSync();
  if (missing && (!writing || drive)) return true;
  while (!at.existsSync() && at.parent.path != at.path) {
    at = at.parent;
  }
  final now = HostOs.current.mountOf(at.path);
  // Mounted deeper or as before: the same drive, or a new one put over it.
  final lost = mount != null && now != null && now.length < mount.length;
  if (missing) {
    return lost ||
        (mount == null &&
            now != null &&
            db.select('SELECT 1 FROM files WHERE location_id = ? LIMIT 1', [
              id,
            ]).isNotEmpty);
  }
  final spot = now == root || drive;
  if (!lost && !spot) return false;
  final known = db.select(
    'SELECT path FROM files WHERE location_id = ? LIMIT 20',
    [id],
  );
  for (final f in known) {
    final path = safePathAt(root, f['path'] as String);
    if (path != null && File(path).existsSync()) return false;
  }
  if (lost) return true;
  // A new, empty drive is not away. One that had songs and now has nothing
  // at all, not even a hidden folder, is.
  if (known.isEmpty) return false;
  try {
    return Directory(root).listSync(followLinks: false).isEmpty;
  } on FileSystemException {
    return true;
  }
}
