import 'package:mai_an_core/search_palette.dart';
import 'package:flutter/cupertino.dart' show CupertinoPageTransitionsBuilder;
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

import 'press_wave.dart';

/// Port of StreamripApp/ui/tokens.py (Apple HIG dark palette).
abstract final class Tokens {
  static const bg = Color(0xFF000000);
  static const surface = Color(0xFF1C1C1E);
  static const surface2 = Color(0xFF2C2C2E);
  static const surfaceElevated = Color(0xFF3A3A3C);

  /// Default accent. The Python app reads it from config `appearance.accent_color`.
  static const accent = Color(0xFFFFD60A);
  static const text = Color(0xFFFFFFFF);
  static const dim = Color(0xFF8E8E93);
  static const textTertiary = Color(0xFF636366);
  static const border = Color(0xFF38383A);

  /// BORDER_SUBTLE: translucent 10% white, for dividers and hairlines
  /// inside a surface. Not for outer edges: see [edge].
  static const borderSubtle = Color(0x1AFFFFFF);

  /// The outer edge of a card or panel in a scrolling list: opaque, so it
  /// reads as a clean line and never picks up colour from what is behind.
  static const edge = Color(0xFF3A3A3C);

  /// The outer edge of floating glass chrome ([GlassSurface]): opaque and a
  /// step brighter than [edge], so a pill stays outlined over blurred
  /// artwork without a translucent halo.
  static const glassEdge = Color(0xFF48484A);

  /// Edge stroke width, shared by cards and glass.
  static const edgeWidth = 1.0;

  /// [c] made opaque by laying it over [surface]: a translucent tint
  /// (`accent.withValues(alpha: 0.4)`) becomes the solid colour it would
  /// show on a card, so an edge in that tint stays crisp over anything.
  static Color solidEdge(Color c) =>
      c.a >= 1 ? c : Color.alphaBlend(c, surface);

  /// The one coloured edge: [c] (accent, category or status colour) at
  /// [tintEdgeAlpha] over [surface], opaque. For an active, selected or
  /// status-coloured container; a quiet container takes [edge] instead.
  static Color tintEdge(Color c) =>
      Color.alphaBlend(c.withValues(alpha: tintEdgeAlpha), surface);
  static const tintEdgeAlpha = 0.4;

  /// Apple-style dark glass chrome tokens (used with BackdropFilter).
  static const defaultGlassOpacity = 0.46;
  static const minGlassOpacity = 0.0;
  static const maxGlassOpacity = 1.0;

