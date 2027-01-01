import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/song_match.dart';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

class _Shop implements PictureSource {
  var asked = 0;
  @override
  String get name => 'shop';
  @override
  Future<List<PictureOffer>> pictures(String name) async => const [];
  @override
  Future<List<PictureOffer>> covers(String album, String artist) async {
    asked++;
    return [
      PictureOffer(
        'https://cdn.dzcdn.net/a/1000x1000-x.jpg',
        album,
        by: artist,
      ),
    ];
  }
}

void main() {
  test('the library first, also when its list comes later', () async {
    final shop = _Shop();
    final covers = AlbumCovers(
      own: () async => const [(title: 'Animals', by: 'Pink Floyd', art: 'aa')],
      mayAsk: () async => true,
      source: () => shop,
    );
    expect(await covers.find('Pink Floyd', 'Animals'), (art: 'aa', url: null));
    expect(shop.asked, 0);
    expect(
      (await covers.find('Pink Floyd', 'Meddle'))?.url,
      contains('/250x250-'),
    );
    expect(await covers.find('', 'Meddle'), isNull);
  });

  test('a library that can not be read is asked again', () async {
    var broken = true;
    final covers = AlbumCovers(
      own: () => broken
          ? throw StateError('busy')
          : const [(title: 'Animals', by: 'Pink Floyd', art: 'aa')],
      mayAsk: () => false,
      source: _Shop.new,
    );
    expect(await covers.find('Pink Floyd', 'Animals'), isNull);
    broken = false;
    expect((await covers.find('Pink Floyd', 'Animals'))?.art, 'aa');
  });

  test('only covers whose small copy is here, where those are shown', () {
    final cat = Catalogue(sqlite3.openInMemory());
    addTearDown(cat.db.close);
    final e = Entities(cat.db);
    for (final (title, art, thumb) in [
      ('Animals', 'aa', 'x'),
      ('Meddle', 'bb', null),
    ]) {
      cat.db.execute(
        "INSERT INTO artwork (hash, type, size, thumb) "
        "VALUES (?, 'image/jpeg', 1, ?)",
        [art, thumb],
      );
      cat.db.execute('UPDATE albums SET artwork = ? WHERE id = ?', [
        art,
        e.album(e.artist('Pink Floyd'), title),
      ]);
    }
    expect(coveredAlbums(cat.db), hasLength(2));
    expect(coveredAlbums(cat.db, small: true).single.title, 'Animals');
  });
}
