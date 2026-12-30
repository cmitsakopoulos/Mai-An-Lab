import 'dart:typed_data';

/// A song in Opus inside an MP4, laid out before a byte of it is
/// converted (5.3).
///
/// At a constant bitrate every Opus packet is the same size, so a song's
/// length alone says how big its file is and where each moment of it sits.
/// The header can then go out first, with the packets behind it as the
/// converter makes them, and the player seeks as in a finished file. (In
/// Ogg the player looks at the end of the file before it starts, which
/// would wait for the whole conversion.)
class OpusMp4 {
  OpusMp4(this.samples, {this.kbps = 192})
    : assert(samples >= shortest),
      assert(kbps * 5 % 2 == 0);

  /// For a song of [seconds]; null when it is too short to lay out, or its
  /// length isn't known.
  static OpusMp4? of(double? seconds, {int kbps = 192}) {
    if (seconds == null || !seconds.isFinite) return null;
    final n = (seconds * rate).round();
    return n < shortest || n > longest ? null : OpusMp4(n, kbps: kbps);
  }

  static const rate = 48000;

  /// The samples of a packet (20 ms).
  static const packetSamples = 960;

  /// The song's bitrate, and what a packet of it takes: 480 bytes at 192.
  final int kbps;
  int get packetBytes => kbps * 5 ~/ 2;

  /// What libopus puts in front of the song, for the player to leave out.
  static const lead = 312;

  /// One second to six hours.
  static const shortest = rate, longest = 6 * 3600 * rate;

  /// The song's length, in samples at 48 kHz.
  final int samples;

  int get packets => (samples + lead + packetSamples - 1) ~/ packetSamples;
  int get audioBytes => packets * packetBytes;

  late final Uint8List header = _header();

  /// The finished file's size.
  int get size => header.length + audioBytes;

  Uint8List _header() {
    final ms = (samples * 1000 / rate).round();
    // The packets sit right after the header, whose size doesn't depend on
    // where that is.
    final length = _boxes(ms, 0).length;
    return _boxes(ms, length);
  }

  Uint8List _boxes(int ms, int audioAt) {
    const unity = [0x00010000, 0, 0, 0, 0x00010000, 0, 0, 0, 0x40000000];
    final last = samples + lead - (packets - 1) * packetSamples;
    final out = BytesBuilder()
      ..add(
        _box('ftyp', [
          ..._ascii('isom'),
          ..._u32([0x200]),
          ..._ascii('isomiso2mp41'),
        ]),
      )
      ..add(
        _box('moov', [
          ..._box('mvhd', [
            ..._u32([0, 0, 0, 1000, ms, 0x00010000]),
            ..._u16([0x0100, 0]),
            ..._u32([0, 0, ...unity, 0, 0, 0, 0, 0, 0, 2]),
          ]),
          ..._box('trak', [
            ..._box('tkhd', [
              ..._u32([3, 0, 0, 1, 0, ms, 0, 0]),
              ..._u16([0, 1, 0x0100, 0]),
              ..._u32([...unity, 0, 0]),
            ]),
            // Plays from behind what libopus put in front.
            ..._box('edts', [
              ..._box('elst', _u32([0, 1, ms, lead, 0x00010000])),
            ]),
            ..._box('mdia', [
              ..._box('mdhd', [
                ..._u32([0, 0, 0, rate, samples + lead]),
                ..._u16([0x55c4, 0]),
              ]),
              ..._box('hdlr', [
                ..._u32([0, 0]),
                ..._ascii('soun'),
                ..._u32([0, 0, 0]),
                ..._ascii('SoundHandler'),
                0,
              ]),
              ..._box('minf', [
                ..._box('smhd', _u32([0, 0])),
                ..._box('dinf', [
                  ..._box('dref', [
                    ..._u32([0, 1]),
                    ..._box('url ', _u32([1])),
                  ]),
                ]),
                ..._box('stbl', [
                  ..._box('stsd', [
                    ..._u32([0, 1]),
                    ..._box('Opus', [
                      ..._u32([0]),
                      ..._u16([0, 1]),
                      ..._u32([0, 0]),
                      ..._u16([2, 16, 0, 0]),
                      ..._u32([rate << 16]),
                      ..._box('dOps', [
                        0,
                        2,
                        ..._u16([lead]),
                        ..._u32([rate]),
                        ..._u16([0]),
                        0,
                      ]),
                    ]),
                  ]),
                  ..._box(
                    'stts',
                    _u32([0, 2, packets - 1, packetSamples, 1, last]),
                  ),
                  ..._box('stsc', _u32([0, 1, 1, packets, 1])),
                  ..._box('stsz', _u32([0, packetBytes, packets])),
                  ..._box('stco', _u32([0, 1, audioAt])),
                  // A seek decodes four packets (80 ms) before its place.
                  ..._box('sgpd', [
                    ..._u32([0x01000000]),
                    ..._ascii('roll'),
                    ..._u32([2, 1]),
                    ..._u16([0xfffc]),
                  ]),
                  ..._box('sbgp', [
                    ..._u32([0]),
                    ..._ascii('roll'),
                    ..._u32([2, 4, 0, packets - 4, 1]),
                  ]),
                ]),
              ]),
            ]),
          ]),
        ]),
      )
      ..add(_u32([audioBytes + 8]))
      ..add(_ascii('mdat'));
    return out.toBytes();
  }

  static List<int> _box(String type, List<int> body) => [
    ..._u32([body.length + 8]),
    ..._ascii(type),
    ...body,
  ];

  static List<int> _ascii(String s) => s.codeUnits;

  static List<int> _u32(List<int> v) => [
    for (final x in v) ...[x >> 24 & 255, x >> 16 & 255, x >> 8 & 255, x & 255],
  ];

  static List<int> _u16(List<int> v) => [
    for (final x in v) ...[x >> 8 & 255, x & 255],
  ];
}
