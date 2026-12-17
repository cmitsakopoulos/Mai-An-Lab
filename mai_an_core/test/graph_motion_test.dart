// PLAN_5.3_HUB_POLISH H1: looks, cues, the timeline, the stale graph, hub lines.
import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/hub_lines.dart';
import 'package:test/test.dart';

Map<String, Object?> g(Map<String, String> paths, {Map<String, int>? behind}) =>
    {
      'here': 'mac',
      'nodes': [
        {'uid': 'mac', 'role': 'companion', 'here': true},
        for (final u in paths.keys)
          {
            'uid': u,
            'name': u,
            'role': u.startsWith('pc') ? 'companion' : 'phone',
            'behind': ?behind?[u],
          },
      ],
      'edges': [
        for (final e in paths.entries)
          <String, Object?>{'a': 'mac', 'b': e.key, 'path': e.value},
      ],
    };

void main() {
  test('looks: by path, role and the way it was last up', () {
    expect(edgeLook(path: 'cable', role: 'phone'), EdgeLook.cable);
    expect(edgeLook(path: 'lan', role: 'phone'), EdgeLook.wifi);
    expect(edgeLook(path: 'lan', role: 'server'), EdgeLook.ethernet);
    expect(edgeLook(path: 'direct', role: 'phone'), EdgeLook.internet);
    expect(edgeLook(path: 'relay', role: 'phone'), EdgeLook.relay);
    expect(
      edgeLook(path: 'asleep', role: 'phone', was: 'cable'),
      EdgeLook.asleep,
    );
    expect(edgeLook(path: 'none', role: 'phone', was: 'cable'), EdgeLook.cut);
    expect(edgeLook(path: 'none', role: 'phone', was: 'lan'), EdgeLook.lost);
    expect(edgeLook(path: 'none', role: 'phone'), EdgeLook.none);
  });

  test(
    'cues: plugged, unplugged, woke, dropped, up/downgraded, joined, left, synced',
    () {
      List<String> cues(Map<String, Object?> a, Map<String, Object?> b) => [
        for (final c in graphCues(a, b)) '${c.uid}:${c.cue.name}',
      ];
      expect(cues(g({'p': 'lan'}), g({'p': 'cable'})), ['p:plugged']);
      expect(cues(g({'p': 'cable'}), g({'p': 'none'})), ['p:unplugged']);
      expect(cues(g({'p': 'cable'}), g({'p': 'lan'})), ['p:unplugged']);
      expect(cues(g({'p': 'asleep'}), g({'p': 'relay'})), ['p:woke']);
      expect(cues(g({'p': 'none'}), g({'p': 'direct'})), ['p:connected']);
      expect(cues(g({'p': 'direct'}), g({'p': 'asleep'})), ['p:dropped']);
      expect(cues(g({'p': 'relay'}), g({'p': 'direct'})), ['p:upgraded']);
      expect(cues(g({'p': 'lan'}), g({'p': 'relay'})), ['p:downgraded']);
      expect(cues(g({'p': 'asleep'}), g({'p': 'none'})), isEmpty);
      expect(cues(g({}), g({'p': 'lan'})), ['p:joined']);
      expect(cues(g({'p': 'lan'}), g({})), ['p:left']);
      expect(
        cues(
          g({'pc': 'lan'}, behind: {'pc': 4}),
          g({'pc': 'lan'}, behind: {'pc': 0}),
        ),
        ['pc:synced'],
      );
    },
  );

  test(
    'timeline: cues once with ids, kept 30 s; looks remember the last path',
    () {
      var now = DateTime(2026, 12, 17, 12);
      final t = GraphTimeline(clock: () => now);
      var out = t.feed(g({'p': 'cable', 'pc': 'lan'}));
      expect(out['cues'], isEmpty);
      expect(
        [for (final e in out['edges'] as List) (e as Map)['look']],
        ['cable', 'ethernet'],
      );
      expect((out['motion'] as Map)['unplugged'], 1200);

      now = now.add(const Duration(seconds: 5));
      out = t.feed(g({'p': 'none', 'pc': 'lan'}));
      final cues = out['cues'] as List;
      expect(cues, hasLength(1));
      expect((cues.first as Map)['cue'], 'unplugged');
      expect((cues.first as Map)['id'], isA<String>());
      final e = (out['edges'] as List).first as Map;
      expect(e['look'], 'cut');
      expect(e['was'], 'cable');

      now = now.add(const Duration(seconds: 10));
      expect(t.feed(g({'p': 'none', 'pc': 'lan'}))['cues'], hasLength(1));
      now = now.add(const Duration(seconds: 31));
      expect(t.feed(g({'p': 'none', 'pc': 'lan'}))['cues'], isEmpty);
    },
  );

  test('stale: this phone cut off, nothing moving, when', () {
    final live = g({'p': 'cable', 'pc': 'lan'});
    ((live['edges'] as List)[1] as Map)['flows'] = [
      {'what': 'stream'},
    ];
    final s = staleGraph(
      live,
      selfName: 'p',
      at: DateTime.fromMillisecondsSinceEpoch(5),
    );
    final edges = [for (final e in s['edges'] as List) e as Map];
    expect(edges[0]['path'], 'none');
    expect(edges[0]['look'], 'cut');
    expect(edges[1]['look'], 'ethernet');
    expect(edges[1]['flows'], isNull);
    expect(s['stale_at'], 5);
    expect(graphCues(live, s).map((c) => c.cue), [GraphCue.unplugged]);
  });

  test('pace: a trickle to a stream', () {
    expect(flowPace(null), closeTo(2.6, 1e-9));
    expect(flowPace(1e9), 0.35);
  });

  test('hub lines', () {
    expect(
      hubFriendsLine(friends: 3, requests: 0),
      '3 friends · invites and what they see',
    );
    expect(hubFriendsLine(friends: 3, requests: 2), '2 requests');
    expect(hubMessagesLine(unread: 2), '2 unread');
    expect(hubMessagesLine(unread: 0, lastName: 'Ana', last: 'hi'), 'Ana: hi');
    expect(hubMessagesLine(unread: 0, jarvis: true), 'Jarvis and your friends');
    expect(hubPartyLine(on: true, guests: 4), '4 guests adding songs');
    final t = hubTilesJson(friends: 1, requests: 0, unread: 0, partyOn: true);
    expect((t['party'] as Map)['title'], 'Party is on');
  });
}
