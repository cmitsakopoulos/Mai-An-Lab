import 'package:flutter/material.dart';

import '../ui/expandable_tile.dart' show ExpandChevron, QuietPress;
import '../ui/frost.dart';
import '../ui/reveal.dart';
import '../core/progress_notify.dart' show shortEta;
import '../sync/coming.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';

/// How a device is reached, as its icon shows it.
enum DeviceLink {
  /// Connected: green.
  on,

  /// Connected, but something keeps it from syncing: amber, with a "!".
  trouble,

  /// It should answer and doesn't: red, with a cross.
  lost,

  /// Not connected, and nothing is wrong with that: grey, with a cross. A
  /// phone is on one computer at a time.
  away,

  /// Nothing to reach: switched off, paused, or never paired with this phone.
  idle,
}

/// The device's icon on a tinted tile, with a mark at its bottom right when
/// it isn't connected: the colour alone wouldn't tell everyone.
class DeviceBadge extends StatelessWidget {
  const DeviceBadge(this.icon, this.link, {super.key});

  final IconData icon;
  final DeviceLink link;

  static const size = 48.0;

  @override
  Widget build(BuildContext context) {
    // Plain green and red, not turned toward the accent: beside a yellow or
    // orange one the two would look alike.
    final tone = switch (link) {
      DeviceLink.on => Tokens.accentGreen,
      DeviceLink.trouble => Tokens.amber,
      DeviceLink.lost => Tokens.accentRed,
      DeviceLink.away || DeviceLink.idle => context.tones.dim,
    };
    final mark = switch (link) {
      DeviceLink.lost || DeviceLink.away => Icons.close_rounded,
      DeviceLink.trouble => Icons.priority_high_rounded,
      _ => null,
    };
    return Semantics(
      label: switch (link) {
        DeviceLink.on => 'Connected',
        DeviceLink.trouble => 'Connected, with a problem',
        DeviceLink.lost || DeviceLink.away => 'Not connected',
        DeviceLink.idle => null,
      },
      child: SizedBox.square(
        dimension: size,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedContainer(
              duration: Tokens.motionSlow,
              curve: Curves.easeOutCubic,
              width: size,
              height: size,
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    tone.withValues(alpha: 0.30),
                    tone.withValues(alpha: 0.12),
                  ],
                ),
                borderRadius: BorderRadius.circular(15),
              ),
              child: Icon(icon, color: tone, size: 25),
            ),
            Positioned(
              right: -4,
              bottom: -4,
              child: AnimatedScale(
                scale: mark == null ? 0 : 1,
                duration: Tokens.motionSlow,
                curve: Curves.easeOutBack,
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: tone,
                    shape: BoxShape.circle,
                    border: Border.all(color: context.tones.surface, width: 2),
                  ),
                  child: Icon(mark, size: 13, color: Colors.white),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One device: its icon, its name and how it is reached; its switch, and
/// under that the arrow that opens what can be done with it.
class DeviceCard extends StatefulWidget {
  const DeviceCard({
    super.key,
    required this.icon,
    required this.link,
    required this.name,
    required this.line,
    this.extra = const [],
    this.pinned = false,
    this.control,
    this.moving,
    this.notes = const [],
    this.options = const [],
  });

  final IconData icon;
  final DeviceLink link;
  final String name;

  /// How it is reached, in words.
  final String line;

  /// More lines under [line].
  final List<Widget> extra;

  /// Always the one to use.
  final bool pinned;

  /// The switch.
  final Widget? control;

  /// What moves between it and this phone: a [MovingLine].
  final Widget? moving;

  /// Rows that want something now: seen without opening the card.
  final List<Widget> notes;

  /// What can be done with it. None: the card doesn't open.
  final List<Widget> options;

  @override
  State<DeviceCard> createState() => _DeviceCardState();
}

class _DeviceCardState extends State<DeviceCard> {
  bool _open = false;

  Widget _rule(BuildContext context) => Divider(
    height: 0.5,
    thickness: 0.5,
    indent: SettingsStyle.hPad,
    color: context.tones.borderSubtle,
  );

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final opens = widget.options.isNotEmpty;
    final head = Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 14, 14),
      child: Row(
        children: [
          DeviceBadge(widget.icon, widget.link),
          const SizedBox(width: 16),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        widget.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SettingsStyle.title(
                          context,
                        ).copyWith(fontSize: 16, fontWeight: FontWeight.w600),
                      ),
                    ),
                    if (widget.pinned) ...[
                      const SizedBox(width: 6),
                      Icon(
                        Icons.push_pin_rounded,
                        size: 14,
                        color: accent,
                        semanticLabel: 'Always used',
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Text(widget.line, style: SettingsStyle.subtitle(context)),
                ...widget.extra,
              ],
            ),
          ),
          const SizedBox(width: 12),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ?widget.control,
              if (opens) ...[
                if (widget.control != null) const SizedBox(height: 6),
                ExpandChevron(expanded: _open, accent: accent, size: 24),
              ],
            ],
          ),
        ],
      ),
    );
    return GlassCard(
      padding: EdgeInsets.zero,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (opens)
              Semantics(
                button: true,
                expanded: _open,
                child: QuietPress(
                  child: InkWell(
                    onTap: () => setState(() => _open = !_open),
                    child: head,
                  ),
                ),
              )
            else
              head,
            ?widget.moving,
            for (final n in widget.notes) ...[_rule(context), n],
            Reveal(
              child: !_open || !opens
                  ? null
                  : SettingsInset(
                      children: [
                        for (final o in widget.options) ...[_rule(context), o],
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One quiet line while songs come: how many, how long, and a thin bar. The
/// Downloads page has the rest.
class MovingLine extends StatelessWidget {
  const MovingLine({super.key, required this.coming, this.onTap});

  final ComingSongs coming;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final still = MediaQuery.disableAnimationsOf(context);
    return ListenableBuilder(
      listenable: coming,
      builder: (context, _) => Reveal(
        child: !coming.running
            ? null
            : InkWell(
                onTap: onTap,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 14, 14),
                  child: Column(
                    children: [
                      Row(
                        children: [
                          Icon(
                            Icons.arrow_downward_rounded,
                            size: 16,
                            color: accent,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              [
                                '${coming.done + 1} of ${coming.total} '
                                    'song${coming.total == 1 ? '' : 's'}',
                                if (coming.eta case final s?) shortEta(s),
                              ].join(' · '),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: SettingsStyle.subtitle(context).copyWith(
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          if (onTap != null)
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 20,
                              color: context.tones.dim,
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      TweenAnimationBuilder<double>(
                        tween: Tween(end: coming.fraction ?? 0),
                        duration: still ? Duration.zero : Tokens.motionSlow,
                        curve: Tokens.curveIn,
                        builder: (context, f, _) => LinearProgressIndicator(
                          value: f,
                          minHeight: 3,
                          borderRadius: BorderRadius.circular(2),
                          color: accent,
                          backgroundColor: accent.withValues(alpha: .15),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
      ),
    );
  }
}

/// Something to do at once, as an icon over its name; a few stand side by
/// side in a [QuickActions].
class QuickAction {
  const QuickAction(this.icon, this.label, this.onTap);
  final IconData icon;
  final String label;

  /// Null: not now.
  final VoidCallback? onTap;
}

class QuickActions extends StatelessWidget {
  const QuickActions(this.actions, {super.key});

  final List<QuickAction> actions;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final r = BorderRadius.circular(Tokens.radiusControl);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: IntrinsicHeight(
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          spacing: 8,
          children: [
            for (final a in actions)
              Expanded(
                child: Semantics(
                  button: true,
                  enabled: a.onTap != null,
                  child: Opacity(
                    opacity: a.onTap == null ? 0.45 : 1,
                    child: Material(
                      color: accent.withValues(alpha: 0.12),
                      borderRadius: r,
                      child: InkWell(
                        borderRadius: r,
                        onTap: a.onTap,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 11,
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(a.icon, size: 21, color: accent),
                              const SizedBox(height: 5),
                              Text(
                                a.label,
                                textAlign: TextAlign.center,
                                style: TextStyle(
                                  color: context.tones.text,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
