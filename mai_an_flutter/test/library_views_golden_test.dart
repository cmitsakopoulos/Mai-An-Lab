// Compare real album, artist, genre and search queries with Flet.
// Manual: MAIAN_REAL_FIXTURES=1 with what tool/prepare_flet_reference.py made
// (see README), or LIBRARY_GOLDEN naming a disposable copy of another export.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/browse_queries.dart';
import 'package:mai_an_lab/data/library_repository.dart';

import 'landing_queries_test.dart' show landingRows;
import 'support/flet_reference.dart';

List<Object?> _album(AlbumRow a) => [a.id, a.title, a.artist, a.trackCount];
List<Object?> _artist(ArtistRow a) => [
  a.id,
  a.name,
  a.albumCount,
  a.trackCount,
];

void main() {
  final fixtures = fletFixtures();
  if (fixtures == null) {
    test('library view goldens', () {}, skip: kNoFletFixtures);
    return;
  }
  final file = fixtures.golden(
    'library_views.json',
    override: 'LIBRARY_GOLDEN',
  );
  final golden = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
  final library = insideFolder(file.parent.path, golden['db'] as String);
  late LibraryRepository repo;

  setUpAll(() async {
    repo = await LibraryRepository.open(library);
  });
  tearDownAll(() => repo.close());

  test('albums, every sort', () async {
    for (final MapEntry(:key, :value) in (golden['albums'] as Map).entries) {
      final rows = await repo.allAlbums(key as String);
      expect([for (final a in rows) _album(a)], value, reason: key);
    }
  });

  test('artists, every sort', () async {
    for (final MapEntry(:key, :value) in (golden['artists'] as Map).entries) {
      final rows = await repo.allArtists(key as String);
      expect([for (final a in rows) _artist(a)], value, reason: key);
    }
  });

  test('genres, every sort', () async {
    for (final MapEntry(:key, :value) in (golden['genres'] as Map).entries) {
      final rows = await repo.allGenres(key as String);
      expect(
        [
          for (final g in rows)
            [g.name, g.artistCount, g.albumCount, g.trackCount],
        ],
        value,
        reason: key,
      );
    }
  });

  test('genre expansions: artists, their albums, the play queue', () async {
    for (final MapEntry(key: genre as String, :value)
        in (golden['by_genre'] as Map).entries) {
      final g = value as Map<String, dynamic>;
      final artists = await repo.artistsByGenre(genre);
      expect(
        [for (final a in artists) _artist(a)],
        g['artists'],
        reason: genre,
      );
      for (final MapEntry(key: artist as String, value: albums)
          in (g['albums'] as Map).entries) {
        final rows = await repo.albumsByArtist(artist, genre: genre);
        expect(
          [for (final a in rows) _album(a)],
          albums,
          reason: '$genre / $artist',
        );
      }
      final tracks = await repo.tracksByGenre(genre);
      expect([for (final t in tracks) t.path], g['tracks'], reason: genre);
    }
  });

  test('artist expansions', () async {
    for (final MapEntry(key: artist as String, value: albums)
        in (golden['by_artist'] as Map).entries) {
      final rows = await repo.albumsByArtist(artist);
      expect([for (final a in rows) _album(a)], albums, reason: artist);
    }
  });

  test('album expansions', () async {
    for (final a in golden['by_album'] as List) {
      final tracks = await repo.tracksByAlbum(
        a['album'] as String?,
        a['artist'] as String?,
      );
      expect([for (final t in tracks) t.path], a['tracks'], reason: '$a');
    }
  });

  test('Search landing queries', () async {
    final landing = golden['landing'] as Map<String, dynamic>?;
    if (landing == null) {
      markTestSkipped('export predates the landing queries');
      return;
    }
    for (final MapEntry(:key, :value) in landing.entries) {
      expect(await landingRows(repo, int.parse(key)), value, reason: key);
    }
  });
}
