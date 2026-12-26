import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/sync/sync_dialogs.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

const _cost = 'About 120 MB, through a relay, on mobile data.';

class _Transfers implements TransferPrompt {
  _Transfers(this.count);
  final int count;
  var downloads = 0;
  @override
  String get macName => 'Studio Mac';
  @override
  late final List<Map<String, Object?>> transfers = [
    for (var i = 0; i < count; i++) {'title': 'Song $i', 'artist': 'Artist $i'},
  ];
  @override
  String get summary => '$count tracks · AAC VBR';
  @override
  String? get cost => _cost;
  @override
  void download() => downloads++;
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

/// IK6: the transfers offer on an iPhone is read with one thumb, from the
/// middle of its songs. The songs used to scroll by themselves inside it and
/// kept the finger: the cost and the last songs could only be reached from
/// the dialog's margins. Real drags here, never ensureVisible.
void main() {
  const phones = {
    'small': (Size(375, 667), FakeViewPadding(top: 20)),
    'large': (Size(440, 956), FakeViewPadding(top: 62, bottom: 34)),
    'small, on its side': (Size(667, 375), FakeViewPadding.zero),
    'on its side': (
      Size(874, 402),
      FakeViewPadding(left: 62, right: 62, bottom: 20),
    ),
  };

  Future<_Transfers> open(
    WidgetTester t,
    (Size, FakeViewPadding) phone,
    double text, {
    int count = 12,
  }) async {
    final (size, inset) = phone;
    t.view
      ..devicePixelRatio = 1
      ..physicalSize = size
      ..padding = inset
      ..viewPadding = inset;
    t.platformDispatcher.textScaleFactorTestValue = text;
    addTearDown(t.view.reset);
    addTearDown(t.platformDispatcher.clearAllTestValues);
    final prompt = _Transfers(count);
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => TransferDialog(prompt: prompt),
            ),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await t.tap(find.text('open'));
    await t.pumpAndSettle();
    return prompt;
  }

  /// Swipes from the middle of the songs on screen (of the words while no
  /// song is) until [target] can be touched.
  Future<bool> swipeTo(WidgetTester t, Finder target, double dy) async {
    final buttons = t.getRect(find.text('Later')).top;
    for (var i = 0; i < 240; i++) {
      if (target.hitTestable().evaluate().isNotEmpty) return true;
      final songs = [
        for (final e in find.textContaining('Song ').hitTestable().evaluate())
          t.getCenter(find.byWidget(e.widget)),
      ];
      final from = songs.isEmpty
          ? Offset(t.view.physicalSize.width / 2, buttons - 40)
          : songs[songs.length ~/ 2];
      await t.dragFrom(from, Offset(0, dy));
      await t.pumpAndSettle();
      expect(find.text('Later').hitTestable(), findsOneWidget);
      expect(find.textContaining('Download (').hitTestable(), findsOneWidget);
    }
    return false;
  }

  for (final MapEntry(key: where, value: phone) in phones.entries) {
    for (final text in [1.0, 1.35, 2.0, 3.12]) {
      testWidgets(
        '12 songs, $where iPhone, text $text: to the last song and back',
        (t) async {
          final prompt = await open(t, phone, text);
          expect(t.takeException(), isNull);
          final cost = find.textContaining(_cost);
          expect(
            await swipeTo(t, find.text('Song 11'), -60),
            isTrue,
            reason: 'the last song',
          );
          expect(await swipeTo(t, cost, 60), isTrue, reason: 'the cost, again');
          expect(t.takeException(), isNull);
          await t.tap(find.text('Download (12)'));
          expect(prompt.downloads, 1);
          await t.tap(find.text('Later'));
          await t.pumpAndSettle();
          expect(find.byType(TransferDialog), findsNothing);
          expect(prompt.downloads, 1);
        },
        variant: TargetPlatformVariant.only(TargetPlatform.iOS),
      );
    }
  }

  testWidgets(
    'a whole library waiting: only the songs near the screen are built',
    (t) async {
      await open(t, phones['small']!, 1, count: 5000);
      expect(find.textContaining('Song ').evaluate().length, lessThan(60));
    },
    variant: TargetPlatformVariant.only(TargetPlatform.iOS),
  );

  testWidgets(
    'Android keeps its list, 260 high, scrolling by itself',
    (t) async {
      await open(t, phones['large']!, 1);
      final list = find.descendant(
        of: find.byType(TransferDialog),
        matching: find.byType(ListView),
      );
      expect(t.getSize(list).height, closeTo(260 - 16, 3));
      final cost = t.getRect(find.textContaining(_cost));
      await t.drag(list, const Offset(0, -400));
      await t.pumpAndSettle();
      expect(find.text('Song 11').hitTestable(), findsOneWidget);
      expect(t.getRect(find.textContaining(_cost)), cost);
      expect(find.textContaining('(home, the cable, or a'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );
}
