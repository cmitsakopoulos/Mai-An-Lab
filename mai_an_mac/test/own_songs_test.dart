// Songs no phone has a file of (5.3): the computer analyses them and looks up
// their lyrics, as a phone does for its own.
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/features.dart';
import '../src/home.dart';
import '../src/own_songs.dart';

const _wire = <String, Object?>{
  'bpm': 120.0,
  'energy': .5,
  'key_index': 3,
  'timbre_b64': 'AAAA',
  'features_version': featuresVersion,
};

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late Catalogue cat;
  late int here, there, far;
  late List<String> analysed;
  late List<int> asked;
  var on = true;

  setUp(() {
    on = true;
    analysed = [];
    asked = [];
    tmp = Directory.systemTemp.createTempSync('own_songs_');
    home = MaiAnHome('${tmp.path}/home');
    cat = home.catalogue;
    final self = home.sync.deviceUid;
    int song(int loc, String name) {
      cat.addFile(
        loc,
        '$name.flac',
        tags: {'title': name, 'artist': 'Ann', 'album': 'Days'},
        facts: const FileFacts(codec: 'flac', duration: 200),
      );
      return cat.db.select('SELECT id FROM songs WHERE title = ?', [
            name,
          ]).first['id']
          as int;
    }

    Directory('${tmp.path}/music').createSync();
    File('${tmp.path}/music/Here.flac').writeAsStringSync('x');
    final music = cat.ensureLocation(
      uid: 'l',
      kind: 'folder',
      name: 'Music',
      root: '${tmp.path}/music',
    );
    final drive = cat.ensureLocation(
      uid: 'd',
      kind: 'drive',
      name: 'Drive',
      root: '${tmp.path}/away',
    );
    final phone = cat.ensureLocation(uid: 'p', kind: 'phone', name: 'Phone');
    cat.db.execute('UPDATE locations SET device = ? WHERE id != ?', [
      self,
      phone,
    ]);
    cat.db.execute("UPDATE locations SET device = 'pixel' WHERE id = ?", [
      phone,
    ]);
    here = song(music, 'Here');
    far = song(drive, 'Far'); // its drive isn't connected
    there = song(phone, 'There');
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  OwnSongs own({
    Map<String, Object?>? features = _wire,
    bool offline = false,
    void Function(int)? onDone,
  }) {
    final o = OwnSongs(
      () => cat,
      self: () => home.sync.deviceUid,
      allowed: () => on,
      analyse: (p) async {
        analysed.add(p);
        return features;
      },
      lyrics: (id) async {
        asked.add(id);
        if (offline) throw const LyricsLookupError('offline');
        storeLyrics(cat.db, id, SongLyrics.fromText('La', source: 'lrclib'));
      },
      onDone: onDone,
      pause: Duration.zero,
    );
    addTearDown(o.close);
    return o;
  }

  List<int> have() => [
    for (final r in cat.db.select('SELECT song_id FROM song_features'))
      r['song_id'] as int,
  ];

  test('analysed and looked up once; the phone sees to its own', () async {
    final done = <int>[];
    final o = own(onDone: done.add);
    expect(await o.run(), 2);
    expect(analysed, ['${tmp.path}/music/Here.flac']);
    expect(have(), [here]);
    expect(asked, unorderedEquals([here, far]));
    expect(asked, isNot(contains(there)));
    expect(done, [2]);
    final r = cat.db.select('SELECT * FROM song_features').first;
    expect((r['bpm'], r['codec'], r['version']), (120.0, 'flac', 5));
    // Sync carries it.
    expect(
      cat.db.select("SELECT 1 FROM sync_log WHERE entity = 'features'"),
      hasLength(1),
    );

    expect(await o.run(), 0);
    expect(analysed, hasLength(1));
    expect(asked, hasLength(2));
    expect(done, [2]);
  });

  test('nothing while it is switched off', () async {
    on = false;
    expect(await own().run(), 0);
    expect(analysed, isEmpty);
    expect(asked, isEmpty);
  });

  test(
    'a file that cannot be analysed is left; offline, lyrics wait',
    () async {
      final o = own(features: null, offline: true);
      expect(await o.run(), 0);
      expect(await o.run(), 0);
      expect(analysed, hasLength(1));
      expect(asked, hasLength(2), reason: 'one ask in each pass');
      expect(have(), isEmpty);
    },
  );
}
