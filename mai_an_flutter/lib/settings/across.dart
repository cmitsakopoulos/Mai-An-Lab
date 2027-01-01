import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_core/shared_settings.dart';

import '../library/track_query.dart' show LibrarySort;
import '../sync/shared_settings_bridge.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';

/// Who uses what, on the settings themselves (5.3): beside a setting's title
/// the icons of the devices that share it, at its top right corner those
/// that have something else. All of it is from [SharedSettingsBridge].

/// A setting and what this phone has for it, as the household writes it.
typedef Across = ({String key, String value});

/// The picture of [icon], one of [kDeviceIcons].
IconData deviceIcon(String icon) => switch (icon) {
  'phone' => Icons.smartphone_rounded,
  'server' => Icons.dns_rounded,
  'laptop' => Icons.laptop_rounded,
  'tablet' => Icons.tablet_rounded,
  'tv' => Icons.tv_rounded,
  'speaker' => Icons.speaker_rounded,
  'headphones' => Icons.headphones_rounded,
  'car' => Icons.directions_car_rounded,
  'home' => Icons.home_rounded,
  'work' => Icons.work_rounded,
  'star' => Icons.star_rounded,
  'heart' => Icons.favorite_rounded,
  'bolt' => Icons.bolt_rounded,
  'moon' => Icons.dark_mode_rounded,
  'music' => Icons.music_note_rounded,
  _ => Icons.desktop_windows_rounded,
};

class AcrossScope extends InheritedNotifier<SharedSettingsBridge> {
  const AcrossScope({
    super.key,
    required SharedSettingsBridge? bridge,
    required super.child,
  }) : super(notifier: bridge);

  static SharedSettingsBridge? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<AcrossScope>()?.notifier;

  static SharedSettingsBridge? read(BuildContext context) =>
      context.getInheritedWidgetOfExactType<AcrossScope>()?.notifier;
}

/// The other devices that have something else than [a], and what.
List<(DeviceStand, String)> apartOf(BuildContext context, Across? a) =>
    a == null
    ? const []
    : AcrossScope.of(context)?.across.apart(a.key, a.value) ?? const [];

/// Those of [apart] that have [value].
List<DeviceStand> standingAt(
  List<(DeviceStand, String)> apart,
  bool Function(String value) here,
) => [
  for (final (d, v) in apart)
    if (here(v)) d,
];

/// A device's icon on a small disc: [lit], it is what was asked for.
class DeviceDot extends StatelessWidget {
  const DeviceDot(this.device, {super.key, this.lit = false});

  final DeviceStand device;
  final bool lit;

  static const size = 18.0;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Semantics(
      label: device.name,
      child: Container(
        width: size,
        height: size,
        decoration: BoxDecoration(
          color: lit ? accent : context.tones.surfaceElevated,
          shape: BoxShape.circle,
          border: Border.all(color: context.tones.surface, width: 1.5),
        ),
        child: Icon(
          deviceIcon(device.icon),
          size: 10.5,
          color: lit ? Tokens.onAccent(accent) : context.tones.text,
        ),
      ),
    );
  }
}

/// Several [DeviceDot]s, each over the edge of the next.
class DeviceDots extends StatelessWidget {
  const DeviceDots(this.devices, {super.key, this.lit = false});

  final List<DeviceStand> devices;
  final bool lit;

  static const _step = DeviceDot.size - 5;

  @override
  Widget build(BuildContext context) {
    final few = devices.take(3).toList();
    if (few.isEmpty) return const SizedBox.shrink();
    return SizedBox(
      width: DeviceDot.size + _step * (few.length - 1),
      height: DeviceDot.size,
      child: Stack(
        children: [
          for (final (i, d) in few.indexed)
            Positioned(
              left: i * _step,
              child: DeviceDot(d, lit: lit),
            ),
        ],
      ),
    );
  }
}

/// Beside a setting's title: who shares it. Nothing while this phone is the
/// only device that has it.
class TogetherIcons extends StatelessWidget {
  const TogetherIcons(this.across, {super.key, required this.title});

  final Across across;
  final String title;

  static bool any(BuildContext context, Across across) {
    final all = AcrossScope.of(context)?.across, key = across.key;
    return all != null &&
        SharedSetting.of(key) != null &&
        all.devices.where((d) => all.valueOf(d, key) != null).length > 1;
  }

