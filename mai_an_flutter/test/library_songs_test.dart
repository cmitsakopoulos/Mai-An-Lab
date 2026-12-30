// The Artists and Albums lists ask for an artist's or album's songs on every
// draw: they are sorted out once per change of the library, not per row.
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/browse_queries.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/track_query.dart';

AlbumRow _album(int id, {int? only}) =>
    AlbumRow(id: id, title: 'Al', artist: 'Ar', trackCount: 0, only: only);

/// [songs] with ids from [from], each with up to three of [artists] (one of
/// them twice now and then) and one of [albums], or none.
List<Track> _songs(
  Random r,
  int songs, {
  int artists = 12,
  int albums = 20,
  bool here = true,
}) => [
  for (var i = 1; i <= songs; i++)
    Track(
      id: here ? i : -i,
      path: here ? '/m/$i.flac' : '',
      title: 'Song ${r.nextInt(1 << 20)}',
      artist: 'Ar',
      album: 'Al',
      duration: 1,
      format: 'flac',
      albumId: r.nextInt(8) == 0 ? null : r.nextInt(albums),
      artistIds: [for (var n = r.nextInt(4); n > 0; n--) r.nextInt(artists)],
      songUid: here ? null : 'u$i',
      onPhone: here,
    ),
];

/// A library whose songs are set by the test.
class _Repo implements LibraryRepository {
  List<Track> here = const [], grey = const [];

  @override
  Future<List<Track>> allTracks() async => here;
  @override
  Future<List<Track>> greyTracks() async => grey;
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation i) =>
      throw FileSystemException('not in this test: ${i.memberName}');
}

void main() {
  late _Repo repo;
  late LibraryController lib;
  setUp(() {
    repo = _Repo();
    lib = LibraryController(() async => repo);
  });
  tearDown(() => lib.dispose());

  /// Every answer, against a walk through all the songs.
  void check(String when) {
    for (var a = -1; a <= 12; a++) {
      final here = [
        for (final t in lib.allTracks)
          if (t.artistIds.contains(a)) t,
      ];
      final grey = [
        for (final t in repo.grey)
          if (t.artistIds.contains(a)) t,
      ];
      expect(lib.localOfArtist(a), here, reason: '$when: artist $a, here');
      expect(lib.greyOfArtist(a), grey, reason: '$when: artist $a, grey');
      expect(
        lib.greyOnlyAlbums(a),
        {
          for (final t in grey) ?t.albumId,
        }.difference({for (final t in here) t.albumId}).length,
        reason: '$when: artist $a, albums not here',
      );
    }
    for (var al = -1; al <= 20; al++) {
      for (final only in [null, 0, 5, 99]) {
        final row = _album(al, only: only);
        expect(lib.greyOfAlbum(row), [
          for (final t in repo.grey)
            if (t.albumId == al && row.has(t)) t,
        ], reason: '$when: album $al, only $only');
      }
    }
  }

  test('an artist and an album list the songs a full walk finds', () async {
    for (var seed = 0; seed < 20; seed++) {
      final r = Random(seed);
      repo
        ..here = _songs(r, r.nextInt(80))
        ..grey = _songs(r, r.nextInt(80), here: false);
      if (seed == 0) {
        await lib.load();
      } else {
        await lib.reload();
      }
      check('library $seed');
      lib.setSort(LibrarySort.values[seed % LibrarySort.values.length]);
      check('library $seed, sorted');
    }
    // The last song of an artist leaves, and nothing is left behind.
    repo
      ..here = const []
      ..grey = const [];
    await lib.reload();
    check('empty');
  });

  test('asked again, nothing is sorted out again', () async {
    repo
      ..here = _songs(Random(1), 200)
      ..grey = _songs(Random(2), 200, here: false);
    await lib.load();
    final artist = lib.greyOfArtist(3), album = lib.greyOfAlbum(_album(4));
    expect(artist, isNotEmpty);
    expect(album, isNotEmpty);
    lib.setQuery('song');
    lib.setScope(LibraryScope.here);
    expect(lib.greyOfArtist(3), same(artist));
    expect(lib.greyOfAlbum(_album(4)), same(album));
  });
}