  /// The one scrim behind every floating top header ([PageHeader]): solid
  /// under the status bar and title, fading out below the last header row.
  static const headerScrim = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    stops: [0.0, 0.6, 1.0],
    colors: [bg, Color(0xCC000000), Color(0x00000000)],
  );

  /// Responsive horizontal gutter for Android phones (narrow vs standard).
  static double pagePad(BuildContext context) =>
      MediaQuery.sizeOf(context).width <= 360 ? s12 : s16;

  /// Horizontal inset for floating glass pills.
  static double dockPad(BuildContext context) =>
      MediaQuery.sizeOf(context).width <= 360 ? 10.0 : 14.0;
  static const amber = Color(0xFFFF9F0A);
  static const accentGreen = Color(0xFF30D158);
  static const accentRed = Color(0xFFFF453A);

  // LIB_*_COLOR: the library views' category colours.
  static const libArtist = Color(0xFFBF5AF2);
  static const libAlbum = Color(0xFF0A84FF);
  static const libTrack = Color(0xFF30D158);
  static const libPlaylist = Color(0xFFFF9F0A);
  static const libGenre = Color(0xFFFF375F);

  // Corner scale. Anything nested keeps concentric corners: inner radius =
  // outer radius - inset.
  /// Cards, panels, banners in a list.
  static const radiusCard = 14.0;

  /// Non-stadium pills: chip rows, filter pills, banners in a pill shape.
  static const radiusPill = 20.0;

  /// Artwork thumbnails.
  static const radiusThumb = 8.0;

  /// Small badges, tags and compact action chips.
  static const radiusChip = 8.0;

  /// Buttons, text fields and selectable rows.
  static const radiusControl = 10.0;

  /// Top corners of a bottom sheet; dialogs and hero artwork.
  static const radiusSheet = 22.0;

  /// A square icon tile of [size]: the same rounded-square shape at every
  /// size (40 → 10, 32 → 8, 28 → 7).
  static double tileRadius(double size) => size / 4;

  // Motion: one vocabulary so timings feel consistent across screens.
  static const motionFast = Duration(milliseconds: 160);
  static const motionBase = Duration(milliseconds: 220);
  static const motionSlow = Duration(milliseconds: 320);

  /// One song giving way to another: cover, background, names and the road
  /// all take this long, so it reads as one change.
  static const motionSong = Duration(milliseconds: 420);

  /// The wave out of a chevron as its row opens.
  static const motionWave = Duration(milliseconds: 560);

  /// How often small things that flicker in place are drawn (the bars of the
  /// song that plays, Punch's meter): 24 times a second. Each frame has the
  /// whole screen drawn again, and they look the same with fewer. Whatever
  /// travels, or follows a finger, keeps the screen's own rate.
  static const flickerFrame = Duration(microseconds: 41667);
  static const curveIn = Curves.easeOutCubic;
  static const curveOut = Curves.easeInCubic;

  // Spacing scale (4-pt grid).
  static const s4 = 4.0;
  static const s8 = 8.0;
  static const s12 = 12.0;
  static const s16 = 16.0;
  static const s24 = 24.0;

  /// The darkest HCT tone an accent may take: tone 42 keeps at least 3:1
  /// against the black background (WCAG non-text contrast).
  static const minAccentTone = 42.0;

  /// [c] with its tone raised to [minAccentTone] when it would sink into
  /// the black background. Hue and chroma are kept.
  static Color legibleAccent(Color c) {
    final hct = Hct.fromInt(c.toARGB32());
    if (hct.tone >= minAccentTone) return c;
    return Color(Hct.from(hct.hue, hct.chroma, minAccentTone).toInt());
  }

  /// Black or white, whichever reads better on [c] (labels and checkmarks
  /// drawn on the accent).
  static Color onAccent(Color c) {
    final l = c.computeLuminance();
    return (l + 0.05) / 0.05 >= 1.05 / (l + 0.05) ? bg : text;
  }

  static Color lightAccent(Color color) =>
      color == accent ? const Color(0xFF795D00) : _lightInk(color);

  /// [accentColor]: config `appearance.accent_color` (AppConfig), raised to
  /// a legible tone. Widgets read it as `Theme.of(context).colorScheme.primary`.
  /// [categoryStyle]: config `appearance.pill_style`; see [CategoryStyle].
  static ThemeData theme({
    Brightness brightness = Brightness.dark,
    Color accentColor = accent,
    CategoryStyle categoryStyle = CategoryStyle.harmonised,
  }) {
    final light = brightness == Brightness.light;
    final searchOnly = light && defaultTargetPlatform != TargetPlatform.iOS;
    final tones = light ? SurfaceTones.light : SurfaceTones.dark;
    accentColor = light ? lightAccent(accentColor) : legibleAccent(accentColor);
    final palette = CategoryPalette.resolve(
      accent: accentColor,
      style: categoryStyle,
      light: light,
    );
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accentColor,
          brightness: brightness,
        ).copyWith(
          primary: accentColor,
          onPrimary: onAccent(accentColor),
          surface: tones.surface,
          onSurface: tones.text,
          onSurfaceVariant: light ? tones.dim : null,
          outline: light ? tones.glassEdge : tones.border,
          // Material errors follow the same palette as the app's status labels.
          error: palette.danger,
          onError: searchOnly ? null : onAccent(palette.danger),
        );
    final input = InputDecorationTheme(
      filled: true,
      fillColor: tones.surface2,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(radiusPill),
        borderSide: BorderSide.none,
      ),
      hintStyle: TextStyle(color: tones.dim),
    );
    // Pixel's light Search tab uses the stock Material sheet and control
    // themes. Only iOS applies the full app theme in light mode.
    if (searchOnly) {
      return ThemeData(
        colorScheme: scheme,
        extensions: [palette],
        splashFactory: PressWave.factory,
        splashColor: PressWave.colorOf(accentColor),
        highlightColor: Colors.transparent,
        scaffoldBackgroundColor: tones.bg,
        dividerColor: tones.edge,
        inputDecorationTheme: input,
      );
    }
    return ThemeData(
      colorScheme: scheme,
      extensions: [palette],
      // A press answers under the finger; the row doesn't light up.
      splashFactory: PressWave.factory,
      splashColor: PressWave.colorOf(accentColor),
      highlightColor: Colors.transparent,
      scaffoldBackgroundColor: tones.bg,
      appBarTheme: AppBarTheme(
        backgroundColor: tones.bg,
        elevation: 0,
        scrolledUnderElevation: 0,
      ),
      // Predictive back on Android (manifest opts in); fade-forwards elsewhere.
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: PredictiveBackPageTransitionsBuilder(),
          TargetPlatform.iOS: CupertinoPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
        },
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor: tones.surface,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(radiusSheet),
          ),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: tones.surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard + 4),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: tones.surfaceElevated,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard),
        ),
      ),
      dividerColor: tones.border,
      // A fallback for any Material [Switch]; settings use AppSwitch. Without
      // it, M3 draws the off thumb in `outline` (near-black here) and the on
      // thumb in the seeded `onPrimary`.
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(text),
        trackColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.selected)
              ? accentColor
              : tones.surfaceElevated,
        ),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accentColor,
        inactiveTrackColor: tones.surface2,
        thumbColor: tones.text,
        overlayShape: SliderComponentShape.noOverlay,
      ),
      inputDecorationTheme: input,
    );
  }
}

