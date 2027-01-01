import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import 'sync_harness.dart';

/// 5.3: which songs a drive or a phone holds, and what may be cleaned up
/// when a computer has more than one drive.
void main() {
  late Dev a;
  late int drive;
  setUp(() {
    a = Dev('a');
    drive = a.cat.ensureLocation(
      uid: 'loc-drive',
      kind: 'drive',
      name: 'One Touch',
    );
  });
  tearDown(() => a.close());

  int onDrive(String uid, String path, {String codec = 'flac'}) => a.cat
      .addFile(
        drive,
        path,
        songUid: uid,
        facts: FileFacts(codec: codec, duration: 200),
      )
      .fileId;
  int fileAt(int loc) =>
      a.db.select('SELECT id FROM files WHERE location_id = ?', [
            loc,
          ]).single['id']
          as int;

  test(
    'a rule is kept and sent whole; what it does not know brings nothing',
    () {
      final r = KeepRule(
        from: KeepFrom.same,
        of: KeepRule.place('loc-drive'),
        playlists: const {'p2', 'p1'},
        format: FormatProfile.opus192,
      );
      expect(KeepRule.fromJson(r.toJson()), r);
      expect(r.copyWith(from: KeepFrom.all).of, isNull);
      for (final bad in [
        null,
        {'from': 'everything'},
        {'from': 'same'},
        {'from': 'same', 'of': 'x'},
      ]) {
        expect(KeepRule.fromJson(bad).idle, isTrue, reason: '$bad');
      }
    },
  );

  test('songs chosen, in a playlist as it is now, or of another drive', () {
    final ids = [
      for (var i = 1; i < 5; i++) a.addSong('/m/$i.flac', {'title': 'Song $i'}),
    ];
    final u = [for (final id in ids) a.uidOf(id)];
    onDrive(u[2], '3.flac');
    a.db.execute(
      "INSERT INTO playlists (uid, name, created) VALUES ('pl', 'Mix', 1)",
    );
    void put(int song, double at) => a.db.execute(
      'INSERT INTO playlist_entries (uid, playlist_id, song_id, position) '
      'VALUES (?, 1, ?, ?)',
      ['e$song', ids[song], at],
    );
    put(1, 1);
    Set<String>? of(KeepRule r) => songsOfRule(a.cat, r, marked: [u[0]]);
    const lists = KeepRule(playlists: {'pl'});
    expect(of(const KeepRule()), {u[0]});
    expect(of(lists), {u[0], u[1]});
    put(3, 2);
    expect(of(lists), {u[0], u[1], u[3]});
    expect(of(KeepRule(from: KeepFrom.same, of: KeepRule.place('loc-drive'))), {
      u[0],
      u[2],
    });
    expect(
      of(KeepRule(from: KeepFrom.same, of: KeepRule.device(a.uid))),
      u.toSet(),
    );
    expect(of(const KeepRule(from: KeepFrom.all)), isNull);
  });

  test('another connected drive counts as elsewhere; its small copy never '
      'lets a lossless file go', () {
    final id = a.addSong('/m/x.flac', {'title': 'X'});
    final own = fileAt(a.loc), sha = 'ab' * 32;
    a.cat.setFileHash(own, sha);
    final there = onDrive(a.uidOf(id), 'x.flac');
    a.cat.setFileHash(there, sha);

    bool safe({Set<int> drives = const {}}) =>
        copiesElsewhere(a.cat, id, sha, device: a.uid, drives: drives).safe;
    List<int> order({Set<int> drives = const {}}) => [
      for (final f in freeUpOrder(
        a.cat,
        device: a.uid,
        at: {a.loc},
        drives: drives,
      ))
        f.fileId,
    ];
    // Away: not counted.
    expect(safe(), isFalse);
    expect(order(), isEmpty);
    expect(safe(drives: {drive}), isTrue);
    expect(order(drives: {drive}), [own]);
    expect(
      copiesElsewhere(a.cat, id, sha, device: a.uid, drives: {drive}).same,
      ['One Touch'],
    );

    a.db.execute("UPDATE files SET codec = 'OPUS', sha256 = ? WHERE id = ?", [
      'cd' * 32,
      there,
    ]);
    expect(safe(drives: {drive}), isFalse);
    expect(order(drives: {drive}), isEmpty);

    // The other way round, the copy Mai An made goes; a file of the same
    // kind it didn't make stays.
    CopiesElsewhere small({required bool made}) => copiesElsewhere(
      a.cat,
      id,
      'cd' * 32,
      device: a.uid,
      drives: {a.loc},
      lossless: false,
      made: made,
    );
    expect(small(made: true).source, ['Music of a']);
    expect(small(made: true).safe, isTrue);
    expect(small(made: false).safe, isFalse);
    expect(CopiesElsewhere.fromJson(small(made: true).toJson()).safe, isTrue);
  });
}
