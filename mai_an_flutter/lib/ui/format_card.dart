import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatFamily, FormatProfile;

import 'tokens.dart';

/// The one card a file type and bitrate are chosen on (5.3), wherever a
/// quality is: a song's menu, Devices & Sync, the player. The types stand
/// side by side, and under them the bitrates of the one chosen; a type with
/// one file to it says there what that is. The household's default, [usual],
/// is marked.
class FormatCard extends StatefulWidget {
  const FormatCard({
    super.key,
    required this.value,
    required this.offers,
    required this.onPick,
    this.usual,
    this.says,
    this.auto,
    this.wait = Duration.zero,
  });

  /// The one in use; null is [auto].
  final FormatProfile? value;
  final List<FormatProfile> offers;
  final FormatProfile? usual;

  /// What one means here, such as its size. For [FormatProfile.original],
  /// what the file itself is.
  final String? Function(FormatProfile f)? says;

  /// Leaves the choice to the app, a type of its own in front.
  final ({String label, String? says})? auto;

  /// How long a choice stands before [onPick] hears of it, so that going
  /// through a type to its bitrate is one choice.
  final Duration wait;
  final ValueChanged<FormatProfile?> onPick;

  @override
  State<FormatCard> createState() => _FormatCardState();
}

class _FormatCardState extends State<FormatCard> {
  late FormatProfile? _now = widget.value;
  Timer? _timer;

  @override
  void didUpdateWidget(FormatCard old) {
    super.didUpdateWidget(old);
    if (widget.value != old.value && _timer?.isActive != true) {
      _now = widget.value;
    }
  }

  @override
  void dispose() {
    // Put away before it was told: it still counts.
    if (_timer?.isActive ?? false) {
      _timer!.cancel();
      final f = _now, tell = widget.onPick;
      scheduleMicrotask(() => tell(f));
    }
    super.dispose();
  }

  void _pick(FormatProfile? f) {
    if (f == _now) return;
    setState(() => _now = f);
    _timer?.cancel();
    if (widget.wait == Duration.zero) return widget.onPick(f);
    _timer = Timer(widget.wait, () {
      if (f != widget.value) widget.onPick(f);
    });
  }

  void _type(FormatFamily to) {
    if (_now?.family == to) return;
    final usual = widget.usual;
    _pick(
      (_now ?? usual ?? FormatProfile.opus192).inFamily(
        to,
        usual: usual,
        among: widget.offers,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = _now, usual = widget.usual, auto = widget.auto;
    final types = {for (final f in widget.offers) f.family};
    final rates = [
      if (now != null && now.isLossy)
        for (final f in widget.offers)
          if (f.family == now.family) f,
    ]..sort((a, b) => a.bitrateKbps!.compareTo(b.bitrateKbps!));
    final says = now == null
        ? auto?.says
        : widget.says?.call(now) ??
              (now == FormatProfile.original
                  ? 'The same file, unchanged'
                  : rates.isEmpty
                  ? now.subtitle
                  : null);
    final dim = TextStyle(color: context.tones.dim, fontSize: 12.5);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _Row([
          if (auto != null)
            _Choice(auto.label, on: now == null, onTap: () => _pick(null)),
          for (final t in types)
            _Choice(
              t.label,
              on: now?.family == t,
              usual: usual?.family == t,
              onTap: () => _type(t),
            ),
        ]),
        const SizedBox(height: Tokens.s8),
        ConstrainedBox(
          constraints: const BoxConstraints(minHeight: _height),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (rates.isNotEmpty) ...[
                SizedBox(
                  width:
                      rates.length *
                      46 *
                      (MediaQuery.textScalerOf(context).scale(13) / 13).clamp(
                        1,
                        1.7,
                      ),
                  child: _Row([
                    for (final f in rates)
                      _Choice(
                        '${f.bitrateKbps}',
                        says: '${f.bitrateKbps} kbps',
                        on: f == now,
                        usual: f == usual,
                        onTap: () => _pick(f),
                      ),
                  ]),
                ),
                Text('kbps', style: dim),
              ],
              if (says != null) Text(says, style: dim),
              if (now != null && now == usual) const _Default(),
            ],
          ),
        ),
      ],
    );
  }
}

const _height = 38.0;

class _Choice {
  const _Choice(
    this.label, {
    required this.on,
    required this.onTap,
    this.usual = false,
    this.says,
  });
  final String label;
  final bool on;
  final bool usual;
  final String? says;
  final VoidCallback onTap;
}

/// Choices side by side in one frame, each as wide as its word asks; what
/// doesn't fit in big type goes on a second line.
class _Row extends StatelessWidget {
  const _Row(this.choices);
  final List<_Choice> choices;

  @override
  Widget build(BuildContext context) {
    final tones = context.tones, accent = Theme.of(context).colorScheme.primary;
    final scaler = MediaQuery.textScalerOf(context);
    const style = TextStyle(fontSize: 13, fontWeight: FontWeight.w600);
    double least(String s) {
      final p = TextPainter(
        text: TextSpan(
          text: s,
          style: DefaultTextStyle.of(context).style.merge(style),
        ),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
      )..layout();
      final w = p.width + 14;
      p.dispose();
      return w;
    }

    final widths = [for (final c in choices) least(c.label)];
    final need = widths.fold(0.0, (a, b) => a + b);
    Widget one(_Choice c, double width) => SizedBox(
      width: width,
      child: Semantics(
        button: true,
        inMutuallyExclusiveGroup: true,
        selected: c.on,
        label: '${c.says ?? c.label}${c.usual ? ', the default' : ''}',
        excludeSemantics: true,
        onTap: c.onTap,
        child: InkWell(
          onTap: c.onTap,
          borderRadius: BorderRadius.circular(Tokens.radiusControl),
          child: AnimatedContainer(
            duration: Tokens.motionFast,
            constraints: const BoxConstraints(minHeight: _height),
            decoration: BoxDecoration(
              color: c.on ? accent.withValues(alpha: .16) : Colors.transparent,
              borderRadius: BorderRadius.circular(Tokens.radiusControl),
              border: Border.all(
                color: c.on ? accent : Colors.transparent,
                width: 1.5,
              ),
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    c.label,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.visible,
                    style: style.copyWith(color: c.on ? tones.text : tones.dim),
                  ),
                ),
                if (c.usual)
                  Positioned(
                    bottom: 3,
                    child: Container(
                      width: 12,
                      height: 2,
                      decoration: BoxDecoration(
                        color: accent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    return Material(
      color: tones.text.withValues(alpha: .07),
      borderRadius: BorderRadius.circular(Tokens.radiusControl),
      clipBehavior: Clip.antiAlias,
      child: LayoutBuilder(
        builder: (context, box) {
          final more = (box.maxWidth - need) / choices.length;
          final row = Row(
            children: [
              for (final (i, c) in choices.indexed)
                one(c, widths[i] + (more > 0 ? more : 0)),
            ],
          );
          return more >= 0
              ? row
              : Wrap(
                  children: [
                    for (final (i, c) in choices.indexed) one(c, widths[i]),
                  ],
                );
        },
      ),
    );
  }
}

class _Default extends StatelessWidget {
  const _Default();

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(
      color: Theme.of(context).colorScheme.primary.withValues(alpha: .16),
      borderRadius: BorderRadius.circular(99),
    ),
    child: Text(
      'Default',
      style: TextStyle(
        color: context.tones.text,
        fontSize: 10.5,
        fontWeight: FontWeight.w600,
      ),
    ),
  );
}
