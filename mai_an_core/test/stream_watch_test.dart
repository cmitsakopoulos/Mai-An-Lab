import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

void main() {
  late List<(String, Map<String, Object?>)> seen;
  late DateTime now;
  StreamWatch watch({Duration quiet = const Duration(milliseconds: 40)}) {
    seen = [];
    now = DateTime(2026, 12, 21, 22);
    return StreamWatch(
      (k, d) => seen.add((k, d)),
      quiet: quiet,
      clock: () => now,
    );
  }

  const about = {
    'song': 'Cherish the Day',
    'from': 'Pixel 8',
    'to': 'Mac',
    'via': 'remote relay',
    'quality': 'FLAC 16/44.1',
  };

  test('start, first part, a slow part, then a summary once quiet', () async {
    final w = watch();
    w.start('k', about);
    now = now.add(const Duration(milliseconds: 7200));
    w.part('k', 512 << 10, 7000);
    w.part('k', 512 << 10, 5000);
    w.part('k', 512 << 10, 6000); // slow again within 30 s: not said
    expect(seen.map((e) => e.$1), ['stream.start', 'stream.first', 'stream.slow']);
    expect(seen[1].$2['ms'], 7200);
    expect(seen[1].$2['song'], 'Cherish the Day');
    expect(seen[2].$2['kbps'], StreamWatch.kbps(512 << 10, 5000));
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(seen.last.$1, 'stream.done');
    expect(seen.last.$2['parts'], 3);
    expect(seen.last.$2['bytes'], 3 * (512 << 10));
    expect(seen.last.$2['slowest_ms'], 7000);
    expect(w.openCount, 0);
  });

  test('nothing arriving is said once, and a failure carries the facts', () async {
    final w = watch();
    w.start('k', about);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(seen.where((e) => e.$1 == 'stream.stuck'), hasLength(1));
    w.fail('k', 'No device could send it (The phone asks first)');
    expect(seen.last.$1, 'stream.fail');
    expect(seen.last.$2['from'], 'Pixel 8');
    expect(seen.last.$2['parts'], 0);
    expect(w.openCount, 0);
  });

  test('a failure before any start says what it can', () {
    final w = watch();
    w.fail('k', 'Streaming is set to Wi-Fi only', {'song': 'X', 'via': 'remote direct'});
    expect(seen.single.$2, {
      'song': 'X',
      'via': 'remote direct',
      'why': 'Streaming is set to Wi-Fi only',
    });
  });

  test('a part after the summary carries on under the same name', () async {
    final w = watch();
    w.start('k', about);
    w.end('k'); // cached whole: nothing to say
    expect(seen.map((e) => e.$1), ['stream.start']);
    w.part('k', 100, 10);
    w.end('k');
    expect(seen.last.$1, 'stream.done');
    expect(seen.last.$2['resumed'], true);
    expect(seen.last.$2['to'], 'Mac');
  });

  test('lines read alone', () {
    expect(
      StreamWatch.line('stream.first', {...about, 'ms': 7200}),
      'Stream "Cherish the Day" from Pixel 8 to Mac (remote relay, '
      'FLAC 16/44.1): first part in 7.2 s',
    );
    expect(
      StreamWatch.line('stream.done', {
        'song': 'X',
        'parts': 12,
        'bytes': 6 << 20,
        'secs': 52,
        'kbps': 940,
        'slowest_ms': 5300,
      }),
      'Stream "X": 12 parts, 6.0 MB in 52 s (940 kbit/s), slowest part 5.3 s',
    );
    expect(
      StreamWatch.line('stream.fail', {'why': 'nope'}),
      'Stream a song failed: nope',
    );
  });
}
