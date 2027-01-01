import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';

import 'drive_copies.dart';
import 'drive_rules.dart';
import 'quick_copies.dart';

/// Turns the small copies kept out of sight ([QuickCopies]) into what they
/// are now (5.3): music files of this computer's own disk, which then is the
/// same as the drive they were made from. Nothing is encoded again; each
/// gets the tags and the cover of its song. A song with a file of its own on
/// this disk needs none.
///
/// One at a time, each whole before the one it came from goes, so it can stop
/// and go on anywhere.
class QuickMove {
  QuickMove(
    this._cat, {
    required this.quick,
    required this.copies,
    required this.rules,
    required this.here,
    required this.asked,
    required this.setAsked,
    this.turn,
    this.onDone,
    this.log,
  });

  final Catalogue _cat;
  final QuickCopies quick;
  final DriveCopies copies;
  final DriveRules rules;
  final String Function() here;

  /// Whether someone asked for it, kept over restarts.
  final bool Function() asked;
  final void Function(bool on) setAsked;
  final Future<void> Function()? turn;
  final void Function()? onDone;
  final void Function(String line)? log;

  bool _running = false, _stopped = false;
  DateTime _last = DateTime(0);

  /// Songs still to move, and why none does now.
  int left = 0;
  String? waits;

  bool get running => asked();

  /// How many there are, and how many of them a file here makes needless.
  ({int songs, int bytes, int beside}) look() {
    final own = _ownSongs();
    var songs = 0, bytes = 0, beside = 0;
    for (final (:copy, :file, as: _) in _all()) {
      songs++;
      bytes += file.lengthSync();
      if (own.contains(copy.songId)) beside++;
    }
    return (songs: songs, bytes: bytes, beside: beside);
  }

  void start() {
    setAsked(true);
    _last = DateTime(0);
    tick();
  }

  void stop() => _stopped = true;

  void tick() {
    if (_running || !asked()) return;
    if (DateTime.now().difference(_last).inSeconds < 60) return;
    unawaited(run().catchError((Object e) => log?.call('Small copies: $e')));
  }

  Set<int> _ownSongs() {
    final d = rules.list().first;
    return d.ids.isEmpty
        ? const {}
        : {
            for (final r in _cat.db.select(
              'SELECT DISTINCT song_id FROM files '
              'WHERE location_id IN (${d.ids.join(',')})',
            ))
              r['song_id'] as int,
          };
  }

  /// Each song's small copy, with the file it was made from.
  List<({SongCopy copy, File file, FormatProfile? as})> _all() => [
    for (final c in quick.wanted())
      if (quick.of(c) case final q?) (copy: c, file: q.file, as: q.as),
  ];

  Future<void> run() async {
    if (_running) return;
    _running = true;
    try {
      final own = _ownSongs(), todo = _all();
      left = todo.length;
      waits = null;
      var failed = 0;
      for (final (:copy, :file, as: made) in todo) {
        if (_stopped) return;
        final all = rules.list();
        final src = all
            .where((d) => d.uids.contains(copy.locationUid))
            .firstOrNull;
        if (own.contains(copy.songId)) {
          file.deleteSync();
          left--;
          continue;
        }
        // Its tags and cover are in the song's file.
        if (src == null || !src.here) {
          waits = '${src?.name ?? 'The drive'} isn\'t connected';
          continue;
        }
        await turn?.call();
        try {
          if (await copies.adopt(
            copy,
            file,
            as: made,
            to: all.first,
            all: all,
          )) {
            file.deleteSync();
            left--;
          }
        } catch (e) {
          failed++;
          log?.call('"${copy.path.split('/').last}" stays where it is: $e');
        }
        if (left % 25 == 0) copies.onChange?.call();
      }
      if (waits != null) return;
      // One that couldn't be moved is made anew by the drive's rule.
      if (failed > 0 && failed == todo.length) {
        waits = 'The small copies could not be read';
        return;
      }
      _finish();
    } finally {
      _running = false;
      _last = DateTime.now();
      copies.onChange?.call();
    }
  }

  void _finish() {
    setAsked(false);
    quick.leave();
    final all = rules.list(), own = all.first;
    if (source(all) case final from?) {
      final format = FormatProfile.opus192;
      // Kept small here, a new song would lose its only lossless file.
      if (landsHere(all)) rules.receiveOn(from, all);
      rules.setRule(
        own,
        all,
        KeepRule(
          from: KeepFrom.same,
          of: KeepRule.place(from.uids.first),
          format: format,
        ),
      );
    }
    log?.call('The small copies are music files of this computer now');
    onDone?.call();
  }

  /// The drive they were made from: with several, the one most were.
  MusicDrive? source(List<MusicDrive> all) {
    final drives = [
      for (final d in all)
        if (!d.own && d.uids.isNotEmpty) d,
    ]..sort((a, b) => _madeFrom(b) - _madeFrom(a));
    return drives.firstOrNull;
  }

  bool landsHere(List<MusicDrive> all) => rules.receiving(all).own;

  /// How many songs on [d] are on this computer's own disk too.
  int _madeFrom(MusicDrive d) {
    final own = _ownSongs();
    return _cat.db
        .select(
          'SELECT DISTINCT song_id FROM files '
          'WHERE location_id IN (${d.ids.join(',')})',
        )
        .where((r) => own.contains(r['song_id']))
        .length;
  }

  Map<String, Object?> toPage() => {
    'songs': quick.done,
    'bytes': quick.bytes,
    if (asked()) 'left': left,
    'waits': ?waits,
  };
}
