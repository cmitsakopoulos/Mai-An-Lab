import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/search/search_cards.dart';
import 'package:mai_an_lab/search/search_result_adapter.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';
import 'package:mai_an_lab/soulseek/soulseek_results.dart';

/// 5.2 R1: the maps Search draws today read into [SearchResult] and back
/// unchanged, so readers can move over one file at a time.
void main() {
  SoulseekResultSet soulseek() => SoulseekResultSet()
    ..add(
      const SoulseekResponse(
        username: 'alice',
        hasFreeUploadSlot: true,
        uploadSpeed: 1200000,
        queueLength: 0,
        files: [
          SoulseekFile(
            filename: r'@@music\Sine\Tones\01 - Blue.flac',
            size: 22334455,
            bitDepth: 24,
            sampleRate: 96000,
            lengthSeconds: 241,
          ),
          SoulseekFile(
            filename: r'@@music\Sine\Tones\02 - Red.mp3',
            size: 9000000,
            bitRate: 320,
          ),
        ],
      ),
    )
    ..add(
      const SoulseekResponse(
        username: 'bob',
        hasFreeUploadSlot: false,
        uploadSpeed: 300000,
        queueLength: 14,
        files: [
          SoulseekFile(
            filename: r'@@music\Sine\Tones\01 - Blue.mp3',
            size: 5000000,
            bitRate: 245,
            isVbr: true,
          ),
        ],
      ),
    );

  test('Soulseek track and folder maps round-trip unchanged', () {
    final set = soulseek();
    for (final m in [...set.tracks, ...set.albums]) {
      final back = readResult(m).toMap();
      expect(back, equals(m));
      expect(back.keys.toList(), m.keys.toList());
      expect(identical(back['slsk_file'], m['slsk_file']), isTrue);
    }
  });

  test('the live Soulseek file fills in the typed quality', () {
    final set = soulseek();
    final flac = set.tracks.firstWhere(
      (t) => '${t['filename']}'.endsWith('flac'),
    );
    final r = readResult(flac);
    expect(r.quality.label, 'FLAC 24/96');
    expect(r.quality.hiRes, isTrue);
    expect(r.peer!.username, 'alice');
    expect(r.peer!.freeSlot, isTrue);
    expect(r.size, 22334455);
    final vbr = set.tracks.firstWhere((t) => t['username'] == 'bob');
    expect(readResult(vbr).quality.label, 'MP3 245 VBR');
  });

  test('folder results carry the peer and the file count', () {
    final folders = soulseek().albums;
    final alice = readResult(
      folders.firstWhere((f) => f['username'] == 'alice'),
    );
    expect(alice.kind, SearchKind.album);
    expect(alice.numTracks, 2);
    expect(alice.folder, r'@@music\Sine\Tones');
    expect(alice.lossless, isTrue);
  });

  test('migrated readers give what they gave before', () {
    final t = soulseek().tracks.first;
    expect(resultFormat(t), isIn(['FLAC', 'MP3']));
    expect(resultFormat({'source': 'qobuz', 'filename': 'x.flac'}), isNull);
    expect(resultFormat({'source': 'soulseek', 'filename': 'noext'}), isNull);
    final own = ownershipFromResult({
      'media_type': 'album',
      'is_in_library': true,
      'owned_tracks': 3,
      'num_tracks': 10,
    });
    expect(own.mediaType, 'album');
    expect(own.isInLibrary, isTrue);
    expect(own.ownedTracks, 3);
    expect(own.numTracks, 10);
    expect(ownershipFromResult(const {}).mediaType, 'track');
  });
}
