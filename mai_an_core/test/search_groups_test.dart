import 'package:mai_an_core/search_groups.dart';
import 'package:mai_an_core/search_result.dart';
import 'package:test/test.dart';

/// A Soulseek file row as the phone builds it.
Map<String, Object?> file(
  String user,
  String path, {
  required int size,
  int? depth,
  int? rate,
  int? br,
  bool vbr = false,
  bool free = true,
  int queue = 0,
  int speed = 100,
}) {
  final ext = path.substring(path.lastIndexOf('.') + 1);
  return {
    'id': '$user|$path',
    'source': 'soulseek',
    'media_type': 'track',
    'filename': path,
    'size': size,
    'username': user,
    'free_slot': free,
    'queue_length': queue,
    'upload_speed': speed,
    'quality': AudioQuality.fromExtension(
      ext,
      bitDepth: depth,
      sampleRate: rate,
      bitRate: br,
      vbr: vbr,
    ).toJson(),
  };
}

Map<String, Object?> folder(
  String user,
  String path, {
  bool free = true,
  int queue = 0,
  int speed = 100,
}) => {
  'id': '$user|$path',
  'source': 'soulseek',
  'media_type': 'album',
  'folder': path,
  'username': user,
  'free_slot': free,
  'queue_length': queue,
  'upload_speed': speed,
};

