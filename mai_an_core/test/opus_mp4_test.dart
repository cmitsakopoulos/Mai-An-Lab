import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

/// ffmpeg 8's own header for 30 s of Opus 256 (`-movflags +faststart
/// -fflags +bitexact`), without the parts that say nothing: the bitrate
/// note, the encoder's name and the padding.
const _moov = '6d766864000000000000000000000000000003e800007530';

void main() {
  test('a song\'s size follows from its length alone', () {
    final m = OpusMp4.of(30, kbps: 256)!;
    expect((m.samples, m.packets), (1440000, 1501));
    expect(m.audioBytes, 960640);
    expect(m.size, m.header.length + 960640);
    expect(OpusMp4.of(30)!.audioBytes, 1501 * 480);
    // Just under, at and over a whole packet.
    expect(OpusMp4(960 * 100 - 312).packets, 100);
    expect(OpusMp4(960 * 100 - 311).packets, 101);
  });

  test('too short, too long, or no length: not laid out', () {
    for (final s in [null, 0.0, .5, double.nan, double.infinity, 1e6]) {
      expect(OpusMp4.of(s), isNull);
    }
  });

  test('the header points at the packets behind it', () {
    final h = OpusMp4.of(30, kbps: 256)!.header;
    String hex(Iterable<int> b) =>
        b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
    final all = hex(h);
    expect(all, startsWith('0000001c6674797069736f6d'));
    expect(all, contains(_moov));
    // One size for all packets, how many, and where the first one is.
    expect(all, contains('7374737a0000000000000280000005dd'));
    expect(
      all,
      contains(
        '7374636f0000000000000001${hex([h.length >> 24 & 255, h.length >> 16 & 255, h.length >> 8 & 255, h.length & 255])}',
      ),
    );
    expect(
      all,
      contains(
        '73747473000000000000000200000'
        '5dc000003c00000000100000138',
      ),
    );
    expect(hex(h.sublist(h.length - 8)), '000ea8886d646174');
  });
}
