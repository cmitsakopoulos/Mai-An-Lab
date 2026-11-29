import 'package:flutter/material.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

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

  /// BORDER_SUBTLE: translucent 10% white card edge.
  static const borderSubtle = Color(0x1AFFFFFF);

  /// Apple-style dark glass chrome tokens (used with BackdropFilter).
  static const defaultGlassOpacity = 0.46;
  static const minGlassOpacity = 0.0;
  static const maxGlassOpacity = 1.0;
  static const glassFill = Color(0x751C1C1E);
  static const glassFillDeep = Color(0x9E161618);
  static const glassBorder = Color(0x28FFFFFF);
  static const glassHighlight = Color(0x16FFFFFF);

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

  // QOBUZ_COLOR / DEEZER_COLOR: streaming source accents (ui/tokens.py).
  static const qobuz = Color(0xFFFF9F0A);
  static const deezer = Color(0xFFBF5AF2);

  static const radiusCard = 14.0;
  static const radiusPill = 20.0;
  static const radiusThumb = 8.0;

  // Motion: one vocabulary so timings feel consistent across screens.
  static const motionFast = Duration(milliseconds: 160);
  static const motionBase = Duration(milliseconds: 220);
  static const motionSlow = Duration(milliseconds: 320);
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

  /// [accentColor]: config `appearance.accent_color` (AppConfig), raised to
  /// a legible tone. Widgets read it as `Theme.of(context).colorScheme.primary`.
  /// [categoryStyle]: config `appearance.pill_style`; see [CategoryStyle].
  static ThemeData theme({
    Color accentColor = accent,
    CategoryStyle categoryStyle = CategoryStyle.harmonised,
  }) {
    accentColor = legibleAccent(accentColor);
    final scheme =
        ColorScheme.fromSeed(
          seedColor: accentColor,
          brightness: Brightness.dark,
        ).copyWith(
          primary: accentColor,
          onPrimary: onAccent(accentColor),
          surface: surface,
          onSurface: text,
          outline: border,
        );
    return ThemeData(
      colorScheme: scheme,
      extensions: [
        CategoryPalette.resolve(accent: accentColor, style: categoryStyle),
      ],
      scaffoldBackgroundColor: bg,
      appBarTheme: const AppBarTheme(
        backgroundColor: bg,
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
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: surface,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard + 4),
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: surfaceElevated,
        surfaceTintColor: Colors.transparent,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard),
        ),
      ),
      dividerColor: border,
      // A fallback for any Material [Switch]; settings use AppSwitch. Without
      // it, M3 draws the off thumb in `outline` (near-black here) and the on
      // thumb in the seeded `onPrimary`.
      switchTheme: SwitchThemeData(
        thumbColor: const WidgetStatePropertyAll(text),
        trackColor: WidgetStateProperty.resolveWith(
          (s) =>
              s.contains(WidgetState.selected) ? accentColor : surfaceElevated,
        ),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
      sliderTheme: SliderThemeData(
        activeTrackColor: accentColor,
        inactiveTrackColor: surface2,
        thumbColor: text,
        overlayShape: SliderComponentShape.noOverlay,
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: surface2,
        contentTextStyle: const TextStyle(color: text),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(radiusCard),
        ),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: surface2,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(radiusPill),
          borderSide: BorderSide.none,
        ),
        hintStyle: const TextStyle(color: dim),
      ),
    );
  }
}

/// How the library categories (Artists, Albums, Tracks, Playlists, Genres)
/// are coloured: config `appearance.pill_style`.
enum CategoryStyle {
  /// `"category"`: five fixed system colours ([Tokens.libArtist], ...).
  multi('category'),

  /// `"harmonised"`: analogous variants of the accent, so screens stay
  /// colourful without the hues fighting it. The default.
  harmonised('harmonised'),

  /// `"unified"`: every category in the accent.
  unified('unified');

  const CategoryStyle(this.config);

  /// The `pill_style` value.
  final String config;

  /// Unknown and missing values fall back to [harmonised].
  static CategoryStyle fromConfig(Object? raw) {
    final v = '${raw ?? ''}'.trim().toLowerCase();
    return switch (v) {
      'category' || 'multi' || 'multicolor' => multi,
      'unified' => unified,
      _ => harmonised,
    };
  }
}

