import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile, fileFactsOf;

import '../data/scan_writes.dart' show ScannedTrack;
import '../scan/library_scanner.dart' show formatOf;
import '../scan/tinytag.dart';

/// Why a song was not swapped: its file is as it was.
class SwapRefused implements Exception {
  const SwapRefused(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Puts [made], the whole smaller copy of a song, in the place of the file
/// at [old] (5.3), under the same name in the same folder. [old] goes only
/// once the new file was read back, is as long as the song and [commit] has
/// listed it; until then anything that goes wrong leaves it as it was.
/// Throws [SwapRefused] with why not. Returns the new path.
///
/// [size] and [seconds] are what the library says of [old]. [note] says
/// what goes on while it does, for [mendSwap].
Future<String> swapCopy({
  required File made,
  required String old,
  required int size,
  required double seconds,
  required FormatProfile format,
  required File note,
  required Future<void> Function(ScannedTrack track) commit,
}) async {
  final was = File(old);
  final before = was.statSync();
  if (before.type != FileSystemEntityType.file ||
      FileSystemEntity.isLinkSync(old) ||
      before.size != size) {
    throw const SwapRefused('The file here is not as the library knows it');
  }
  final dir = was.parent;
  final name = old.substring(dir.path.length + 1);
  final dot = name.lastIndexOf('.');
  final stem = dot <= 0 ? name : name.substring(0, dot);
  final ext = format.extension!;
  var path = '${dir.path}/$stem.$ext';
  for (var n = 2; path != old && File(path).existsSync(); n++) {
    path = '${dir.path}/$stem ($n).$ext';
  }
  // Beside the file it replaces, so putting it in place is only a rename.
  final aside = dir.createTempSync('.maian-swap-');
  var placed = false, done = false;
  File? kept;
  try {
    note.writeAsStringSync(
      jsonEncode({'old': old, 'new': path, 'aside': aside.path}),
      flush: true,
    );
    // No music file's name: a scan passing by leaves it alone.
    final staged = await made.copy('${aside.path}/new');
    if (staged.lengthSync() != made.lengthSync()) {
      throw const SwapRefused('The new copy came only in part');
    }
    if (staged.lengthSync() >= size) {
      throw const SwapRefused('The file here is smaller already');
    }
    final TinyTag tag;
    try {
      tag = TinyTag.get(made.path);
    } catch (e) {
      throw SwapRefused('The new copy can\'t be read: $e');
    }
    final facts = fileFactsOf(
      tag,
      codec: ext.toUpperCase(),
      mtime: staged.statSync().modified.microsecondsSinceEpoch / 1e6,
    );
    final length = facts.duration ?? 0;
    if ((length - seconds).abs() > 2) {
      throw const SwapRefused('The new copy is not as long as the song');
    }
    if (format.byComputer
        ? facts.codec != format.codec
        : facts.codec == 'OPUS') {
      throw SwapRefused('The new copy is not ${format.shortLabel}');
    }
    if (path == old) kept = await was.copy('${aside.path}/old');
    final now = was.statSync();
    if (now.size != before.size || now.modified != before.modified) {
      throw const SwapRefused('The file here changed meanwhile');
    }
    staged.renameSync(path);
    placed = true;
    await commit(
      ScannedTrack(
        title: tag.title ?? stem,
        artist: tag.artist ?? '',
        album: tag.album ?? '',
        path: path,
        format: formatOf(path),
        addedDate: facts.mtime ?? 0,
        bitrate: facts.bitrate?.toDouble() ?? 0,
        duration: length,
        facts: facts,
      ),
    );
    done = true;
    if (path != old) was.deleteSync();
    return path;
  } finally {
    if (!done && placed) {
      if (kept != null) {
        kept.renameSync(old);
      } else {
        File(path).deleteSync();
      }
    }
    _tidy(aside, note);
  }
}

void _tidy(Directory aside, File note) {
  try {
    if (aside.existsSync()) aside.deleteSync(recursive: true);
    if (note.existsSync()) note.deleteSync();
  } on FileSystemException catch (e) {
    debugPrint('Swap: could not tidy up: $e');
  }
}

/// Clears up after a swap the app was stopped in, as [note] tells: of the
/// two files the one the library lists stays ([listed]). The path of the one
/// that went, if any.
Future<String?> mendSwap(
  File note,
  Future<bool> Function(String path) listed,
) async {
  if (!note.existsSync()) return null;
  final Map<String, Object?> j;
  try {
    j = (jsonDecode(note.readAsStringSync()) as Map).cast();
  } on FormatException {
    // Stopped while it was written, before anything else was done.
    note.deleteSync();
    return null;
  }
  final old = j['old']! as String, path = j['new']! as String;
  String? gone;
  // Under one name there is only ever one file, and it is whole.
  if (path != old && File(old).existsSync() && File(path).existsSync()) {
    gone = await listed(path) ? old : path;
    File(gone).deleteSync();
  }
  _tidy(Directory(j['aside']! as String), note);
  return gone;
}
