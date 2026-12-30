import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/notification_health.dart';
import '../scan/ios_folders.dart';
import '../scan/storage_paths.dart';
import '../settings/config_controller.dart';
import '../settings/folder_browser.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_ui.dart';
import '../soulseek/engine_setup.dart';
import '../sync/app_update.dart';
import '../sync/p2p_link.dart' show P2pLib;
import '../sync/qr_scan_page.dart';
import '../sync/sync_manager.dart';
import '../sync/update_check.dart';
import '../ui/tokens.dart';
import 'first_run_permissions.dart';
import 'onboarding.dart';

/// The project's pages: everything the first run doesn't set up is
/// explained there (PLAN_ONBOARDING D3).
final kProjectPage = Uri.parse(
  'https://cmitsakopoulos.github.io/projects/mai-an/',
);
final kRepoPage = Uri.parse('https://github.com/cmitsakopoulos/Mai-An-Lab');

/// What the first run can act on. Anything null leaves its step out.
class FirstRunDeps {
  const FirstRunDeps({
    required this.dataDir,
    required this.config,
    required this.storage,
    required this.folder,
    this.folderDisplay,
    this.folderError,
    this.accent = '#FFD60A',
    this.startup = 'Library',
    this.sync,
    this.updates,
    this.iphoneSoulseek,
    this.askMusicAccess = true,
    this.askNotifications = true,
  });

  final String dataDir;
  final ConfigController config;
  final StoragePaths storage;

  /// Pre-filled: the suggested folder on a fresh install, else the user's.
  final String folder;

  /// Human-readable label for [folder] (e.g. resolved iOS Files bookmark).
  final String? folderDisplay;

  /// Inline error shown on the Music folder card (e.g. moved Files bookmark).
  final String? folderError;
  final String accent;
  final String startup;

  /// Pairing (step 3).
  final CompanionSyncManager? sync;

  /// The Soulseek engine's install (step 4, Android).
  final UpdateChecker? updates;

  /// The iPhone's Soulseek choices (step 4, iPhone).
  final SoulseekSession? iphoneSoulseek;

  /// Android: the music folder step asks for storage access.
  final bool askMusicAccess;
  final bool askNotifications;
}

/// Opens the first run over everything; (start page, saved folder) once
/// finished or skipped. It can't be dismissed: Skip set-up finishes it.
Future<(String, String)?> showFirstRun(
  BuildContext context,
  FirstRunDeps deps,
) => Navigator.of(context, rootNavigator: true).push<(String, String)>(
  PageRouteBuilder(
    opaque: true,
    transitionDuration: Tokens.motionSlow,
    pageBuilder: (_, _, _) =>
        PopScope(canPop: false, child: FirstRunPage(deps: deps)),
    transitionsBuilder: (context, a, _, child) =>
        FadeTransition(opacity: a, child: child),
  ),
);

enum FirstRunStep { welcome, music, devices, soulseek, notifications, yours }

class FirstRunPage extends StatefulWidget {
  const FirstRunPage({super.key, required this.deps});
  final FirstRunDeps deps;

  @override
  State<FirstRunPage> createState() => FirstRunPageState();
}

class FirstRunPageState extends State<FirstRunPage> {
  FirstRunDeps get d => widget.deps;

  late final List<FirstRunStep> steps = [
    FirstRunStep.welcome,
    FirstRunStep.music,
    if (d.sync != null) FirstRunStep.devices,
    if ((_engine != null && !(d.updates?.engineUnsupported ?? false)) ||
        d.iphoneSoulseek != null)
      FirstRunStep.soulseek,
    if (d.askNotifications) FirstRunStep.notifications,
    FirstRunStep.yours,
  ];
  int _at = 0;
  bool _forward = true;
  FirstRunStep get step => steps[_at];

  late String _folder = d.folder;
  late String _folderDisplay = _displayFor(d.folder, d.folderDisplay);
  late String? _folderError = d.folderError;
  late String _accent = d.accent.toUpperCase();

  String _displayFor(String folder, String? explicit) {
    final ios = d.storage.platform.documentsDir != null;
    final label = (explicit != null && explicit.isNotEmpty) ? explicit : folder;
    if (ios && label == d.storage.defaultMusicDir()) {
      return 'On My iPhone → Mai An → Music';
    }
    return label;
  }

  late String _startup = d.startup;
  bool _finishing = false;

  bool _musicOk = !Platform.isAndroid;

