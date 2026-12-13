// The web demo's Qobuz and Deezer: no network. Results are made up from
// what the visitor typed, in each service's page shape, so the app's own
// parsing and screens show them as they would real ones.
import 'dart:math';
import 'dart:typed_data';

import 'package:maian_web_shims/io.dart' show MemDisk;

import 'demo_art.dart';

import '../sources/downloadable.dart';
import '../sources/source_client.dart';

const _names = [
  'Velvet Static', 'Mara Lindqvist', 'The Low Orchard', 'Ines Calloway',
  'Northbound Choir', 'Theo Ashgrove', 'Saltwater Radio', 'Juno Park',
];
const _shapes = [
  '%', '% (Acoustic)', 'Chasing %', '% Again', 'Under the %', '% (Live)',
  'Little %', '% in the Morning', 'After %', '% Forever',
];
const _albumShapes = ['%', 'Songs for %', '% (Deluxe Edition)', 'The % Sessions', '% EP'];

class DemoSourceClient implements SourceClient {
  DemoSourceClient(this.source);

  @override
  final String source;
  @override
  int get maxQuality => source == 'qobuz' ? 4 : 2;
  @override
  bool get loggedIn => true;
  @override
  bool isClosed = false;

  @override
  Future<void> login() async {}

  static String _title(String q) => q
      .trim()
      .split(RegExp(r'\s+'))
      .map((w) => w.isEmpty ? w : '${w[0].toUpperCase()}${w.substring(1)}')
      .join(' ');

  static String _fill(String shape, String q) => shape.replaceAll('%', q);

  int _hz(int i) => source == 'qobuz' && i.isEven ? 96000 : 44100;

  Map<String, Object?> _artist(String name) => {
    'id': 'art|$name',
    'name': name,
    'albums_count': 3 + name.length % 6,
  };

  Map<String, Object?> _album(String title, String artist, int n) => {
    'id': 'alb|$artist|$title|$n',
    'title': title,
    'artist': {'name': artist},
    'tracks_count': n,
    'nb_tracks': n,
    'release_date_original': '${2012 + (title.length * 7 + n) % 14}-0${1 + n % 9}-1${n % 9}',
    'maximum_bit_depth': source == 'qobuz' ? 24 : 16,
    'maximum_sampling_rate': _hz(n) / 1000,
  };

  Map<String, Object?> _track(String title, String artist, Map<String, Object?> album, int i) => {
    'id': 'trk|$artist|$title|$i',
    'title': title,
    'performer': {'name': artist},
    'artist': {'name': artist},
    'album': album,
    'duration': 150 + (title.length * 13 + i * 29) % 170,
    'track_number': i + 1,
    'maximum_bit_depth': source == 'qobuz' ? 24 : 16,
    'maximum_sampling_rate': _hz(i) / 1000,
  };

  List<Map<String, Object?>> _items(String mediaType, String q) {
    final t = _title(q);
    final r = Random(t.toLowerCase().hashCode);
    final artists = [..._names]..shuffle(r);
    switch (mediaType) {
      case 'track':
        return [
          for (var i = 0; i < _shapes.length; i++)
            () {
              final a = artists[i % artists.length];
              final title = _fill(_shapes[i], t);
              return _track(title, a, _album(_fill(_albumShapes[i % _albumShapes.length], t), a, 8 + i % 5), i);
            }(),
        ];
      case 'album':
        return [
          for (var i = 0; i < 6; i++)
            _album(_fill(_albumShapes[i % _albumShapes.length], t), artists[i % artists.length], 6 + (i * 3) % 9),
        ];
      case 'artist':
        return [_artist(t), for (final a in artists.take(4)) _artist(a)];
      default:
        return const [];
    }
  }

  @override
  Future<List<Map<String, Object?>>> search(
    String mediaType,
    String query, {
    int limit = 500,
    int offset = 0,
    ProgressStageCallback? progressCallback,
  }) async {
    // A moment's wait, as a real search takes one.
    await Future<void>.delayed(const Duration(milliseconds: 450));
    if (offset > 0) return const [];
    final items = _items(mediaType, query);
    // Each made-up album gets a drawn cover, kept in memory like a file.
    for (final it in items) {
      final album = (it['album'] as Map<String, Object?>?) ?? (mediaType == 'album' ? it : null);
      if (album == null) continue;
      final title = '${album['title']}';
      final artist = '${(album['artist'] as Map)['name']}';
      final path = '/demo/search-covers/${'$artist|$title'.hashCode.toUnsigned(32).toRadixString(16)}.png';
      if (MemDisk.files[MemDisk.norm(path)] == null) {
        MemDisk.put(path, await drawnCover(title, artist));
      }
      final image = {'small': path, 'large': path};
      album['image'] = image;
      it['image'] = image;
      album['cover_xl'] = path;
      album['cover_big'] = path;
    }
    return [
      source == 'deezer'
          ? {'data': items, 'total': items.length}
          : {
              '${mediaType}s': {'items': items, 'total': items.length},
            },
    ];
  }

