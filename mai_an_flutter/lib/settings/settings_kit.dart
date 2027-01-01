import 'dart:async';

import 'package:flutter/material.dart';

import '../ui/anchored_menu.dart';
import '../ui/app_switch.dart';
import '../ui/expandable_tile.dart' show ExpandChevron, QuietPress;
import '../ui/frost.dart';
import '../ui/reveal.dart';
import '../ui/slide_choice.dart';
import '../ui/tokens.dart';
import 'across.dart';

export '../ui/app_switch.dart';

/// The one visual language for every Settings page: grouped inset sections
/// of uniform rows. A page is a list of [SettingsSection]s; a section is a
/// list of rows ([SettingsTile] and its variants, or [SettingsCustomTile]
/// for panels that are not rows). Dividers, padding and type come from here,
/// never from the page.
abstract final class SettingsStyle {
  static const hPad = 16.0;
  static const vPad = 11.0;
  static const minRowHeight = 50.0;
  static const iconBadge = 30.0;
  static const iconGap = 12.0;

  /// Where a divider starts under a row with a leading icon badge.
  static const iconIndent = hPad + iconBadge + iconGap;

  static TextStyle title(BuildContext context) => TextStyle(
    color: context.tones.text,
    fontSize: 15,
    fontWeight: FontWeight.w500,
    height: 1.25,
  );
  static TextStyle subtitle(BuildContext context) =>
      TextStyle(color: context.tones.dim, fontSize: 12, height: 1.3);
  static TextStyle value(BuildContext context) =>
      TextStyle(color: context.tones.dim, fontSize: 14);
  static TextStyle footer(BuildContext context) =>
      TextStyle(color: context.tones.dim, fontSize: 12, height: 1.35);
}

/// An uppercase header, a card of rows split by inset hairlines, and an
/// optional footnote.
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    super.key,
    this.header,
    this.headerTrailing,
    this.footer,
    this.info,
    required this.children,
  });

  final String? header;
  final Widget? headerTrailing;
  final String? footer;

  /// What the section is for, behind an ⓘ beside the header (see
  /// [showSettingsInfo]). Paragraphs split on blank lines.
  final String? info;
  final List<Widget> children;

  static double _indentOf(Widget w) => switch (w) {
    SettingsAnchor(:final child) => _indentOf(child),
    SettingsTile(leading: _?) => SettingsStyle.iconIndent,
    SettingsPickerTile(leading: _?) => SettingsStyle.iconIndent,
    SettingsDisclosure(leading: _?) => SettingsStyle.iconIndent,
    SettingsSegmentedTile(leading: _?, inline: true) =>
      SettingsStyle.iconIndent,
    _ => SettingsStyle.hPad,
  };

  @override
  Widget build(BuildContext context) {
    final rows = [for (final c in children) c];
    const r = BorderRadius.all(Radius.circular(Tokens.radiusCard));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (header != null || headerTrailing != null)
          SettingsHeader(header, info: info, trailing: headerTrailing),
        GlassCard(
          padding: EdgeInsets.zero,
          child: ClipRRect(
            borderRadius: r,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (final (i, row) in rows.indexed) ...[
                  if (i > 0)
                    Divider(
                      height: 0.5,
                      thickness: 0.5,
                      indent: _indentOf(row),
                      color: context.tones.borderSubtle,
                    ),
                  row,
                ],
              ],
            ),
          ),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(footer!, style: SettingsStyle.footer(context)),
          ),
      ],
    );
  }
}

/// The header over a card, or over several.
class SettingsHeader extends StatelessWidget {
  const SettingsHeader(this.header, {super.key, this.info, this.trailing});

  final String? header;
  final String? info;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    // The ⓘ is taller than the header text; it takes the gap under the text
    // so the card stays where it was.
    padding: EdgeInsets.fromLTRB(4, 0, 4, info == null ? 8 : 1),
    child: Row(
      children: [
        if (header != null)
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    header!.toUpperCase(),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.primary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 0.6,
                    ),
                  ),
                ),
                if (info != null)
                  SettingsInfoButton(title: header!, info: info!),
              ],
            ),
          )
        else
          const Spacer(),
        ?trailing,
      ],
    ),
  );
}

/// A rounded-square tinted icon, the leading badge of a row.
class SettingsIcon extends StatelessWidget {
  const SettingsIcon(this.icon, {super.key, this.color});

  final IconData icon;

