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

  test('the tab that took the handover keeps the commands', () {
    final p = PagePlayer();
    final a = <Map<String, Object?>>[], b = <Map<String, Object?>>[];
    final c = <Map<String, Object?>>[];
    final leaveA = p.attach(a.add);
    p.send({
      'op': 'play_paths',
      'paths': ['song:u1'],
    });
    expect(a.single['op'], 'play_paths');
    // Another tab opens (or one reconnects its stream) after the handover.
    p.attach(b.add);
    p.send({'op': 'toggle'});
    expect(a.last, {'op': 'toggle'});
    expect(b, isEmpty);
    p.send({
      'op': 'play_paths',
      'paths': ['song:replacement'],
      'replaceHandover': true,
    });
    expect(a.last, {
      'op': 'play_paths',
      'paths': ['song:replacement'],
      'replaceHandover': true,
    });
    expect(b, isEmpty);
    // A new handover goes to the newest tab, which then holds it.
    p.send({
      'op': 'play_paths',
      'paths': ['song:u2'],
    });
    p.send({'op': 'next'});
    expect(b.map((e) => e['op']), ['play_paths', 'next']);
    expect(a.length, 3);
    // The holder closes: commands go to the newest tab again.
    p.attach(c.add);
    p.send({
      'op': 'play_paths',
      'paths': ['song:u3'],
    });
    leaveA();
    p.send({'op': 'pause'});
    expect(c.last, {'op': 'pause'});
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
    // Waiting on the link (`loading`): the position does not run on.
    p.report({'pos': 1000, 'dur': 5000, 'playing': true, 'loading': true});
    t = t.add(const Duration(seconds: 2));
    expect((p.toJson()['now'] as Map)['pos'], 1000);
    p.report({'title': 'Jóga', 'pos': 1000, 'dur': 5000, 'playing': false});
    t = t.add(const Duration(seconds: 2));
    expect((p.toJson()['now'] as Map)['pos'], 1000);
    leave();
    expect(p.toJson(), {'open': false, 'now': null});
  });
}
