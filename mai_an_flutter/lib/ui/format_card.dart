import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatFamily, FormatProfile;

import 'slide_choice.dart';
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
    this.others,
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

  /// What stands at the corner of the choices other devices made.
  final Widget? Function(bool Function(FormatProfile f) of)? others;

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
        SlideChoice<FormatFamily?>(
          value: now?.family,
          onChanged: (t) => t == null ? _pick(null) : _type(t),
          options: [
            if (auto != null) SlideOption(null, auto.label),
            for (final t in types)
              SlideOption(
                t,
                t.label,
                marked: usual?.family == t,
                corner: widget.others?.call((f) => f.family == t),
              ),
          ],
        ),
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
                      48 *
                      (MediaQuery.textScalerOf(context).scale(13) / 13).clamp(
                        1,
                        1.7,
                      ),
                  child: SlideChoice<FormatProfile>(
                    value: now!,
                    onChanged: _pick,
                    options: [
                      for (final f in rates)
                        SlideOption(
                          f,
                          '${f.bitrateKbps}',
                          says: '${f.bitrateKbps} kbps',
                          marked: f == usual,
                          corner: widget.others?.call((x) => x == f),
                        ),
                    ],
                  ),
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

const _height = 40.0;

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
