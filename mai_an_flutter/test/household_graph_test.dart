import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show EdgeLook, staleGraph;
import 'package:mai_an_core/formats.dart' show FormatProfile;
import 'package:mai_an_lab/network/graph_memory.dart';
import 'package:mai_an_lab/network/household_graph.dart';

/// The graph as the Companion serves it (core's NetworkGraph JSON).
Map<String, Object?> sample({bool moving = false}) => {
  'v': 2,
  'here': 'mac',
  'nodes': [
    {
      'uid': 'mac',
      'name': 'MacBook',
      'role': 'companion',
      'here': true,
      'state': 'here',
      'keep_format': 'flac_16',
      'songs': 0,
      'only_here': 0,
    },
    {
      'uid': 'pix',
      'name': 'Pixel 8',
      'role': 'phone',
      'here': false,
      'state': 'up',
      'keep_format': 'aac_320k',
      'wakeable': true,
      'songs': 1224,
      'only_here': 1224,
      'behind': 2,
    },
    {
      'uid': 'srv',
      'name': 'Server',
      'role': 'server',
      'here': false,
      'state': 'away',
      'seen': DateTime.now()
          .subtract(const Duration(hours: 3))
          .millisecondsSinceEpoch,
    },
  ],
  'edges': [
    {
      'a': 'mac',
      'b': 'pix',
      'path': 'relay',
      'rtt_ms': 46.6,
      'relay': 'euc1-1.relay.n0.iroh.link',
      if (moving)
        'flows': [
          {'what': 'stream', 'to_them': false, 'rate': 250000, 'label': 'Song'},
        ],
      if (moving) 'rate': 250000,
    },
    {'a': 'mac', 'b': 'srv', 'path': 'none'},
  ],
};

