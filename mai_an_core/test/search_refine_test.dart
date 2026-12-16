import 'dart:convert';

import 'package:mai_an_core/search_refine.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:test/test.dart';

/// 5.2 R3: the shared sort and filters, on plain JSON-safe maps (what the
/// Companion and a host get), with no engine objects.
Map<String, Object?> file(
  String name, {
  String user = 'u',
  int? br,
  int? depth,
  int? rate,
  bool free = true,
  int queue = 0,
  int speed = 0,
  int size = 1,
}) {
  final ext = name.substring(name.lastIndexOf('.') + 1);
  final q = AudioQuality.fromExtension(
    ext,
    bitRate: br,
    bitDepth: depth,
    sampleRate: rate,
  );
  return {
    'source': 'soulseek',
    'media_type': 'track',
    'id': '$user|$name',
    'ui_title': name,
    'filename': name,
    'username': user,
    'size': size,
    'lossless': q.lossless,
    'free_slot': free,
    'queue_length': queue,
    'upload_speed': speed,
    'quality': q.toJson(),
  };
}

void main() {
  test('works on maps that went through JSON', () {
    final rows = [
      file('a.mp3', br: 192),
      file('b.flac', depth: 24, rate: 96000),
      file('c.mp3', br: 320),
      file('d.flac', depth: 16, rate: 44100),
    ];
    final wire = [
      for (final r in rows) jsonDecode(jsonEncode(r)) as Map<String, Object?>,
    ];
    final sorted = const SearchRefine(sort: SearchSort.quality).apply(wire);
    expect(
      [for (final r in sorted) r['filename']],
      ['b.flac', 'd.flac', 'c.mp3', 'a.mp3'],
    );
    final floor = const SearchRefine(minBitrate: 256).apply(wire);
    expect(
      [for (final r in floor) r['filename']],
      ['b.flac', 'c.mp3', 'd.flac'],
    );
  });

  test('without a quality map the file name decides the format', () {
    final m = {
      'source': 'soulseek',
      'media_type': 'track',
      'filename': r'x\y.m4a',
    };
    expect(SearchRefine.fileQuality(m)!.extension, 'm4a');
    expect(
      const SearchRefine(formats: {SoulseekFormat.aac}).fileMatches(m),
      isTrue,
    );
    expect(
      const SearchRefine(minBitrate: 192).fileMatches(m),
      isFalse,
      reason: 'unknown bitrate fails a floor',
    );
    expect(SearchRefine.fileQuality(const {'media_type': 'album'}), isNull);
  });

  test('folders sort by their best file', () {
    final folders = [
      {
        'media_type': 'album',
        'id': 'a',
        'best_quality': [1, 0, 0, -320],
      },
      {
        'media_type': 'album',
        'id': 'b',
        'best_quality': [0, -16, -44100, 0],
      },
      {'media_type': 'album', 'id': 'c', 'lossless': false},
    ];
    final out = const SearchRefine(sort: SearchSort.quality).apply(folders);
    expect([for (final f in out) f['id']], ['b', 'a', 'c']);
  });

  test('text filter folds case and accents; owned and slot filters', () {
    final rows = [
      {...file('x.flac', user: 'Björk'), 'is_in_library': true},
      file('y.flac', user: 'sigur', free: false),
    ];
    expect(const SearchRefine(text: 'BJORK').apply(rows).length, 1);
    expect(
      const SearchRefine(hideOwned: true).apply(rows).single['username'],
      'sigur',
    );
    expect(
      const SearchRefine(freeSlotOnly: true).apply(rows).single['username'],
      'Björk',
    );
  });

  test('queue sort: free slot, then short queue, then speed', () {
    final rows = [
      file('a.flac', user: 'q5', free: false, queue: 5),
      file('b.flac', user: 'fast', speed: 900),
      file('c.flac', user: 'slow', speed: 100),
      file('d.flac', user: 'q1', free: false, queue: 1),
    ];
    final out = const SearchRefine(sort: SearchSort.queue).apply(rows);
    expect([for (final r in out) r['username']], ['fast', 'slow', 'q1', 'q5']);
  });

  test('saved settings round-trip without the text', () {
    const r = SearchRefine(
      sort: SearchSort.size,
      text: 'once',
      formats: {SoulseekFormat.flac},
      minBitrate: 256,
    );
    final back = SearchRefine.fromJson(
      jsonDecode(jsonEncode(r.toJson())),
      source: 'soulseek',
    );
    expect(back.sort, SearchSort.size);
    expect(back.text, '');
    expect(back.formats, {SoulseekFormat.flac});
    expect(back.minBitrate, 256);
    expect(
      SearchRefine.fromJson({'sort': 'size'}, source: 'qobuz').sort,
      SearchSort.relevance,
      reason: 'a Soulseek-only sort is dropped for Qobuz',
    );
  });

  test('filterCount counts non-default sort and cleared resets sort', () {
    expect(SearchRefine.none.filterCount, 0);
    const sorted = SearchRefine(sort: SearchSort.newest);
    expect(sorted.filterCount, 1);
    const both = SearchRefine(
      sort: SearchSort.quality,
      losslessOnly: true,
      text: 'flac',
    );
    expect(both.filterCount, 3);
    expect(both.cleared(), same(SearchRefine.none));
    expect(both.cleared().sort, SearchSort.relevance);
    expect(both.cleared().filterCount, 0);
  });
}