  /// The engine was already there when the first run opened: installing it
  /// here is what turns Soulseek on.
  late final bool _hadEngine = _engine?.build != null;
  bool _pairing = false;
  String? _pairNote;
  late final AppLifecycleListener _life;

  AppUpdater? get _engine => d.updates?.engine;

  @override
  void initState() {
    super.initState();
    _hadEngine;
    // Back from a Settings page (all-files, install unknown apps,
    // notifications): read again what it changed.
    _life = AppLifecycleListener(onResume: _refresh);
    unawaited(_refresh());
    d.sync?.addListener(_changed);
    d.updates?.addListener(_changed);
    _engine?.addListener(_changed);
    AppNotifications.instance.addListener(_changed);
  }

  @override
  void dispose() {
    _life.dispose();
    d.sync?.removeListener(_changed);
    d.updates?.removeListener(_changed);
    _engine?.removeListener(_changed);
    AppNotifications.instance.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    final ok = !d.askMusicAccess || await MusicAccess.granted();
    if (d.askNotifications) await AppNotifications.instance.check();
    await _engine?.refreshInstalled();
    if (mounted) setState(() => _musicOk = ok);
  }

  void _go(int i) => setState(() {
    _forward = i > _at;
    _at = i.clamp(0, steps.length - 1);
  });
  void _next() => _at == steps.length - 1 ? _finish() : _go(_at + 1);
  void _back() => _go(_at - 1);

  Future<void> _finish() async {
    if (_finishing) return;
    setState(() => _finishing = true);
    final folder = await finishOnboarding(
      dataDir: d.dataDir,
      config: d.config,
      storage: d.storage,
      choices: OnboardingChoices(
        accent: _accent,
        startup: _startup,
        folder: _folder.trim(),
      ),
    );
    if (!_hadEngine && _engine?.build != null) {
      await d.config.update({
        'soulseek': {'enabled': true},
      });
    }
    if (mounted) Navigator.of(context).pop((_startup, folder));
  }