  /// Null: the accent.
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = color ?? Theme.of(context).colorScheme.primary;
    return Container(
      width: SettingsStyle.iconBadge,
      height: SettingsStyle.iconBadge,
      decoration: BoxDecoration(
        color: c.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Icon(icon, color: c, size: 17),
    );
  }
}

/// One settings row: optional leading badge, title over subtitle, and a
/// trailing control. The named constructors are the standard kinds.
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.enabled = true,
    this.titleColor,
    this.destructive = false,
    this.info,
    this.across,
    this.onApart,
  });

  /// A switch; the whole row toggles it. [switchKey] keys the switch
  /// itself (for finders), [key] the row.
  factory SettingsTile.toggle({
    Key? key,
    required String title,
    String? subtitle,
    Widget? leading,
    required bool value,
    required ValueChanged<bool>? onChanged,
    Key? switchKey,
    String? info,
    Across? across,
  }) => SettingsTile(
    key: key,
    across: across,
    title: title,
    subtitle: subtitle,
    leading: leading,
    info: info,
    enabled: onChanged != null,
    onTap: onChanged == null ? null : () => onChanged(!value),
    trailing: AppSwitch(key: switchKey, value: value, onChanged: onChanged),
  );

  /// Opens something: a sub-page, a sheet. Shows [value] before the
  /// chevron when given.
  factory SettingsTile.nav({
    Key? key,
    required String title,
    String? subtitle,
    Widget? leading,
    String? value,
    required VoidCallback? onTap,
    String? info,
    Across? across,
    VoidCallback? onApart,
  }) => SettingsTile(
    key: key,
    across: across,
    onApart: onApart,
    title: title,
    subtitle: subtitle,
    leading: leading,
    info: info,
    onTap: onTap,
    enabled: onTap != null,
    trailing: _NavTrailing(value: value),
  );

  /// Does something now. [destructive] colours it red.
  factory SettingsTile.action({
    Key? key,
    required String title,
    String? subtitle,
    Widget? leading,
    bool destructive = false,
    required VoidCallback? onTap,
    String? info,
  }) => SettingsTile(
    key: key,
    title: title,
    subtitle: subtitle,
    leading: leading,
    info: info,
    onTap: onTap,
    enabled: onTap != null,
    destructive: destructive,
  );

  final String title;
  final String? subtitle;
  final Widget? leading;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool enabled;

  /// Null: the text colour; [SettingsTile.action] uses the accent.
  final Color? titleColor;

  /// Title in the theme's danger red (wins over [titleColor]).
  final bool destructive;

  /// An explanation behind an ⓘ before the trailing control; tapping it
  /// opens [showSettingsInfo] and does not tap the row.
  final String? info;

  /// Shows which devices share this setting, and which have something else.
  final Across? across;

  /// A tap on the latter; null lists them.
  final VoidCallback? onApart;

  @override
  Widget build(BuildContext context) {
    final isAction = trailing == null && onTap != null;
    final color = destructive
        ? context.danger
        : titleColor ??
              (isAction
                  ? Theme.of(context).colorScheme.primary
                  : context.tones.text);
    final row = ConstrainedBox(
      constraints: const BoxConstraints(minHeight: SettingsStyle.minRowHeight),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SettingsStyle.hPad,
          vertical: SettingsStyle.vPad,
        ),
        child: Row(
          children: [
            if (leading != null) ...[
              leading!,
              const SizedBox(width: SettingsStyle.iconGap),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _titled(
                    title,
                    SettingsStyle.title(context).copyWith(color: color),
                    across,
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 2),
                    Text(subtitle!, style: SettingsStyle.subtitle(context)),
                  ],
                ],
              ),
            ),
            if (info != null) ...[
              const SizedBox(width: 4),
              SettingsInfoButton(title: title, info: info!),
            ],
            if (trailing != null) ...[
              SizedBox(width: info == null ? 12 : 4),
              trailing!,
            ],
          ],
        ),
      ),
    );
    final tile = Opacity(
      opacity: enabled ? 1 : 0.45,
      child: onTap == null ? row : InkWell(onTap: onTap, child: row),
    );
    final a = across;
    return a == null
        ? tile
        : ApartCorner(
            apart: apartOf(context, a),
            onTap:
                onApart ??
                () => unawaited(showAcross(context, a, title: title)),
            row: tile,
          );
  }
}