  @override
  Future<Map<String, Object?>> getMetadata(
    String itemId,
    String mediaType, {
    int limit = 500,
    int offset = 0,
  }) async {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    final p = itemId.split('|');
    if (mediaType == 'album' && p.length == 4) {
      final album = _album(p[2], p[1], int.tryParse(p[3]) ?? 8);
      final words = [
        'Opening', 'Glow', 'Interlude', 'Signal', 'Homeward', 'Paper Planes',
        'Weather', 'Coda', 'Reprise', 'Blue Hour', 'Mirrors', 'Last Light',
      ];
      final tracks = [
        for (var i = 0; i < (album['tracks_count'] as int); i++)
          _track(i == 0 ? p[2].replaceAll(RegExp(r' \(.*\)| EP$'), '') : words[i % words.length], p[1], album, i),
      ];
      return {...album, 'tracks': {'items': tracks}};
    }
    if (mediaType == 'artist' && p.length == 2) {
      final albums = [
        for (var i = 0; i < 4; i++)
          _album(['First Light', 'Paper Rooms', 'Afterhours', 'Open Roads'][i], p[1], 7 + i),
      ];
      return {
        ..._artist(p[1]),
        'albums': source == 'deezer' ? albums : {'items': albums},
      };
    }
    return {};
  }

  @override
  Future<Downloadable> getDownloadable(String itemId, int quality) async {
    // A preview is a short piece of made-up music, written to memory: the
    // player then plays it as it would a real stream.
    final name = itemId.hashCode.toUnsigned(32).toRadixString(16);
    final path = '/demo/previews/$name.wav';
    if (MemDisk.files[MemDisk.norm(path)] == null) {
      MemDisk.put(path, previewWav(itemId));
    }
    return BasicDownloadable(http: _NoHttp(), url: path, extension: 'wav', source: source);
  }

  @override
  Future<List<int>?> fetchBytes(String url) async => null;

  @override
  Future<void> close() async => isClosed = true;
}

class _NoHttp implements SourceHttpClient {
  @override
  dynamic noSuchMethod(Invocation i) =>
      throw UnsupportedError('The web demo makes no network requests.');
}

/// About 30 seconds of gentle music, the same every time for one [seed]:
/// four chords, a plucked arpeggio and a soft pulse. 16-bit mono WAV.
Uint8List previewWav(String seed, {int seconds = 30}) {
  const rate = 22050;
  final r = Random(seed.hashCode);
  final root = 45 + r.nextInt(12); // MIDI note, A2 to G#3
  const progressions = [
    [0, 9, 5, 7], [0, 7, 9, 5], [9, 5, 0, 7], [0, 5, 9, 7], [2, 7, 0, 5],
  ];
  final prog = progressions[r.nextInt(progressions.length)];
  final bpm = 78 + r.nextInt(40);
  final beat = 60 / bpm;
  final bar = beat * 4;
  final step = beat / 2;
  final pattern = [for (var i = 0; i < 8; i++) [0, 4, 7, 12, 16][r.nextInt(5)]];
  double hz(num m) => 440 * pow(2, (m - 69) / 12).toDouble();
  List<int> chord(int deg) {
    // Major or minor triad on the scale degree.
    final minor = deg == 9 || deg == 2 || deg == 4;
    return [deg, deg + (minor ? 3 : 4), deg + 7];
  }

  final n = rate * seconds;
  final pcm = Int16List(n);
  for (var i = 0; i < n; i++) {
    final t = i / rate;
    final ci = (t / bar).floor() % prog.length;
    final notes = chord(prog[ci]);
    // Pad: three detuned sines.
    var pad = 0.0;
    for (final m in notes) {
      final f = hz(root + 12 + m);
      pad += sin(2 * pi * f * t) + 0.5 * sin(2 * pi * f * 1.003 * t);
    }
    pad *= 0.06;
    // Arpeggio: a pluck every half beat.
    final si = (t / step).floor();
    final st = t - si * step;
    final am = root + 24 + notes[0] + pattern[si % 8];
    final pluck = sin(2 * pi * hz(am) * st) * exp(-st * 7) * 0.22;
    // Bass on the beat.
    final bt = t % beat;
    final bass = sin(2 * pi * hz(root + notes[0] - 12) * t) * exp(-bt * 3) * 0.3;
    var v = pad + pluck + bass;
    // Fade in and out.
    final edge = min(t / 1.5, (seconds - t) / 2.0).clamp(0.0, 1.0);
    v = (v * edge).clamp(-1.0, 1.0);
    pcm[i] = (v * 26000).round();
  }
  final data = pcm.buffer.asUint8List();
  final out = BytesBuilder();
  void u32(int x) => out.add((ByteData(4)..setUint32(0, x, Endian.little)).buffer.asUint8List());
  void u16(int x) => out.add((ByteData(2)..setUint16(0, x, Endian.little)).buffer.asUint8List());
  out.add('RIFF'.codeUnits);
  u32(36 + data.length);
  out.add('WAVEfmt '.codeUnits);
  u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16);
  out.add('data'.codeUnits);
  u32(data.length);
  out.add(data);
  return out.toBytes();
}
