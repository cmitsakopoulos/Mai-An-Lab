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
    expect(() => p.send({'op': 'copy'}), throwsFormatException);
    leaveB();
    p.send({'op': 'seek', 'ms': 3000});
    expect(a.single, {'op': 'seek', 'ms': 3000});
    leaveA();
    expect(p.open, false);
  });

  test('a handover brings where the listener has been, checked', () {
    final p = PagePlayer();
    final a = <Map<String, Object?>>[];
    p.attach(a.add);
    Object? sent(Object? fork) {
      p.send({
        'op': 'play_paths',
        'paths': ['song:u1'],
        'fork': fork,
      });
      return a.last['fork'];
    }

    expect(
      sent({
        'on': 'Jazz',
        'home': ['/m/b.flac', 3],
        'route': [1, 'x'],
        'left': {
          'label': 'Calmer',
          'songs': ['/m/c.flac'],
        },
        'extra': 'dropped',
      }),
      {
        'on': 'Jazz',
        'home': ['/m/b.flac'],
        'route': [1],
        'left': {
          'label': 'Calmer',
          'songs': ['/m/c.flac'],
        },
      },
    );
    expect(sent({'home': 'x', 'left': 4}), isEmpty);
    expect(sent('nonsense'), isNull);
    expect(a.last, isNot(contains('fork')));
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

  test('the queue goes to a phone that doesn\'t have it yet', () {
    final p = PagePlayer();
    p.attach((_) {});
    final now = {
      'title': 'Jóga',
      'pos': 0,
      'q': {'rev': 'a.1', 'at': 0},
    };
    final queue = {'rev': 'a.1', 'rows': <Object?>[]};
    expect(p.report(now), isNull, reason: 'the page is to send it');
    expect((p.toJson(have: '')['now'] as Map), isNot(contains('q')));
    expect(p.report(now, queue: queue), 'a.1');
    expect(p.toJson(have: '')['queue'], queue);
    expect(p.toJson(have: 'a.1'), isNot(contains('queue')));
    expect(p.toJson(), isNot(contains('queue')), reason: 'an older phone');
    // Changed there: until the new one came, the phone hears no number.
    p.report({
      ...now,
      'q': {'rev': 'a.2', 'at': 1},
    });
    expect((p.toJson(have: 'a.1')['now'] as Map), isNot(contains('q')));
    // Nothing of a handover could play.
    p.report(null, refused: {'key': 'k'});
    expect(p.toJson(have: 'a.1'), {
      'open': true,
      'now': null,
      'refused': {'key': 'k'},
    });
  });

  test('a change on the phone and its buttons carry their numbers', () {
    final p = PagePlayer();
    final a = <Map<String, Object?>>[];
    p.attach(a.add);
    p.send({
      'op': 'requeue',
      'rev': 'a.1',
      'edit': 7,
      'at': 2,
      'paths': ['x'],
      'extra': 1,
    });
    expect(a.last, {
      'op': 'requeue',
      'rev': 'a.1',
      'edit': 7,
      'at': 2,
      'paths': ['x'],
    });
    expect(() => p.send({'op': 'requeue', 'paths': []}), throwsFormatException);
    p.send({'op': 'next', 'nr': 8});
    expect(a.last, {'op': 'next', 'nr': 8});
    p.send({'op': 'stop', 'key': 'k'});
    expect(a.last, {'op': 'stop', 'key': 'k'});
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