  @override
  Widget build(BuildContext context) {
    final bridge = AcrossScope.of(context), key = across.key;
    if (bridge == null || !any(context, across)) return const SizedBox.shrink();
    final all = bridge.across, with_ = all.together(key);
    final own = all.isOwn(key);
    return Semantics(
      button: true,
      label: own
          ? 'Saved for this device'
          : 'The same on ${with_.map((d) => d.name).join(', ')}',
      excludeSemantics: true,
      child: InkResponse(
        radius: 20,
        onTap: () => unawaited(showAcross(context, across, title: title)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(7, 3, 5, 3),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final (i, d) in with_.take(4).indexed) ...[
                if (i > 0) const SizedBox(width: 3),
                Icon(
                  deviceIcon(d.icon),
                  size: 13,
                  color: own
                      ? Theme.of(context).colorScheme.primary
                      : context.tones.dim,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// [row], with the devices that have something else at its top right corner,
/// small and raised, so that no row is laid out anew for them. A tap on
/// them is [onTap].
class ApartCorner extends StatelessWidget {
  const ApartCorner({
    super.key,
    required this.apart,
    required this.onTap,
    required this.row,
    this.lit = false,
  });

  final List<(DeviceStand, String)> apart;
  final VoidCallback onTap;
  final Widget row;
  final bool lit;

  @override
  Widget build(BuildContext context) => Stack(
    children: [
      row,
      if (apart.isNotEmpty)
        Positioned(
          top: 0,
          right: 0,
          child: Semantics(
            button: true,
            label:
                '${apart.map((a) => a.$1.name).join(', ')}: '
                'something else. Show it',
            excludeSemantics: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onTap,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 6, 8),
                child: DeviceDots([for (final a in apart) a.$1], lit: lit),
              ),
            ),
          ),
        ),
    ],
  );
}

/// [value] of the setting [key] in words.
String acrossWords(String key, String value) {
  final s = SharedSetting.of(key);
  return switch (s) {
    SharedSetting.accent =>
      kAccentChoices.where((c) => c.$2 == value).firstOrNull?.$1 ?? value,
    SharedSetting.librarySort => LibrarySort.fromConfig(value).label,
    SharedSetting.defaultQuality => switch (value) {
      'mp3' => 'High',
      'cd' => 'CD Quality',
      'hires' => 'Hi-Res',
      _ => 'Ask every time',
    },
    SharedSetting.colorStyle => value == 'multi' ? 'Multi-Color' : 'Harmonised',
    SharedSetting.libraryViews || SharedSetting.searchLanding =>
      value.isEmpty
          ? 'None'
          : [for (final v in value.split(',')) _parts[v] ?? v].join(', '),
    SharedSetting.jarvis => value == 'on' ? 'On' : 'Off',
    SharedSetting.jarvisModel => value.isEmpty ? 'The usual model' : value,
    SharedSetting.jarvisInstructions => value.isEmpty ? 'None' : 'Its own',
    SharedSetting.smallerFormat ||
    null => FormatProfile.tryParse(value)?.label ?? value,
  };
}

const _parts = {
  'tracks': 'Tracks',
  'albums': 'Albums',
  'artists': 'Artists',
  'genres': 'Genres',
  'playlists': 'Playlists',
  'new_releases': 'New releases',
  'most_listened': 'Tracks',
  'top_artists': 'Artists',
  'top_genres': 'Genres',
  'library_stats': 'Stats',
};

/// Every device and what it has for a setting. One that keeps its own here
/// can go back to the household's.
Future<void> showAcross(
  BuildContext context,
  Across across, {
  required String title,
}) {
  final bridge = AcrossScope.read(context);
  if (bridge == null) return Future.value();
  final s = SharedSetting.of(across.key);
  return showFrostedSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: ListenableBuilder(
        listenable: bridge,
        builder: (ctx, _) {
          final all = bridge.across, own = all.isOwn(across.key);
          return SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _SheetHead(
                  title,
                  s == null
                      ? 'Each device has its own.'
                      : own
                      ? 'Saved for this device. The others share theirs.'
                      : 'Saved for the household.',
                ),
                for (final d in all.devices)
                  if (d.uid == all.me
                          ? across.value
                          : all.valueOf(d, across.key)
                      case final v?)
                    SettingsTile(
                      leading: SettingsIcon(deviceIcon(d.icon)),
                      title: d.uid == all.me ? 'This device' : d.name,
                      subtitle: acrossWords(across.key, v),
                      trailing: Icon(
                        Icons.edit_outlined,
                        size: 17,
                        color: ctx.tones.dim,
                      ),
                      onTap: () => unawaited(
                        showDeviceIcons(
                          ctx,
                          bridge,
                          uid: d.uid,
                          name: d.uid == all.me ? 'this device' : d.name,
                        ),
                      ),
                    ),
                if (own)
                  SettingsTile.action(
                    leading: const SettingsIcon(Icons.undo_rounded),
                    title: 'Use the household\'s',
                    onTap: () {
                      Navigator.pop(ctx);
                      unawaited(bridge.follow(s!));
                    },
                  ),
                const SizedBox(height: 10),
              ],
            ),
          );
        },
      ),
    ),
  );
}

class _SheetHead extends StatelessWidget {
  const _SheetHead(this.title, this.line);