/// The approved light surfaces and the original dark token values.
enum SurfaceTones {
  dark,
  light;

  bool get isLight => this == light;
  Color ink(Color c) => isLight ? _lightInk(c) : c;
  Color get bg => isLight ? const Color(0xFFFAF9F5) : Tokens.bg;
  Color get surface => isLight ? Colors.white : Tokens.surface;
  Color get surface2 => isLight ? const Color(0xFFE9E7E1) : Tokens.surface2;
  Color get surfaceElevated =>
      isLight ? const Color(0xFFD6D4CD) : Tokens.surfaceElevated;
  Color get text => isLight ? const Color(0xFF23231E) : Tokens.text;
  Color get dim => isLight ? const Color(0xFF5B5B53) : Tokens.dim;
  Color get dimOnTint => isLight ? dim : const Color(0xFFA3A3A8);
  Color get textTertiary => isLight ? dim : Tokens.textTertiary;
  Color get edge => isLight ? const Color(0xFFCCC9C0) : Tokens.edge;
  Color get glassEdge => isLight ? const Color(0xFFA9A69C) : Tokens.glassEdge;
  Color get border => isLight ? edge : Tokens.border;
  Color get borderSubtle => isLight ? Colors.black12 : Tokens.borderSubtle;
  Color solidEdge(Color c) => c.a >= 1 ? c : Color.alphaBlend(c, surface);
  Color tintEdge(Color c) =>
      solidEdge(c.withValues(alpha: Tokens.tintEdgeAlpha));
  LinearGradient get headerScrim => isLight
      ? LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          stops: Tokens.headerScrim.stops,
          colors: [bg, bg.withValues(alpha: .95), bg.withValues(alpha: 0)],
        )
      : Tokens.headerScrim;
}

/// Keep user hues but cap tone so small text also works on tinted pills.
Color _lightInk(Color c) {
  final hct = Hct.fromInt(c.toARGB32());
  if (hct.tone <= 34) return c;
  return Color(
    Hct.from(hct.hue, hct.chroma, 34).toInt(),
  ).withValues(alpha: c.a);
}

/// How the app's colours relate to the accent: config `appearance.pill_style`.
enum CategoryStyle {
  /// `"category"`: every colour keeps its own fixed value (the five
  /// category colours [Tokens.libArtist], ..., format badges, sources,
  /// status reds and greens).
  multi('category'),

  /// `"harmonised"`: every colour is drawn from around the accent, so
  /// screens stay colourful without the hues fighting it. The default.
  harmonised('harmonised');

  const CategoryStyle(this.config);

  /// The `pill_style` value.
  final String config;

  /// Unknown and missing values fall back to [harmonised]; so does the
  /// retired `"unified"` style.
  static CategoryStyle fromConfig(Object? raw) {
    final v = '${raw ?? ''}'.trim().toLowerCase();
    return switch (v) {
      'category' || 'multi' || 'multicolor' => multi,
      _ => harmonised,
    };
  }
}

/// The app's colour roles, resolved against the accent and [CategoryStyle].
///
/// [CategoryStyle.multi]: each colour keeps its fixed value.
/// [CategoryStyle.harmonised]: the five categories take hues a step around
/// the accent's; any other decorative colour goes through [decor] and any
/// status colour through [status], so nothing coloured sits outside the
/// accent's family.
@immutable
class CategoryPalette extends ThemeExtension<CategoryPalette> {
  CategoryPalette({
    this.light = false,
    required this.style,
    required this.accent,
    required this.artist,
    required this.album,
    required this.track,
    required this.playlist,
    required this.genre,
  });

