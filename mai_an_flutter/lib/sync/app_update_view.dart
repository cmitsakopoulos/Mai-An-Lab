import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../ui/tokens.dart';
import 'app_update.dart';

/// What the update looks like right now: the line under the title, and
/// whether the progress bar shows.
String appUpdateStatusText(AppUpdater u) {
  if (u.isEngine) return _engineStatusText(u);
  final e = u.engine;
  if (u.chaining && e != null) {
    return 'Soulseek engine first: ${_engineStatusText(e)}';
  }
  final b = u.build;
  final mine = b == null ? '' : 'This phone runs ${b.label}.';
  final gh = u.fromGithub;
  final from = updateSourceName(u);
  return switch (u.state) {
    AppUpdateState.none =>
      u.offer == null
          ? 'No update found. $mine'
          : gh
          ? 'No newer release. $mine'
          : 'No update from the computer. $mine',
    AppUpdateState.upToDate =>
      gh
          ? 'Up to date: $mine It is the latest release.'
          : 'Up to date: the computer offers the build you run ($mine).',
    AppUpdateState.available =>
      u.isRebuild
          ? 'A new build of the version this phone runs: ${u.offerLabel}. '
                '$mine${_costText(u)}'
          : 'Mai An ${u.offerLabel}. $mine${_costText(u)}',
    AppUpdateState.downloading =>
      u.progress == null
          ? 'Downloading from $from…'
          : 'Downloading from $from… ${(u.progress! * 100).round()}%',
    AppUpdateState.verifying => 'Checking the download…',
    AppUpdateState.needsPermission =>
      'Android needs your OK to let Mai An install updates: turn on '
          '"Allow from this source", then come back.',
    AppUpdateState.installing =>
      'Installing. Confirm on the Android screen; the app closes and a '
          'notification reopens it.',
    AppUpdateState.failed => u.error.isEmpty ? 'Update failed.' : u.error,
  };
}

/// Away from home (a relay, mobile data): what the download moves, before
/// it starts. The engine comes along when it has an update too.
String _costText(AppUpdater u) {
  final c = u.downloadCost;
  if (c == null || !c.costly) return '';
  var bytes = u.offerSize;
  if (engineAlongText(u) != null) bytes += u.engine!.offerSize;
  return '\n${c.notice(bytes)}';
}

String _engineStatusText(AppUpdater u) {
  final b = u.build;
  final mine = b == null
      ? 'It isn\'t installed yet.'
      : 'This phone has ${b.label}.';
  return switch (u.state) {
    AppUpdateState.none =>
      b == null
          ? 'The Soulseek engine isn\'t installed.'
          : 'Soulseek engine ${b.label}. No update${u.fromGithub || u.offer == null ? '' : ' from the computer'}.',
    AppUpdateState.upToDate => 'Soulseek engine ${b?.label ?? ''}: up to date.',
    AppUpdateState.available =>
      u.fromGithub
          ? 'Soulseek engine from Mai An ${u.offerLabel}. '
                '$mine${_costText(u)}'
          : 'Soulseek engine ${u.offerLabel}. $mine${_costText(u)}',
    AppUpdateState.downloading =>
      u.progress == null
          ? 'Downloading the engine from ${updateSourceName(u)}…'
          : 'Downloading the engine from ${updateSourceName(u)}… '
                '${(u.progress! * 100).round()}%',
    AppUpdateState.verifying => 'Checking the engine download…',
    AppUpdateState.needsPermission =>
      'Android needs your OK to let Mai An install the engine: turn on '
          '"Allow from this source", then come back.',
    AppUpdateState.installing =>
      'Installing the engine. Confirm on the Android screen.',
    AppUpdateState.failed =>
      u.error.isEmpty ? 'The engine update failed.' : u.error,
  };
}

/// Where the update in use comes from, in a sentence: "GitHub" or
/// "your Mac".
String updateSourceName(AppUpdater u) =>
    u.fromGithub ? 'GitHub' : 'your computer';

/// The title for an update on offer: the dialog's, the notification's,
/// the reminder card's. Names the version; the source line says where.
String appUpdateTitle(AppUpdater u) {
  final v = '${u.offer?['version_name'] ?? ''}';
  if (u.isEngine) return 'Soulseek engine update';
  if (v.isEmpty) return 'Mai An update';
  return u.isRebuild ? 'New build of Mai An $v' : 'Mai An $v is ready';
}

