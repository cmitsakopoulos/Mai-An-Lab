import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;

import '../ui/expandable_tile.dart' show ExpandChevron;
import '../ui/format_card.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'across.dart';
import 'settings_kit.dart';

/// A setting that is a quality (5.3): its row names the one in use, and
/// folds open to the [FormatCard].
class SettingsFormatTile extends StatefulWidget {
  const SettingsFormatTile({
    super.key,
    this.icon,
    required this.title,
    required this.value,
    required this.offers,
    required this.onChanged,
    this.subtitle,
    this.usual,
    this.says,
    this.auto,
    this.across,
  });

  /// Null inside a drive, whose rows have none.
  final IconData? icon;
  final String title;
  final String? subtitle;
  final FormatProfile? value;
  final List<FormatProfile> offers;
  final FormatProfile? usual;
  final String? Function(FormatProfile f)? says;
  final ({String label, String? says})? auto;
  final ValueChanged<FormatProfile?> onChanged;

  /// See [SettingsTile.across].
  final Across? across;

  @override
  State<SettingsFormatTile> createState() => _SettingsFormatTileState();
}

class _SettingsFormatTileState extends State<SettingsFormatTile>
    with ApartShown {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final w = widget, accent = context.palette.accent;
    final apart = apartOf(context, w.across);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsTile(
          leading: w.icon == null ? null : SettingsIcon(w.icon!),
          title: w.title,
          subtitle: w.subtitle,
          across: w.across,
          onApart: () {
            showApart();
            if (!_open) setState(() => _open = true);
          },
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                // In big type on a small screen the title keeps its room.
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.sizeOf(context).width * .28,
                ),
                child: Text(
                  w.value?.shortLabel ?? w.auto?.label ?? '',
                  textAlign: TextAlign.end,
                  style: TextStyle(color: context.tones.dim, fontSize: 14),
                ),
              ),
              const SizedBox(width: 4),
              ExpandChevron(expanded: _open, accent: accent),
            ],
          ),
          onTap: () => setState(() => _open = !_open),
        ),
        Reveal(
          child: !_open
              ? null
              : Padding(
                  padding: const EdgeInsets.fromLTRB(
                    SettingsStyle.hPad,
                    0,
                    SettingsStyle.hPad,
                    Tokens.s12,
                  ),
                  child: FormatCard(
                    value: w.value,
                    offers: w.offers,
                    usual: w.usual,
                    says: w.says,
                    auto: w.auto,
                    others: !apartShown
                        ? null
                        : (of) => DeviceDots(
                            standingAt(
                              apart,
                              (v) => switch (FormatProfile.tryParse(v)) {
                                final f? => of(f),
                                null => false,
                              },
                            ),
                            lit: true,
                          ),
                    wait: const Duration(milliseconds: 600),
                    onPick: w.onChanged,
                  ),
                ),
        ),
      ],
    );
  }
}
