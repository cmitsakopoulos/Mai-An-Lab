import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:path/path.dart' as p;

import 'disk_room.dart';
import 'layout_here.dart';
import 'os/os.dart';
import 'server.dart';

/// A new server's two questions, how it syncs and which disk its music goes
/// on, answered from the phone that was just paired with it (H2): nobody
/// sits at a server.
///
/// Open only until they are answered, here or on its page: from then on its
/// page's Settings change them. A folder is never named from outside, one of
/// the [places] offered is picked.
class ServerSetup {
  ServerSetup(this.server);

  final CompanionServer server;

  static const _closed =
      'This server is set up already. Its Settings change it.';

  bool get due =>
      server.role == DeviceRole.server &&
      !LibraryLayout.chosenIn(server.settings);

  Future<Map<String, Object?>> toJson() async => {
    'name': server.deviceName,
    'due': due,
    if (due) 'places': [for (final x in await places()) x.toJson()],
  };

  /// Where the music can go: where it goes now, then a folder of its own on
  /// each other disk.
  Future<List<MusicPlace>> places() async {
    final os = HostOs.current;
    final now = server.receiveDir;
    final at = os.mountOf(DiskRoom.there(now));
    return [
      await _place(now, p.basename(now), now: true),
      for (final d in os.musicDisks())
        // Not the disk it is on already, nor a container's own data.
        if (d.path != at &&
            !_holds(d.path, now) &&
            !_holds(d.path, server.home.root.path))
          await _place(p.join(d.path, 'MaiAn'), d.name),
    ];
  }

  static bool _holds(String disk, String path) =>
      p.equals(disk, path) || p.isWithin(disk, path);

  Future<MusicPlace> _place(
    String path,
    String name, {
    bool now = false,
  }) async {
    final there = DiskRoom.there(path);
    final (space, writable) = await (
      HostOs.current.diskSpace(there),
      HostOs.current.canWrite(there),
    ).wait;
    return MusicPlace(
      path: path,
      name: name,
      free: space?.free,
      total: space?.total,
      writable: writable,
      now: now,
    );
  }

  /// Answers both: `choice` as `/api/layout` takes it (with `format` for
  /// `lower`), `place` the path of one of the [places]. Throws
  /// [ArgumentError] on an answer it can't take, changing nothing, and
  /// [StateError] once it was answered.
  Future<void> answer(Map<String, Object?> b) async {
    if (!due) throw StateError(_closed);
    final choice = b['choice'];
    if (choice is! String || !LibraryLayout.choices.contains(choice)) {
      throw ArgumentError('Pick Mirror, Mirror at lower res or Independent');
    }
    final lower = b['format'] == null
        ? FormatProfile.aac256
        : FormatProfile.tryParse(b['format']);
    if (choice == 'lower' && !LibraryLayout.lowerFormats.contains(lower)) {
      throw ArgumentError('Pick a lower quality');
    }
    final place = (await places())
        .where((x) => b['place'] == null ? x.now : x.path == b['place'])
        .firstOrNull;
    if (place == null) throw ArgumentError('That disk is not there any more');
    if (_cantWrite(place.path)) {
      throw ArgumentError(
        'Mai An may not write to ${place.path} on ${server.deviceName}. '
        'Give the user it runs as access to that folder first',
      );
    }
    // Two phones answering at once: the first one counts.
    if (!due) throw StateError(_closed);
    if (!place.now) server.settings.set('receive_dir', place.path);
    server.layout.setChoice(choice, lower: choice == 'lower' ? lower : null);
    server.finishFirstRun();
    server.note('Set up from a phone: $choice, music in ${place.path}');
    await server.sayRecord(force: true);
  }

  /// Tried for real: a share or a container can say yes and then refuse.
  static bool _cantWrite(String path) {
    try {
      Directory(path).createSync(recursive: true);
      File(p.join(path, '.mai-an-$pid'))
        ..writeAsStringSync('')
        ..deleteSync();
      return false;
    } on FileSystemException {
      return true;
    }
  }
}

/// A folder a server's music can go in. [now]: where it goes until told
/// otherwise.
class MusicPlace {
  const MusicPlace({
    required this.path,
    required this.name,
    required this.writable,
    this.free,
    this.total,
    this.now = false,
  });

  final String path, name;
  final int? free, total;
  final bool writable, now;

  Map<String, Object?> toJson() => {
    'path': path,
    'name': name,
    'free': ?free,
    'total': ?total,
    'writable': writable,
    if (now) 'now': true,
  };
}