/// "From your Mac · 40.1 MB · debug build": where the update comes from,
/// and what it moves. Says so when the other source has it too.
String updateSourceText(AppUpdater u) {
  final parts = [
    'From ${updateSourceName(u)}',
    if (u.offerSize > 0) formatBytes(u.offerSize),
    if (u.offerIsDebug) 'debug build',
    if (u.otherOffer != null)
      'also on ${u.fromGithub ? 'your computer' : 'GitHub'}',
  ];
  return parts.join(' · ');
}

/// The background notification's body for an update on offer.
String appUpdateNotificationText(AppUpdater u) {
  final size = u.offerSize > 0 ? ' (${formatBytes(u.offerSize)})' : '';
  return u.isEngine
      ? 'Soulseek engine ${u.offerLabel} from ${updateSourceName(u)}$size. '
            'Tap to install it.'
      : 'From ${updateSourceName(u)}$size. Tap to install it.';
}

/// The line under the app's update that says the engine comes along.
String? engineAlongText(AppUpdater u) {
  final e = u.engine;
  if (u.isEngine || e == null || u.state != AppUpdateState.available) {
    return null;
  }
  if (e.state != AppUpdateState.available && e.state != AppUpdateState.failed) {
    return null;
  }
  if (e.keyMismatch) return null;
  return 'Also installs Soulseek engine ${e.offerLabel} '
      '(${formatBytes(e.offerSize)}) first.';
}

/// The progress bar, the status line, and the buttons that fit the state.
class AppUpdatePanel extends StatelessWidget {
  const AppUpdatePanel({
    super.key,
    required this.updater,
    this.compact = false,
  });
  final AppUpdater updater;

  /// Inside the dialog, which brings its own buttons.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([updater, ?updater.engine]),
      builder: (context, _) {
        final u = updater;
        // While the engine goes first, its progress is this update's.
        final shown = u.chaining && u.engine != null ? u.engine! : u;
        final busy =
            shown.state == AppUpdateState.downloading ||
            shown.state == AppUpdateState.verifying;
        final along = engineAlongText(u);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_showsSource(u)) ...[
              UpdateSourceRow(updater: u),
              const SizedBox(height: 6),
            ],
            Text(
              appUpdateStatusText(u),
              style: TextStyle(
                color: u.state == AppUpdateState.failed
                    ? context.danger
                    : context.tones.dim,
                fontSize: 13,
              ),
            ),
            if (along != null) ...[
              const SizedBox(height: 6),
              Text(
                along,
                style: TextStyle(color: context.tones.dim, fontSize: 12.5),
              ),
            ],
            if (u.notes.isNotEmpty && _showsNotes(u.state)) ...[
              const SizedBox(height: 10),
              AppUpdateNotes(notes: u.notes, compact: compact),
            ],
            if (busy) ...[
              const SizedBox(height: 10),
              ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  value: shown.progress,
                  minHeight: 4,
                  color: Theme.of(context).colorScheme.primary,
                  backgroundColor: context.tones.surface2,
                ),
              ),
            ],
            if (!compact) ...[
              const SizedBox(height: 10),
              AppUpdateActions(updater: u),
            ],
          ],
        );
      },
    );
  }
}

/// The source row shows while there's an update to get, or one coming.
bool _showsSource(AppUpdater u) =>
    u.offer != null &&
    !u.chaining &&
    switch (u.state) {
      AppUpdateState.available ||
      AppUpdateState.downloading ||
      AppUpdateState.verifying ||
      AppUpdateState.needsPermission ||
      AppUpdateState.failed => true,
      _ => false,
    };

/// Where the update comes from at a glance: the Mac or GitHub, the size,
/// and, when both have it, a switch to the other one.
class UpdateSourceRow extends StatelessWidget {
  const UpdateSourceRow({super.key, required this.updater});
  final AppUpdater updater;

