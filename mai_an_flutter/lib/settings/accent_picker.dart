import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:material_color_utilities/material_color_utilities.dart';

import '../ui/frost.dart';
import '../ui/tokens.dart';

/// `#RRGGBB` for [c], the form `appearance.accent_color` stores.
String accentHex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

/// Opens the custom accent sheet seeded with [initial]; the chosen colour,
/// or null when dismissed.
Future<Color?> showAccentPicker(BuildContext context, Color initial) =>
    showFrostedSheet<Color>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => AccentPicker(initial: initial),
    );

/// A hue ring with vibrancy and brightness sliders, in HCT so equal steps
/// look equal. Brightness stops at [Tokens.minAccentTone], so every colour
/// it can make stays readable on the black background.
class AccentPicker extends StatefulWidget {
  const AccentPicker({super.key, required this.initial});

  final Color initial;

  static const maxTone = 92.0;
  static const maxChroma = 100.0;

  @override
  State<AccentPicker> createState() => _AccentPickerState();
}

class _AccentPickerState extends State<AccentPicker> {
  late double _hue, _chroma, _tone;
  late final _hex = TextEditingController();
  final _hexFocus = FocusNode();

  @override
  void initState() {
    super.initState();
    _load(widget.initial);
    _hex.text = accentHex(_color).substring(1);
  }

  @override
  void dispose() {
    _hex.dispose();
    _hexFocus.dispose();
    super.dispose();
  }

  void _load(Color c) {
    final h = Hct.fromInt(c.toARGB32());
    _hue = h.hue;
    _chroma = h.chroma.clamp(0.0, AccentPicker.maxChroma);
    _tone = h.tone.clamp(Tokens.minAccentTone, AccentPicker.maxTone);
  }

  Color get _color => _at(_hue, _chroma, _tone);

  static Color _at(double hue, double chroma, double tone) =>
      Color(Hct.from(hue, chroma, tone).toInt());

  /// A slider or the ring moved: the hex field follows unless being typed in.
  void _update(VoidCallback change) {
    setState(change);
    if (!_hexFocus.hasFocus) _hex.text = accentHex(_color).substring(1);
  }

  void _onHex(String v) {
    if (v.length != 6) return;
    final n = int.tryParse(v, radix: 16);
    if (n == null) return;
    setState(() => _load(Color(0xFF000000 | n)));
  }

