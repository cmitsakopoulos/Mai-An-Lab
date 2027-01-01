import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/haptics.dart';
import 'package:mai_an_lab/ui/slide_choice.dart';
import 'package:mai_an_lab/ui/slide_track.dart';
import 'package:mai_an_lab/ui/sliding_segmented.dart';
import 'package:mai_an_lab/ui/tokens.dart';

class _Ticks extends Haptics {
  _Ticks() : super(const HapticsConfig());
  final played = <String>[];

  @override
  Future<void> trigger(String action) async => played.add(action);
}

void main() {
  late _Ticks ticks;
  setUp(() => ticks = _Ticks());
  tearDown(() => Haptics.current = null);

  final pill = find.byKey(SlideTrack.pillKey);

  /// [takes]: what the caller does with a choice: takes it at once, or after
  /// a while, or (null) never.
  Future<List<String>> show(
    WidgetTester t, {
    String value = 'Opus',
    List<String> labels = const ['Original', 'Opus', 'AAC', 'MP3'],
    Duration? takes = Duration.zero,
    bool still = false,
    bool can = true,
    double scale = 1,
    double width = 480,
  }) async {
    final picked = <String>[];
    var now = value;
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: MediaQuery(
          data: MediaQueryData(
            disableAnimations: still,
            textScaler: TextScaler.linear(scale),
          ),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: StatefulBuilder(
                  builder: (_, set) => SlideChoice<String>(
                    value: now,
                    options: [for (final l in labels) SlideOption(l, l)],
                    onChanged: !can
                        ? null
                        : (v) {
                            picked.add(v);
                            if (takes == Duration.zero) set(() => now = v);
                            if (takes != null && takes > Duration.zero) {
                              Future.delayed(takes, () => set(() => now = v));
                            }
                          },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    return picked;
  }

  void on(WidgetTester t, String label) => expect(
    t.getCenter(pill).dx,
    closeTo(t.getCenter(find.text(label)).dx, 1),
    reason: 'the pill is on $label',
  );

  testWidgets('the pill follows the finger, ticks at each choice, and is '
      'taken where it is let go', (t) async {
    final picked = await show(t);
    on(t, 'Opus');
    final to = t.getCenter(find.text('MP3'));
    final g = await t.startGesture(t.getCenter(find.text('Opus')));
    await g.moveBy(const Offset(24, 0));
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    // Between two choices: under the finger, not snapped to one.
    final aac = t.getCenter(find.text('AAC'));
    await g.moveTo(aac + const Offset(15, 30));
    await t.pump();
    expect(t.getCenter(pill).dx, closeTo(aac.dx + 15, 1));
    await g.moveTo(to);
    await t.pump();
    on(t, 'MP3');
    expect(picked, isEmpty, reason: 'still held');
    expect(ticks.played, ['eq_drag', 'eq_drag']);
    // Past the end it stays in the capsule.
    await g.moveBy(const Offset(200, 0));
    await t.pump();
    on(t, 'MP3');
    await g.up();
    await t.pumpAndSettle();
    expect(picked, ['MP3']);
    on(t, 'MP3');
  });

  testWidgets('back to where it was is no choice', (t) async {
    final picked = await show(t);
    final home = t.getCenter(find.text('Opus'));
    final g = await t.startGesture(home);
    await g.moveTo(t.getCenter(find.text('MP3')));
    await t.pump();
    await g.moveTo(home);
    await g.up();
    await t.pumpAndSettle();
    expect(picked, isEmpty);
    on(t, 'Opus');
  });

  testWidgets('it waits for a caller that saves first, and goes back for one '
      'that refuses', (t) async {
    Future<void> drag() async {
      await t.timedDragFrom(
        t.getCenter(find.text('Opus')),
        t.getCenter(find.text('MP3')) - t.getCenter(find.text('Opus')),
        const Duration(milliseconds: 200),
      );
      await t.pump(const Duration(milliseconds: 250));
    }

    await show(t, takes: const Duration(milliseconds: 400));
    await drag();
    on(t, 'MP3');
    await t.pump(const Duration(milliseconds: 200));
    await t.pump(const Duration(seconds: 1));
    on(t, 'MP3');
    await t.pumpWidget(const SizedBox());
    await show(t, takes: null);
    await drag();
    on(t, 'MP3');
    await t.pump(const Duration(seconds: 1));
    await t.pumpAndSettle();
    on(t, 'Opus');
  });

  testWidgets('one that can\'t be changed stays; without motion it is there '
      'at once', (t) async {
    var picked = await show(t, can: false);
    await t.drag(find.text('Opus'), const Offset(120, 0));
    await t.tap(find.text('AAC'), warnIfMissed: false);
    await t.pumpAndSettle();
    expect(picked, isEmpty);
    on(t, 'Opus');
    await t.pumpWidget(const SizedBox());
    picked = await show(t, still: true);
    await t.tap(find.text('MP3'));
    await t.pump();
    expect(picked, ['MP3']);
    on(t, 'MP3');
  });

  testWidgets('big type goes on two lines, and is dragged across both', (
    t,
  ) async {
    final picked = await show(t, scale: 2, width: 260);
    final box = t.getRect(find.byType(SlideChoice<String>));
    for (final l in ['Original', 'Opus', 'AAC', 'MP3']) {
      final r = t.getRect(find.text(l));
      expect(box.contains(r.topLeft) && box.contains(r.bottomRight), isTrue);
    }
    final a = t.getCenter(find.text('Original'));
    final b = t.getCenter(find.text('MP3'));
    expect(b.dy, greaterThan(a.dy));
    final g = await t.startGesture(a);
    await g.moveBy(const Offset(40, 0));
    await g.moveTo(b);
    await t.pump();
    await t.pump(const Duration(milliseconds: 200));
    expect(t.getRect(pill).contains(b), isTrue);
    await g.up();
    await t.pumpAndSettle();
    expect(picked, ['MP3']);
    expect(t.takeException(), isNull);
  });

  testWidgets('in a dialog, and with none chosen', (t) async {
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: AlertDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SlideChoice<int>(
                value: 7,
                onChanged: (_) {},
                options: const [SlideOption(25, '25'), SlideOption(50, '50')],
              ),
            ],
          ),
        ),
      ),
    );
    expect(t.takeException(), isNull);
    expect(t.widget<AnimatedOpacity>(pill).opacity, 0);
    expect(t.getSize(find.byType(SlideChoice<int>)).height, 40);
  });

  testWidgets('the bars drag too, and a hold still opens a choice\'s menu', (
    t,
  ) async {
    final picked = <String>[];
    var menus = 0;
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Center(
          child: SizedBox(
            width: 300,
            child: SlidingSegmented<String>(
              selected: 'a',
              accent: Colors.amber,
              onSelect: picked.add,
              segments: [
                const Segment(value: 'a', label: 'A'),
                const Segment(value: 'b', label: 'B'),
                Segment(value: 'c', label: 'C', onMenu: (_) => menus++),
              ],
            ),
          ),
        ),
      ),
    );
    await t.longPress(find.text('C'));
    expect((menus, picked.length), (1, 0));
    await t.drag(find.text('A'), const Offset(200, 0));
    expect(picked, ['c']);
    await t.pumpWidget(const SizedBox());
  });
}
