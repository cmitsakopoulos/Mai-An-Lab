import 'dart:convert';

import 'package:mai_an_core/search_result.dart';
import 'package:test/test.dart';

/// A live object a producer keeps in the map (the phone's `slsk_file`).
class _Live {
  const _Live(this.name);
  final String name;
}

// Shapes copied from the producers: streamrip_search.dart (Qobuz/Deezer),
// soulseek_results.dart (Soulseek), plus what the controller adds.
Map<String, Object?> qobuzTrack() => {
  'id': 123456,
  'name': 'Blue Frequency',
  'artist': 'Sine Ensemble',
  'source': 'qobuz',
  'media_type': 'track',
  'url': 'https://www.qobuz.com/track/123456',
  'year': '2012',
  'album': 'Tones',
  'image': 'https://img/1.jpg',
  'num_tracks': 0,
  'ui_title': 'Blue Frequency',
  'ui_subtitle': 'Sine Ensemble',
  'ui_detail': 'Tones  •  2012  •  TRACK',
  'ui_source_color': '#FF9F0A',
  'is_in_library': true,
  'owned_tracks': 1,
};

Map<String, Object?> deezerArtist() => {
  'id': '77',
  'name': 'Sine Ensemble',
  'artist': '',
  'source': 'deezer',
  'media_type': 'artist',
  'url': 'https://www.deezer.com/artist/77',
  'year': 'N/A',
  'album': '',
  'image': '',
  'num_tracks': 0,
  'ui_title': 'Sine Ensemble',
  'ui_subtitle': '12 Albums',
  'ui_detail': 'ARTIST',
  'ui_source_color': '#BF5AF2',
  '_media_type': 'artist',
};

Map<String, Object?> loadMore() => {
  'media_type': 'load_more_artist',
  'id': 'more:77:2',
  'source': 'deezer',
  'artist_id': '77',
  'ui_title': 'Load More',
};

Map<String, Object?> soulseekTrack() => {
  'source': 'soulseek',
  'media_type': 'track',
  'id': r'alice|@@music\Sine\Tones\01 - Blue.flac',
  'ui_title': 'Blue',
  'ui_subtitle': 'Sine — Tones',
  'ui_detail': 'FLAC 16/44.1 · 21.3 MB · alice · free slot',
  'artist': 'Sine',
  'name': 'Blue',
  'previewable': false,
  'username': 'alice',
  'filename': r'@@music\Sine\Tones\01 - Blue.flac',
  'size': 22334455,
  'lossless': true,
  'free_slot': true,
  'queue_length': 0,
  'upload_speed': 1200000,
  'slsk_file': const _Live('01 - Blue.flac'),
};

Map<String, Object?> soulseekFolder() => {
  'source': 'soulseek',
  'media_type': 'album',
  'id': r'bob|@@music\Sine\Tones',
  'ui_title': 'Tones',
  'ui_subtitle': 'Sine',
  'name': 'Tones',
  'artist': 'Sine',
  'username': 'bob',
  'folder': r'@@music\Sine\Tones',
  'lossless': false,
  'free_slot': false,
  'queue_length': 14,
  'upload_speed': 300000,
  'peer_label': 'bob · queue 14',
  'num_tracks': 7,
  'size': 70000000,
  'best_quality': [1, -320],
  'ui_detail': '7 files · 66.8 MB · bob · queue 14',
};