  Future<void> _open(Uri u) async {
    try {
      await launchUrl(u, mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('open $u failed: $e');
    }
  }

  // ── layout ──────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final reduce = MediaQuery.disableAnimationsOf(context);
    final page = _page();
    return Scaffold(
      backgroundColor: context.tones.bg,
      body: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 8, 0),
              child: Row(
                children: [
                  _Progress(count: steps.length, at: _at),
                  const SizedBox(width: 12),
                  if (_at < steps.length - 1)
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          key: const ValueKey('first-run-skip-all'),
                          onPressed: _finishing ? null : _finish,
                          child: Text(
                            'Skip set-up',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(color: context.tones.dim),
                          ),
                        ),
                      ),
                    )
                  else
                    const SizedBox(height: 48),
                ],
              ),
            ),
            Expanded(
              child: AnimatedSwitcher(
                duration: reduce ? Duration.zero : Tokens.motionBase,
                switchInCurve: Tokens.curveIn,
                switchOutCurve: Tokens.curveOut,
                transitionBuilder: (child, a) => FadeTransition(
                  opacity: a,
                  child: SlideTransition(
                    position: Tween(
                      begin: Offset(_forward ? 0.04 : -0.04, 0),
                      end: Offset.zero,
                    ).animate(a),
                    child: child,
                  ),
                ),
                child: KeyedSubtree(key: ValueKey(step), child: page.body),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Row(
                    children: [
                      if (_at > 0)
                        TextButton(
                          key: const ValueKey('first-run-back'),
                          onPressed: _back,
                          child: const Text('Back'),
                        ),
                      // Narrow or large text: the two stack, Continue on top.
                      Expanded(
                        child: OverflowBar(
                          alignment: MainAxisAlignment.end,
                          overflowAlignment: OverflowBarAlignment.end,
                          overflowDirection: VerticalDirection.up,
                          spacing: 8,
                          children: [
                            if (page.skip != null)
                              TextButton(
                                key: const ValueKey('first-run-later'),
                                onPressed: _next,
                                child: Text(page.skip!),
                              ),
                            FilledButton(
                              key: const ValueKey('first-run-next'),
                              style: FilledButton.styleFrom(
                                minimumSize: const Size(104, 48),
                                backgroundColor: _accentColor,
                                foregroundColor: Tokens.onAccent(_accentColor),
                              ),
                              onPressed: _finishing || page.busy
                                  ? null
                                  : page.onMain ?? _next,
                              child: Text(page.main),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color get _accentColor {
    final c = _hex(_accent);
    return context.tones.isLight ? Tokens.lightAccent(c) : c;
  }

  _Page _page() => switch (step) {
    FirstRunStep.welcome => _welcome(),
    FirstRunStep.music => _music(),
    FirstRunStep.devices => _devices(),
    FirstRunStep.soulseek => _soulseek(),
    FirstRunStep.notifications => _notifications(),
    FirstRunStep.yours => _yours(),
  };

  Widget _frame({
    required IconData icon,
    required String title,
    required String text,
    List<Widget> children = const [],
  }) => LayoutBuilder(
    builder: (context, box) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(28, 24, 28, 24),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: box.maxHeight - 48),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: _accentColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(Tokens.tileRadius(56)),
                  ),
                  child: Icon(icon, color: _accentColor, size: 28),
                ),
                const SizedBox(height: 24),
                Text(
                  title,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 28,
                    fontWeight: FontWeight.w700,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  text,
                  style: TextStyle(
                    color: context.tones.dim,
                    fontSize: 16,
                    height: 1.4,
                  ),
                ),
                if (children.isNotEmpty) const SizedBox(height: 28),
                ...children,
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _card(List<Widget> children) => Container(
    width: double.infinity,
    padding: const EdgeInsets.all(16),
    decoration: BoxDecoration(
      color: context.tones.surface,
      borderRadius: BorderRadius.circular(Tokens.radiusCard),
      border: Border.all(color: context.tones.borderSubtle),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ),
  );

  Widget _done(String text) => Row(
    children: [
      Icon(Icons.check_circle_rounded, color: context.success, size: 20),
      const SizedBox(width: 10),
      Expanded(
        child: Text(
          text,
          style: TextStyle(color: context.tones.text, fontSize: 15),
        ),
      ),
    ],
  );

  Widget _note(String text) => Text(
    text,
    style: TextStyle(color: context.tones.dim, fontSize: 13.5, height: 1.4),
  );

  Widget _links() => Wrap(
    spacing: 4,
    children: [
      TextButton.icon(
        onPressed: () => _open(kProjectPage),
        icon: const Icon(Icons.public_rounded, size: 18),
        label: const Text('Project page'),
      ),
      TextButton.icon(
        onPressed: () => _open(kRepoPage),
        icon: const Icon(Icons.code_rounded, size: 18),
        label: const Text('GitHub'),
      ),
    ],
  );

  // ── steps ───────────────────────────────────────────────────────────

  _Page _welcome() => _Page(
    main: 'Get started',
    body: _frame(
      icon: Icons.graphic_eq_rounded,
      title: 'Welcome to Mai-An',
      text:
          'A music player for your own library, shared across your devices. '
          'A few short steps set it up. Each one can be skipped and changed '
          'later in Settings.',
      children: [
        _note('To learn what else Mai-An can do:'),
        const SizedBox(height: 4),
        _links(),
      ],
    ),
  );

  Future<void> _browse() async {
    final String? path;
    if (IosFolders.enabled) {
      try {
        path = await IosFolders.pick(download: true);
      } on FolderAccessException catch (error) {
        if (mounted) setState(() => _folderError = error.message);
        return;
      }
    } else {
      path = await showFolderBrowser(
        context,
        label: 'Music folder',
        isPrivate: d.storage.isAppPrivate,
        documentsDir: d.storage.platform.documentsDir,
      );
    }
    if (path == null || !mounted) return;
    final chosen = path;
    var display = chosen;
    if (IosFolders.enabled && IosFolders.isReference(chosen)) {
      final roots = await IosFolders.restore([chosen]);
      if (!mounted) return;
      final resolved = roots[chosen];
      if (resolved == null) {
        setState(
          () => _folderError =
              'Could not access that folder. Choose an available folder in Files.',
        );
        return;
      }
      display = resolved;
    }
    setState(() {
      _folder = chosen;
      _folderDisplay = _displayFor(chosen, display);
      _folderError = null;
    });
  }

  _Page _music() {
    final ios = d.storage.platform.documentsDir != null;
    return _Page(
      main: 'Continue',
      skip: 'Skip',
      body: _frame(
        icon: Icons.folder_rounded,
        title: 'Your music',
        text: ios
            ? 'Mai-An plays the songs in its Music folder '
                  '(On My iPhone → Mai An → Music in Files), or any folder '
                  'you choose in Files.'
            : 'Choose the folder that holds your music. Mai-An reads it and '
                  'saves downloads there.',
        children: [
          _card([
            Text(
              'Music folder',
              style: TextStyle(color: context.tones.dim, fontSize: 13),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Text(
                    _folderDisplay,
                    key: const ValueKey('first-run-folder'),
                    style: TextStyle(color: context.tones.text, fontSize: 15),
                  ),
                ),
                TextButton(
                  key: const ValueKey('first-run-folder-change'),
                  onPressed: _browse,
                  child: const Text('Change'),
                ),
              ],
            ),
            if (_folderError case final err?) ...[
              const SizedBox(height: 8),
              Text(
                err,
                key: const ValueKey('first-run-folder-error'),
                style: TextStyle(
                  color: context.danger,
                  fontSize: 13,
                  height: 1.35,
                ),
              ),
            ],
          ]),
          if (d.askMusicAccess) ...[
            const SizedBox(height: 16),
            _card([
              if (_musicOk)
                _done('Access to your music is allowed.')
              else ...[
                _note(
                  'Android asks you to allow access to all files. Without '
                  'it, Mai-An can’t read your music or save downloads.',
                ),
                const SizedBox(height: 12),
                FilledButton.tonal(
                  key: const ValueKey('first-run-music-access'),
                  onPressed: () async {
                    await MusicAccess.request();
                    await _refresh();
                  },
                  child: const Text('Allow access'),
                ),
              ],
            ]),
          ],
        ],
      ),
    );
  }

  Future<void> _find() async {
    final m = d.sync!;
    setState(() {
      _pairing = true;
      _pairNote = null;
    });
    String note;
    try {
      note = await m.findMac();
    } catch (e) {
      note = 'Couldn’t search: $e';
    }
    if (mounted) {
      setState(() {
        _pairing = false;
        _pairNote = note;
      });
    }
  }

  /// Pairs by the computer's QR code, from anywhere.
  Future<void> _scan(P2pLib lib) async {
    final m = d.sync!;
    final code = await QrScanPage.open(context, lib);
    if (code == null || !mounted) return;
    setState(() {
      _pairing = true;
      _pairNote = null;
    });
    String? note;
    try {
      note = await m.pairByCode(code);
    } catch (e) {
      note = 'Couldn’t pair: $e';
    }
    if (mounted) {
      setState(() {
        _pairing = false;
        _pairNote =
            note ??
            (m.isConnected
                ? null
                : 'Paired with ${code.name ?? 'your computer'}. Connecting…');
      });
    }
  }

  _Page _devices() {
    final m = d.sync!;
    final paired = m.isConnected;
    return _Page(
      main: 'Continue',
      skip: paired ? null : 'Skip',
      body: _frame(
        icon: Icons.devices_rounded,
        title: 'Your devices',
        text:
            'Is your music on a computer? Pair with Mai An Companion there '
            'and its library appears here, to stream or to download.',
        children: [
          _card([
            if (paired)
              _done(
                'Paired with ${m.macName('your computer')}. Its songs will be '
                'in your library.',
              )
            else ...[
              _note(
                'Open Mai An Companion on the computer. On the same network, '
                'find it and type the PIN it shows; from anywhere, scan its '
                'QR code.',
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 10,
                runSpacing: 4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  FilledButton.tonal(
                    key: const ValueKey('first-run-find'),
                    onPressed: _pairing ? null : _find,
                    child: Text(_pairing ? 'Searching…' : 'Find my computer'),
                  ),
                  if (m.remote?.lib case final lib? when !_pairing)
                    TextButton.icon(
                      key: const ValueKey('first-run-qr'),
                      onPressed: () => _scan(lib),
                      icon: const Icon(Icons.qr_code_scanner_rounded, size: 18),
                      label: const Text('Scan QR code'),
                    ),
                  if (_pairing) ...[
                    const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  ],
                ],
              ),
              if (_pairNote case final n?) ...[
                const SizedBox(height: 10),
                _note(n),
              ],
            ],
          ]),
          const SizedBox(height: 12),
          _note(
            'No computer? Skip this. You can pair later in Hub → '
            'Devices & Sync.',
          ),
        ],
      ),
    );
  }

  _Page _soulseek() {
    if (d.iphoneSoulseek case final s?) {
      return _Page(
        main: 'Continue',
        skip: 'Later',
        body: _frame(
          icon: Icons.travel_explore_rounded,
          title: 'Soulseek',
          text:
              'Optional. Search and download from the Soulseek network. '
              'It only goes online through a VPN.',
          children: [IPhoneSoulseekChoices(session: s)],
        ),
      );
    }
    final setup = EngineSetup(d.updates!);
    final installed = setup.installed;
    return _Page(
      main: installed
          ? 'Continue'
          : (setup.failed ? 'Try again' : 'Install now'),
      skip: installed ? null : 'Later',
      busy: setup.busy,
      onMain: installed ? null : setup.install,
      body: _frame(
        icon: Icons.travel_explore_rounded,
        title: 'Soulseek',
        text:
            'Optional. Search and download music from the Soulseek network. '
            'It runs in a small separate app, the Soulseek engine, so its VPN '
            'lock covers Soulseek and nothing else.',
        children: [
          _card([EngineSetupCard(setup: setup, button: false)]),
          if (!installed) ...[
            const SizedBox(height: 12),
            _note(
              'Later, install it from Search or Settings → Account → '
              'Soulseek. You add your Soulseek account the first time you '
              'search.',
            ),
          ],
        ],
      ),
    );
  }

  _Page _notifications() {
    final n = AppNotifications.instance;
    final on = !n.blocked;
    return _Page(
      main: on ? 'Continue' : 'Turn on',
      skip: on ? null : 'Not now',
      onMain: on
          ? null
          : () async {
              await n.turnOn();
              await n.check();
              if (mounted && !n.blocked) _next();
            },
      body: _frame(
        icon: Icons.notifications_rounded,
        title: 'Notifications',
        text:
            'Mai-An tells you when downloads finish, when Soulseek is online, '
            'and when friends send you something. Nothing else.',
        children: [
          if (on) _card([_done('Notifications are on.')]),
        ],
      ),
    );
  }

  static const _startIcons = {
    'Library': Icons.library_music_rounded,
    'Search': Icons.search_rounded,
    'Jarvis': Icons.hub_rounded,
  };

  _Page _yours() => _Page(
    main: 'Finish',
    body: _frame(
      icon: Icons.palette_rounded,
      title: 'Make it yours',
      text: 'Optional. Both can be changed later in Settings → Appearance.',
      children: [
        _note('Accent colour'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 14,
          runSpacing: 12,
          children: [
            for (final (hex, name) in [
              ...kOnboardingAccents,
              if (!kOnboardingAccents.any(
                (a) => a.$1 == d.accent.toUpperCase(),
              ))
                (d.accent.toUpperCase(), 'Your colour'),
            ])
              Semantics(
                button: true,
                selected: hex == _accent,
                label: name,
                child: GestureDetector(
                  onTap: () => setState(() => _accent = hex),
                  child: AnimatedContainer(
                    duration: Tokens.motionFast,
                    width: 44,
                    height: 44,
                    decoration: BoxDecoration(
                      color: _hex(hex),
                      shape: BoxShape.circle,
                      border: Border.all(
                        width: hex == _accent ? 3 : 1,
                        color: hex == _accent
                            ? context.tones.text
                            : context.tones.edge,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 28),
        _note('Open Mai-An on'),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final (key, label) in kOnboardingStartups)
              ChoiceChip(
                key: ValueKey('first-run-start-$key'),
                avatar: Icon(_startIcons[key], size: 18),
                label: Text(label),
                selected: key == _startup,
                onSelected: (_) => setState(() => _startup = key),
              ),
          ],
        ),
        const SizedBox(height: 28),
        _note('Everything else is explained on the project page.'),
        const SizedBox(height: 4),
        _links(),
      ],
    ),
  );
}

class _Page {
  const _Page({
    required this.main,
    required this.body,
    this.skip,
    this.onMain,
    this.busy = false,
  });
  final String main;
  final Widget body;

  /// The quiet "skip this step" button; null hides it.
  final String? skip;

  /// The main button; null goes to the next step.
  final VoidCallback? onMain;

  /// Disables the main button (an install running).
  final bool busy;
}

class _Progress extends StatelessWidget {
  const _Progress({required this.count, required this.at});
  final int count;
  final int at;

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Step ${at + 1} of $count',
    child: Row(
      children: [
        for (var i = 0; i < count; i++)
          AnimatedContainer(
            duration: Tokens.motionBase,
            margin: const EdgeInsets.only(right: 6),
            width: i == at ? 22 : 7,
            height: 7,
            decoration: BoxDecoration(
              color: i <= at
                  ? context.tones.text
                  : context.tones.dim.withValues(alpha: 0.35),
              borderRadius: BorderRadius.circular(4),
            ),
          ),
      ],
    ),
  );
}

Color _hex(String h) => Color(int.parse('FF${h.substring(1)}', radix: 16));
