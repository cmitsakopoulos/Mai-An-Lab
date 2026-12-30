// 5.2 R4: the widgets Search now shares with the Library.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/track_row.dart';
import 'package:mai_an_lab/ui/expandable_tile.dart';
import 'package:mai_an_lab/ui/media_row.dart';
import 'package:mai_an_lab/ui/progress_banner.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Widget host(Widget child) => MaterialApp(
  theme: Tokens.theme(),
  home: Scaffold(body: Column(children: [child])),
);

const _track = Track(
  id: 1,
  path: '/m/1.flac',
  title: 'Blue',
  artist: 'Sine',
  album: 'Tones',
  duration: 200,
  format: 'flac',
);

void main() {
  testWidgets('ProgressBanner: bar, status, optional action', (tester) async {
    var stopped = 0;
    await tester.pumpWidget(
      host(
        ProgressBanner(
          value: null,
          status: 'Asking Soulseek… 34 people',
          action: TextButton(
            onPressed: () => stopped++,
            child: const Text('Stop'),
          ),
        ),
      ),
    );
    final bar = tester.widget<LinearProgressIndicator>(
      find.byType(LinearProgressIndicator),
    );
    expect(bar.value, isNull, reason: 'indeterminate');
    expect(find.text('Asking Soulseek… 34 people'), findsOneWidget);
    await tester.tap(find.text('Stop'));
    expect(stopped, 1);

    await tester.pumpWidget(
      host(const ProgressBanner(value: 0.4, status: 's')),
    );
    expect(
      tester
          .widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator))
          .value,
      0.4,
    );
    expect(find.byType(TextButton), findsNothing);
  });

  testWidgets('ExpandableTile turns its chevron a quarter when open', (
    tester,
  ) async {
    Future<double> turns(bool expanded) async {
      await tester.pumpWidget(
        host(
          ExpandableTile(
            icon: Icons.album,
            accent: Colors.amber,
            indent: 0,
            title: 'Tones',
            subtitle: '3 tracks',
            expanded: expanded,
            onTap: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      return tester
          .widget<AnimatedRotation>(find.byType(AnimatedRotation))
          .turns;
    }

    expect(await turns(false), 0);
    expect(await turns(true), 0.25);
    expect(find.byType(ExpandChevron), findsOneWidget);
  });

  testWidgets('a row that opens answers with a wave, not by lighting up', (
    tester,
  ) async {
    Future<void> pump(bool expanded) => tester.pumpWidget(
      host(
        ExpandableTile(
          icon: Icons.album,
          accent: Colors.amber,
          indent: 0,
          title: 'Tones',
          subtitle: '3 tracks',
          expanded: expanded,
          trailing: const [Text('own')],
          onTap: () {},
        ),
      ),
    );
    CustomPainter? wave() => tester
        .widget<CustomPaint>(
          find
              .descendant(
                of: find.byType(ExpandChevron),
                matching: find.byType(CustomPaint),
              )
              .first,
        )
        .painter;

    await pump(false);
    expect(wave(), isNull, reason: 'nothing is kept for a row never opened');
    final row = Theme.of(tester.element(find.text('Tones')));
    expect(row.splashFactory, NoSplash.splashFactory);
    expect(row.highlightColor, Colors.transparent);
    // A button in the row still lights up.
    final own = Theme.of(tester.element(find.text('own')));
    expect(own.splashFactory, isNot(NoSplash.splashFactory));

    final size = tester.getSize(find.byType(ExpandableTile));
    await pump(true);
    await tester.pump(const Duration(milliseconds: 200));
    expect(wave(), isNotNull);
    expect(tester.hasRunningAnimations, isTrue);
    expect(tester.getSize(find.byType(ExpandableTile)), size);
    await tester.pumpAndSettle();
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('Reduce Motion: the chevron turns at once, without a wave', (
    tester,
  ) async {
    // One theme: a new one would fade in, which is an animation too.
    final theme = Tokens.theme();
    Future<void> pump(bool open) => tester.pumpWidget(
      MaterialApp(
        theme: theme,
        home: MediaQuery(
          data: const MediaQueryData(disableAnimations: true),
          child: ExpandChevron(expanded: open, accent: Colors.amber),
        ),
      ),
    );
    await pump(false);
    await pump(true);
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('TrackRow is a MediaRow: duration, cloud, selection', (
    tester,
  ) async {
    await tester.pumpWidget(host(const TrackRow(track: _track)));
    expect(find.byType(MediaRow), findsOneWidget);
    expect(find.text('3:20'), findsOneWidget);
    expect(find.text('Sine  ·  Tones'), findsOneWidget);
    expect(tester.getSize(find.byType(MediaRow)).height, lessThanOrEqualTo(64));

    // One this phone streams: the same row, with a cloud for its format.
    Track far({bool canGet = true}) => Track(
      id: 2,
      path: '',
      title: 'Far',
      artist: 'Sine',
      album: 'Tones',
      duration: 10,
      format: 'flac',
      onPhone: false,
      canGet: canGet,
      place: 'on Server',
    );
    double opacity() =>
        tester.widget<AnimatedOpacity>(find.byType(AnimatedOpacity)).opacity;
    await tester.pumpWidget(host(TrackRow(track: far())));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.cloud_rounded), findsOneWidget);
    expect(find.text('FLAC'), findsNothing);
    expect(find.text('0:10'), findsOneWidget);
    expect(find.text('Sine  ·  Tones'), findsOneWidget);
    expect(opacity(), 1);

    // Nothing connected has it: dimmed, and where it is.
    await tester.pumpWidget(host(TrackRow(track: far(canGet: false))));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.cloud_off_rounded), findsOneWidget);
    expect(find.text('Sine  ·  on Server'), findsOneWidget);
    expect(opacity(), 0.55);

    await tester.pumpWidget(
      host(TrackRow(track: _track, selected: true, onTap: () {})),
    );
    expect(tester.widget<Checkbox>(find.byType(Checkbox)).value, isTrue);
  });

  testWidgets('MediaRow takes a caller trailing slot (Search rows)', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(
        const MediaRow(
          badge: 'FLAC',
          title: 'Tones',
          subtitle: 'Sine · 7 files',
          trailing: Icon(Icons.download_rounded),
        ),
      ),
    );
    expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    expect(find.text('FLAC'), findsOneWidget);
  });
}