void main() {
  group('map adapter round trip', () {
    for (final (name, make) in [
      ('Qobuz track', qobuzTrack),
      ('Deezer artist', deezerArtist),
      ('load more row', loadMore),
      ('Soulseek track', soulseekTrack),
      ('Soulseek folder', soulseekFolder),
    ]) {
      test('$name: toMap(fromMap(m)) is m, keys in order', () {
        final m = make();
        final back = SearchResult.fromMap(m).toMap();
        expect(back, equals(m));
        expect(back.keys.toList(), m.keys.toList());
        // Values keep their types (a Qobuz id is an int, year 'N/A').
        for (final k in m.keys) {
          expect(back[k].runtimeType, m[k].runtimeType, reason: k);
        }
      });
    }
  });

  test('fields are read from Qobuz/Deezer maps', () {
    final r = SearchResult.fromMap(qobuzTrack());
    expect(r.source, 'qobuz');
    expect(r.kind, SearchKind.track);
    expect(r.id, '123456');
    expect(r.title, 'Blue Frequency');
    expect(r.subtitle, 'Sine Ensemble');
    expect(r.album, 'Tones');
    expect(r.year, '2012');
    expect(r.isInLibrary, isTrue);
    expect(r.ownedTracks, 1);
    expect(r.peer, isNull);
    expect(r.isSoulseek, isFalse);
    expect(r.extra, {'ui_source_color': '#FF9F0A'});
  });

  test('fields are read from Soulseek maps', () {
    final t = SearchResult.fromMap(soulseekTrack());
    expect(t.isSoulseek, isTrue);
    expect(
      t.peer,
      const PeerOffer(
        username: 'alice',
        freeSlot: true,
        queueLength: 0,
        uploadSpeed: 1200000,
      ),
    );
    expect(t.quality.extension, 'flac');
    expect(t.lossless, isTrue);
    expect(t.previewable, isFalse);
    expect(t.extra['slsk_file'], isA<_Live>());

    final f = SearchResult.fromMap(soulseekFolder());
    expect(f.kind, SearchKind.album);
    expect(f.numTracks, 7);
    expect(f.folder, r'@@music\Sine\Tones');
    expect(f.peer!.queueLength, 14);
    expect(f.lossless, isFalse);
  });

  test('qualityOf fills details a live file carries', () {
    final r = SearchResult.fromMap(
      soulseekTrack(),
      qualityOf: (_) =>
          AudioQuality.fromExtension('flac', bitDepth: 24, sampleRate: 96000),
    );
    expect(r.quality.label, 'FLAC 24/96');
    expect(r.quality.hiRes, isTrue);
    // The map is still the same map.
    expect(r.toMap(), equals(soulseekTrack()));
  });

  test('copyWith on a read result writes only the changed fields back', () {
    final r = SearchResult.fromMap(qobuzTrack());
    final m = r.copyWith(isInLibrary: false, ownedTracks: 0).toMap();
    expect(m['is_in_library'], isFalse);
    expect(m['owned_tracks'], 0);
    expect(m['id'], 123456, reason: 'untouched value keeps its type');
    expect(m.keys.toList(), qobuzTrack().keys.toList());
  });

  test('an unknown media_type survives', () {
    final m = {'source': 'qobuz', 'media_type': 'label', 'id': 'x'};
    final r = SearchResult.fromMap(m);
    expect(r.kind, SearchKind.other);
    expect(r.toMap(), m);
    expect(r.toJson()['kind'], 'label');
  });

  test('a result built in code gives a map the old readers understand', () {
    const r = SearchResult(
      source: 'soulseek',
      kind: SearchKind.track,
      id: 'u|a\\b.mp3',
      title: 'b',
      filename: 'a\\b.mp3',
      quality: AudioQuality(extension: 'mp3', bitRate: 320),
      peer: PeerOffer(username: 'u', queueLength: 3),
    );
    final m = r.toMap();
    expect(m['media_type'], 'track');
    expect(m['ui_title'], 'b');
    expect(m['username'], 'u');
    expect(m['queue_length'], 3);
    expect(m['free_slot'], isFalse);
    expect(m['lossless'], isFalse);
    expect(m.containsKey('year'), isFalse);
    final again = SearchResult.fromMap(m);
    expect(again.peer, r.peer);
    expect(again.quality.extension, 'mp3');
  });

  group('JSON for jobs and RPC', () {
    test('round trips through jsonEncode', () {
      for (final m in [qobuzTrack(), soulseekTrack(), soulseekFolder()]) {
        final r = SearchResult.fromMap(
          m,
          qualityOf: (m) => m['source'] == 'soulseek' && m['lossless'] == true
              ? AudioQuality.fromExtension(
                  'flac',
                  bitDepth: 16,
                  sampleRate: 44100,
                )
              : null,
        );
        final json = jsonDecode(jsonEncode(r.toJson())) as Map<String, Object?>;
        final back = SearchResult.fromJson(json);
        expect(back.toJson(), r.toJson());
        expect(back.peer, r.peer);
        expect(back.quality, r.quality);
        expect(back.filename, r.filename);
        expect(back.size, r.size);
      }
    });

    test('has no live objects or UI-only keys', () {
      final j = SearchResult.fromMap(soulseekTrack()).toJson();
      expect(() => jsonEncode(j), returnsNormally);
      expect(j.containsKey('slsk_file'), isFalse);
      expect(j['peer'], containsPair('username', 'alice'));
    });
  });

  group('AudioQuality', () {
    test('labels match the Soulseek row labels', () {
      expect(
        AudioQuality.fromExtension(
          'flac',
          bitDepth: 16,
          sampleRate: 44100,
        ).label,
        'FLAC 16/44.1',
      );
      expect(
        AudioQuality.fromExtension('mp3', bitRate: 245, vbr: true).label,
        'MP3 245 VBR',
      );
      expect(AudioQuality.fromExtension('ogg').label, 'OGG');
      expect(AudioQuality.unknown.label, '');
    });

    test('hi-res is lossless above CD only', () {
      expect(
        AudioQuality.fromExtension(
          'flac',
          bitDepth: 16,
          sampleRate: 44100,
        ).hiRes,
        isFalse,
      );
      expect(
        AudioQuality.fromExtension(
          'flac',
          bitDepth: 24,
          sampleRate: 44100,
        ).hiRes,
        isTrue,
      );
      expect(AudioQuality.fromExtension('mp3', bitRate: 320).hiRes, isFalse);
    });
  });
}
