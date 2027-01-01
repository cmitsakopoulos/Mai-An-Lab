import 'dart:convert';

import 'package:mai_an_core/catalogue.dart' show audioFormatOf;

import 'drive_rules.dart';
import 'home.dart';
import 'locations.dart';
import 'os/os.dart';
import 'quick_copies.dart';

/// Where the music of this computer is (5.3): one entry for each disk, with
/// the songs and the folders on it, whether it is connected, and its room.
/// The page shows them, and so does a phone, so nobody has to guess which
/// disk "58 GB" is on.
///
/// Its own disk comes first and is always there: the small copies, and what
/// streamed here, are on it.
class MusicPlaces {
  MusicPlaces(
    this._home,
    this._locations, {
    required this.quick,
    required this.drives,
    this.more,
    this.streamed,
    this.onChange,
  });

  final MaiAnHome _home;
  final MacLocations _locations;
  final QuickCopies quick;
  final DriveRules drives;

  /// What else is said of a drive: its rule, and what is being copied to it.
  final Map<String, Object?> Function(MusicDrive d, List<MusicDrive> all)? more;

  /// What the songs streamed here take, when known.
  final int? Function()? streamed;

  /// A disk came, went, or has other songs than at the last look.
  final void Function()? onChange;

  /// As last looked at, for the page and the phone.
  List<Map<String, Object?>> last = const [];

  /// Whether a disk with songs isn't connected.
  bool get anyAway => last.any((e) => e['here'] == false);

  DateTime _at = DateTime(0);
  int _rev = -1;
  bool _looking = false;
  static const _every = Duration(seconds: 20);

  /// [last], looked at again when it is old. Cheap: called with every state.
  List<Map<String, Object?>> now() {
    if (_rev != _locations.rev || DateTime.now().difference(_at) > _every) {
      look().ignore();
    }
    return last;
  }

  Future<List<Map<String, Object?>>> look() async {
    if (_looking || !_home.catalogueOpen) return last;
    _looking = true;
    _rev = _locations.rev;
    try {
      final next = await _look();
      final changed = jsonEncode(next) != jsonEncode(last);
      last = next;
      if (changed) onChange?.call();
    } finally {
      _at = DateTime.now();
      _looking = false;
    }
    return last;
  }

  /// The demo's disks, in place of this computer's.
  List<Map<String, Object?>>? made;

  Future<List<Map<String, Object?>>> _look() async {
    if (made case final m?) return m;
    final os = HostOs.current, disks = drives.list();
    final into = drives.receiving(disks);
    final held = <MusicDrive, _Held>{};
    for (final d in disks) {
      final h = held[d] = _Held();
      if (d.ids.isEmpty) continue;
      for (final f in _home.catalogue.db.select(
        'SELECT song_id, path, codec, size FROM files '
        'WHERE location_id IN (${d.ids.join(',')})',
      )) {
        h.songs.add(f['song_id'] as int);
        h.bytes += f['size'] as int? ?? 0;
        final type = audioFormatOf(f).toUpperCase();
        h.types[type] = (h.types[type] ?? 0) + 1;
      }
    }
    return [
      for (final d in disks)
        {
          // None: the computer's own disk, which goes by its name.
          'name': ?d.name,
          'key': d.key,
          'locs': d.uids,
          // Where new songs are saved.
          if (d.key == into.key) 'into': true,
          ...?more?.call(d, disks),
          'drive': d.drive,
          'here': d.here,
          'folders': d.folders,
          'songs': held[d]!.songs.length,
          'bytes': held[d]!.bytes,
          'types': {
            for (final e
                in held[d]!.types.entries.toList()
                  ..sort((a, b) => b.value.compareTo(a.value)))
              e.key: e.value,
          },
          if (d.here)
            if (await os.diskSpace(d.own ? _home.root.path : d.at)
                case final room?) ...{
              'free': _about(room.free),
              'total': room.total,
            },
          if (d.own)
            if (streamed?.call() case final n?) 'streamed': n ~/ 1e6 * 1000000,
        },
    ];
  }

  /// To the nearest 100 MB: a page isn't told of every file written.
  static int _about(int bytes) => bytes ~/ 100e6 * 100000000;
}

class _Held {
  final songs = <int>{};
  int bytes = 0;
  final types = <String, int>{};
}
