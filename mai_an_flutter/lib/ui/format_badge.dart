import 'package:flutter/material.dart';

import 'playing_bars.dart';
import 'tokens.dart';

/// Vibrant, distinct colour per audio format tag so formats are scannable at a
/// glance and bleed colour cleanly through frosted glass pills.
Color formatBadgeColor(String badge) {
  final key = badge.trim().toUpperCase();
  return switch (key) {
    'FLAC' => const Color(0xFF32D2F2), // crisp lossless cyan
    'MP3' => const Color(0xFFFF9F0A), // warm amber
    'WAV' || 'AIFF' || 'AIF' || 'PCM' => const Color(0xFF5E5CE6), // indigo
    'ALAC' || 'M4A' || 'AAC' || 'MP4' => const Color(0xFFFF375F), // coral rose
    'OGG' || 'OPUS' || 'OGA' => const Color(0xFF30D158), // emerald
    'DSD' || 'DSF' || 'DFF' => const Color(0xFFBF5AF2), // royal violet
    'WV' || 'APE' || 'WMA' || 'MPC' => const Color(0xFF64D2FF), // sky
    _ => _fallbackColor(key),
  };
}

const _fallbackPalette = [
  Color(0xFF32D2F2),
  Color(0xFF30D158),
  Color(0xFFFF9F0A),
  Color(0xFFFF375F),
  Color(0xFFBF5AF2),
  Color(0xFF5E5CE6),
  Color(0xFFFFD60A),
];

Color _fallbackColor(String key) {
  if (key.isEmpty) return Tokens.dim;
  var hash = 0;
  for (final code in key.codeUnits) {
    hash = (hash * 31 + code) & 0x7fffffff;
  }
  return _fallbackPalette[hash % _fallbackPalette.length];
}

/// Colour-coded pill badge for a track's audio format (FLAC, MP3, ALAC, ...).
enum FormatBadgeTone { hiRes, lossless, lossy }

class FormatBadge extends StatelessWidget {
  const FormatBadge({
    super.key,
    required this.label,
    this.highlighted = false,
    this.moves = true,
    this.compact = false,
    this.tone,
  });

  final String label;

  /// Its song plays: bars dance behind the letters ([BarsDance]).
  final bool highlighted;

  /// Whether that song moves: paused, the bars stand.
  final bool moves;
  final bool compact;
  final FormatBadgeTone? tone;

  @override
  Widget build(BuildContext context) {
    final color = context.decor(switch (tone) {
      FormatBadgeTone.hiRes when context.tones.isLight => const Color(
        0xFF165D96,
      ),
      FormatBadgeTone.lossless when context.tones.isLight => const Color(
        0xFF426518,
      ),
      FormatBadgeTone.lossy when context.tones.isLight => const Color(
        0xFF8B450A,
      ),
      FormatBadgeTone.hiRes => const Color(0xFFBF5AF2),
      FormatBadgeTone.lossless => const Color(0xFF32D2F2),
      FormatBadgeTone.lossy => const Color(0xFFFF9F0A),
      null => formatBadgeColor(label),
    });
    final plays = highlighted && !compact;
    final letters = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.clip,
      style: TextStyle(
        fontSize: 9,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.3,
        // Clear of the bars behind them.
        color: plays ? context.tones.text : color,
      ),
    );
    return Container(
      width: compact ? null : 42,
      height: compact ? null : 21,
      padding: compact
          ? const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5)
          : null,
      alignment: compact || plays ? null : Alignment.center,
      // Outline style (5.3): no fill, a crisp border and solid letters in the
      // same colour, so the badge reads as one shape. The playing row gets a
      // faint fill with bars dancing in it.
      decoration: BoxDecoration(
        color: highlighted
            ? color.withValues(alpha: context.tones.isLight ? 0.10 : 0.16)
            : Colors.transparent,
        border: Border.all(color: color, width: compact ? 1.0 : 1.25),
        borderRadius: BorderRadius.circular(compact ? 4 : 5),
      ),
      child: plays
          ? ClipRRect(
              borderRadius: BorderRadius.circular(3.75),
              child: BarsDance(
                moves: moves,
                builder: (context, dance) => CustomPaint(
                  painter: BarsBehind(dance, color.withValues(alpha: .34)),
                  child: Center(child: letters),
                ),
              ),
            )
          : letters,
    );
  }
}
