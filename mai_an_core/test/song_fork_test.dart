import 'dart:convert';

import 'package:mai_an_core/song_fork.dart';
import 'package:test/test.dart';

void main() {
  String says(SongFork f) => [
    for (var i = 0; i < f.ways.length; i++)
      '${f.turnsLeft(i) ? '<' : '>'}${f.ways[i].label}',
  ].join(' ');

  test('a new song: new ways, and the way to where one has been', () {
    const found = ['Jazz', 'Calmer', 'House'];
    expect(says(SongFork.offer(found)), '<Jazz >Calmer');
    expect(says(SongFork.offer(found, on: 'Jazz')), '<Calmer >My queue');
    expect(says(SongFork.offer(['Jazz'], on: 'Jazz')), '>My queue');
    expect(says(SongFork.offer([], on: '')), '>My queue');
    expect(says(SongFork.offer(found, left: 'Jazz')), '<Jazz >Calmer');
    expect(SongFork.offer(found, left: 'Jazz').ways.first.kind, WayKind.left);
    expect(says(SongFork.offer(found, left: '')), '<Last route >Jazz');
    expect(SongFork.offer([]).ways, isEmpty);
  });

  test('the road that was ahead goes to the far side of the one taken', () {
    final f = SongFork.offer(['Jazz', 'Calmer']);
    final left = f.turned(on: 'Jazz', away: false);
    expect(left.taken, 0);
    expect(says(left.fork), '<Calmer >My queue');
    expect(left.main, 1);

    final right = f.turned(on: 'Calmer', away: false);
    expect(right.taken, 1);
    expect(says(right.fork), '<My queue >Jazz');
    expect(right.main, 0);
  });

  test('home and back: nothing is lost', () {
    final f = SongFork.offer([
      'Jazz',
      'Calmer',
    ]).turned(on: 'Jazz', away: false);
    final home = f.fork.turned(on: null, away: true, left: 'Jazz');
    expect(home.taken, 1);
    expect(says(home.fork), '<Jazz >Calmer');
    expect(home.fork.ways.first.kind, WayKind.left);
    expect(home.main, 0);

    final again = home.fork.turned(on: 'Jazz', away: false);
    expect(again.taken, 0);
    expect(says(again.fork), '<Calmer >My queue');

    // Nothing was left of the route: it has no road.
    final empty = f.fork.turned(on: null, away: true);
    expect(says(empty.fork), '>Calmer');
    expect(empty.main, isNull);
  });

  test('from one route to another, the own queue keeps its road', () {
    final f = SongFork.offer(['Jazz', 'Calmer'], on: 'House');
    expect(says(f), '<Jazz >My queue');
    final t = f.turned(on: 'Jazz', away: true, left: 'House');
    expect(says(t.fork), '<My queue >House');
    expect(t.main, 1);

    // It had none in sight.
    final bare = const SongFork([Way('Jazz'), Way('Calmer')]);
    final u = bare.turned(on: 'Jazz', away: true, left: 'House');
    expect(says(u.fork), '<My queue >House');
  });

  test('a turn that no road shows', () {
    final t = const SongFork([Way('Jazz')]).turned(on: 'Rock', away: false);
    expect(t.taken, isNull);
    expect(says(t.fork), '<Jazz >My queue');
    final none = const SongFork([]).turned(on: 'Rock', away: false);
    expect(says(none.fork), '>My queue');
  });

  test('as JSON, and with anything else in it', () {
    final f = SongFork.offer(['Jazz'], on: 'Jazz');
    final back = SongFork.fromJson(jsonDecode(jsonEncode(f.toJson())));
    expect(back.ways, f.ways);
    expect(back.mirrored, isTrue);
    expect(SongFork.fromJson(null).ways, isEmpty);
    expect(SongFork.fromJson({'ways': 3}).ways, isEmpty);
    final odd = SongFork.fromJson({
      'ways': [
        {'label': 'A', 'kind': 'x'},
        {'label': 4},
        {'label': 'B'},
      ],
    });
    expect(odd.ways, [const Way('A')]);
  });
}