  @override
  Widget build(BuildContext context) {
    final color = _color;
    final on = Tokens.onAccent(color);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        12,
        20,
        16 + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Center(
            child: Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: context.tones.dim.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            'Custom Accent',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: context.tones.text,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 18),
          Center(
            child: _HueRing(
              hue: _hue,
              color: color,
              onHue: (h) => _update(() => _hue = h),
            ),
          ),
          const SizedBox(height: 22),
          _GradientSlider(
            label: 'Vibrancy',
            value: _chroma,
            min: 0,
            max: AccentPicker.maxChroma,
            thumb: color,
            colors: [
              for (var i = 0; i <= 4; i++)
                _at(_hue, AccentPicker.maxChroma * i / 4, _tone),
            ],
            onChanged: (v) => _update(() => _chroma = v),
          ),
          const SizedBox(height: 14),
          _GradientSlider(
            label: 'Brightness',
            value: _tone,
            min: Tokens.minAccentTone,
            max: AccentPicker.maxTone,
            thumb: color,
            colors: [
              for (var i = 0; i <= 5; i++)
                _at(
                  _hue,
                  _chroma,
                  Tokens.minAccentTone +
                      (AccentPicker.maxTone - Tokens.minAccentTone) * i / 5,
                ),
            ],
            onChanged: (v) => _update(() => _tone = v),
          ),
          const SizedBox(height: 18),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _hex,
                  focusNode: _hexFocus,
                  onChanged: _onHex,
                  maxLength: 6,
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp('[0-9a-fA-F]')),
                  ],
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 15,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                  decoration: InputDecoration(
                    counterText: '',
                    isDense: true,
                    prefixText: '#  ',
                    prefixStyle: TextStyle(
                      color: context.tones.dim,
                      fontSize: 15,
                    ),
                    hintText: 'RRGGBB',
                    contentPadding: EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: color,
                  foregroundColor: on,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 14,
                  ),
                ),
                onPressed: () => Navigator.pop(context, color),
                child: const Text(
                  'Use Colour',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// The hue ring: drag or tap around it to pick a hue; the centre shows the
/// result as it will look.
class _HueRing extends StatelessWidget {
  const _HueRing({required this.hue, required this.color, required this.onHue});

  final double hue;
  final Color color;
  final ValueChanged<double> onHue;

  static const size = 208.0;
  static const stroke = 26.0;

  void _pick(Offset local) {
    final d = local - const Offset(size / 2, size / 2);
    if (d.distance < 8) return;
    final deg = math.atan2(d.dy, d.dx) * 180 / math.pi;
    onHue((deg + 360) % 360);
  }

  @override
  Widget build(BuildContext context) {
    final on = Tokens.onAccent(color);
    final a = hue * math.pi / 180;
    const r = (size - stroke) / 2;
    return Semantics(
      label: 'Hue',
      value: '${hue.round()} degrees',
      child: GestureDetector(
        onPanDown: (e) => _pick(e.localPosition),
        onPanUpdate: (e) => _pick(e.localPosition),
        child: SizedBox.square(
          dimension: size,
          child: Stack(
            children: [
              const Positioned.fill(
                child: CustomPaint(painter: _RingPainter()),
              ),
              Center(
                child: AnimatedContainer(
                  duration: Tokens.motionFast,
                  width: size - stroke * 2 - 28,
                  height: size - stroke * 2 - 28,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: color.withValues(alpha: 0.35),
                        blurRadius: 24,
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    accentHex(color),
                    style: TextStyle(
                      color: on,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                ),
              ),
              Positioned(
                left: size / 2 + r * math.cos(a) - 15,
                top: size / 2 + r * math.sin(a) - 15,
                child: Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: color,
                    shape: BoxShape.circle,
                    border: Border.all(color: context.tones.text, width: 3),
                    boxShadow: const [
                      BoxShadow(color: Color(0x66000000), blurRadius: 6),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter();

  /// Hues at an even chroma and tone, so the ring has no bright bands.
  static final _colors = [
    for (var h = 0; h <= 360; h += 10)
      Color(Hct.from(h % 360 * 1.0, 64, 70).toInt()),
  ];

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _HueRing.stroke
      ..shader = SweepGradient(colors: _colors).createShader(rect);
    canvas.drawCircle(
      rect.center,
      (size.shortestSide - _HueRing.stroke) / 2,
      paint,
    );
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) => false;
}

/// A labelled slider whose track is a gradient of what each position gives.
class _GradientSlider extends StatelessWidget {
  const _GradientSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.colors,
    required this.thumb,
    required this.onChanged,
  });

  final String label;
  final double value, min, max;
  final List<Color> colors;
  final Color thumb;
  final ValueChanged<double> onChanged;

  static const height = 28.0;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(left: 4, bottom: 8),
        child: Text(
          label,
          style: TextStyle(
            color: context.tones.dim,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
      Semantics(
        label: label,
        value: '${((value - min) / (max - min) * 100).round()}%',
        child: LayoutBuilder(
          builder: (context, box) {
            final w = box.maxWidth;
            void set(double x) => onChanged(
              (min + (x - height / 2) / (w - height) * (max - min)).clamp(
                min,
                max,
              ),
            );
            final t = ((value - min) / (max - min)).clamp(0.0, 1.0);
            return GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragDown: (e) => set(e.localPosition.dx),
              onHorizontalDragUpdate: (e) => set(e.localPosition.dx),
              child: SizedBox(
                height: height,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(colors: colors),
                          borderRadius: BorderRadius.circular(height / 2),
                          border: Border.all(color: context.tones.borderSubtle),
                        ),
                      ),
                    ),
                    Positioned(
                      left: t * (w - height),
                      child: Container(
                        width: height,
                        height: height,
                        decoration: BoxDecoration(
                          color: thumb,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: context.tones.text,
                            width: 3,
                          ),
                          boxShadow: const [
                            BoxShadow(color: Color(0x66000000), blurRadius: 5),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    ],
  );
}