/// A title, and after its last word who shares the setting.
Widget _titled(String title, TextStyle style, Across? across) => Builder(
  builder: (context) => across == null || !TogetherIcons.any(context, across)
      ? Text(title, style: style)
      : Text.rich(
          TextSpan(
            text: title,
            children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: TogetherIcons(across, title: title),
              ),
            ],
          ),
          style: style,
        ),
);

class _NavTrailing extends StatelessWidget {
  const _NavTrailing({this.value});

  final String? value;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (value != null)
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 170),
          child: Text(
            value!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.right,
            style: SettingsStyle.value(context),
          ),
        ),
      const SizedBox(width: 2),
      Icon(
        Icons.chevron_right_rounded,
        color: context.tones.dim.withValues(alpha: 0.6),
        size: 20,
      ),
    ],
  );
}

/// One choice in a [SettingsPickerTile] or [SettingsSegmented].
class SettingsOption<T> {
  const SettingsOption(this.value, this.label, {this.subtitle, this.icon});

  final T value;
  final String label;
  final String? subtitle;
  final IconData? icon;
}

/// A row showing the current choice; tapping opens a dropdown of the
/// options by the row's right edge.
/// For more than three options, or labels too long for a segmented control.
class SettingsPickerTile<T> extends StatelessWidget {
  const SettingsPickerTile({
    super.key,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.info,
    this.across,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final T value;
  final List<SettingsOption<T>> options;
  final ValueChanged<T>? onChanged;

  /// The setting's key in the household, and how an option is written there.
  final ({String key, String Function(T) wire})? across;

  /// See [SettingsTile.info].
  final String? info;

  @override
  Widget build(BuildContext context) {
    final current = options.where((o) => o.value == value).firstOrNull;
    final a = across;
    final here = a == null ? null : (key: a.key, value: a.wire(value));
    final apart = apartOf(context, here);
    Future<void> open({bool lit = false}) async {
      // A dropdown by the row's value, not a sheet (5.3 fixes S6).
      // Indexes, so a nullable T can be picked.
      final i = await showAnchoredMenu<int>(
        context,
        alignRight: true,
        width: 280,
        selected: options.indexWhere((o) => o.value == value),
        items: [
          for (final (i, o) in options.indexed)
            AnchoredMenuItem(
              value: i,
              label: o.label,
              subtitle: o.subtitle,
              leading: o.icon == null
                  ? null
                  : Icon(o.icon, size: 18, color: context.tones.dim),
              trailing: a == null
                  ? null
                  : DeviceDots(
                      standingAt(apart, (v) => v == a.wire(o.value)),
                      lit: lit,
                    ),
            ),
        ],
      );
      if (i != null) onChanged!(options[i].value);
    }

    return SettingsTile.nav(
      across: here,
      onApart: onChanged == null ? null : () => unawaited(open(lit: true)),
      title: title,
      subtitle: subtitle,
      leading: leading,
      info: info,
      value: current?.label ?? '',
      onTap: onChanged == null ? null : () => unawaited(open()),
    );
  }
}

/// A frosted sheet listing [options] with a check on [value]. Returns the
/// picked option (wrapped, so a nullable `T` can be picked), or null when
/// dismissed.
Future<SettingsOption<T>?> showSettingsPicker<T>(
  BuildContext context, {
  required String title,
  required T value,
  required List<SettingsOption<T>> options,
}) {
  final accent = Theme.of(context).colorScheme.primary;
  return showFrostedSheet<SettingsOption<T>>(
    context: context,
    showDragHandle: true,
    isScrollControlled: options.length > 7,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
              child: Text(
                title,
                style: TextStyle(
                  color: ctx.tones.text,
                  fontSize: 16,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            Divider(height: 1, color: ctx.tones.borderSubtle),
            for (final o in options)
              InkWell(
                onTap: () => Navigator.pop(ctx, o),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 20,
                    vertical: 13,
                  ),
                  child: Row(
                    children: [
                      if (o.icon != null) ...[
                        Icon(
                          o.icon,
                          size: 20,
                          color: o.value == value ? accent : ctx.tones.dim,
                        ),
                        const SizedBox(width: 14),
                      ],
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              o.label,
                              style: SettingsStyle.title(ctx).copyWith(
                                color: o.value == value
                                    ? accent
                                    : ctx.tones.text,
                                fontWeight: o.value == value
                                    ? FontWeight.w600
                                    : FontWeight.w400,
                              ),
                            ),
                            if (o.subtitle != null)
                              Text(
                                o.subtitle!,
                                style: SettingsStyle.subtitle(ctx),
                              ),
                          ],
                        ),
                      ),
                      if (o.value == value)
                        Icon(Icons.check_rounded, color: accent, size: 20),
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    ),
  );
}

/// A row with a [SettingsSegmented] control: beside the title when
/// [inline] (two or three short labels), else full width under it.
class SettingsSegmentedTile<T> extends StatefulWidget {
  const SettingsSegmentedTile({
    super.key,
    required this.title,
    required this.value,
    required this.options,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.inline = true,
    this.info,
    this.across,
  });