/// Theme-aware category accents for Library, Search, and dialogs.
///
/// [CategoryStyle.multi]: each entity type keeps its own fixed colour.
/// [CategoryStyle.harmonised]: each type takes a hue a step around the
/// accent's. [CategoryStyle.unified]: every category resolves to the
/// accent, with [atDepth] providing subtle opacity stepping for nested
/// browse rows so hierarchy stays readable.
@immutable
class CategoryPalette extends ThemeExtension<CategoryPalette> {
  const CategoryPalette({
    required this.style,
    required this.artist,
    required this.album,
    required this.track,
    required this.playlist,
    required this.genre,
  });

  factory CategoryPalette.resolve({
    required Color accent,
    required CategoryStyle style,
  }) => switch (style) {
    CategoryStyle.unified => CategoryPalette(
      style: style,
      artist: accent,
      album: accent,
      track: accent,
      playlist: accent,
      genre: accent,
    ),
    CategoryStyle.multi => const CategoryPalette(
      style: CategoryStyle.multi,
      artist: Tokens.libArtist,
      album: Tokens.libAlbum,
      track: Tokens.libTrack,
      playlist: Tokens.libPlaylist,
      genre: Tokens.libGenre,
    ),
    CategoryStyle.harmonised => _harmonised(accent),
  };

  /// Hue steps (HCT degrees) from the accent, in view-bar order: playlists,
  /// genres, artists, albums, tracks. Artists sit on the accent itself.
  static const harmonySteps = (-44.0, -22.0, 0.0, 22.0, 44.0);

  static CategoryPalette _harmonised(Color accent) {
    final a = Hct.fromInt(accent.toARGB32());
    final tone = a.tone.clamp(64.0, 82.0);
    Color at(double hue, double chroma) =>
        Color(Hct.from(hue % 360, chroma, tone).toInt());
    // A near-neutral accent (silver, sand) has no hue to step around: the
    // fixed category hues, muted, keep the types apart instead.
    if (a.chroma < 12) {
      Color muted(Color c) => at(Hct.fromInt(c.toARGB32()).hue, 30);
      return CategoryPalette(
        style: CategoryStyle.harmonised,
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
      playlist: at(a.hue + p, chroma),
      genre: at(a.hue + g, chroma),
      artist: at(a.hue + ar, chroma),
      album: at(a.hue + al, chroma),
      track: at(a.hue + t, chroma),
    );
  }

  final CategoryStyle style;
  final Color artist;
  final Color album;
  final Color track;
  final Color playlist;
  final Color genre;

  /// Every category is the accent.
  bool get unified => style == CategoryStyle.unified;

  static CategoryPalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<CategoryPalette>() ??
        CategoryPalette.resolve(
          accent: theme.colorScheme.primary,
          style: CategoryStyle.harmonised,
        );
  }

  /// Subtle tonal stepping for nested hierarchy rows in unified mode so
  /// Genre → Artist → Album trees retain visual depth.
  Color atDepth(Color color, int depth) {
    if (!unified || depth <= 0) return color;
    final alpha = depth == 1 ? 0.78 : 0.60;
    return color.withValues(alpha: alpha);
  }

  @override
  CategoryPalette copyWith({
    CategoryStyle? style,
    Color? artist,
    Color? album,
    Color? track,
    Color? playlist,
    Color? genre,
  }) => CategoryPalette(
    style: style ?? this.style,
    artist: artist ?? this.artist,
    album: album ?? this.album,
    track: track ?? this.track,
    playlist: playlist ?? this.playlist,
    genre: genre ?? this.genre,
  );

  @override
  CategoryPalette lerp(CategoryPalette? other, double t) {
    if (other is! CategoryPalette) return this;
    return CategoryPalette(
      style: t < 0.5 ? style : other.style,
      artist: Color.lerp(artist, other.artist, t) ?? artist,
      album: Color.lerp(album, other.album, t) ?? album,
      track: Color.lerp(track, other.track, t) ?? track,
      playlist: Color.lerp(playlist, other.playlist, t) ?? playlist,
      genre: Color.lerp(genre, other.genre, t) ?? genre,
    );
  }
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
