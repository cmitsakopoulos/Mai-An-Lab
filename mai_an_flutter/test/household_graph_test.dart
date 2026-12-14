import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/formats.dart' show FormatProfile;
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
  test('reads the model, and says each device and link in words', () {
    final g = HouseholdModel.parse(sample(moving: true))!;
    expect(g.here, 'mac');
    expect(g.nodes.map((n) => n.name), ['MacBook', 'Pixel 8', 'Server']);
    final pix = g.nodes[1], srv = g.nodes[2];
    final e = g.edgeTo('pix')!;
    expect(e.flows.single.label, 'Song');
    expect(g.moving, isTrue);

    expect(edgeLabel(e, pix, GraphLens.links), 'Frankfurt · 47 ms · 244 kB/s');
    expect(edgeLabel(e, pix, GraphLens.sync), '2 to send');
    expect(nodeLine(pix, e, GraphLens.sync), '2 changes behind');
    expect(nodeLine(pix, e, GraphLens.links, self: true), 'This phone');
    expect(nodeLine(pix, e, GraphLens.music), '1224 songs · High');
    expect(nodeLine(g.nodes[0], null, GraphLens.music), '0 songs · CD');
    expect(g.nodes[0].keepFormat, FormatProfile.cd);
    expect(pix.keepFormat, FormatProfile.high);
    expect(srv.keepFormat, FormatProfile.original);
    expect(nodeLine(pix, e, GraphLens.activity), 'Streaming');
    expect(nodeLine(srv, g.edgeTo('srv'), GraphLens.links), 'Seen 3 h ago');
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
    expect(pos['mac']!.dx, 180);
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
}
