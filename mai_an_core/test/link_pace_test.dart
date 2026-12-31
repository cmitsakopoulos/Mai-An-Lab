import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

void main() {
  var now = DateTime(2026);
  late LinkPace pace;
  setUp(() {
    now = DateTime(2026);
    pace = LinkPace(clock: () => now);
  });

  test('quick parts double up to the most', () {
    expect(pace.part, LinkPace.first);
    pace.moved(LinkPace.first, 50);
    expect(pace.part, 256 << 10);
    pace.moved(20 << 10, 5);
    expect(pace.part, 256 << 10, reason: 'the end of a file says little');
    pace.moved(256 << 10, 50);
    pace.moved(512 << 10, 50);
    expect(pace.part, LinkPace.most);
    expect(pace.weak, isFalse);
  });

  test('a slow part cuts the next to about four seconds', () {
    // 16 KB/s, as measured on a line losing 6% of its packets.
    pace.moved(128 << 10, 8000);
    expect(pace.part, 64 << 10);
    expect(pace.weak, isTrue);
    pace.moved(64 << 10, 4000);
    expect(pace.part, 64 << 10, reason: 'neither quick nor slow: it stays');
  });

  test('one that never came: much smaller, never under the least', () {
    pace.gaveUp(512 << 10);
    expect(pace.part, 64 << 10);
    pace.gaveUp(64 << 10);
    pace.gaveUp(32 << 10);
    expect(pace.part, LinkPace.least);
    expect(pace.weak, isTrue);
  });

  test('a long round trip alone is not a weak link', () {
    pace.moved(32 << 10, 1500);
    expect(pace.weak, isFalse);
  });

  test('a song opens with about a second of what the link carries', () {
    expect(pace.opening, LinkPace.first, reason: 'nothing known yet');
    // Fast Wi-Fi: the most there is.
    for (final kb in [128, 256, 512]) {
      pace.moved(kb << 10, 50);
    }
    expect(pace.opening, LinkPace.most);
    // Mobile data at 1 Mbit/s: parts stay large, the first one doesn't.
    for (var i = 0; i < 12; i++) {
      pace.moved(512 << 10, 4200);
    }
    expect(pace.part, LinkPace.most);
    expect(pace.opening, LinkPace.first);
    // What was learned a while ago may be of another network.
    for (var i = 0; i < 12; i++) {
      pace.moved(512 << 10, 50);
    }
    expect(pace.opening, LinkPace.most);
    now = now.add(const Duration(minutes: 3));
    expect(pace.part, LinkPace.most);
    expect(pace.opening, LinkPace.first);
    // A link known to be weak opens smaller still.
    pace.gaveUp(512 << 10);
    expect(pace.opening, 64 << 10);
  });

  test('weak passes with a good part, or with time; so does the size', () {
    pace.gaveUp(512 << 10);
    pace.moved(64 << 10, 300);
    expect(pace.weak, isFalse);
    pace.gaveUp(64 << 10);
    now = now.add(const Duration(minutes: 3));
    expect(pace.weak, isFalse);
    expect(pace.part, LinkPace.least);
    now = now.add(const Duration(minutes: 8));
    expect(pace.part, LinkPace.first);
  });
}
