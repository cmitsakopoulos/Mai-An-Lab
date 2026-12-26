import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/app_version.dart';

import '../sync/app_update.dart';
import '../sync/app_update_view.dart';
import '../sync/iphone_update.dart';
import '../sync/update_check.dart';
import '../ui/tokens.dart';
import 'config_controller.dart';
import 'settings_kit.dart';
import 'settings_page.dart' show GroupBody, notifySettings;

/// Opens the existing GitHub releases page in the external browser.
Future<void> openIPhoneReleases() async {
  try {
    if (await launchUrl(
      kIPhoneReleasesUri,
      mode: LaunchMode.externalApplication,
    )) {
      return;
    }
  } catch (_) {
    // Some sideloaded builds may have no browser available.
  }
  notifySettings('Could not open GitHub releases.', problem: true);
}

/// The Updates page's one search anchor, shared by iPhone and Android.
Widget _updatesCheckAnchor(Widget child) =>
    SettingsAnchor(id: 'updates.check', child: child);

String _formatLastCheck(DateTime? at) {
  if (at == null) return 'Not checked yet';
  final d = DateTime.now().difference(at);
  final ago = d.inMinutes < 1
      ? 'just now'
      : d.inMinutes < 60
      ? '${d.inMinutes} min ago'
      : d.inHours < 24
      ? '${d.inHours} h ago'
      : '${d.inDays} d ago';
  return 'Last checked $ago';
}

/// iOS updates check GitHub for a newer iPhone IPA and open the releases page.
class IPhoneUpdatesGroup extends StatelessWidget {
  const IPhoneUpdatesGroup({
    super.key,
    this.checker,
    this.config,
    this.openReleases,
  });

  final IPhoneUpdateChecker? checker;
  final ConfigController? config;
  final Future<void> Function()? openReleases;

  Future<void> _open() => (openReleases ?? openIPhoneReleases)();

  @override
  Widget build(BuildContext context) {
    final c = checker;
    final cfg = config;
    if (c == null) {
      return GroupBody(
        children: [
          _updatesCheckAnchor(
            SettingsSection(
              header: 'Mai An $kAppVersion · $kAppBuildNumber',
              footer:
                  'Look for an iPhone IPA. Use the same signing account and '
                  'installation method to update in place. Keep this app '
                  'installed.',
              children: [
                SettingsTile.nav(
                  title: 'Open GitHub releases',
                  subtitle: 'Check for a newer iPhone build',
                  onTap: _open,
                ),
              ],
            ),
          ),
        ],
      );
    }
    return ListenableBuilder(
      listenable: Listenable.merge([c, ?cfg]),
      builder: (context, _) {
        final accent = Theme.of(context).colorScheme.primary;
        return GroupBody(
          children: [
            _updatesCheckAnchor(
              SettingsSection(
                header: 'Mai An ${c.currentVersion} · ${c.currentBuild}',
                info:
                    'Each check asks GitHub (github.com) for the newest '
                    'release with an iPhone IPA: a few kilobytes, no account. '
                    'Nothing downloads automatically.',
                footer:
                    'Look for an iPhone IPA. Use the same signing account and '
                    'installation method to update in place. Keep this app '
                    'installed.',
                children: [
                  if (c.available)
                    SettingsCustomTile(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(
                            iphoneUpdateTitle(c),
                            style: TextStyle(
                              color: context.tones.text,
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Mai An ${c.offerLabel} is on GitHub. '
                            'This iPhone runs ${c.currentLabel}.',
                            style: TextStyle(
                              color: context.tones.dim,
                              fontSize: 13,
                            ),
                          ),
                          if (c.notes.isNotEmpty) ...[
                            const SizedBox(height: 10),
                            AppUpdateNotes(notes: c.notes),
                          ],
                          const SizedBox(height: 10),
                          Align(
                            alignment: Alignment.centerLeft,
                            child: FilledButton.icon(
                              key: const ValueKey('iphone-open-releases'),
                              style: FilledButton.styleFrom(
                                backgroundColor: accent,
                                foregroundColor: context.tones.bg,
                              ),
                              icon: const Icon(
                                Icons.open_in_new_rounded,
                                size: 18,
                              ),
                              label: const Text('Open GitHub releases'),
                              onPressed: _open,
                            ),
                          ),
                        ],
                      ),
                    )
                  else
                    SettingsTile(
                      leading: SettingsIcon(
                        Icons.verified_rounded,
                        color: context.tones.dim,
                      ),
                      title: 'This iPhone runs ${c.currentLabel}',
                      subtitle: _statusLine(c),
                    ),
                  SettingsTile.action(
                    key: const ValueKey('updates-check-now'),
                    leading: c.checking
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: Padding(
                              padding: EdgeInsets.all(3),
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : const SettingsIcon(Icons.refresh_rounded),
                    title: c.checking ? 'Checking…' : 'Check now',
                    subtitle: _formatLastCheck(c.lastCheck),
                    onTap: c.checking
                        ? null
                        : () => unawaited(c.check(prompt: false)),
                  ),
                  if (cfg != null)
                    SettingsTile.toggle(
                      switchKey: const ValueKey('updates-daily'),
                      leading: const SettingsIcon(Icons.schedule_rounded),
                      title: 'Check daily',
                      subtitle: 'Once a day, in the background',
                      value: cfg.config.checkUpdates,
                      onChanged: (v) => unawaited(
                        cfg.update({
                          'general': {'check_updates': v},
                        }),
                      ),
                    ),
                  if (!c.available)
                    SettingsTile.nav(
                      key: const ValueKey('iphone-open-releases'),
                      title: 'Open GitHub releases',
                      subtitle: 'View iPhone builds on GitHub',
                      onTap: _open,
                    ),
                ],
              ),
            ),
            if (c.error case final err?)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  err,
                  style: TextStyle(color: context.danger, fontSize: 13),
                ),
              ),
          ],
        );
      },
    );
  }

  static String? _statusLine(IPhoneUpdateChecker c) {
    if (c.state == IPhoneUpdateState.upToDate) return 'Up to date';
    final latest = c.latest;
    if (latest == null) return null;
    if (c.offerBuild == null) return 'No iPhone build in ${latest.versionName}';
    return 'The latest release is ${latest.versionName}';
  }
}

