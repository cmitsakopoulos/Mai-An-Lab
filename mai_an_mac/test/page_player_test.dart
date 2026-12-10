// The page's player as the phone reaches it (5.0 D2.9).
import 'package:test/test.dart';

import '../src/page_player.dart';

void main() {
  test('commands go to the tab opened last, checked', () {
    final p = PagePlayer();
    expect(p.open, false);
    expect(() => p.send({'op': 'toggle'}), throwsStateError);
    final a = <Map<String, Object?>>[], b = <Map<String, Object?>>[];
    final leaveA = p.attach(a.add);
    final leaveB = p.attach(b.add);
    p.send({
      'op': 'play_paths',
      'paths': ['/sdcard/Music/a.flac', 'song:u2'],
      'start': 1,
      'at': 12.5,
      'paused': true,
      'from': 'Pixel',
      'extra': 'dropped',
    });
    expect(a, isEmpty);
    expect(b.single, {
      'op': 'play_paths',
      'paths': ['/sdcard/Music/a.flac', 'song:u2'],
      'start': 1,
      'at': 12.5,
      'paused': true,
      'from': 'Pixel',
    });
    expect(() => p.send({'op': 'rm -rf'}), throwsFormatException);
    expect(
      () => p.send({'op': 'play_paths', 'paths': []}),
      throwsFormatException,
    );
    expect(() => p.send({'op': 'seek'}), throwsFormatException);
    leaveB();
    p.send({'op': 'seek', 'ms': 3000});
    expect(a.single, {'op': 'seek', 'ms': 3000});
    leaveA();
    expect(p.open, false);
  });

  test('what plays moves on with the clock, and goes with the last tab', () {
    var t = DateTime(2026, 12, 10, 20);
    final p = PagePlayer(now: () => t);
    final leave = p.attach((_) {});
    p.report({'title': 'Jóga', 'pos': 1000, 'dur': 5000, 'playing': true});
    t = t.add(const Duration(seconds: 2));
    expect(p.toJson(), {
      'open': true,
      'now': {'title': 'Jóga', 'pos': 3000, 'dur': 5000, 'playing': true},
    });
    t = t.add(const Duration(seconds: 9));
    expect((p.toJson()['now'] as Map)['pos'], 5000);
    p.report({'title': 'Jóga', 'pos': 1000, 'dur': 5000, 'playing': false});
    t = t.add(const Duration(seconds: 2));
    expect((p.toJson()['now'] as Map)['pos'], 1000);
    leave();
    expect(p.toJson(), {'open': false, 'now': null});
  });
}