  factory CategoryPalette.resolve({
    required Color accent,
    required CategoryStyle style,
    bool light = false,
  }) {
    final base = switch (style) {
      CategoryStyle.multi => CategoryPalette(
        style: CategoryStyle.multi,
        accent: accent,
        artist: Tokens.libArtist,
        album: Tokens.libAlbum,
        track: Tokens.libTrack,
        playlist: Tokens.libPlaylist,
        genre: Tokens.libGenre,
      ),
      CategoryStyle.harmonised => _harmonised(accent),
    };
    if (!light) return base;
    return base.copyWith(
      light: true,
      artist: _lightInk(base.artist),
      album: _lightInk(base.album),
      track: _lightInk(base.track),
      playlist: _lightInk(base.playlist),
      genre: _lightInk(base.genre),
    );
  }

  /// Hue steps (HCT degrees) from the accent, in view-bar order: playlists,
  /// genres, artists, albums, tracks. Artists sit on the accent itself.
  static const harmonySteps = (-44.0, -22.0, 0.0, 22.0, 44.0);

  /// How far either side of the accent [decor] spreads the colour wheel.
  static const decorSpread = 60.0;

  /// Below this chroma an accent has no hue to build around (silver, sand).
  static const _neutralChroma = 12.0;

  static CategoryPalette _harmonised(Color accent) {
    final a = Hct.fromInt(accent.toARGB32());
    final tone = a.tone.clamp(64.0, 82.0);
    Color at(double hue, double chroma) =>
        Color(Hct.from(hue % 360, chroma, tone).toInt());
    // A near-neutral accent (silver, sand) has no hue to step around: the
    // fixed category hues, muted, keep the types apart instead.
    if (a.chroma < _neutralChroma) {
      Color muted(Color c) => at(Hct.fromInt(c.toARGB32()).hue, 30);
      return CategoryPalette(
        style: CategoryStyle.harmonised,
        accent: accent,
        artist: muted(Tokens.libArtist),
        album: muted(Tokens.libAlbum),
        track: muted(Tokens.libTrack),
        playlist: muted(Tokens.libPlaylist),
        genre: muted(Tokens.libGenre),
      );
    }
    final chroma = a.chroma.clamp(28.0, 72.0);
    final (p, g, ar, al, t) = harmonySteps;
    return CategoryPalette(
      style: CategoryStyle.harmonised,
      accent: accent,
      playlist: at(a.hue + p, chroma),
      genre: at(a.hue + g, chroma),
      artist: at(a.hue + ar, chroma),
      album: at(a.hue + al, chroma),
      track: at(a.hue + t, chroma),
    );
  }

  final CategoryStyle style;
  final bool light;

  /// The (legible) accent the palette was built around.
  final Color accent;
  final Color artist;
  final Color album;
  final Color track;
  final Color playlist;
  final Color genre;

  bool get harmonised => style == CategoryStyle.harmonised;

  /// Memo for [decor] and [status]: both run inside build methods and
  /// painters, and an HCT round trip per call adds up in long lists.
  final _decorMemo = <int, Color>{};
  final _statusMemo = <int, Color>{};

  /// A decorative colour (a format badge, genre, source, section icon, ...)
  /// in this palette. Multi-Color: [c] unchanged. Harmonised: the five
  /// category colours become their roles; any other colour keeps its
  /// place on the colour wheel relative to the accent but squeezed into
  /// [decorSpread] degrees either side of it, so distinct colours stay
  /// distinct and all of them sit in the accent's family. Greys, white
  /// and black are left alone, and [c]'s alpha is kept.
  Color decor(Color c) {
    if (!harmonised && !light) return c;
    final argb = c.toARGB32();
    return _decorMemo[argb] ??= light
        ? _lightInk(harmonised ? _decor(c) : c)
        : _decor(c);
  }