  final String title, line;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(SettingsStyle.hPad, 4, 16, 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: SettingsStyle.title(
            context,
          ).copyWith(fontSize: 16, fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 3),
        Text(line, style: SettingsStyle.subtitle(context)),
      ],
    ),
  );
}

/// The icons a device can have; the one tapped is its icon everywhere.
Future<void> showDeviceIcons(
  BuildContext context,
  SharedSettingsBridge bridge, {
  required String uid,
  required String name,
}) => showFrostedSheet<void>(
  context: context,
  showDragHandle: true,
  isScrollControlled: true,
  builder: (ctx) => SafeArea(
    child: ListenableBuilder(
      listenable: bridge,
      builder: (ctx, _) {
        final now = bridge.across.devices
            .where((d) => d.uid == uid)
            .firstOrNull
            ?.icon;
        final accent = Theme.of(ctx).colorScheme.primary;
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _SheetHead('Icon for $name', 'Shown on all your devices.'),
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final (icon, label) in kDeviceIcons)
                      Semantics(
                        button: true,
                        selected: icon == now,
                        label: label,
                        excludeSemantics: true,
                        child: InkWell(
                          key: ValueKey('icon-$icon'),
                          borderRadius: BorderRadius.circular(16),
                          onTap: () => unawaited(bridge.pickIcon(uid, icon)),
                          child: AnimatedContainer(
                            duration: Tokens.motionFast,
                            width: 76,
                            padding: const EdgeInsets.symmetric(vertical: 12),
                            decoration: BoxDecoration(
                              color: icon == now
                                  ? accent.withValues(alpha: .18)
                                  : ctx.tones.text.withValues(alpha: .05),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: Column(
                              children: [
                                Icon(
                                  deviceIcon(icon),
                                  size: 26,
                                  color: icon == now ? accent : ctx.tones.text,
                                ),
                                const SizedBox(height: 5),
                                Text(
                                  label,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SettingsStyle.subtitle(
                                    ctx,
                                  ).copyWith(fontSize: 11),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    ),
  ),
);

/// For whom a change is, asked once it is made: this device on the left, the
/// household on the right. Left unanswered it goes where it was.
class SaveForBar extends StatelessWidget {
  const SaveForBar({super.key});

  static const _names = {
    SharedSetting.accent: 'accent color',
    SharedSetting.librarySort: 'library sort',
    SharedSetting.defaultQuality: 'default quality',
    SharedSetting.smallerFormat: 'default format',
    SharedSetting.colorStyle: 'color style',
    SharedSetting.libraryViews: 'library views',
    SharedSetting.searchLanding: 'search page',
    SharedSetting.jarvis: 'Jarvis on or off',
    SharedSetting.jarvisModel: 'Gemini model',
    SharedSetting.jarvisInstructions: 'instructions',
  };

  @override
  Widget build(BuildContext context) {
    final bridge = AcrossScope.of(context);
    final todo = [...?bridge?.pending];
    return AnimatedSwitcher(
      duration: Tokens.motionSlow,
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, t) => SlideTransition(
        position: Tween(
          begin: const Offset(0, 1.2),
          end: Offset.zero,
        ).animate(t),
        child: child,
      ),
      child: todo.isEmpty
          ? const SizedBox.shrink()
          : SafeArea(
              top: false,
              minimum: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: Center(
                heightFactor: 1,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 440),
                  child: Material(
                    type: MaterialType.transparency,
                    child: GlassSurface(
                      radius: 24,
                      opacity: GlassScope.opacityOf(context).clamp(.86, 1.0),
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            todo.length == 1
                                ? 'Save ${_names[todo.single]} for'
                                : 'Save ${todo.length} changes for',
                            textAlign: TextAlign.center,
                            style: SettingsStyle.subtitle(
                              context,
                            ).copyWith(fontSize: 13),
                          ),
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              Expanded(
                                child: _button(
                                  context,
                                  deviceIcon(
                                    bridge!.across.here?.icon ?? 'phone',
                                  ),
                                  'This device',
                                  () => bridge.save(household: false),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: _button(
                                  context,
                                  Icons.home_rounded,
                                  'Household',
                                  () => bridge.save(household: true),
                                  main: true,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
    );
  }

  Widget _button(
    BuildContext context,
    IconData icon,
    String label,
    Future<void> Function() run, {
    bool main = false,
  }) {
    final accent = Theme.of(context).colorScheme.primary;
    return FilledButton.icon(
      onPressed: () => unawaited(run()),
      icon: Icon(icon, size: 18),
      label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 46),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        backgroundColor: main
            ? accent
            : context.tones.text.withValues(alpha: .1),
        foregroundColor: main ? Tokens.onAccent(accent) : context.tones.text,
        elevation: 0,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusPill),
        ),
      ),
    );
  }
}