void main() {
  group('cleaned names and numbering', () {
    test('track numbers, punctuation, accents and extension go', () {
      expect(
        cleanTrackName(r'@@m\Art\Alb\03 - Blue Frequency.flac'),
        'blue frequency',
      );
      expect(cleanTrackName('03. Blue  Frequency!.mp3'), 'blue frequency');
      expect(cleanTrackName('A1 Björk_Song.flac'), 'bjork song');
    });

    test('gaps in numbering mark a folder incomplete', () {
      expect(numberingGaps(['01 a.flac', '03 c.flac']), [2]);
      expect(numberingGaps(['01 a.flac', '02 b.flac', '03 c.flac']), isEmpty);
      expect(
        numberingGaps(['a.flac', 'b.flac']),
        isEmpty,
        reason: 'unnumbered',
      );
      expect(
        numberingGaps(['1999 x.flac', '2001 y.flac']),
        isEmpty,
        reason: 'years are not track numbers',
      );
    });
  });

  group('tracks (E1)', () {
    test('the same file from two people is one row with two sources', () {
      final rows = groupTracks([
        file(
          'a',
          r'm\X\01 - Sine.flac',
          size: 20000000,
          depth: 16,
          rate: 44100,
        ),
        file('b', r'n\Y\1. Sine.flac', size: 20300000, depth: 16, rate: 44100),
      ]);
      expect(rows, hasLength(1));
      expect(rows.single['source_count'], 2);
      expect(rows.single['id'], startsWith('g:'));
      expect(rows.single['group_id'], rows.single['id']);
    });

    test('near-misses stay apart: size, format, depth, rate, bitrate, vbr', () {
      final rows = groupTracks([
        file('a', 'Sine.flac', size: 20000000, depth: 16, rate: 44100),
        file('b', 'Sine.flac', size: 20640000, depth: 16, rate: 44100), // >3%
        file('c', 'Sine.flac', size: 20000000, depth: 16, rate: 48000), // rate
        file('d', 'Sine.flac', size: 20000000, depth: 24, rate: 96000), // depth
        file('e', 'Sine.flac', size: 20000000), // didn't say
        file('f', 'Sine.mp3', size: 20000000, br: 320),
        file('g', 'Sine.mp3', size: 20000000, br: 320, vbr: true), // vbr
        file('h', 'Sine.mp3', size: 20000000, br: 256), // bitrate
        file('i', 'Other.flac', size: 20000000, depth: 16, rate: 44100),
      ]);
      expect(rows, hasLength(9));
      expect(rows.every((r) => r['source_count'] == 1), isTrue);
    });

    test('exact 3% boundary merges while 3.1% stays apart', () {
      final merged = groupTracks([
        file('a', 'Sine.flac', size: 10000000, depth: 16, rate: 44100),
        file('b', 'Sine.flac', size: 10300000, depth: 16, rate: 44100),
      ]);
      expect(merged, hasLength(1));
      expect(merged.single['source_count'], 2);

      final split = groupTracks([
        file('a', 'Sine.flac', size: 10000000, depth: 16, rate: 44100),
        file('b', 'Sine.flac', size: 10320000, depth: 16, rate: 44100),
      ]);
      expect(split, hasLength(2));
    });

    test('a middle-sized anchor cannot merge copies outside tolerance', () {
      final rows = groupTracks([
        file('a', 'Sine.flac', size: 10000),
        file('b', 'Sine.flac', size: 9750),
        file('c', 'Sine.flac', size: 10250),
      ]);
      expect(rows.map((r) => r['source_count']), [2, 1]);
      expect(cleanTrackName('1999.flac'), '1999');
      expect(cleanTrackName('1000 - Sine.flac'), '1000 sine');
    });

    test('one person sharing a file twice is one source', () {
      final rows = groupTracks([
        file('a', r'x\Sine.flac', size: 100, depth: 16, rate: 44100),
        file('a', r'y\Sine.flac', size: 100, depth: 16, rate: 44100),
      ]);
      expect(rows.single['source_count'], 1);
    });

    test('the group id survives more people answering', () {
      final first = groupTracks([
        file('a', 'Sine.flac', size: 100, depth: 16, rate: 44100),
      ]).single['id'];
      final later = groupTracks([
        file('a', 'Sine.flac', size: 100, depth: 16, rate: 44100),
        file('b', 'Sine.flac', size: 101, depth: 16, rate: 44100, queue: 2),
      ]).single['id'];
      expect(later, first);
    });
  });

  group('best source and selection (E2)', () {
    test('tier ≫ free slot ≫ short queue > speed', () {
      final rows = groupTracks([
        file(
          'queued',
          'S.flac',
          size: 100,
          depth: 16,
          rate: 44100,
          free: false,
          queue: 1,
          speed: 900,
        ),
        file('slow', 'S.flac', size: 100, depth: 16, rate: 44100, speed: 1),
        file('fast', 'S.flac', size: 100, depth: 16, rate: 44100, speed: 9),
      ], tier: 'cd');
      final order = [
        for (final s in rows.single['sources']! as List) (s as Map)['username'],
      ];
      expect(order, ['fast', 'slow', 'queued']);
      expect(rows.single['username'], 'fast', reason: 'the row is the best');
      expect(activeMemberId(rows.single), 'fast|S.flac');

      final picked = selectGroupSource(rows.single, 2);
      expect(picked['best_source'], 2);
      expect(picked['username'], 'queued');
      expect(picked['free_slot'], isFalse);
      expect(picked['queue_length'], 1);
      expect(activeMemberId(picked), 'queued|S.flac');
    });

    test('the tier decides first: High prefers MP3 320 over FLAC', () {
      final mp3 = file(
        'm',
        'S.mp3',
        size: 9000,
        br: 320,
        free: false,
        queue: 9,
      );
      final flac = file('f', 'S.flac', size: 30000, depth: 16, rate: 44100);
      expect(compareSources(mp3, flac, tier: 'mp3'), lessThan(0));
      expect(compareSources(mp3, flac, tier: 'cd'), greaterThan(0));
      final hi = file('h', 'S.flac', size: 60000, depth: 24, rate: 96000);
      expect(compareSources(hi, flac, tier: 'hires'), lessThan(0));
      expect(compareSources(hi, flac, tier: 'cd'), greaterThan(0));
    });

    test('tierFit: a 256 kbps MP3 is a poor fit for High', () {
      expect(
        tierFit(AudioQuality.fromExtension('mp3', bitRate: 256), 'mp3'),
        2,
      );
      expect(
        tierFit(AudioQuality.fromExtension('mp3', bitRate: 320), 'mp3'),
        0,
      );
      expect(tierFit(AudioQuality.fromExtension('flac'), 'mp3'), 1);
      expect(tierFit(AudioQuality.unknown, ''), 0);
    });
  });

  group('folders (E1, E4)', () {
    final files = <String, List<Map<String, Object?>>>{};
    Map<String, Object?> share(
      String user,
      String path,
      List<(String, int)> tracks, {
      int? depth = 16,
      bool free = true,
      int queue = 0,
    }) {
      final f = folder(user, path, free: free, queue: queue);
      files[f['id']! as String] = [
        for (final (name, size) in tracks)
          file(user, '$path\\$name', size: size, depth: depth, rate: 44100),
      ];
      return f;
    }

    List<Map<String, Object?>> filesOf(Map<String, Object?> f) =>
        files[f['id']]!;

    final album = [
      ('01 - Sine Study.flac', 19400000),
      ('02 - Overtones.flac', 20200000),
      ('03 - Quiet Interval.flac', 22400000),
    ];

    test('the mock-up case: two copies fold, the 24-bit edition and the '
        'gappy copy stay apart', () {
      files.clear();
      final rows = groupFolders(
        [
          share('tone_archive', r'm\Tone\Frequency Studies', album),
          share(
            'sine_library',
            r'x\Frequency Studies (2019)',
            [for (final (n, s) in album) (n, (s * 1.01).round())],
            free: false,
            queue: 3,
          ),
          share('hires', r'h\Frequency Studies 24', [
            for (final (n, s) in album) (n, s * 2),
          ], depth: 24),
          share('gappy', r'g\Frequency Studies', [album[0], album[2]]),
        ],
        filesOf: filesOf,
        tier: 'cd',
      );
      expect(rows, hasLength(3));
      final two = rows.firstWhere((r) => r['source_count'] == 2);
      expect(two['username'], 'tone_archive', reason: 'free slot first');
      expect(two['num_tracks'], 3);
      expect(two['incomplete'], isFalse);
      expect(two['size'], 19400000 + 20200000 + 22400000);
      final gappy = rows.firstWhere((r) => r['username'] == 'gappy');
      expect(gappy['incomplete'], isTrue);
      expect(gappy['missing'], [2]);
      expect(rows.last['username'], 'gappy', reason: 'incomplete ranks last');

      // Selecting the second source switches active member id and peer fields.
      final switched = selectGroupSource(two, 1);
      expect(switched['username'], 'sine_library');
      expect(switched['queue_length'], 3);
      expect(
        activeMemberId(switched),
        r'sine_library|x\Frequency Studies (2019)',
      );
    });

    test('matching formats must belong to the same titles', () {
      final a = share('a', 'A', [('Sine.flac', 100), ('Overtones.mp3', 100)]);
      final b = share('b', 'B', [('Sine.mp3', 100), ('Overtones.flac', 100)]);
      expect(groupFolders([a, b], filesOf: filesOf), hasLength(2));
    });

    test(
      'a folder with one file of a different size or extra track stays apart',
      () {
        files.clear();
        final rows = groupFolders([
          share('a', 'A', album),
          share('b', 'B', [
            album[0],
            album[1],
            ('03 - Quiet Interval.flac', 30000000),
          ]),
          share('c', 'C', [...album, ('04 - Bonus Track.flac', 15000000)]),
        ], filesOf: filesOf);
        expect(rows, hasLength(3));
      },
    );
  });
}
