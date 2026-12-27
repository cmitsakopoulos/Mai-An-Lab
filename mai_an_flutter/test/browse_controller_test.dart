import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/song_match.dart' show EditKind;
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/browse_controller.dart';
import 'package:mai_an_lab/library/library_controller.dart';
import 'package:mai_an_lab/library/smart_playlists.dart';
import 'package:mai_an_lab/library/track_query.dart';
import 'package:sqlite3/sqlite3.dart';

import 'fixtures.dart';

/// Until the rows are read, however long the database takes.
Future<void> settled(BrowseController b) async {
  await pumpEventQueue();
  for (var i = 0; b.loading && i < 500; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  await pumpEventQueue();
}

void main() {
  late Directory dir;
  late String path;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_browse');
    path = '${dir.path}/library.db';
    final db = sqlite3.open(path);
    createLibrarySchema(db);
    db.execute('''
      INSERT INTO artists (id, name, album_count, track_count) VALUES
        (1, 'Björk', 1, 1), (2, 'Radiohead', 2, 3);
      INSERT INTO albums (id, artist_id, title, genre, genre_bucket, track_count) VALUES
        (1, 1, 'Post', 'Electronic', 'Electronic,Pop', 1),
        (2, 2, 'OK Computer', 'Alternative Rock', 'Alt,Rock', 2),
        (3, 2, 'Kid A', 'Electronic', 'Electronic', 1);
      INSERT INTO tracks (id, album_id, title, track_num, path, added_date) VALUES
        (1, 1, 'Army of Me', 1, '/m/1', 100),
        (2, 2, 'Airbag', 1, '/m/2', 300),
        (3, 2, 'Let Down', 5, '/m/3', 200),
        (4, 3, 'Idioteque', 8, '/m/4', 50);
    ''');
    db.close();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Future<(LibraryController, BrowseController)> loaded(LibraryView v) async {
    final lib = LibraryController(() => LibraryRepository.open(path));
    final b = BrowseController(lib, views: LibraryView.values);
    await lib.load();
    b.setView(v);
    await settled(b);
    return (lib, b);
  }

  List<String> labels(BrowseController b) => [
    for (final n in b.rows)
      switch (n) {
        GenreNode(:final genre) => 'g:${genre.name}',
        ArtistNode(:final artist) => '${'  ' * n.depth}a:${artist.name}',
        AlbumNode(:final album) => '${'  ' * n.depth}al:${album.title}',
        TrackNode(:final track) => '${'  ' * n.depth}t:${track.title}',
        PlaylistNode(:final playlist) => 'p:${playlist.name}',
      },
  ];

  test('config: bar order, defaults, initial view', () {
    expect(LibraryView.fromConfig(const LibraryTabs().visible), [
      LibraryView.playlists,
      LibraryView.genres,
      LibraryView.artists,
      LibraryView.tracks,
    ]);
    final all = LibraryTabs.fromToml({
      'show_albums': 'yes',
      'show_tracks': false,
      'show_network': true,
      'pill_style': 'Unified',
    });
    expect(all.visible, ['playlists', 'genres', 'artists', 'albums']);
    // The retired Unified style falls back to Harmonised.
    expect(all.categoryStyle, CategoryStyle.harmonised);
    final views = LibraryView.fromConfig(all.visible);
    expect(views, [
      LibraryView.playlists,
      LibraryView.genres,
      LibraryView.artists,
      LibraryView.albums,
    ]);
    // library.py: tracks, then albums, artists, genres, playlists.
    expect(LibraryView.initial(views), LibraryView.albums);
    expect(LibraryView.initial([LibraryView.playlists]), LibraryView.playlists);
    expect(LibraryView.fromConfig(['network']), [LibraryView.tracks]);
  });

  test(
    'albums follow the tracks sort; newest album first by default',
    () async {
      final (lib, b) = await loaded(LibraryView.albums);
      expect(labels(b), ['al:OK Computer', 'al:Post', 'al:Kid A']);
      lib.setSort(LibrarySort.album);
      await settled(b);
      expect(labels(b), ['al:Kid A', 'al:OK Computer', 'al:Post']);
      expect((b.shown, b.total), (3, 3));
      b.dispose();
      lib.dispose();
    },
  );

  test('genres open onto artists, albums in that genre, tracks', () async {
    final (lib, b) = await loaded(LibraryView.genres);
    expect(labels(b), ['g:Alt', 'g:Electronic', 'g:Pop', 'g:Rock']);
    final electronic = b.rows[1];
    await b.toggle(electronic);
    expect(labels(b), [
      'g:Alt',
      'g:Electronic',
      '  a:Björk',
      '  a:Radiohead',
      'g:Pop',
      'g:Rock', //
    ]);
    // Under a genre, an artist shows only that genre's albums.
    await b.toggle(b.rows[3]);
    expect(labels(b).sublist(3, 5), ['  a:Radiohead', '    al:Kid A']);
    await b.toggle(b.rows[4]);
    expect(labels(b)[5], '      t:Idioteque');
    final t = b.rows[5] as TrackNode;
    expect(t.context.map((t) => t.title), ['Idioteque']);
    // Closing the genre closes everything under it.
    await b.toggle(electronic);
    await b.toggle(electronic);
    expect(labels(b).sublist(1, 4), [
      'g:Electronic',
      '  a:Björk',
      '  a:Radiohead',
    ]);
    b.dispose();
    lib.dispose();
  });

  test('the lines above a row: past it to the next, or ending at it', () async {
    final (_, b) = await loaded(LibraryView.genres);
    BrowseNode row(String label) =>
        b.rows.firstWhere((n) => labels(b)[b.rows.indexOf(n)].trim() == label);
    // Each level, outermost first: true when its line goes on below.
    List<bool> goesOn(String label) => [
      for (final (_, :goesOn) in b.above(row(label))) goesOn,
    ];
    while (true) {
      final shut = b.rows
          .where((n) => n is! TrackNode && !b.isExpanded(n))
          .firstOrNull;
      if (shut == null) break;
      await b.toggle(shut);
      expect(b.hasRows(shut), isTrue);
    }
    for (final (i, n) in b.rows.indexed) {
      final above = b.above(n);
      expect(above, hasLength(n.depth));
      for (final (level, (parent, goesOn: on)) in above.indexed) {
        expect(parent.depth, level);
        expect(n.key, startsWith('${parent.key}/'));
        // It goes on when another row of the same parent comes further down.
        final more = b.rows
            .skip(i + 1)
            .any(
              (r) => r.depth == level + 1 && r.key.startsWith('${parent.key}/'),
            );
        expect(on, more, reason: '${labels(b)[i]} at $level');
      }
    }
    expect(goesOn(labels(b).first), isEmpty);
    // What closes keeps its lines until it is gone.
    final genre = b.rows.first, child = b.rows[1];
    await b.toggle(genre);
    expect(b.above(child), hasLength(1));
  });

  test('album tracks in disc order; a search collapses the tree', () async {
    final (lib, b) = await loaded(LibraryView.artists);
    expect(labels(b), ['a:Björk', 'a:Radiohead']);
    await b.toggle(b.rows[1]);
    await b.toggle(b.rows[2]); // Kid A (title order)
    await b.toggle(b.rows[4]); // OK Computer
    expect(labels(b), [
      'a:Björk', 'a:Radiohead', '  al:Kid A', '    t:Idioteque', //
      '  al:OK Computer', '    t:Airbag', '    t:Let Down',
    ]);
    lib.setQuery('radio');
    await settled(b);
    expect(labels(b), ['a:Radiohead']);
    b.dispose();
    lib.dispose();
  });

  test('artist and album search match through their tracks', () async {
    final (lib, b) = await loaded(LibraryView.artists);
    lib.setQuery('idiot');
    await settled(b);
    expect(labels(b), ['a:Radiohead']);
    expect(b.closestMatch, isFalse);
    b.setView(LibraryView.albums);
    await settled(b);
    expect(labels(b), ['al:Kid A']);
    lib.setQuery('bjork');
    await settled(b);
    expect(labels(b), ['al:Post']);
    lib.setQuery('Komputer');
    await settled(b);
    expect(b.closestMatch, isTrue);
    expect(labels(b).first, 'al:OK Computer');
    b.dispose();
    lib.dispose();
  });

  test('genre sort by tracks, ties by name; genre play queue', () async {
    final (lib, b) = await loaded(LibraryView.genres);
    b.setGenreSort(GenreSort.tracks);
    await settled(b);
    expect(labels(b), ['g:Alt', 'g:Electronic', 'g:Rock', 'g:Pop']);
    final tracks = await b.genreTracks('Electronic');
    expect(tracks.map((t) => t.title), ['Army of Me', 'Idioteque']);
    b.dispose();
    lib.dispose();
  });

  test(
    'playlists: create, add, reorder, sort, remove, undo, rename, delete',
    () async {
      withoutCredits(path);
      final lib = LibraryController(
        () => LibraryRepository.open(path, writable: true),
      );
      final b = BrowseController(lib, views: LibraryView.values);
      await lib.load();
      b.setView(LibraryView.playlists);
      await settled(b);
      expect(labels(b), isEmpty);
      expect(b.total, 0);

      var (id, err) = await b.createPlaylist('  Mix ', paths: ['/m/2', '/m/1']);
      expect(err, isNull);
      expect(labels(b), ['p:Mix']);
      final (_, clash) = await b.createPlaylist('MIX');
      expect(clash, 'UNIQUE constraint failed: playlists.name');

      // A playlist row doesn't open inline: it has its own page.
      await b.toggle(b.rows.first);
      expect(labels(b), ['p:Mix']);

      final rev = b.playlistRevision;
      expect(await b.addToPlaylist(id!, ['/m/4', '/m/2']), isNull);
      expect(b.playlistRevision, greaterThan(rev));
      Future<List<String>> paths() async => [
        for (final t in await b.playlistTracks(id)) t.path,
      ];
      expect(await paths(), ['/m/2', '/m/1', '/m/4']);
      final row = (b.rows.first as PlaylistNode).playlist;
      expect(row.present, 3);
      expect(b.covers[id]!.map((t) => t.path), ['/m/2', '/m/1', '/m/4']);

      expect(await b.reorderPlaylist(id, ['/m/4', '/m/2', '/m/1']), isNull);
      expect(await paths(), ['/m/4', '/m/2', '/m/1']);

      expect(await b.sortPlaylist(id, PlaylistOrder.title), isNull);
      expect(await paths(), ['/m/2', '/m/1', '/m/4']); // Airbag, Army, Idio
      expect(await b.sortPlaylist(id, PlaylistOrder.added), isNull);
      expect(await paths(), ['/m/2', '/m/1', '/m/4']); // 300, 100, 50
      expect(await b.sortPlaylist(id, PlaylistOrder.reverse), isNull);
      expect(await paths(), ['/m/4', '/m/1', '/m/2']);

      // Remove two, then undo puts them back where they were.
      final before = await paths();
      expect(await b.removeManyFromPlaylist(id, ['/m/4', '/m/2']), isNull);
      expect(await paths(), ['/m/1']);
      expect(await b.restoreToPlaylist(id, ['/m/4', '/m/2'], before), isNull);
      expect(await paths(), before);

      // A row from before the library knew songs, for a file that is gone
      // (adoption keeps these apart): counted as missing, listed apart, kept
      // by reorders, removed on request.
      final repo = lib.repository!;
      await repo.debugExecute([
        (
          "INSERT INTO playlist_missing (playlist_id, path, position) "
              "VALUES (?, '/gone/x.flac', 99)",
          [id],
        ),
      ]);
      expect(await b.missingPaths(id), ['/gone/x.flac']);
      expect(await b.reorderPlaylist(id, ['/m/2', '/m/1', '/m/4']), isNull);
      expect(await b.missingPaths(id), ['/gone/x.flac']);
      final listed = (await b.playlist(id))!;
      expect((listed.trackCount, listed.present, listed.missing), (4, 3, 1));
      expect(await b.removeMissing(id), isNull);
      expect(await b.missingPaths(id), isEmpty);

      // Duplicate: a plain copy under a free name.
      final (copy, copyName, dupErr) = await b.duplicatePlaylist(listed);
      expect(dupErr, isNull);
      expect(copyName, 'Mix copy');
      expect([
        for (final t in await b.playlistTracks(copy!)) t.path,
      ], await paths());
      expect(labels(b).toSet(), {'p:Mix', 'p:Mix copy'});
      expect(await b.deletePlaylist(copy), isNull);

      for (final p in ['/m/4', '/m/2', '/m/1']) {
        expect(await b.removeFromPlaylist(id, p), isNull);
      }
      expect((b.rows.first as PlaylistNode).playlist.present, 0);

      final r = lib.repository!;
      final list = (await r.readEdit(EditKind.playlist, id: id))!;
      expect((list['name'], list['songs']), ('Mix', 0));
      expect(
        await r.applyEdit(EditKind.playlist, '${list['uid']}', {
          'name': 'Road',
          'color': '#FF5555',
        }),
        isTrue,
      );
      await b.playlistEdited();
      expect(labels(b).first, 'p:Road');
      expect((b.rows.first as PlaylistNode).playlist.color, '#FF5555');

      lib.setQuery('rod');
      await settled(b);
      expect(labels(b), ['p:Road']); // closest match
      expect(b.closestMatch, isTrue);
      lib.setQuery('');
      await settled(b);

      expect(await b.deletePlaylist(id), isNull);
      expect(labels(b), isEmpty);
      b.dispose();
      lib.dispose();
    },
  );

  test('smart playlists: live rules refill, plain again on request', () async {
    withoutCredits(path);
    final lib = LibraryController(
      () => LibraryRepository.open(path, writable: true),
    );
    final b = BrowseController(lib, views: LibraryView.values);
    await lib.load();
    b.setView(LibraryView.playlists);
    await settled(b);

    const rule = SmartRule(kind: SmartKind.recentlyAdded, size: 2);
    final (id, err) = await b.createSmart('New', rule);
    expect(err, isNull);
    Future<List<String>> paths() async => [
      for (final t in await b.playlistTracks(id!)) t.path,
    ];
    expect(await paths(), ['/m/2', '/m/3']);
    var p = (await b.playlist(id!))!;
    expect(SmartRule.decode(p.rule)?.kind, SmartKind.recentlyAdded);

    // A newer track arrives: the next refresh picks it up.
    await lib.repository!.insertTracksBatch([
      const ScannedTrack(
        title: 'Hyperballad',
        artist: 'Björk',
        album: 'Post',
        path: '/m/5',
        format: 'FLAC',
        addedDate: 400,
      ),
    ], const {});
    await b.refreshIfLive(p);
    expect(await paths(), ['/m/5', '/m/2']);

    // Resized and saved.
    expect(
      await b.refreshSmart(id, rule.copyWith(size: 3), save: true),
      isNull,
    );
    expect(await paths(), ['/m/5', '/m/2', '/m/3']);
    p = (await b.playlist(id))!;
    expect(SmartRule.decode(p.rule)?.size, 3);

    // Never played: none have counts yet; newest first.
    final (np, _) = await b.createSmart(
      'Unheard',
      const SmartRule(kind: SmartKind.neverPlayed, size: 10),
    );
    expect((await b.playlistTracks(np!)).length, 5);

    // A walk without analysed songs can't start.
    final (w, walkErr) = await b.createSmart(
      'Walk',
      const SmartRule(kind: SmartKind.walk, seed: '/m/1'),
    );
    expect(w, isNull);
    expect(walkErr, isNotNull);

    expect(await b.makePlain(id), isNull);
    p = (await b.playlist(id))!;
    expect(p.rule, isNull);
    expect(await paths(), ['/m/5', '/m/2', '/m/3']);
    b.dispose();
    lib.dispose();
  });

  test('smart rules round-trip and tolerate junk', () {
    const r = SmartRule(
      kind: SmartKind.walk,
      size: 50,
      seed: '/m/1',
      seedLabel: 'Army of Me · Björk',
      focused: true,
    );
    final back = SmartRule.decode(r.encode())!;
    expect(
      (back.kind, back.size, back.seed, back.seedLabel, back.focused),
      (SmartKind.walk, 50, '/m/1', 'Army of Me · Björk', true),
    );
    expect(back.live, isFalse);
    expect(back.suggestedName, 'Walk from Army of Me');
    expect(SmartRule.decode('{"kind":"nope"}'), isNull);
    expect(SmartRule.decode('not json'), isNull);
    expect(SmartRule.decode(null), isNull);
  });
}
