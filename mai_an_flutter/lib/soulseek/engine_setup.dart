import 'dart:async';

import 'package:flutter/material.dart';

import '../sync/app_update.dart';
import '../sync/update_check.dart';
import '../ui/tokens.dart';

/// Installing the Soulseek engine, in one place (PLAN_ONBOARDING O3): the
/// first run, Settings → Account → Soulseek and Search all show this.
/// GitHub first, the paired Mac's copy if GitHub fails
/// ([UpdateChecker.installEngine]).
class EngineSetup {
  const EngineSetup(this.updates);
  final UpdateChecker updates;

  AppUpdater? get engine => updates.engine;
  bool get installed => engine?.build != null;

  /// Android older than 10: the engine can't run on this phone.
  bool get unsupported => !installed && updates.engineUnsupported;

  bool get busy {
    final e = engine;
    return updates.installingEngine ||
        (e != null &&
            const {
              AppUpdateState.downloading,
              AppUpdateState.verifying,
              AppUpdateState.installing,
            }.contains(e.state));
  }

  bool get failed =>
      !busy && !installed && engine?.state == AppUpdateState.failed;
  bool get needsPermission => engine?.state == AppUpdateState.needsPermission;

  /// What's happening now, or null.
  String? get status {
    final e = engine;
    if (e == null || installed) return null;
    return switch (e.state) {
      AppUpdateState.downloading =>
        'Downloading${e.progress == null ? '…' : ' ${(e.progress! * 100).round()}%'}',
      AppUpdateState.verifying => 'Checking the download…',
      AppUpdateState.installing => 'Confirm in Android’s install screen.',
      _ when updates.installingEngine => 'Looking for the engine…',
      _ => null,
    };
  }

  String get failure {
    final e = engine?.error ?? '';
    return e.isEmpty ? 'The engine couldn’t be installed.' : e;
  }

  void install() => unawaited(updates.installEngine());

  Listenable get listenable => Listenable.merge([updates, ?engine]);
}

/// The engine's state as a card body: what it is when missing, progress,
/// Android's install permission, failures. [button] adds the card's own
/// Install button (the first run has its own in its footer).
class EngineSetupCard extends StatelessWidget {
  const EngineSetupCard({
    super.key,
    required this.setup,
    this.button = true,
    this.explain = true,
  });

  final EngineSetup setup;
  final bool button;

  /// The three lines on what the engine is and does.
  final bool explain;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: setup.listenable,
    builder: (context, _) {
      final s = setup;
      final e = s.engine;
      final dim = TextStyle(
        color: context.tones.dim,
        fontSize: 13.5,
        height: 1.4,
      );
      if (s.installed) {
        return Row(
          children: [
            Icon(Icons.check_circle_rounded, color: context.success, size: 20),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'The Soulseek engine is installed.',
                style: TextStyle(color: context.tones.text, fontSize: 15),
              ),
            ),
          ],
        );
      }
      if (s.unsupported) {
        return Text(UpdateChecker.engineTooOld, style: dim);
      }
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (explain)
            Text(
              '• It only goes online through a VPN.\n'
              '• It goes offline on purpose when the VPN changes, or when '
              'nothing is downloading.\n'
              '• You share a folder back, as the network requires.',
              style: dim,
            ),
          if (s.needsPermission && e != null) ...[
            const SizedBox(height: 14),
            Text(
              'Android needs your permission for Mai-An to install apps. '
              'Turn on “Allow from this source”, then come back: the install '
              'carries on.',
              style: dim,
            ),
            const SizedBox(height: 10),
            FilledButton.tonal(
              key: const ValueKey('engine-allow-installs'),
              onPressed: () => unawaited(e.allowInstalls()),
              child: const Text('Open settings'),
            ),
          ],
          if (s.status case final status?) ...[
            const SizedBox(height: 14),
            if (e?.state == AppUpdateState.downloading)
              LinearProgressIndicator(value: e!.progress),
            const SizedBox(height: 8),
            Text(status, style: dim),
          ],
          if (s.failed) ...[
            const SizedBox(height: 14),
            Text(
              s.failure,
              style: TextStyle(color: context.danger, fontSize: 13.5),
            ),
          ],
          if (button && !s.busy && !s.needsPermission) ...[
            const SizedBox(height: 14),
            FilledButton.tonal(
              key: const ValueKey('engine-install'),
              onPressed: s.install,
              child: Text(s.failed ? 'Try again' : 'Install Soulseek engine'),
            ),
          ],
        ],
      );
    },
  );
}
