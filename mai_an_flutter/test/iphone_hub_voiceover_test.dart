import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/network/hub_stage.dart';
import 'package:mai_an_lab/ui/tokens.dart';

/// IK5: the Hub's stage takes taps on its links, so VoiceOver stopped on the
/// whole stage, a button without a name. Only the devices are stops.
void main() {
  final iphone = TargetPlatformVariant.only(TargetPlatform.iOS);
  late List<Offset> links;
  late List<String> opened;

  Future<void> pump(WidgetTester t) async {
    links = [];
    opened = [];
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Center(
          child: SizedBox(
            width: 375,
            height: 420,
            child: HubStage(
              middle: 'me',
              nodes: [
                for (final (id, name) in [('me', 'iPhone'), ('mac', 'Mac')])
                  HubStageNode(
                    id: id,
                    name: name,
                    said: '$name: connected',
                    face: (r) => HubDisc(icon: Icons.computer_rounded, r: r),
                    onTap: () => opened.add(id),
                  ),
              ],
              place: (room) =>
                  placeDevices(room, me: 'me', others: const ['mac']),
              painter: (places, moving) => _Nothing(),
              onTapAt: (at, places) => links.add(at),
            ),
          ),
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  testWidgets('every stop has a name, and opens its device', (t) async {
    final semantics = t.ensureSemantics();
    await pump(t);
    await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
    for (final (id, said) in [
      ('me', 'iPhone: connected'),
      ('mac', 'Mac: connected'),
    ]) {
      final node = t.getSemantics(find.bySemanticsLabel(said));
      expect(node.getSemanticsData().hasAction(SemanticsAction.tap), isTrue);
      t.binding.performSemanticsAction(
        SemanticsActionEvent(
          type: SemanticsAction.tap,
          viewId: t.view.viewId,
          nodeId: node.id,
        ),
      );
      expect(opened.last, id);
    }
    semantics.dispose();
  }, variant: iphone);

  testWidgets('a finger still picks a link', (t) async {
    await pump(t);
    final stage = t.getRect(find.byType(HubStage));
    await t.tapAt(stage.topLeft + const Offset(6, 6));
    expect(links, hasLength(1));
    expect(opened, isEmpty);
  }, variant: iphone);
}

class _Nothing extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {}
  @override
  bool shouldRepaint(_Nothing old) => false;
}