/// Shown once per newer iPhone release on GitHub: what is new, and Open
/// GitHub releases / Not now.
class IPhoneUpdateDialog extends StatelessWidget {
  const IPhoneUpdateDialog({
    super.key,
    required this.checker,
    this.openReleases,
  });

  final IPhoneUpdateChecker checker;
  final Future<void> Function()? openReleases;

  @override
  Widget build(BuildContext context) {
    final width = math.min(
      380.0,
      math.max(280.0, MediaQuery.sizeOf(context).width - 48),
    );
    final accent = Theme.of(context).colorScheme.primary;
    return ListenableBuilder(
      listenable: checker,
      builder: (context, _) => AlertDialog(
        scrollable: true,
        title: Row(
          children: [
            Icon(Icons.system_update_rounded, color: accent, size: 24),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                iphoneUpdateTitle(checker),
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
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Mai An ${checker.offerLabel} is on GitHub. '
                'This iPhone runs ${checker.currentLabel}.',
                style: TextStyle(color: context.tones.dim, fontSize: 13),
              ),
              if (checker.notes.isNotEmpty) ...[
                const SizedBox(height: 10),
                AppUpdateNotes(notes: checker.notes, compact: true),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              unawaited(checker.decline());
              Navigator.pop(context);
            },
            child: const Text('Not now'),
          ),
          FilledButton.icon(
            key: const ValueKey('iphone-update-open'),
            style: FilledButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: context.tones.bg,
            ),
            icon: const Icon(Icons.open_in_new_rounded, size: 18),
            label: const Text('Open GitHub releases'),
            onPressed: () {
              Navigator.pop(context);
              unawaited((openReleases ?? openIPhoneReleases)());
            },
          ),
        ],
      ),
    );
  }
}

/// At the top of Settings on iPhone after "Not now": tap to open Updates,
/// or × to hide it for this release.
class IPhoneUpdateReminderCard extends StatelessWidget {
  const IPhoneUpdateReminderCard({
    super.key,
    required this.checker,
    required this.onOpen,
  });

