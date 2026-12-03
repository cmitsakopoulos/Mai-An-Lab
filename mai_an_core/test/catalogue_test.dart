import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Database db;
  late Catalogue cat;
  late int phone, mac;

  setUp(() {
    db = sqlite3.openInMemory();
    cat = Catalogue(db, random: Random(1));
    phone = cat.ensureLocation(uid: 'p1', kind: 'phone', name: 'Pixel');
    mac = cat.ensureLocation(
      uid: 'm1',
      kind: 'folder',
      name: 'Music',
      root: '/Music',
    );
  });
  tearDown(() => db.close());

  const song = {'title': 'Halo', 'artist': 'Beyoncé', 'album': 'I Am…'};

  test('schema is idempotent and the first location is the master', () {
    Catalogue.ensureSchema(db);
    Catalogue(db);
    final locs = cat.locations();
    expect(locs, hasLength(2));
    expect(locs[0]['is_master'], 1);
    expect(locs[1]['is_master'], 0);
    // Seen again: renamed, not duplicated.
    expect(
      cat.ensureLocation(uid: 'p1', kind: 'phone', name: 'Pixel 9'),
      phone,
    );
    expect(cat.locations().first['name'], 'Pixel 9');
  });

  test('uids are 32 hex characters and unique', () {
    final a = cat.newUid(), b = cat.newUid();
    expect(a, matches(RegExp(r'^[0-9a-f]{32}$')));
    expect(a, isNot(b));
  });

  test('fold ignores case, accents, punctuation and features', () {
    expect(Catalogue.fold('Beyoncé'), Catalogue.fold('BEYONCE'));
    expect(Catalogue.fold('Halo (feat. Someone)'), 'halo');
    expect(Catalogue.fold('Halo ft. Someone'), 'halo');
    expect(Catalogue.fold("Don't Stop"), 'don t stop');
    expect(Catalogue.matchKey(null, null), '');
  });

  group('addFile', () {
    test('a first file makes a song whose tags are current', () {
      final r = cat.addFile(
        mac,
        '/Music/halo.flac',
        tags: {...song, 'track_no': '3/12'},
        facts: const FileFacts(codec: 'flac', duration: 261.0),
      );
      expect(r.outcome, 'new-song');
      final s = cat.song(r.songId)!;
      expect(s['title'], 'Halo');
      expect(s['track_no'], 3);
      expect(s['meta_rev'], 1);
      expect(s['duration'], 261.0);
      expect(cat.staleCount(), 0);
    });

    test('a second copy with the same tags and length joins the song', () {
      final a = cat.addFile(
        mac,
        '/Music/halo.flac',
        tags: song,
        facts: const FileFacts(duration: 261.0),
      );
      final b = cat.addFile(
        phone,
        '/sdcard/halo.m4a',
        tags: {'title': 'HALO', 'artist': 'Beyonce', 'album': 'I Am…'},
        facts: const FileFacts(codec: 'aac', duration: 261.9),
      );
      expect(b.songId, a.songId);
      // Its tags differ in case: proposals. The copy is behind, but waits
      // for them to be settled before it's rewritten.
      expect(b.outcome, 'proposed');
      expect(cat.files(a.songId), hasLength(2));
      expect(cat.staleCount(locationId: phone), 0);
      cat.rejectProposal(cat.openProposals().first['id'] as int);
      expect(cat.staleCount(locationId: phone), 0); // one still open
      for (final p in cat.openProposals()) {
        cat.rejectProposal(p['id'] as int);
      }
      expect(cat.staleCount(locationId: phone), 1);
      expect(cat.staleCount(locationId: mac), 0);
    });

    test('an identical second copy matches without proposals', () {
      final a = cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(duration: 200),
      );
      final b = cat.addFile(
        phone,
        '/a.m4a',
        tags: song,
        facts: const FileFacts(duration: 200.5),
      );
      expect(b.outcome, 'matched');
      expect(b.songId, a.songId);
      expect(cat.openProposals(), isEmpty);
    });

    test('a copy that knows more proposes filling the gap', () {
      final a = cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(duration: 200),
      );
      cat.addFile(
        phone,
        '/a.m4a',
        tags: {...song, 'composer': 'Ryan Tedder'},
        facts: const FileFacts(duration: 200),
      );
      final p = cat.openProposals(songId: a.songId);
      expect(p, hasLength(1));
      expect(p.first['field'], 'composer');
      expect(p.first['value'], 'Ryan Tedder');
      // Nothing changes until it's accepted.
      expect(cat.song(a.songId)!['composer'], isNull);
    });

    test('same ISRC matches even with other tags', () {
      final a = cat.addFile(
        mac,
        '/a.flac',
        tags: {...song, 'isrc': 'USSM10804554'},
        facts: const FileFacts(duration: 261),
      );
      final b = cat.addFile(
        phone,
        '/x.m4a',
        tags: {'title': 'Track 1', 'isrc': 'USSM10804554'},
        facts: const FileFacts(duration: 262),
      );
      expect(b.songId, a.songId);
    });

    test('same fingerprint matches with no tags at all', () {
      final a = cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(duration: 261, fingerprint: 'fp1'),
      );
      final b = cat.addFile(
        phone,
        '/unknown.mp3',
        facts: const FileFacts(duration: 261, fingerprint: 'fp1'),
      );
      expect(b.songId, a.songId);
      expect(b.outcome, 'matched');
    });

    test('a live version (other length) is a new song plus a review', () {
      final a = cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(duration: 261),
      );
      final b = cat.addFile(
        mac,
        '/live.flac',
        tags: {...song, 'album': 'Live'},
        facts: const FileFacts(duration: 264),
      );
      expect(b.songId, isNot(a.songId));
      expect(b.outcome, 'review');
      final r = cat.openReviews();
      expect(r, hasLength(1));
      expect(r.first['song_id'], a.songId);
      expect(r.first['file_id'], b.fileId);
    });

    test('a much longer take is simply another song', () {
      cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(duration: 261),
      );
      final b = cat.addFile(
        mac,
        '/extended.flac',
        tags: song,
        facts: const FileFacts(duration: 400),
      );
      expect(b.outcome, 'new-song');
      expect(cat.openReviews(), isEmpty);
    });

    test('untagged files never match each other by tags', () {
      final a = cat.addFile(
        mac,
        '/1.mp3',
        facts: const FileFacts(duration: 100),
      );
      final b = cat.addFile(
        mac,
        '/2.mp3',
        facts: const FileFacts(duration: 100),
      );
      expect(b.songId, isNot(a.songId));
      expect(b.outcome, 'new-song');
    });

    test('seeing the same file again is known, and refreshes facts', () {
      final a = cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(size: 10),
      );
      final b = cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(size: 12),
      );
      expect(b.outcome, 'known');
      expect(b.fileId, a.fileId);
      expect(cat.files(a.songId).single['size'], 12);
    });

    test('a tag changed by another program becomes a proposal', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      final b = cat.addFile(mac, '/a.flac', tags: {...song, 'genre': 'Pop'});
      expect(b.outcome, 'proposed');
      expect(cat.song(a.songId)!['genre'], isNull);
      // Seen again: still one proposal.
      cat.addFile(mac, '/a.flac', tags: {...song, 'genre': 'Pop'});
      expect(cat.openProposals(), hasLength(1));
    });

    test('an emptied tag never proposes clearing the song', () {
      cat.addFile(mac, '/a.flac', tags: {...song, 'genre': 'Pop'});
      final b = cat.addFile(mac, '/a.flac', tags: {...song, 'genre': ''});
      expect(b.outcome, 'known');
    });

    test('a stale file says nothing new', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      cat.editSong(a.songId, {'title': 'Halo (Remix)'}, author: 'mac');
      final b = cat.addFile(mac, '/a.flac', tags: song);
      expect(b.outcome, 'stale');
      expect(cat.openProposals(), isEmpty);
    });
  });

  group('editSong and history', () {
    test('an edit raises meta_rev, records a revision and stales files', () {
      const f = FileFacts(duration: 200);
      final a = cat.addFile(mac, '/a.flac', tags: song, facts: f);
      cat.addFile(phone, '/a.m4a', tags: song, facts: f);
      cat.markWritten(cat.files(a.songId)[1]['id'] as int, 1);
      expect(cat.staleCount(), 0);
      final rev = cat.editSong(a.songId, {
        'genre': 'Pop',
        'title': 'Halo',
      }, author: 'phone');
      expect(rev, 2);
      expect(cat.staleCount(), 2);
      final h = cat.history(a.songId);
      expect(h, hasLength(1));
      expect(h.first['author'], 'phone');
      expect(h.first['changes'], {
        'genre': [null, 'Pop'],
      });
      for (final f in cat.staleFiles()) {
        cat.markWritten(f['id'] as int, f['meta_rev'] as int);
      }
      expect(cat.staleCount(), 0);
    });

    test('no change is no revision', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      expect(cat.editSong(a.songId, {'title': ' Halo '}, author: 'mac'), 1);
      expect(cat.history(a.songId), isEmpty);
    });

    test('unknown fields are refused', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      expect(
        () => cat.editSong(a.songId, {'path': 'x'}, author: 'mac'),
        throwsArgumentError,
      );
    });

    test('renaming the artist updates the match key', () {
      final a = cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(duration: 100),
      );
      cat.editSong(a.songId, {'artist': 'Beyoncé Knowles'}, author: 'mac');
      final b = cat.addFile(
        phone,
        '/b.m4a',
        tags: {...song, 'artist': 'Beyonce Knowles'},
        facts: const FileFacts(duration: 100),
      );
      expect(b.songId, a.songId);
    });

    test('markWritten never moves backwards', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      cat.editSong(a.songId, {'genre': 'Pop'}, author: 'mac');
      cat.markWritten(a.fileId, 2);
      cat.markWritten(a.fileId, 1);
      expect(cat.files(a.songId).single['written_rev'], 2);
    });
  });

  group('revert', () {
    test('undoes a revision as a new one', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      cat.editSong(a.songId, {'title': 'Halo!', 'genre': 'Pop'}, author: 'mac');
      final r = cat.revert(a.songId, 2);
      expect(r.rev, 3);
      expect(r.skipped, isEmpty);
      final s = cat.song(a.songId)!;
      expect(s['title'], 'Halo');
      expect(s['genre'], isNull);
      expect(cat.history(a.songId).first['author'], 'undo');
    });

    test('leaves fields changed since alone', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      cat.editSong(a.songId, {'title': 'Halo!', 'genre': 'Pop'}, author: 'mac');
      cat.editSong(a.songId, {'genre': 'R&B'}, author: 'phone');
      final r = cat.revert(a.songId, 2);
      expect(r.skipped, ['genre']);
      final s = cat.song(a.songId)!;
      expect(s['title'], 'Halo');
      expect(s['genre'], 'R&B');
    });

    test('an unknown revision throws', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      expect(() => cat.revert(a.songId, 9), throwsStateError);
    });
  });

  group('proposals', () {
    test('accepting edits the song and stales every copy', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      cat.addFile(mac, '/a.flac', tags: {...song, 'year': '2008'});
      final p = cat.openProposals().single;
      final rev = cat.acceptProposal(p['id'] as int);
      expect(rev, 2);
      expect(cat.song(a.songId)!['year'], '2008');
      expect(cat.openProposals(), isEmpty);
      expect(cat.history(a.songId).first['author'], 'review (file-tags)');
    });

    test('rejecting rewrites the file it came from', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      cat.addFile(mac, '/a.flac', tags: {...song, 'year': '2008'});
      cat.rejectProposal(cat.openProposals().single['id'] as int);
      expect(cat.song(a.songId)!['year'], isNull);
      expect(cat.staleFiles().single['id'], a.fileId);
      expect(() => cat.rejectProposal(1), throwsStateError);
    });

    test('an edit of the same field supersedes the proposal', () {
      final a = cat.addFile(mac, '/a.flac', tags: song);
      cat.addFile(mac, '/a.flac', tags: {...song, 'year': '2008'});
      cat.editSong(a.songId, {'year': '2009'}, author: 'mac');
      expect(cat.openProposals(), isEmpty);
    });
  });

  group('merge', () {
    test('moves files and plays, fills gaps, and closes the review', () {
      final a = cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(duration: 261),
      );
      final b = cat.addFile(
        mac,
        '/b.flac',
        tags: {...song, 'album': 'Other', 'composer': 'Tedder'},
        facts: const FileFacts(duration: 264),
      );
      expect(b.outcome, 'review');
      cat.recordPlay(a.songId, at: 10, event: 'completed');
      cat.recordPlay(b.songId, at: 10, event: 'completed');
      cat.recordPlay(b.songId, at: 20, event: 'completed');
      cat.mergeSongs(a.songId, b.songId, author: 'mac');
      expect(cat.song(b.songId), isNull);
      expect(cat.files(a.songId), hasLength(2));
      expect(cat.song(a.songId)!['composer'], 'Tedder');
      expect(cat.openReviews(), isEmpty);
      final plays = db.select('SELECT * FROM plays');
      expect(plays, hasLength(2));
      expect(plays.every((p) => p['song_id'] == a.songId), isTrue);
      // Every copy is rewritten from the kept song.
      expect(cat.staleCount(), 2);
      // The merge is in the history but can't be undone field by field.
      final h = cat.history(a.songId);
      expect(h.first['changes'], contains('merged'));
      final r = cat.revert(a.songId, h.first['rev'] as int);
      expect(r.skipped, ['merged']);
    });

    test('keepApart closes the review only', () {
      cat.addFile(
        mac,
        '/a.flac',
        tags: song,
        facts: const FileFacts(duration: 261),
      );
      cat.addFile(
        mac,
        '/b.flac',
        tags: {...song, 'album': 'Live'},
        facts: const FileFacts(duration: 264),
      );
      cat.keepApart(cat.openReviews().single['id'] as int);
      expect(cat.openReviews(), isEmpty);
      expect(cat.summary()['songs'], 2);
    });
  });

  test('recordPlay ignores repeats', () {
    final a = cat.addFile(mac, '/a.flac', tags: song);
    for (var i = 0; i < 3; i++) {
      cat.recordPlay(
        a.songId,
        at: 5,
        event: 'completed',
        seconds: 200,
        source: 'you',
        device: 'p1',
      );
    }
    expect(db.select('SELECT * FROM plays'), hasLength(1));
  });

  test('removeFile closes its review and summary counts', () {
    cat.addFile(
      mac,
      '/a.flac',
      tags: song,
      facts: const FileFacts(duration: 261),
    );
    final b = cat.addFile(
      mac,
      '/b.flac',
      tags: {...song, 'album': 'Live'},
      facts: const FileFacts(duration: 264),
    );
    expect(cat.summary(), containsPair('reviews', 1));
    cat.removeFile(b.fileId);
    expect(cat.summary(), {
      'songs': 2,
      'files': 1,
      'stale': 0,
      'proposals': 0,
      'reviews': 0,
      'locations': 2,
    });
  });

  test('a failed edit rolls back completely', () {
    final a = cat.addFile(mac, '/a.flac', tags: song);
    db.execute('''CREATE TRIGGER boom BEFORE INSERT ON song_revisions
      BEGIN SELECT RAISE(ABORT, 'boom'); END''');
    expect(
      () => cat.editSong(a.songId, {'genre': 'Pop'}, author: 'mac'),
      throwsA(isA<SqliteException>()),
    );
    final s = cat.song(a.songId)!;
    expect(s['genre'], isNull);
    expect(s['meta_rev'], 1);
  });

  group('mirror', () {
    test('a device\'s songs and files are copied as it reports them', () {
      final id = cat.mirrorSong(
        'u1',
        {...song, 'genre': 'Pop', 'lyrics': 'x'},
        owner: 'p1',
        metaRev: 4,
        duration: 261,
        keep: {'lyrics'},
      );
      var s = cat.song(id)!;
      expect(s['uid'], 'u1');
      expect(s['meta_rev'], 4);
      expect(s['owner'], 'p1');
      expect(s['lyrics'], isNull); // kept as it was: never sent
      expect(s['match_key'], Catalogue.matchKey('Beyoncé', 'Halo'));
      final f = cat.mirrorFile(
        phone,
        '/m/halo.m4a',
        id,
        facts: const FileFacts(codec: 'AAC', bitrate: 256),
        added: 10,
      );
      expect(cat.files(id).single['origin'], 'mirror');
      // Its files are the device's to rewrite, never stale here.
      expect(cat.staleCount(), 0);

      // A later report replaces fields: one cleared, one changed.
      expect(
        cat.mirrorSong(
          'u1',
          {'title': 'Halo', 'artist': 'Beyonce', 'album': 'I Am…'},
          owner: 'p1',
          metaRev: 5,
        ),
        id,
      );
      s = cat.song(id)!;
      expect(s['genre'], isNull);
      expect(s['artist'], 'Beyonce');
      expect(s['duration'], 261);
      expect(cat.history(id), isEmpty); // the device keeps the history
      expect(cat.mirrorFile(phone, '/m/halo.m4a', id), f);
    });

    test('a local copy matches a mirrored song', () {
      final id = cat.mirrorSong(
        'u1',
        song,
        owner: 'p1',
        metaRev: 1,
        duration: 261,
      );
      cat.mirrorFile(phone, '/m/halo.m4a', id);
      final r = cat.addFile(
        mac,
        '/Music/halo.flac',
        tags: song,
        facts: const FileFacts(duration: 261.5),
      );
      expect(r.outcome, 'matched');
      expect(r.songId, id);
    });

    test('forgetting and pruning drop only that device\'s songs', () {
      final a = cat.mirrorSong('a', song, owner: 'p1', metaRev: 1);
      final b = cat.mirrorSong(
        'b',
        {'title': 'Sweet Dreams', 'artist': 'Beyoncé'},
        owner: 'p1',
        metaRev: 1,
      );
      final c = cat.mirrorSong(
        'c',
        {'title': 'If I Were a Boy', 'artist': 'Beyoncé'},
        owner: 'p1',
        metaRev: 1,
      );
      cat.mirrorFile(phone, '/m/a', a);
      cat.mirrorFile(phone, '/m/b', b);
      cat.mirrorFile(phone, '/m/c', c);
      cat.recordPlay(a, at: 1, event: 'completed', device: 'p1');
      // The Mac holds a copy of b; its own song d has no file left.
      cat.mirrorFile(mac, '/Music/b', b);
      final d = cat.addFile(mac, '/Music/d', tags: {'title': 'D'}).songId;
      cat.removePath(mac, '/Music/d');

      expect(cat.forgetSong('a', phone), isTrue);
      expect(cat.song(a), isNull);
      expect(db.select('SELECT * FROM plays'), isEmpty);
      // Not the phone's: left alone.
      expect(cat.forgetSong(cat.song(d)!['uid'] as String, phone), isFalse);
      expect(cat.song(d), isNotNull);

      // A full listing without b and c: c goes; b stays, now the Mac's.
      final r = cat.pruneMirror(phone, paths: {}, uids: {});
      expect(r, (files: 2, songs: 1));
      expect(cat.song(c), isNull);
      expect(cat.song(b)!['owner'], isNull);
      expect(cat.song(d), isNotNull);
      expect(cat.files(b).single['path'], '/Music/b');
    });

    test('an older database gains the owner column', () {
      final old = sqlite3.openInMemory();
      Catalogue.ensureSchema(old);
      old.execute('ALTER TABLE songs DROP COLUMN owner'); // as 2.2 made it
      Catalogue.ensureSchema(old);
      expect(
        old.select('PRAGMA table_info(songs)').map((c) => c['name']),
        contains('owner'),
      );
      old.close();
    });
  });
}
