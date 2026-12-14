import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_results.dart';

void main() {
  test('ownership follows individual files as more of the folder arrives', () {
    final results = SoulseekResultSet();
    void add(String title) => results.add(SoulseekResponse(
      username: 'peer',
      files: [SoulseekFile(filename: 'Artist/Album/$title.flac', size: 1024)],
      hasFreeUploadSlot: true,
      queueLength: 0,
      uploadSpeed: 100,
    ));
    add('01 - One');
    results.markOwned({('one','artist'), ('two','another artist')});
    expect(results.albums.single['is_in_library'], isTrue);
    add('02 - Two');
    expect(results.albums.single['is_in_library'], isFalse);
    expect(results.albums.single['owned_tracks'], 1);
    final files = results.filesOf(results.albums.single);
    expect(files.map((f) => f['is_in_library']), [true, false]);
  });
}