  final IPhoneUpdateChecker checker;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Material(
      key: const ValueKey('iphone-update-reminder'),
      color: context.tones.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: accent.withValues(alpha: 0.5)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
          child: Row(
            children: [
              Icon(Icons.system_update_rounded, color: accent, size: 24),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      iphoneUpdateTitle(checker),
                      style: TextStyle(
                        color: context.tones.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'From GitHub. Tap to view.',
                      style: TextStyle(
                        color: context.tones.dim,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey('iphone-update-reminder-dismiss'),
                tooltip: 'Dismiss',
                icon: Icon(Icons.close_rounded, color: context.tones.dim),
                onPressed: () => unawaited(checker.dismissReminder()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Settings → System → Updates: new versions from GitHub (and the Mac's,
/// when it offers one), Check now, the daily check, and the Soulseek
/// engine. Works with no Companion at all.
class UpdatesGroup extends StatefulWidget {
  const UpdatesGroup({super.key, required this.checker, required this.config});

  final UpdateChecker checker;
  final ConfigController config;

  @override
  State<UpdatesGroup> createState() => _UpdatesGroupState();
}

class _UpdatesGroupState extends State<UpdatesGroup> {
  UpdateChecker get c => widget.checker;

  @override
  void initState() {
    super.initState();
    // What a download would cost, before anyone taps.
    unawaited(c.refreshLocal());
  }

  @override
  Widget build(BuildContext context) {
    final app = c.app;
    return ListenableBuilder(
      listenable: Listenable.merge([c, app, ?app.engine, widget.config]),
      builder: (context, _) {
        final e = app.engine;
        final hot = _hot(app);
        final engineCard =
            e != null && !app.chaining && engineAlongText(app) == null;
        return GroupBody(
          children: [
            _updatesCheckAnchor(
              SettingsSection(
                header: 'Mai An',
                info:
                    'Each check asks GitHub (github.com) for the newest '
                    'release: a few kilobytes, no account. Nothing downloads '
                    'until you tap Update now. A build from your computer shows '
                    'here too, and the newer of the two is offered. When '
                    'both have the same version, the computer\'s comes first '
                    '(faster, no internet); Use GitHub switches.',
                children: [
                  if (hot)
                    SettingsCustomTile(child: AppUpdatePanel(updater: app))
                  else
                    SettingsTile(
                      leading: SettingsIcon(
                        Icons.verified_rounded,
                        color: context.tones.dim,
                      ),
                      title:
                          'This phone runs '
                          '${app.build?.label ?? 'an unknown build'}',
                      subtitle: _statusLine(app),
                    ),
                  SettingsTile.action(
                    key: const ValueKey('updates-check-now'),
                    leading: c.checking
                        ? const SizedBox(
                            width: 22,
                            height: 22,
                            child: Padding(
                              padding: EdgeInsets.all(3),
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : const SettingsIcon(Icons.refresh_rounded),
                    title: c.checking ? 'Checking…' : 'Check now',
                    subtitle: _lastCheckLine(),
                    onTap: c.checking || app.busy
                        ? null
                        : () => unawaited(c.check()),
                  ),
                  SettingsTile.toggle(
                    switchKey: const ValueKey('updates-daily'),
                    leading: const SettingsIcon(Icons.schedule_rounded),
                    title: 'Check daily',
                    subtitle: 'Once a day, in the background',
                    value: widget.config.config.checkUpdates,
                    onChanged: (v) => unawaited(
                      widget.config.update({
                        'general': {'check_updates': v},
                      }),
                    ),
                  ),
                ],
              ),
            ),
            if (e != null)
              SettingsAnchor(
                id: 'updates.engine',
                child: SettingsSection(
                  header: 'Soulseek engine',
                  info:
                      'Soulseek runs in a separate small app, the engine, '
                      'so Mai An itself never touches the network for it. '
                      'Only needed if you use Soulseek. It updates together '
                      'with Mai An.',
                  children: [
                    if (e.build == null && c.engineUnsupported)
                      SettingsCustomTile(
                        child: Text(
                          UpdateChecker.engineTooOld,
                          style: TextStyle(color: context.tones.dim),
                        ),
                      )
                    else if (e.build == null && !_hot(e) && !c.installingEngine)
                      SettingsTile.action(
                        key: const ValueKey('updates-install-engine'),
                        leading: const SettingsIcon(Icons.download_rounded),
                        title: 'Install Soulseek engine',
                        subtitle: 'About 4 MB from GitHub',
                        onTap: () => unawaited(c.installEngine()),
                      )
                    else if (engineCard && (_hot(e) || c.installingEngine))
                      SettingsCustomTile(
                        child: c.installingEngine && !_hot(e)
                            ? Text(
                                'Finding the engine on GitHub…',
                                style: TextStyle(color: context.tones.dim),
                              )
                            : AppUpdatePanel(updater: e),
                      )
                    else
                      SettingsTile(
                        leading: SettingsIcon(
                          Icons.hub_rounded,
                          color: context.tones.dim,
                        ),
                        title: e.build == null
                            ? 'Not installed'
                            : 'Installed: ${e.build!.label}',
                        subtitle: engineAlongText(app) == null
                            ? null
                            : 'Comes with the update above',
                      ),
                  ],
                ),
              ),
            if (c.error case final err?)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  err,
                  style: TextStyle(color: context.danger, fontSize: 13),
                ),
              ),
          ],
        );
      },
    );
  }

  static bool _hot(AppUpdater u) =>
      u.state != AppUpdateState.none && u.state != AppUpdateState.upToDate;

  String? _statusLine(AppUpdater u) {
    final latest = c.latest;
    if (u.state == AppUpdateState.upToDate) return 'Up to date';
    if (latest != null) return 'The latest release is ${latest.versionName}';
    return null;
  }

  String _lastCheckLine() => _formatLastCheck(c.lastCheck);
}

/// At the top of Settings, after "Not now": the update still waits. Tap
/// for the Updates page; × hides it for this version.
class UpdateReminderCard extends StatelessWidget {
  const UpdateReminderCard({
    super.key,
    required this.updater,
    required this.onOpen,
  });

  final AppUpdater updater;
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Material(
      key: const ValueKey('update-reminder'),
      color: context.tones.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: accent.withValues(alpha: 0.5)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onOpen,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
          child: Row(
            children: [
              Icon(Icons.system_update_rounded, color: accent, size: 24),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      appUpdateTitle(updater),
                      style: TextStyle(
                        color: context.tones.text,
                        fontWeight: FontWeight.w700,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${updateSourceText(updater)}. Tap to update.',
                      style: TextStyle(
                        color: context.tones.dim,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                key: const ValueKey('update-reminder-dismiss'),
                tooltip: 'Dismiss',
                icon: Icon(Icons.close_rounded, color: context.tones.dim),
                onPressed: () => unawaited(updater.dismissReminder()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