  @override
  Widget build(BuildContext context) {
    final u = updater;
    final other = u.otherOffer;
    final canSwitch =
        other != null &&
        (u.state == AppUpdateState.available ||
            u.state == AppUpdateState.failed);
    return Row(
      key: const ValueKey('update-source'),
      children: [
        Icon(
          u.fromGithub ? Icons.cloud_download_rounded : Icons.computer_rounded,
          size: 16,
          color: context.tones.text,
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            updateSourceText(u),
            style: TextStyle(
              color: context.tones.text,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (canSwitch)
          TextButton(
            key: const ValueKey('update-source-switch'),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            onPressed: () => u.useOther(),
            child: Text(u.fromGithub ? 'Use computer' : 'Use GitHub'),
          ),
      ],
    );
  }
}

bool _showsNotes(AppUpdateState s) => switch (s) {
  AppUpdateState.none || AppUpdateState.upToDate => false,
  _ => true,
};

/// "What's new", as written on the Mac when the build was made.
class AppUpdateNotes extends StatelessWidget {
  const AppUpdateNotes({super.key, required this.notes, this.compact = false});
  final String notes;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: context.tones.surface2,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            "What's new",
            style: TextStyle(
              color: context.tones.text,
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 4),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: compact ? 160 : 240),
            child: SingleChildScrollView(
              child: Text(
                notes,
                style: TextStyle(
                  color: context.tones.dim,
                  fontSize: 13,
                  height: 1.4,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class AppUpdateActions extends StatelessWidget {
  const AppUpdateActions({super.key, required this.updater, this.onDone});
  final AppUpdater updater;

  /// Called after a choice that ends the dialog (Not now).
  final VoidCallback? onDone;

  @override
  Widget build(BuildContext context) {
    final u = updater;
    final pill = FilledButton.styleFrom(
      backgroundColor: Theme.of(context).colorScheme.primary,
      foregroundColor: context.tones.bg,
    );
    final buttons = <Widget>[
      if (u.chaining)
        TextButton.icon(
          icon: const Icon(Icons.cancel_rounded, size: 18),
          label: const Text('Cancel'),
          onPressed: u.cancel,
        )
      else
        switch (u.state) {
          AppUpdateState.available ||
          AppUpdateState.failed => FilledButton.icon(
            key: const ValueKey('app-update-go'),
            style: pill,
            icon: const Icon(Icons.system_update_rounded, size: 18),
            label: Text(
              u.state == AppUpdateState.failed
                  ? 'Try again'
                  : u.downloaded
                  ? 'Install'
                  : 'Update now',
            ),
            onPressed: u.offer == null || u.keyMismatch ? null : u.update,
          ),
          AppUpdateState.needsPermission => FilledButton.icon(
            style: pill,
            icon: const Icon(Icons.admin_panel_settings_rounded, size: 18),
            label: const Text('Allow installs'),
            onPressed: u.allowInstalls,
          ),
          AppUpdateState.downloading => TextButton.icon(
            icon: const Icon(Icons.cancel_rounded, size: 18),
            label: const Text('Cancel'),
            onPressed: u.cancel,
          ),
          _ => const SizedBox.shrink(),
        },
      if (onDone != null && u.state == AppUpdateState.available)
        TextButton(
          onPressed: () {
            u.decline();
            onDone!();
          },
          child: const Text('Not now'),
        ),
    ];
    return Wrap(spacing: 8, runSpacing: 4, children: buttons);
  }
}

/// Shown once per new build: what it is, and Update now / Not now.
class AppUpdateDialog extends StatelessWidget {
  const AppUpdateDialog({super.key, required this.updater});
  final AppUpdater updater;

  @override
  Widget build(BuildContext context) {
    final width = math.min(
      380.0,
      math.max(280.0, MediaQuery.sizeOf(context).width - 48),
    );
    return ListenableBuilder(
      listenable: Listenable.merge([updater, ?updater.engine]),
      builder: (context, _) => AlertDialog(
        title: Row(
          children: [
            Icon(
              Icons.system_update_rounded,
              color: Theme.of(context).colorScheme.primary,
              size: 24,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                appUpdateTitle(updater),
                style: const TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 16,
                ),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: width,
          child: AppUpdatePanel(updater: updater, compact: true),
        ),
        actions: [
          if (updater.state == AppUpdateState.installing ||
              updater.state == AppUpdateState.upToDate ||
              updater.state == AppUpdateState.none)
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Close'),
            )
          else
            AppUpdateActions(
              updater: updater,
              onDone: () => Navigator.pop(context),
            ),
        ],
      ),
    );
  }
}