void main() {
  test('wired iPhone renders only its live LAN edge as a cable', () {
    final data = sample();
    HouseholdModel read([String? name]) =>
        HouseholdModel.parse(data, wiredPhone: name)!;
    expect(read('Pixel 8').edges.first.look, EdgeLook.relay);
    final edges = data['edges'] as List;
    edges[0] = {'a': 'mac', 'b': 'pix', 'path': 'lan', 'look': 'wifi'};
    expect(read('Pixel 8').edges.first.look, EdgeLook.cable);
    expect(read('another phone').edges.first.look, EdgeLook.wifi);
    expect(read().edges.first.look, EdgeLook.wifi);
    (data['nodes'] as List).add({
      ...((data['nodes'] as List)[1] as Map).cast<String, Object>(),
      'uid': 'second',
    });
    expect(read('Pixel 8').edges.first.look, EdgeLook.wifi);
  });

  test('reads the model, and says each device and link in words', () {
    final g = HouseholdModel.parse(sample(moving: true))!;
    expect(g.here, 'mac');
    expect(g.nodes.map((n) => n.name), ['MacBook', 'Pixel 8', 'Server']);
    final pix = g.nodes[1], srv = g.nodes[2];
    final e = g.edgeTo('pix')!;
    expect(e.flows.single.label, 'Song');
    expect(g.moving, isTrue);

    expect(edgeLabel(e, pix, GraphLens.links), 'Frankfurt · 47 ms · 244 kB/s');
    expect(nodeStatus(pix, self: true), 'This phone');
    expect(nodeLine(pix, e, GraphLens.music), '1224 songs');
    expect(nodeLine(g.nodes[0], null, GraphLens.music), '0 songs');
    expect(g.nodes[0].keepFormat, FormatProfile.cd);
    expect(pix.keepFormat, FormatProfile.high);
    expect(srv.keepFormat, FormatProfile.original);
    // Connections says only what is happening; the state is in the sheet.
    expect(nodeLine(pix, e, GraphLens.links), 'Streaming');
    expect(nodeLine(srv, g.edgeTo('srv'), GraphLens.links), '');
    expect(nodeStatus(srv), 'Seen 3 h ago');
    final syncing = g.syncingWith('pix');
    expect(nodeLine(pix, syncing.edgeTo('pix'), GraphLens.links), 'Syncing…');
    expect(identical(syncing.syncingWith('pix'), syncing), isTrue);
    expect(shortName('A very long computer name'), 'A very long c…');
    expect(shortName('MacBook.local'), 'MacBook');
    expect(GraphLens.parse('sync'), GraphLens.links);
    expect(GraphLens.parse('music'), GraphLens.music);
    expect(edgeLabel(g.edgeTo('srv')!, srv, GraphLens.links), '');
    expect(relayPlace('use1-1.relay.n0.iroh.link'), 'US East');
    expect(relayPlace('my.relay.example'), 'my');
    expect(HouseholdModel.parse({'nodes': <Object?>[]}), isNull);
    expect(HouseholdModel.parse(null), isNull);
  });

  test('the middle device in the centre, the others around it', () {
    final g = HouseholdModel.parse(sample())!;
    const size = Size(360, 250);
    final pos = layoutHousehold(g, size);
    expect(pos['mac']!.dx, closeTo(180, 0.5));
    // Two others: one to the left, one to the right.
    expect(pos['pix']!.dx, lessThan(180));
    expect(pos['srv']!.dx, greaterThan(180));
    expect(hitHousehold(g, size, pos['pix']!), 'pix');
    expect(hitHousehold(g, size, pos['mac']!), 'mac');
    // Half way along the straight link to the server.
    final mid = (pos['mac']! + pos['srv']!) / 2;
    expect(hitHousehold(g, size, mid), 'edge:srv');
    expect(hitHousehold(g, size, const Offset(5, 5)), isNull);
  });

  testWidgets('a tap on a device says what it is; lenses switch', (
    tester,
  ) async {
    var used = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: HouseholdGraph(
              model: HouseholdModel.parse(sample(moving: true))!,
              selfName: 'Pixel 8',
              useComputer: (uid) => uid == 'srv' ? () => used++ : null,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Connections'), findsOneWidget);
    await tester.tap(find.text('Music'));
    await tester.pump();

    final box = tester.getTopLeft(find.byType(CustomPaint).last);
    final pos = layoutHousehold(
      HouseholdModel.parse(sample())!,
      Size(tester.getSize(find.byType(CustomPaint).last).width, 250),
    );
    await tester.tapAt(box + pos['srv']!);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Server'), findsOneWidget);
    expect(find.textContaining('Not reached'), findsOneWidget);
    await tester.tap(find.text('Use this computer'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(used, 1);

    await tester.tapAt(box + pos['pix']!);
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('This phone'), findsOneWidget);
    expect(find.text('1224 songs, 1224 only here'), findsOneWidget);
    expect(find.text('Keeps files as: High'), findsOneWidget);
    expect(find.text('Use this computer'), findsNothing);
  });

  testWidgets('hiding confirms the exact phone and stays off on snapshots', (
    tester,
  ) async {
    final data = sample();
    final stamp = DateTime.now()
        .subtract(const Duration(days: 12))
        .millisecondsSinceEpoch;
    (data['nodes'] as List)[2] = {
      'uid': 'old',
      'name': 'Pixel 8',
      'role': 'phone',
      'state': 'away',
      'seen': stamp,
      'hide_seen': stamp,
      'songs': 3,
    };
    (data['edges'] as List)[1] = {'a': 'mac', 'b': 'old', 'path': 'none'};
    final model = HouseholdModel.parse(data)!;
    final calls = <GNode>[];
    Future<void> open({bool stale = false, String self = 'pix'}) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: HouseholdGraph(
                model: model,
                selfName: 'Pixel 8',
                selfUid: self,
                stale: stale,
                onHide: calls.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      final canvas = find.byType(CustomPaint).last;
      final pos = layoutHousehold(model, tester.getSize(canvas));
      await tester.tapAt(tester.getTopLeft(canvas) + pos['old']!);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    Future<void> press(String text) async {
      await tester.tap(find.text(text));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    await open();
    await press('Hide from Hub');
    expect(find.textContaining('ID old · 3 songs on it'), findsOneWidget);
    await press('Cancel');
    expect(calls, isEmpty);
    await open();
    await press('Hide from Hub');
    await press('Hide from Hub');
    expect(calls.single.uid, 'old');
    expect(calls.single.hideSeen, stamp);
    await open(self: 'old');
    expect(find.text('This phone'), findsOneWidget);
    expect(find.text('Hide from Hub'), findsNothing);
    await tester.tapAt(const Offset(5, 5));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await open(stale: true);
    expect(find.textContaining('Seen 12 d ago'), findsOneWidget);
    expect(find.text('Hide from Hub'), findsNothing);
  });

  test('a graph without looks gets them from core; looks and was read', () {
    final m = HouseholdModel.parse(sample())!;
    expect(m.edgeTo('pix')!.look, EdgeLook.relay);
    expect(m.edgeTo('srv')!.look, EdgeLook.none);
    final cut = HouseholdModel.parse({
      ...sample(),
      'edges': [
        {'a': 'mac', 'b': 'pix', 'path': 'none', 'was': 'cable'},
      ],
    })!;
    expect(cut.edgeTo('pix')!.look, EdgeLook.cut);
    expect(cut.edgeTo('pix')!.was, 'cable');
  });

  testWidgets('every look draws; plugged → unplugged plays and settles', (
    tester,
  ) async {
    Map<String, Object?> withPath(String path, {String? was}) => {
      ...sample(),
      'edges': [
        {'a': 'mac', 'b': 'pix', 'path': path, 'was': ?was},
        {'a': 'mac', 'b': 'srv', 'path': 'lan'},
      ],
    };
    Widget app(Map<String, Object?> g, {bool stale = false}) => MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 360,
          child: HouseholdGraph(
            model: HouseholdModel.parse(g)!,
            selfName: 'Pixel 8',
            stale: stale,
          ),
        ),
      ),
    );
    for (final p in ['lan', 'direct', 'relay', 'asleep', 'none']) {
      await tester.pumpWidget(app(withPath(p)));
      await tester.pump(const Duration(milliseconds: 500));
    }
    // Plugged: the cable draws in.
    await tester.pumpWidget(app(withPath('cable')));
    await tester.pump(const Duration(milliseconds: 300));
    // The link goes: as the Hub shows it, from memory, the cord cut.
    final stale = staleGraph(
      withPath('cable'),
      selfName: 'Pixel 8',
      at: DateTime.now(),
    );
    final model = HouseholdModel.parse(stale)!;
    expect(model.edgeTo('pix')!.look, EdgeLook.cut);
    await tester.pumpWidget(app(stale, stale: true));
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(seconds: 2));
    // Stale, nothing ambient and no cue left: the ticker stops.
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets("this phone's own sync shows on its link, a moment at least", (
    tester,
  ) async {
    final busy = ValueNotifier<bool>(false);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 360,
            child: HouseholdGraph(
              model: HouseholdModel.parse({
                ...sample(),
                'edges': [
                  {'a': 'mac', 'b': 'pix', 'path': 'none'},
                  {'a': 'mac', 'b': 'srv', 'path': 'none'},
                ],
              })!,
              selfName: 'Pixel 8',
              syncing: busy,
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(seconds: 1));
    // Nothing ambient: the clock stands.
    expect(tester.binding.hasScheduledFrame, isFalse);
    busy.value = true;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isTrue, reason: 'beads run');
    busy.value = false;
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.binding.hasScheduledFrame, isTrue, reason: 'held a moment');
    await tester.pump(const Duration(seconds: 3));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(tester.takeException(), isNull);
  });

  test('the graph memory keeps the last network, writes on change', () {
    final store = <String, Object?>{};
    var writes = 0;
    GraphMemory mem() => GraphMemory((k) => store[k], (k, v) async {
      writes++;
      store[k] = v;
    });
    final a = mem();
    expect(a.net, isNull);
    final t = DateTime(2026, 12, 17, 9);
    a.remember(
      {
        'me': {'name': 'MacBook'},
        'graph': sample(),
      },
      self: 'Pixel 8',
      now: t,
    );
    a.remember({
      'me': {'name': 'MacBook'},
      'graph': sample(),
    }, now: t.add(const Duration(seconds: 5)));
    expect(writes, 1, reason: 'same shape, within a minute');
    final b = mem();
    expect((b.net!['me'] as Map)['name'], 'MacBook');
    expect(b.at, t);
    expect(b.self, 'Pixel 8');
    a.lens = 'sync';
    expect(mem().lens, 'sync');
  });
}
