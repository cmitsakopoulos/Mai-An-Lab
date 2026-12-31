import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import '../src/search_covers.dart';

class _Shop implements PictureSource {
  final asked = <String>[];
  bool away = false;

  @override
  String get name => 'shop';
  @override
  Future<List<PictureOffer>> pictures(String name) async => const [];
  @override
  Future<List<PictureOffer>> covers(String album, String artist) async {
    asked.add('$artist/$album');
    if (away) throw const SourceUnavailable('away');
    return const [
      PictureOffer(
        'https://cdn.dzcdn.net/a/1000x1000-x.jpg',
        'Animals',
        by: 'Someone Else',
      ),
      PictureOffer(
        'https://cdn.dzcdn.net/b/1000x1000-x.jpg',
        'Animals (2018 Remix)',
        by: 'Pink Floyd',
      ),
      PictureOffer(
        'https://cdn.dzcdn.net/c/1000x1000-x.jpg',
        'Animals (Deluxe Edition)',
        by: 'Pink Floyd',
      ),
    ];
  }
}

void main() {
  late Catalogue cat;
  late _Shop shop;
  var may = true;
  late SearchCovers covers;
  setUp(() {
    cat = Catalogue(sqlite3.openInMemory());
    addTearDown(cat.db.close);
    shop = _Shop();
    may = true;
    covers = SearchCovers(
      cat,
      mayAsk: () => may,
      version: '0',
      source: () => shop,
    );
  });

  test('the right album by the right artist, asked for once', () async {
    const id = 'Pink Floyd\nAnimals', other = 'Pink Floyd\nMeddle';
    final both = await Future.wait([
      covers.find([id, other]),
      covers.find([id]),
    ]);
    expect(both.first[id], contains(Uri.encodeQueryComponent('/c/250x250-')));
    expect(both.first[other], isNull);
    expect(both.last[id], both.first[id]);
    expect(shop.asked, ['Pink Floyd/Animals', 'Pink Floyd/Meddle']);
  });

  test(
    'asks nobody when details may not be looked up, or a name is missing',
    () async {
      may = false;
      expect(await covers.find(['Pink Floyd\nAnimals']), {
        'Pink Floyd\nAnimals': null,
      });
      may = true;
      expect(await covers.find(['\nAnimals', 'x']), {
        '\nAnimals': null,
        'x': null,
      });
      expect(shop.asked, isEmpty);
    },
  );

  test('one out of reach is asked again later', () async {
    const id = 'Pink Floyd\nAnimals';
    shop.away = true;
    expect((await covers.find([id]))[id], isNull);
    shop.away = false;
    expect((await covers.find([id]))[id], isNotNull);
  });

  test("the library's own cover comes first and asks nobody", () async {
    final db = cat.db;
    void album(String by, String title, String art) {
      db.execute(
        "INSERT INTO artwork (hash, type, size) VALUES (?, 'image/jpeg', 1)",
        [art],
      );
      final e = Entities(db);
      final id = e.album(e.artist(by), title);
      db.execute('UPDATE albums SET artwork = ? WHERE id = ?', [art, id]);
    }

    album('Pink Floyd', 'Animals (Deluxe Edition)', 'aabbccee');
    album('Pink Floyd', 'Animals', 'aabbccdd');
    album(r'A$AP Rocky', r'LIVE.LOVE.A$AP', 'aabbccff');
    album('Migos', 'Culture III (Deluxe)', 'aabbcc00');
    const not = 'Moby\nAnimals';
    const want = {
      'Pink Floyd\nAnimals': 'aabbccdd',
      'Pink Floyd\nAnimals (Deluxe Edition)': 'aabbccee',
      'A\$AP Rocky\nLIVE.LOVE.A\$AP': 'aabbccff',
      'Migos\nCulture III': 'aabbcc00',
    };
    final got = await covers.find([...want.keys, not]);
    for (final MapEntry(key: id, value: art) in want.entries) {
      expect(got[id], '/api/now/art?key=$art', reason: id);
    }
    expect(got[not], isNull);
    expect(shop.asked, ['Moby/Animals']);
  });
}