  final String title;
  final String? subtitle;
  final Widget? leading;
  final T value;
  final List<SettingsOption<T>> options;
  final ValueChanged<T> onChanged;
  final bool inline;

  /// See [SettingsTile.info].
  final String? info;

  /// See [SettingsPickerTile.across].
  final ({String key, String Function(T) wire})? across;

  @override
  State<SettingsSegmentedTile<T>> createState() =>
      _SettingsSegmentedTileState<T>();
}

class _SettingsSegmentedTileState<T> extends State<SettingsSegmentedTile<T>>
    with ApartShown {
  @override
  Widget build(BuildContext context) {
    final w = widget, a = w.across;
    final here = a == null ? null : (key: a.key, value: a.wire(w.value));
    final apart = apartOf(context, here);
    final control = SettingsSegmented<T>(
      value: w.value,
      options: w.options,
      onChanged: w.onChanged,
      corner: a == null || !apartShown
          ? null
          : (v) =>
                DeviceDots(standingAt(apart, (x) => x == a.wire(v)), lit: true),
    );
    // In big type it goes under the title, which needs the width.
    final big = MediaQuery.textScalerOf(context).scale(10) > 13;
    if (w.inline && !big) {
      return SettingsTile(
        title: w.title,
        subtitle: w.subtitle,
        leading: w.leading,
        info: w.info,
        across: here,
        onApart: showApart,
        // As wide as its words ask, so the title keeps the rest.
        trailing: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: 56.0 * w.options.length,
            maxWidth: 84.0 * w.options.length,
          ),
          child: IntrinsicWidth(child: control),
        ),
      );
    }
    return SettingsCustomTile(
      title: w.title,
      subtitle: w.subtitle,
      info: w.info,
      across: here,
      onApart: showApart,
      child: control,
    );
  }
}

/// Shows for a moment where the other devices stand, once their icon was
/// tapped.
mixin ApartShown<W extends StatefulWidget> on State<W> {
  Timer? _shown;
  bool get apartShown => _shown != null;

  void showApart() {
    _shown?.cancel();
    setState(() {
      _shown = Timer(const Duration(seconds: 4), () {
        if (mounted) setState(() => _shown = null);
      });
    });
  }

  @override
  void dispose() {
    _shown?.cancel();
    super.dispose();
  }
}

/// A [SlideChoice] of [SettingsOption]s, low enough to stand in a row.
class SettingsSegmented<T> extends StatelessWidget {
  const SettingsSegmented({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
    this.corner,
  });

  final T value;
  final List<SettingsOption<T>> options;
  final ValueChanged<T> onChanged;

  /// What stands at the top right of an option.
  final Widget Function(T value)? corner;

  @override
  Widget build(BuildContext context) => SlideChoice<T>(
    value: value,
    height: 36,
    onChanged: onChanged,
    options: [
      for (final o in options)
        SlideOption(
          o.value,
          o.label,
          icon: o.icon,
          corner: corner?.call(o.value),
        ),
    ],
  );
}

/// A slider row: title and the current value on one line, the slider under
/// them, and optional end labels.
class SettingsSliderTile extends StatelessWidget {
  const SettingsSliderTile({
    super.key,
    required this.title,
    required this.value,
    required this.valueLabel,
    required this.onChanged,
    this.onChangeEnd,
    this.min = 0,
    this.max = 1,
    this.divisions,
    this.subtitle,
    this.marks = const [],
    this.info,
  });

  final String title;
  final String? subtitle;
  final double value, min, max;
  final int? divisions;
  final String valueLabel;
  final ValueChanged<double>? onChanged;
  final ValueChanged<double>? onChangeEnd;

  /// Labels spread evenly under the track ("Clear", "Solid").
  final List<String> marks;

