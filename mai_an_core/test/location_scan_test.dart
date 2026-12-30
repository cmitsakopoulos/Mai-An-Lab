// Mac locations (Library 4.0 step 2.6): a folder or drive scanned with the
// core tag reader, copies matched to songs by tags, length and audio
// fingerprint, unsure ones left for review.
import 'dart:io';
import 'dart:typed_data';
import 'dart:math';

import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String root;
  late Database db;
  late Catalogue cat;
  late int loc;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('locscan');
    root = '${tmp.path}/Music';
    Directory(root).createSync();
    db = sqlite3.openInMemory();
    cat = Catalogue(db, random: Random(3));
    loc = cat.ensureLocation(
      uid: 'mac-music',
      kind: 'folder',
      name: 'Music',
      root: root,
    );
  });
  tearDown(() {
    db.close();
    tmp.deleteSync(recursive: true);
  });

  /// A real file at [rel] (from a fixture by extension) tagged as given.
  Future<String> file(
    String rel, {
    String title = 'Hyperballad',
    String artist = 'Björk',
    String album = 'Post',
    String? genre,
  }) async {
    final ext = rel.substring(rel.lastIndexOf('.') + 1);
    final p = '$root/$rel';
    File(p).parent.createSync(recursive: true);
    File('test/fixtures/tagged.$ext').copySync(p);
    await tagFile(
      p,
      TrackMetadata(
        id: p,
        title: title,
        artist: artist,
        album: AlbumMetadata(
          id: 'a',
          album: album,
          artist: artist,
          year: '1995',
          tracktotal: 11,
          disctotal: 1,
          genres: [?genre],
        ),
        tracknumber: 4,
        discnumber: 1,
      ),
    );
    return p;
  }

  List<Map<String, Object?>> q(String sql) => [
    for (final r in db.select(sql)) {...r},
  ];

  test(
    'a folder scan makes songs; a copy in another format joins its song',
    () async {
      await file('Björk/Post/04 Hyperballad.flac');
      await file('Björk/Post/04 Hyperballad.m4a');
      await file('.Trash/old.flac');
      File('$root/Björk/Post/cover.jpg').writeAsStringSync('not audio');
      final r = scanLocation(cat, loc);
      expect(r.read, 2);
      expect(r.outcomes['new-song'], 1);
      expect(r.outcomes['matched'] ?? r.outcomes['proposed'], 1);
      final files = q('SELECT path, codec, song_id FROM files ORDER BY path');
      expect(files.map((f) => f['path']), [
        'Björk/Post/04 Hyperballad.flac',
        'Björk/Post/04 Hyperballad.m4a',
      ]);
      expect(files.map((f) => f['codec']), ['FLAC', 'M4A']);
      expect(files[0]['song_id'], files[1]['song_id']);
      final s = q('SELECT * FROM songs').single;
      expect(s['title'], 'Hyperballad');
      expect(s['track_no'], 4);
      expect(cat.locations().single['online'], 1);
      expect(
        pathAt(root, files[0]['path'] as String),
        '$root/${files[0]['path']}',
      );
    },
  );

  test('a rescan reads only what changed; a deleted file leaves', () async {
    final flac = await file('a.flac');
    final m4a = await file('b.m4a', title: 'Isobel');
    scanLocation(cat, loc);
    var r = scanLocation(cat, loc);
    expect((r.read, r.unchanged, r.removed), (0, 2, 0));

    // Another program retags the FLAC: a proposal, not a fork.
    await file('a.flac', genre: 'Trip hop');
    File(flac).setLastModifiedSync(DateTime(2030));
    File(m4a).deleteSync();
    r = scanLocation(cat, loc);
    expect(r.outcomes, {'proposed': 1});
    expect(r.removed, 1);
    expect(cat.openProposals().single['value'], 'Trip hop');
    // Isobel's song stays (its plays would too).
    expect(q('SELECT * FROM songs'), hasLength(2));
    expect(q('SELECT * FROM files'), hasLength(1));
  });

  test('FLAC in an M4A once taken for AAC is read again, once', () async {
    await file('aac.m4a', title: 'Isobel');
    File('test/fixtures/fragmented_flac.m4a').copySync('$root/flac.m4a');
    scanLocation(cat, loc);
    List<Object?> flac() => q(
      "SELECT codec, bit_depth, sample_rate FROM files WHERE path = 'flac.m4a'",
    ).single.values.toList();
    expect(flac(), ['FLAC', 24, 44100]);
    final song = q("SELECT song_id FROM files WHERE path = 'flac.m4a'").single;
    expect(scanLocation(cat, loc).unchanged, 2);

    // As an older version listed it.
    db.execute(
      "UPDATE files SET codec = 'M4A', bitrate = NULL, bit_depth = NULL, "
      "duration = 0, "
      "sample_rate = NULL WHERE path = 'flac.m4a'",
    );
    var r = scanLocation(cat, loc);
    expect((r.read, r.unchanged), (1, 1), reason: 'the AAC is left alone');
    expect(flac(), ['FLAC', 24, 44100]);
    expect(q("SELECT song_id FROM files WHERE path = 'flac.m4a'").single, song);
    r = scanLocation(cat, loc);
    expect((r.read, r.unchanged), (0, 2));
  });

  test('an unplugged drive is offline and keeps its files', () async {
    await file('a.flac');
    scanLocation(cat, loc);
    Directory(root).renameSync('${tmp.path}/elsewhere');
    final r = scanLocation(cat, loc);
    expect(r.offline, isTrue);
    expect(q('SELECT * FROM files'), hasLength(1));
    expect(cat.locations().single['online'], 0);
  });

  test('a drive that left its folder behind, empty, keeps its files', () async {
    final a = await file('a.flac');
    await file('b.flac', title: 'Isobel');
    scanLocation(cat, loc);
    File(a).renameSync('${tmp.path}/a.flac');
    File('$root/b.flac').deleteSync();
    expect(scanLocation(cat, loc, away: () => true).offline, isTrue);
    expect(q('SELECT * FROM files'), hasLength(2));
    expect(cat.locations().single['online'], 0);

    // One of its files is there: the drive is too, whatever is said.
    File('${tmp.path}/a.flac').renameSync(a);
    final r = scanLocation(cat, loc, away: () => true);
    expect((r.offline, r.removed), (false, 1));
    expect(cat.locations().single['online'], 1);

    // Emptied by hand: the files go.
    File(a).deleteSync();
    expect(scanLocation(cat, loc, away: () => false).removed, 1);
  });

  test('a folder that can\'t be read keeps its files', () async {
    await file('Post/a.flac');
    await file('Post 2/b.flac', title: 'Isobel');
    await file('c.flac', title: 'Army of Me');
    scanLocation(cat, loc);
    File('$root/Post 2/b.flac').deleteSync();
    void mode(String m, String path) => Process.runSync('chmod', [m, path]);
    mode('000', '$root/Post');
    addTearDown(() => mode('755', '$root/Post'));
    if (_readable('$root/Post')) return; // root reads everything
    final r = scanLocation(cat, loc);
    expect((r.offline, r.removed), (false, 1));
    expect(q('SELECT path FROM files ORDER BY path').map((f) => f['path']), [
      'Post/a.flac',
      'c.flac',
    ]);
    mode('000', root);
    final all = scanLocation(cat, loc);
    mode('755', root);
    expect((all.offline, all.removed), (true, 0));
  });

  test('a cancelled scan keeps what it read and removes nothing', () async {
    await file('a.flac');
    await file('b.flac', title: 'Isobel');
    scanLocation(cat, loc);
    File('$root/b.flac').deleteSync();
    await file('c.flac', title: 'Possibly Maybe');
    var n = 0;
    final r = scanLocation(cat, loc, cancelled: () => n++ >= 1);
    expect(r.removed, 0);
    expect(q('SELECT path FROM files ORDER BY path').map((f) => f['path']), [
      'a.flac',
      'b.flac',
    ]);
  });

  test('an untitled file is named after itself; junk is skipped', () async {
    // A WAV with no tags: a second of silence.
    final pcm = 8000 * 2;
    final b = BytesBuilder()
      ..add('RIFF'.codeUnits)
      ..add(_u32(36 + pcm))
      ..add('WAVEfmt '.codeUnits)
      ..add(_u32(16))
      ..add([1, 0, 1, 0]) // PCM, mono
      ..add(_u32(8000))
      ..add(_u32(16000))
      ..add([2, 0, 16, 0])
      ..add('data'.codeUnits)
      ..add(_u32(pcm))
      ..add(List.filled(pcm, 0));
    File('$root/Untitled 3.wav').writeAsBytesSync(b.toBytes());
    File('$root/broken.mp3').writeAsStringSync('not an mp3 at all');
    final r = scanLocation(cat, loc);
    expect(r.outcomes['unreadable'], 1);
    expect(q('SELECT title FROM songs').single['title'], 'Untitled 3');
  });

  group('fingerprints', () {
    final rand = Random(7);
    final base = List.generate(240, (_) => rand.nextInt(1 << 32));
    // The same audio through another encoder: a few bits off, shifted.
    final reencoded = [
      for (var i = 2; i < base.length; i++) base[i] ^ (1 << rand.nextInt(32)),
    ];
    final unrelated = List.generate(240, (_) => rand.nextInt(1 << 32));

    test('similarity: same audio high, unrelated audio near half', () {
      final a = encodeFingerprint(base);
      expect(fingerprintSimilarity(a, a), 1.0);
      expect(
        fingerprintSimilarity(a, encodeFingerprint(reencoded)),
        greaterThan(kSameRecording),
      );
      expect(
        fingerprintSimilarity(a, encodeFingerprint(unrelated)),
        lessThan(kOtherRecording),
      );
      // Opaque ones only match themselves.
      expect(fingerprintSimilarity('x', 'x'), 1.0);
      expect(fingerprintSimilarity('x', a), 0.0);
      expect(decodeFingerprint(a), base);
    });

    test('the same audio under other tags joins the song', () async {
      await file('a.flac');
      await file('b.m4a', title: 'Track 04', artist: 'Unknown');
      final fps = {
        'a.flac': encodeFingerprint(base),
        'b.m4a': encodeFingerprint(reencoded),
      };
      final r = scanLocation(
        cat,
        loc,
        fingerprint: (p) => fps[p.substring(root.length + 1)],
      );
      expect(r.outcomes['new-song'], 1);
      expect(r.outcomes['proposed'], 1); // its tags differ: proposals
      expect(q('SELECT DISTINCT song_id FROM files'), hasLength(1));
    });

    test(
      'other audio under the same tags is another song, no review',
      () async {
        await file('studio.flac');
        await file('live.m4a');
        final fps = {
          'studio.flac': encodeFingerprint(base),
          'live.m4a': encodeFingerprint(unrelated),
        };
        final r = scanLocation(
          cat,
          loc,
          fingerprint: (p) => fps[p.substring(root.length + 1)],
        );
        expect(r.outcomes, {'new-song': 2});
        expect(cat.openReviews(), isEmpty);
      },
    );

    test('same tags, audio only partly alike: a review', () async {
      await file('a.flac');
      await file('b.m4a');
      // Half the words differ: between the two thresholds.
      final half = [
        for (var i = 0; i < base.length; i++) i.isEven ? base[i] : unrelated[i],
      ];
      final fps = {
        'a.flac': encodeFingerprint(base),
        'b.m4a': encodeFingerprint(half),
      };
      final r = scanLocation(
        cat,
        loc,
        fingerprint: (p) => fps[p.substring(root.length + 1)],
      );
      expect(r.outcomes, {'new-song': 1, 'review': 1});
      expect(cat.openReviews().single['reason'], 'same tags, audio differs');
    });
  });
}

List<int> _u32(int v) =>
    (ByteData(4)..setUint32(0, v, Endian.little)).buffer.asUint8List();

bool _readable(String dir) {
  try {
    Directory(dir).listSync();
    return true;
  } on FileSystemException {
    return false;
  }
}
