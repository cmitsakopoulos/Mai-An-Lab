import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/settings/groups.dart' show kAccentChoices;
import 'package:material_color_utilities/material_color_utilities.dart';
import 'package:mai_an_lab/player/ui/art_tint.dart';
import 'package:mai_an_lab/ui/frost.dart';
import 'package:mai_an_lab/ui/sliding_segmented.dart';
import 'package:mai_an_lab/ui/tokens.dart';

Widget _app(Widget child) => MaterialApp(
  theme: Tokens.theme(),
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('ArtPalette: missing file is null, a solid cover is its colour', (
    t,
  ) async {
    await t.runAsync(() async {
      expect(await ArtPalette.of('/nonexistent/cover.png'), isNull);
      final dir = Directory.systemTemp.createTempSync('art');
      addTearDown(() => dir.deleteSync(recursive: true));
      final rec = ui.PictureRecorder();
      Canvas(rec).drawRect(
        const Rect.fromLTWH(0, 0, 16, 16),
        Paint()..color = const Color(0xFFD02020),
      );
      final img = await rec.endRecording().toImage(16, 16);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      final f = File('${dir.path}/c.png')
        ..writeAsBytesSync(png!.buffer.asUint8List());
      final c = (await ArtPalette.of(f.path))!;
      expect(c.r, greaterThan(0.7));
      expect(c.g, lessThan(0.3));
    });
  });

  testWidgets('SlidingSegmented selects and slides the pill', (t) async {
    var sel = 'a';
    late StateSetter set;
    await t.pumpWidget(
      _app(
        SizedBox(
          width: 300,
          child: StatefulBuilder(
            builder: (_, s) {
              set = s;
              return SlidingSegmented<String>(
                segments: const [
                  Segment(value: 'a', label: 'A'),
                  Segment(value: 'b', label: 'B'),
                  Segment(value: 'c', label: 'C'),
                ],
                selected: sel,
                onSelect: (v) => set(() => sel = v),
                accent: Colors.amber,
              );
            },
          ),
        ),
      ),
    );
    final pill = find.byType(FractionallySizedBox);
    final x0 = t.getTopLeft(pill).dx;
    await t.tap(find.text('C'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 60));
    final mid = t.getTopLeft(pill).dx;
    await t.pumpAndSettle();
    final x1 = t.getTopLeft(pill).dx;
    expect(sel, 'c');
    expect(mid, greaterThan(x0));
    expect(mid, lessThan(x1)); // in flight, not snapped
    expect(x1 - x0, closeTo(2 * 294 / 3, 2));
  });

  testWidgets('SlidingSegmented iconOnly renders icons with tooltips', (
    t,
  ) async {
    var sel = 'tracks';
    await t.pumpWidget(
      _app(
        SizedBox(
          width: 300,
          child: StatefulBuilder(
            builder: (_, set) => SlidingSegmented<String>(
              segments: const [
                Segment(
                  value: 'tracks',
                  label: 'Tracks',
                  icon: Icons.music_note_rounded,
                ),
                Segment(
                  value: 'albums',
                  label: 'Albums',
                  icon: Icons.album_rounded,
                ),
              ],
              selected: sel,
              onSelect: (v) => set(() => sel = v),
              accent: Colors.amber,
              iconOnly: true,
            ),
          ),
        ),
      ),
    );
    expect(find.text('Tracks'), findsNothing);
    expect(find.byIcon(Icons.album_rounded), findsOneWidget);
    expect(find.byTooltip('Albums'), findsOneWidget);
    await t.tap(find.byIcon(Icons.album_rounded));
    await t.pumpAndSettle();
    expect(sel, 'albums');
  });

  testWidgets('GlassSurface and showFrostedSheet apply BackdropFilter', (
    t,
  ) async {
    await t.pumpWidget(
      _app(
        Builder(
          builder: (c) => GlassSurface(
            child: GlassCard(
              onTap: () => showFrostedSheet<void>(
                context: c,
                showDragHandle: true,
                builder: (_) => const SizedBox(height: 120, child: Text('S')),
              ),
              child: const Text('card'),
            ),
          ),
        ),
      ),
    );
    expect(find.byType(BackdropFilter), findsOneWidget);
    await t.tap(find.text('card'));
    await t.pumpAndSettle();
    expect(find.text('S'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNWidgets(2));
  });

  testWidgets('GlassScope at 100% opacity skips BackdropFilter (solid mode)', (
    t,
  ) async {
    await t.pumpWidget(
      _app(
        const GlassScope(
          opacity: 1.0,
          child: GlassSurface(child: Text('solid')),
        ),
      ),
    );
    expect(find.text('solid'), findsOneWidget);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('glass and cards: flat fill, opaque edges, no gradient', (
    t,
  ) async {
    await t.pumpWidget(
      _app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const GlassSurface(child: Text('glass')),
            GlassSurface(
              borderColor: Colors.amber.withValues(alpha: 0.4),
              child: const Text('tinted'),
            ),
            const GlassCard(child: Text('card')),
          ],
        ),
      ),
    );
    final decos = t
        .widgetList<DecoratedBox>(find.byType(DecoratedBox))
        .map((d) => d.decoration)
        .whereType<BoxDecoration>()
        .where((d) => d.border != null)
        .toList();
    expect(decos, hasLength(3));
    for (final d in decos) {
      expect(d.gradient, isNull);
      final side = (d.border! as Border).top;
      expect(side.color.a, 1.0);
      expect(side.width, Tokens.edgeWidth);
    }
    final card = t.widget<Container>(
      find.ancestor(of: find.text('card'), matching: find.byType(Container)),
    );
    final cardSide =
        ((card.decoration! as BoxDecoration).border! as Border).top;
    expect(cardSide.color, Tokens.edge);
    expect(Tokens.solidEdge(Colors.amber.withValues(alpha: 0.4)).a, 1.0);
    expect(Tokens.tintEdge(Colors.amber).a, 1.0);
    expect(Tokens.tileRadius(40), 10);
  });

  testWidgets('ShellInsets propagates bottom clearance', (t) async {
    double? seen;
    await t.pumpWidget(
      _app(
        ShellInsets(
          bottom: 132,
          child: Builder(
            builder: (c) {
              seen = ShellInsets.bottomOf(c);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    expect(seen, 132);
  });

  testWidgets('CategoryPalette: Multi-Color keeps every colour fixed', (
    t,
  ) async {
    const accent = Color(0xFF00E5FF);
    CategoryPalette? multi;
    ThemeData? theme;

    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(
          accentColor: accent,
          categoryStyle: CategoryStyle.multi,
        ),
        home: Builder(
          builder: (c) {
            multi = CategoryPalette.of(c);
            theme = Theme.of(c);
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(multi!.harmonised, isFalse);
    expect(multi!.artist, Tokens.libArtist);
    expect(multi!.album, Tokens.libAlbum);
    expect(multi!.track, Tokens.libTrack);
    expect(multi!.playlist, Tokens.libPlaylist);
    expect(multi!.genre, Tokens.libGenre);
    expect(multi!.danger, Tokens.accentRed);
    expect(multi!.success, Tokens.accentGreen);
    expect(multi!.warning, Tokens.amber);
    expect(multi!.decor(const Color(0xFF32D2F2)), const Color(0xFF32D2F2));
    expect(theme!.colorScheme.error, Tokens.accentRed);
  });

  group('accent and category colours', () {
    test('appearance follows the OS unless a theme was chosen', () {
      Brightness? choice(String values) =>
          AppConfig.parse('[appearance]\n$values').themeBrightness;
      expect(choice(''), isNull);
      expect(choice('theme_mode="system"'), isNull);
      expect(choice('theme_mode="unexpected"'), isNull);
      expect(choice('theme="Dark"'), Brightness.dark);
      expect(choice('theme_mode="light"\ntheme="dark"'), Brightness.light);
    });

    test('light category and source inks stay legible for every accent', () {
      for (final (_, hex) in kAccentChoices) {
        for (final style in CategoryStyle.values) {
          final theme = Tokens.theme(
            brightness: Brightness.light,
            accentColor: AppConfig.parseAccent(hex)!,
            categoryStyle: style,
          );
          final palette = theme.extension<CategoryPalette>()!;
          expect(palette.style, style);
          expect(theme.brightness, Brightness.light);
          for (final ink in [
            palette.album,
            palette.track,
            palette.artist,
            palette.danger,
            palette.success,
            palette.warning,
            palette.source('qobuz'),
            palette.source('deezer'),
            palette.source('soulseek'),
          ]) {
            final fill = Color.alphaBlend(
              ink.withValues(alpha: .22),
              theme.scaffoldBackgroundColor,
            );
            expect(
              (fill.computeLuminance() + .05) / (ink.computeLuminance() + .05),
              greaterThanOrEqualTo(4.5),
              reason: '$hex $style $ink',
            );
          }
        }
      }
    });

    double hueGap(double a, double b) {
      final d = (a - b).abs() % 360;
      return d > 180 ? 360 - d : d;
    }

    test('pill_style parses, missing or unknown means harmonised', () {
      expect(CategoryStyle.fromConfig(null), CategoryStyle.harmonised);
      expect(CategoryStyle.fromConfig('bogus'), CategoryStyle.harmonised);
      expect(CategoryStyle.fromConfig('Category'), CategoryStyle.multi);
      // The retired Unified style falls back to Harmonised.
      expect(CategoryStyle.fromConfig(' unified '), CategoryStyle.harmonised);
      for (final s in CategoryStyle.values) {
        expect(CategoryStyle.fromConfig(s.config), s);
      }
      expect(
        LibraryTabs.fromToml(null).categoryStyle,
        CategoryStyle.harmonised,
      );
    });

    test('harmonised: five distinct hues stepped around the accent', () {
      for (final (_, hex) in kAccentChoices) {
        final accent = AppConfig.parseAccent(hex)!;
        final p = CategoryPalette.resolve(
          accent: accent,
          style: CategoryStyle.harmonised,
        );
        final cs = [p.playlist, p.genre, p.artist, p.album, p.track];
        expect(cs.toSet(), hasLength(5), reason: hex);
        for (final c in cs) {
          // Every category stays readable on black.
          expect(
            Hct.fromInt(c.toARGB32()).tone,
            greaterThanOrEqualTo(63),
            reason: hex,
          );
        }
        final a = Hct.fromInt(accent.toARGB32());
        if (a.chroma >= 12) {
          expect(
            hueGap(Hct.fromInt(p.artist.toARGB32()).hue, a.hue),
            lessThan(6),
            reason: hex,
          );
        }
      }
    });

    test('harmonised: decorative colours move into the accent family', () {
      // Format badge, source and genre colours from around the wheel.
      const fixed = [
        Color(0xFF32D2F2), Color(0xFF5E5CE6), Color(0xFFFF5500), //
        Color(0xFF00E676), Color(0xFFE040FB), Color(0xFF26C6DA),
      ];
      for (final (_, hex) in kAccentChoices) {
        final accent = AppConfig.parseAccent(hex)!;
        final a = Hct.fromInt(accent.toARGB32());
        final p = CategoryPalette.resolve(
          accent: accent,
          style: CategoryStyle.harmonised,
        );
        final out = [for (final c in fixed) p.decor(c)];
        // Distinct in, distinct out.
        expect(out.toSet(), hasLength(fixed.length), reason: hex);
        for (final c in out) {
          final h = Hct.fromInt(c.toARGB32());
          expect(h.tone, greaterThanOrEqualTo(51), reason: hex);
          if (a.chroma >= 12) {
            expect(
              hueGap(h.hue, a.hue),
              lessThanOrEqualTo(CategoryPalette.decorSpread + 1),
              reason: hex,
            );
          }
        }
        // The category colours become their harmonised roles.
        expect(p.decor(Tokens.libAlbum), p.album, reason: hex);
        // Alpha survives; greys are left alone.
        expect(p.decor(const Color(0x8032D2F2)).a, closeTo(0.5, 0.01));
        expect(p.decor(Tokens.dim), Tokens.dim);
      }
    });

    test('harmonised: status colours lean toward the accent, keep meaning', () {
      final p = CategoryPalette.resolve(
        accent: const Color(0xFF0A84FF), // blue
        style: CategoryStyle.harmonised,
      );
      final red = Hct.fromInt(Tokens.accentRed.toARGB32()).hue;
      final moved = Hct.fromInt(p.danger.toARGB32()).hue;
      expect(p.danger, isNot(Tokens.accentRed));
      // Material's harmonisation turns at most 15 degrees.
      expect(hueGap(moved, red), lessThanOrEqualTo(15.5));
      expect(p.status(p.danger.withValues(alpha: 0.4)).a, closeTo(0.4, 0.01));
    });

    test('dark accents are lifted; presets are left alone', () {
      const navy = Color(0xFF101830);
      final lifted = Tokens.legibleAccent(navy);
      expect(
        Hct.fromInt(lifted.toARGB32()).tone,
        closeTo(Tokens.minAccentTone, 1),
      );
      for (final (name, hex) in kAccentChoices) {
        final c = AppConfig.parseAccent(hex)!;
        expect(Tokens.legibleAccent(c), c, reason: name);
      }
      expect(Tokens.onAccent(const Color(0xFFFFD60A)), Tokens.bg);
      expect(Tokens.onAccent(const Color(0xFF5E5CE6)), Tokens.text);
    });
  });
}