  /// See [SettingsTile.info].
  final String? info;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        SettingsStyle.hPad,
        SettingsStyle.vPad + 2,
        SettingsStyle.hPad,
        SettingsStyle.vPad,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: SettingsStyle.title(context))),
              if (info != null) ...[
                SettingsInfoButton(title: title, info: info!),
                const SizedBox(width: 4),
              ],
              Text(
                valueLabel,
                style: TextStyle(
                  color: accent,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          if (subtitle != null) ...[
            const SizedBox(height: 2),
            Text(subtitle!, style: SettingsStyle.subtitle(context)),
          ],
          const SizedBox(height: 6),
          SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 4,
              activeTrackColor: accent,
              inactiveTrackColor: context.tones.surfaceElevated,
              thumbColor: context.tones.text,
              thumbShape: const RoundSliderThumbShape(
                enabledThumbRadius: 11,
                elevation: 2,
              ),
              overlayShape: SliderComponentShape.noOverlay,
              trackShape: const RoundedRectSliderTrackShape(),
            ),
            child: SizedBox(
              height: 28,
              child: Slider(
                value: value.clamp(min, max),
                min: min,
                max: max,
                divisions: divisions,
                onChanged: onChanged,
                onChangeEnd: onChangeEnd,
              ),
            ),
          ),
          if (marks.isNotEmpty) ...[
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: marks.length == 1
                  ? MainAxisAlignment.start
                  : MainAxisAlignment.spaceBetween,
              children: [
                for (final m in marks)
                  Text(
                    m,
                    style: TextStyle(
                      color: context.tones.textTertiary,
                      fontSize: 11,
                    ),
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// A panel that is not a row (a preview, swatches, a chart) placed in a
/// section with the rows' padding, under an optional row-style title.
class SettingsCustomTile extends StatelessWidget {
  const SettingsCustomTile({
    super.key,
    required this.child,
    this.title,
    this.subtitle,
    this.info,
    this.across,
    this.onApart,
    this.padding = const EdgeInsets.symmetric(
      horizontal: SettingsStyle.hPad,
      vertical: SettingsStyle.vPad + 2,
    ),
  });

  final Widget child;
  final String? title;
  final String? subtitle;
  final EdgeInsetsGeometry padding;

  /// Beside [title]; see [SettingsTile.info]. Needs a [title].
  final String? info;

  /// See [SettingsTile.across]. Needs a [title].
  final Across? across;
  final VoidCallback? onApart;

  @override
  Widget build(BuildContext context) => switch (across) {
    null => _panel(context),
    final a => ApartCorner(
      apart: apartOf(context, a),
      onTap: onApart ?? () => unawaited(showAcross(context, a, title: title!)),
      row: _panel(context),
    ),
  };

  Widget _panel(BuildContext context) => Padding(
    padding: padding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          Row(
            children: [
              Expanded(
                child: _titled(title!, SettingsStyle.title(context), across),
              ),
              if (info != null) SettingsInfoButton(title: title!, info: info!),
            ],
          ),
        if (subtitle != null) ...[
          const SizedBox(height: 2),
          Text(subtitle!, style: SettingsStyle.subtitle(context)),
        ],
        if (title != null || subtitle != null) const SizedBox(height: 10),
        child,
      ],
    ),
  );
}

/// The rows something opened onto: a shade apart from those around them.
class SettingsInset extends StatelessWidget {
  const SettingsInset({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: context.tones.bg.withValues(alpha: 0.35),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
}

/// What the row above brings: set in under it, beside a line.
class SettingsUnder extends StatelessWidget {
  const SettingsUnder({
    super.key,
    required this.children,
    this.indent = SettingsStyle.iconIndent,
  });

  final List<Widget> children;

  /// Where the lines between start: at the titles.
  final double indent;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(left: SettingsStyle.hPad + 6),
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(
            color: context.palette.accent.withValues(alpha: .45),
            width: 2,
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, row) in children.indexed) ...[
            if (i > 0)
              Divider(
                height: 0.5,
                thickness: 0.5,
                indent: indent,
                color: context.tones.borderSubtle,
              ),
            row,
          ],
        ],
      ),
    ),
  );
}