  Color _decor(Color c) {
    final opaque = c.withAlpha(255).toARGB32();
    final role = switch (opaque) {
      0xFFBF5AF2 => artist, // Tokens.libArtist
      0xFF0A84FF => album, // Tokens.libAlbum
      0xFF30D158 => track, // Tokens.libTrack
      0xFFFF9F0A => playlist, // Tokens.libPlaylist
      0xFFFF375F => genre, // Tokens.libGenre
      _ => null,
    };
    if (role != null) return role.withAlpha((c.a * 255).round());
    final h = Hct.fromInt(opaque);
    if (h.chroma < 8) return c;
    final a = Hct.fromInt(accent.toARGB32());
    final tone = h.tone.clamp(52.0, 90.0);
    final Hct out;
    if (a.chroma < _neutralChroma) {
      out = Hct.from(h.hue, h.chroma.clamp(0.0, 30.0), tone);
    } else {
      var d = (h.hue - a.hue) % 360;
      if (d > 180) d -= 360;
      final hue = (a.hue + d * decorSpread / 180) % 360;
      out = Hct.from(
        hue,
        h.chroma.clamp(0.0, a.chroma.clamp(28.0, 72.0)),
        tone,
      );
    }
    return Color(out.toInt()).withAlpha((c.a * 255).round());
  }

  /// A status colour (danger red, success green, warning amber, medal
  /// gold) in this palette. Multi-Color: [c] unchanged. Harmonised:
  /// Material's harmonisation, which turns the hue at most 15 degrees toward
  /// the accent, so red still reads as red.
  Color status(Color c) {
    final argb = c.toARGB32();
    return _statusMemo.putIfAbsent(argb, () {
      final color =
          !harmonised || Hct.fromInt(accent.toARGB32()).chroma < _neutralChroma
          ? c
          : Color(
              Blend.harmonize(c.withAlpha(255).toARGB32(), accent.toARGB32()),
            ).withAlpha((c.a * 255).round());
      return light ? _lightInk(color) : color;
    });
  }

  Color source(String name) => decor(switch (name.toLowerCase()) {
    'qobuz' when light => const Color(0xFF864700),
    'deezer' when light => const Color(0xFF713D93),
    'soulseek' when light => const Color(0xFF1C684C),
    'tidal' => const Color(0xFF0A84FF),
    'soundcloud' => const Color(0xFFFF5500),
    'companion' => const Color(0xFF30D158),
    final key => Color(searchSourceColors[key] ?? Tokens.text.toARGB32()),
  });

  Color get danger => status(Tokens.accentRed);
  Color get success => status(Tokens.accentGreen);
  Color get warning => status(Tokens.amber);

  static CategoryPalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<CategoryPalette>() ??
        CategoryPalette.resolve(
          accent: theme.colorScheme.primary,
          style: CategoryStyle.harmonised,
        );
  }

  @override
  CategoryPalette copyWith({
    bool? light,
    CategoryStyle? style,
    Color? accent,
    Color? artist,
    Color? album,
    Color? track,
    Color? playlist,
    Color? genre,
  }) => CategoryPalette(
    light: light ?? this.light,
    style: style ?? this.style,
    accent: accent ?? this.accent,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    track: track ?? this.track,
    playlist: playlist ?? this.playlist,
    genre: genre ?? this.genre,
  );

  /// Theme animations swap palettes at the midpoint rather than blending:
  /// [decor] and [status] are rules, not colours, and a half-way palette
  /// would memo half-way colours.
  @override
  CategoryPalette lerp(CategoryPalette? other, double t) =>
      other is CategoryPalette && t >= 0.5 ? other : this;
}

/// Colour roles from the theme's [CategoryPalette]. Reading them registers
/// a dependency on the theme, so a widget repaints when the accent or the
/// colour style changes.
extension PaletteColors on BuildContext {
  SurfaceTones get tones =>
      Theme.of(this).extension<CategoryPalette>()?.light == true
      ? SurfaceTones.light
      : SurfaceTones.dark;
  CategoryPalette get palette => CategoryPalette.of(this);
  Color get danger => palette.danger;
  Color get success => palette.success;
  Color get warning => palette.warning;
  Color decor(Color c) => palette.decor(c);
  Color source(String name) => palette.source(name);
  Color status(Color c) => palette.status(c);
}

/// The library categories' glyphs: light outline shapes, so a list of them
/// reads calm. One place, so the view bar, rows and cards agree.
abstract final class CategoryIcons {
  static const playlist = Icons.playlist_play_rounded;
  static const genre = Icons.sell_outlined;
  static const artist = Icons.mic_none_rounded;
  static const album = Icons.album_outlined;
  static const track = Icons.music_note_outlined;
}

/// ui/widgets.py fmt_time: m:ss, minutes unbounded.
String fmtTime(Duration d) {
  final s = d.inSeconds < 0 ? 0 : d.inSeconds;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}