/// "More options": a row that opens inline onto rarely touched rows, so a
/// page shows what most people need first (5.3 fixes W8). It opens on its
/// own when Settings search lands on one of [anchorIds].
class SettingsDisclosure extends StatefulWidget {
  const SettingsDisclosure({
    super.key,
    this.title = 'More options',
    this.subtitle,
    this.leading,
    this.info,
    required this.children,
    this.anchorIds = const [],
  });

  final String title;

  /// What is set inside, so it reads without being opened.
  final String? subtitle;

  /// With an icon it is a row like the others, not a quiet "more".
  final Widget? leading;
  final String? info;
  final List<Widget> children;
  final List<String> anchorIds;

  @override
  State<SettingsDisclosure> createState() => _SettingsDisclosureState();
}

class _SettingsDisclosureState extends State<SettingsDisclosure> {
  bool _open = false;
  String? _answered;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final target = SettingsTarget.of(context);
    if (target == null || target == _answered) return;
    if (widget.anchorIds.contains(target)) {
      _answered = target;
      _open = true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          child: QuietPress(
            child: SettingsTile(
              title: widget.title,
              subtitle: widget.subtitle,
              leading: widget.leading,
              info: widget.info,
              titleColor: widget.leading == null
                  ? context.tones.dim
                  : context.tones.text,
              trailing: ExpandChevron(
                expanded: _open,
                accent: accent,
                size: 20,
              ),
              onTap: () => setState(() => _open = !_open),
            ),
          ),
        ),
        Reveal(
          child: !_open
              ? null
              : SettingsInset(
                  children: [
                    for (final row in widget.children) ...[
                      Divider(
                        height: 0.5,
                        thickness: 0.5,
                        indent: SettingsStyle.hPad,
                        color: context.tones.borderSubtle,
                      ),
                      row,
                    ],
                  ],
                ),
        ),
      ],
    );
  }
}

/// A text field with its label stacked above the box and an optional ⓘ
/// beside the label; for typed values (credentials, prompts), inside a
/// [SettingsCustomTile]. [obscureToggle] hides the text behind an eye.
class ModernTextField extends StatefulWidget {
  const ModernTextField({
    super.key,
    required this.label,
    required this.controller,
    this.hint,
    this.minLines = 1,
    this.maxLines = 1,
    this.obscureToggle = false,
    this.fieldKey,
    this.info,
    this.error,
  });

  final String label;
  final TextEditingController controller;

  /// What's wrong with the value, under the box in red (a form error is
  /// shown where it is, not as a notification).
  final String? error;
  final String? hint;
  final int minLines;
  final int maxLines;
  final bool obscureToggle;
  final Key? fieldKey;

  /// An explanation behind an ⓘ beside the label (see [showSettingsInfo]).
  final String? info;

  @override
  State<ModernTextField> createState() => _ModernTextFieldState();
}

class _ModernTextFieldState extends State<ModernTextField> {
  late bool _obscured = widget.obscureToggle;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    OutlineInputBorder border(Color c, [double width = 1.0]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusControl),
          borderSide: BorderSide(color: c, width: width),
        );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Empty where the tile's own title says it.
        if (widget.label.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(
              left: 2,
              bottom: widget.info == null ? 6 : 0,
            ),
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    widget.label,
                    style: TextStyle(
                      color: context.tones.dim,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (widget.info != null)
                  SettingsInfoButton(title: widget.label, info: widget.info!),
              ],
            ),
          ),
        TextField(
          key: widget.fieldKey,
          controller: widget.controller,
          obscureText: _obscured,
          minLines: _obscured ? 1 : widget.minLines,
          maxLines: _obscured ? 1 : widget.maxLines,
          style: TextStyle(
            color: context.tones.text,
            fontSize: 13,
            height: 1.35,
          ),
          decoration: InputDecoration(
            hintText: widget.hint,
            hintStyle: TextStyle(
              color: context.tones.textTertiary,
              fontSize: 13,
            ),
            filled: true,
            fillColor: context.tones.surface2,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 14,
              vertical: 12,
            ),
            enabledBorder: border(context.tones.edge),
            focusedBorder: border(accent, 1.3),
            border: border(context.tones.edge),
            errorText: widget.error,
            errorMaxLines: 3,
            errorBorder: border(context.danger),
            focusedErrorBorder: border(context.danger, 1.3),
            suffixIcon: widget.obscureToggle
                ? IconButton(
                    icon: Icon(
                      _obscured
                          ? Icons.visibility_rounded
                          : Icons.visibility_off_rounded,
                      size: 18,
                      color: context.tones.dim,
                    ),
                    tooltip: _obscured ? 'Show key' : 'Hide key',
                    onPressed: () => setState(() => _obscured = !_obscured),
                  )
                : null,
          ),
        ),
      ],
    );
  }
}

/// The ⓘ that opens [showSettingsInfo]. 36×28 to tap, so a row or
/// header it sits in keeps its height; it wins the tap over the row's own.
class SettingsInfoButton extends StatelessWidget {
  const SettingsInfoButton({
    super.key,
    required this.title,
    required this.info,
  });

  /// The sheet's title (the row or section it explains).
  final String title;
  final String info;

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    label: 'About $title',
    excludeSemantics: true,
    child: InkResponse(
      radius: 18,
      onTap: () =>
          unawaited(showSettingsInfo(context, title: title, info: info)),
      child: SizedBox(
        width: 36,
        height: 28,
        child: Icon(
          Icons.info_outline_rounded,
          size: 17,
          color: context.tones.dim,
        ),
      ),
    ),
  );
}

/// A frosted sheet explaining a setting: [title] over [info], whose
/// paragraphs are split on blank lines.
Future<void> showSettingsInfo(
  BuildContext context, {
  required String title,
  required String info,
}) => showFrostedSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (ctx) => SafeArea(
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(ctx).height * 0.75,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                color: ctx.tones.text,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 12),
            for (final (i, p) in info.split(RegExp(r'\n\s*\n')).indexed) ...[
              if (i > 0) const SizedBox(height: 10),
              Text(
                p.trim(),
                style: TextStyle(
                  color: ctx.tones.text.withValues(alpha: 0.82),
                  fontSize: 14,
                  height: 1.45,
                ),
              ),
            ],
          ],
        ),
      ),
    ),
  ),
);

/// The anchor a Settings page should bring into view and pulse: a search
/// result (row-level search) or the hub's highlighted entry. Pages wrap
/// findable rows and sections in [SettingsAnchor]s; the one whose id
/// matches scrolls to the middle and pulses once.
class SettingsTarget extends InheritedWidget {
  const SettingsTarget({super.key, required this.id, required super.child});

  /// Null: nothing to find.
  final String? id;

  static String? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsTarget>()?.id;

  @override
  bool updateShouldNotify(SettingsTarget old) => old.id != id;
}

/// A findable row or section; see [SettingsTarget]. Ids are stable
/// (`page.thing`) and listed in `kSettingRows`.
class SettingsAnchor extends StatefulWidget {
  const SettingsAnchor({super.key, required this.id, required this.child});

  final String id;
  final Widget child;

  @override
  State<SettingsAnchor> createState() => _SettingsAnchorState();
}

class _SettingsAnchorState extends State<SettingsAnchor>
    with SingleTickerProviderStateMixin {
  late final _pulse = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  );

  /// The target this anchor already answered (once per arrival).
  String? _answered;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final target = SettingsTarget.of(context);
    if (target != widget.id || _answered == target) return;
    _answered = target;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await Scrollable.ensureVisible(
        context,
        alignment: 0.45,
        duration: const Duration(milliseconds: 360),
        curve: Curves.easeOutCubic,
      );
      if (mounted) unawaited(_pulse.forward(from: 0));
    });
  }

  @override
  void dispose() {
    _pulse.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return AnimatedBuilder(
      animation: _pulse,
      child: widget.child,
      builder: (_, child) {
        final t = _pulse.value;
        if (t == 0 || t == 1) return child!;
        // Quick ease-in pop, hold the glow, then a smooth fade.
        final glow = t < 0.22
            ? Curves.easeOut.transform(t / 0.22)
            : t < 0.55
            ? 1.0
            : 1.0 - Curves.easeIn.transform((t - 0.55) / 0.45);
        final pop = t < 0.20
            ? 1.0 + 0.02 * Curves.easeOutCubic.transform(t / 0.20)
            : t < 0.45
            ? 1.0 + 0.02 * (1.0 - Curves.easeInOut.transform((t - 0.20) / 0.25))
            : 1.0;
        return Transform.scale(
          scale: pop,
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12 * glow),
              border: Border.all(
                color: accent.withValues(alpha: 0.65 * glow),
                width: 1.25,
              ),
              borderRadius: BorderRadius.circular(Tokens.radiusCard),
            ),
            child: child,
          ),
        );
      },
    );
  }
}
