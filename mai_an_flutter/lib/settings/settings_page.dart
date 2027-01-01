import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../core/haptics.dart';
import '../library/library_controller.dart';
import '../metadata/song_facts.dart';
import '../metadata/workbench_controller.dart';
import '../metadata/metadata_page.dart';
import '../player/player_controller.dart';
import '../sync/shared_settings_bridge.dart';
import '../sync/state_bundles.dart';
import '../sync/drive_here.dart';
import '../sync/sync_manager.dart';
import '../ui/tokens.dart';
import 'across.dart';
import 'assistant_settings.dart';
import 'audio_dsp.dart';
import 'auth_settings.dart';
import 'config_controller.dart';
import 'groups.dart';
import 'settings_kit.dart';
import 'friends_page.dart';
import 'party_page.dart';
import 'settings_search.dart';
import 'sync_hub.dart';
import 'updates_page.dart';
import '../sync/app_update.dart' show AppUpdater;
import '../sync/iphone_update.dart' show IPhoneUpdateChecker, iphoneUpdateTitle;
import '../ui/page_header.dart';
import '../ui/glass_search_bar.dart';
import '../soulseek/soulseek_shares.dart';
import '../soulseek/iphone_sharing.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_ui.dart';
import '../soulseek/companion_lab_engine.dart';
import '../soulseek/companion_lab_page.dart';
import '../soulseek/iphone_direct_search.dart';

export 'settings_search.dart' show SettingsPage;

/// What the Settings pages act on.
class SettingsDeps {
  const SettingsDeps({
    required this.dataDir,
    required this.config,
    required this.library,
    required this.player,
    required this.haptics,
    this.sync,
    this.drive,
    this.shared,
    this.bundles,
    this.workbench,
    this.songFacts,
    this.soulseekShares,
    this.iphoneSharing,
    this.iphoneSoulseek,
    this.iphoneSoulseekMusic,
    this.iphoneUpdates,
  });

  final String dataDir;
  final ConfigController config;
  final LibraryController library;
  final ValueListenable<PlayerController?> player;
  final Haptics haptics;

  /// The Companion manager; null leaves Companion & Sync out (tests).
  final CompanionSyncManager? sync;

  /// This phone as a drive.
  final DriveHere? drive;

  /// The settings shared with the other devices; null leaves their icons
  /// out (tests).
  final SharedSettingsBridge? shared;

  /// State bundles (export, import, the backup upload); null leaves them
  /// out (tests).
  final StateBundles? bundles;

  /// The metadata workbench; null leaves Settings → Metadata out (a
  /// read-only library, tests).
  final WorkbenchController? workbench;

  /// Filling in what songs lack (5.3), on the same page.
  final SongFacts? songFacts;

  /// What Soulseek shares; null leaves the share settings out (tests).
  final ShareLibrary? soulseekShares;
  final IPhoneSharing? iphoneSharing;
  final SoulseekSession? iphoneSoulseek;
  final String? iphoneSoulseekMusic;
  final IPhoneUpdateChecker? iphoneUpdates;
}

IPhoneCompanionRoute companionSelectorRoute(
  GlobalKey<NavigatorState> navigator,
  SettingsDeps Function() settings,
) {
  MaterialPageRoute<void>? active;
  final pairing = CompanionLabPairing(
    companionLabHost,
    base64Decode(companionLabCertificate),
  );
  return IPhoneCompanionRoute(
    open: () async {
      final route = MaterialPageRoute<void>(
        builder: (_) => companionLabPageFor(settings(), pairing),
      );
      active = route;
      try {
        await navigator.currentState!.push(route);
        await route.completed;
      } finally {
        active = null;
      }
    },
    close: () async {
      if (active case final route? when route.isActive) {
        navigator.currentState!.removeRoute(route);
      }
    },
  );
}

CompanionLabPage companionLabPageFor(
  SettingsDeps d,
  CompanionLabPairing pairing,
) => CompanionLabPage(
  session: d.iphoneSoulseek!,
  defaultQuality: d.config.config.sources.defaultQuality,
  pairing: pairing,
  library: d.library,
  music: () async => Directory(d.iphoneSoulseekMusic!),
  play: (path) => _playSoulseekTrack(d, path),
);

Future<void> showDirectSoulseekSearch(NavigatorState nav, SettingsDeps d) =>
    nav.push(
      MaterialPageRoute<void>(
        builder: (_) => IPhoneDirectSearch(
          session: d.iphoneSoulseek!,
          defaultQuality: d.config.config.sources.defaultQuality,
          library: d.library,
          play: (path) => _playSoulseekTrack(d, path),
        ),
      ),
    );

Future<void> _playSoulseekTrack(SettingsDeps d, String path) async {
  final tracks = await d.library.repository?.allTracks();
  final track = tracks?.where((v) => v.path == path).firstOrNull;
  final player = d.player.value;
  if (track == null || player == null) {
    throw StateError('Imported track is not ready in the library.');
  }
  await player.playTrack(track, context: [track]);
}

/// Settings: its hub with the search, or [initial] on its own, from where back
/// goes to whatever opened it. [highlight] opens the hub and smoothly scrolls
/// to + pulses that entry.
Future<void> openSettings(
  BuildContext context,
  SettingsDeps deps, {
  SettingsPage? initial,
  SettingsPage? highlight,
}) => initial != null
    ? openSettingsPage(context, deps, initial)
    : Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SettingsScreen(deps: deps, highlight: highlight),
        ),
      );

/// One page of Settings, or of the Hub (5.3: Friends, Party and the link to
/// the Companion), pushed over whatever opened it. [target] scrolls to and
/// pulses a row (a Settings search result).
Future<void> openSettingsPage(
  BuildContext context,
  SettingsDeps deps,
  SettingsPage page, {
  String? target,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (_) => SettingsSubpage(deps: deps, page: page, target: target),
  ),
);

/// The body of a Hub page ([SettingsPage.inHub]).
Widget hubPageBody(SettingsDeps d, SettingsPage p) => switch (p) {
  SettingsPage.friends => switch (d.sync?.friends) {
    final f? => FriendsGroup(friends: f),
    null => const Center(child: Dim('Friends are not running.')),
  },
  SettingsPage.party => switch (d.sync?.party) {
    final p? => PartyGroup(party: p),
    null => const Center(child: Dim('The party queue is not running.')),
  },
  _ => switch (d.sync) {
    final m? => Builder(
      builder: (context) => SyncHubGroup(
        manager: m,
        // iPhone: the private Mac Soulseek fixture, when configured.
        openSoulseekLab:
            Platform.isIOS && companionLabConfigured && d.iphoneSoulseek != null
            ? () => showSoulseekSheet(context, d.iphoneSoulseek!)
            : null,
        bundles: d.bundles,
        library: d.library,
        drive: d.drive,
      ),
    ),
    null => const Center(child: Dim('Linking is not running.')),
  },
};

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.deps, this.highlight});

  final SettingsDeps deps;
  final SettingsPage? highlight;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _open(SettingsPage page, {String? target}) {
    // The keyboard goes with the search it was for, and stays away on the way
    // back.
    FocusScope.of(context).unfocus();
    unawaited(openSettingsPage(context, widget.deps, page, target: target));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      top: false,
      child: _Hub(
        search: _search,
        onOpen: _open,
        onOpenRow: (r) => _open(r.page, target: r.id),
        hasSync: widget.deps.sync != null,
        hasFriends: widget.deps.sync?.friends != null,
        hasParty: widget.deps.sync?.party != null,
        hasIPhoneSoulseek: widget.deps.iphoneSoulseek != null,
        hasSharing:
            widget.deps.iphoneSharing != null &&
            widget.deps.soulseekShares != null,
        hasWorkbench: widget.deps.workbench != null,
        updater: widget.deps.sync?.updateChecker?.app,
        iphoneUpdates: widget.deps.iphoneUpdates,
        highlight: widget.highlight,
      ),
    ),
  );
}

/// A page of Settings or of the Hub.
class SettingsSubpage extends StatefulWidget {
  const SettingsSubpage({
    super.key,
    required this.deps,
    required this.page,
    this.target,
  });

  final SettingsDeps deps;
  final SettingsPage page;
  final String? target;

  @override
  State<SettingsSubpage> createState() => _SettingsSubpageState();
}

class _SettingsSubpageState extends State<SettingsSubpage> {
  /// Left with the button, which has no swipe to feel.
  bool _tapped = false;

  @override
  void dispose() {
    // After this frame: it tells the widgets that are still there.
    if (widget.deps.shared case final s?) scheduleMicrotask(s.settle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => PopScope(
    onPopInvokedWithResult: (didPop, _) {
      if (didPop && !_tapped) widget.deps.haptics.trigger('swipe_back');
    },
    child: Scaffold(
      body: SafeArea(
        top: false,
        child: SettingsTarget(
          id: widget.target,
          child: AcrossScope(
            bridge: widget.deps.shared,
            child: Stack(
              children: [
                SubpageFrame(
                  title: widget.page.title,
                  onBack: () {
                    _tapped = true;
                    Navigator.of(context).maybePop();
                  },
                  child: _body(widget.page),
                ),
                const Positioned(
                  left: 0,
                  right: 0,
                  bottom: 0,
                  child: SaveForBar(),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _body(SettingsPage p) {
    final d = widget.deps;
    return switch (p) {
      SettingsPage.companion ||
      SettingsPage.friends ||
      SettingsPage.party => hubPageBody(d, p),
      SettingsPage.storage => StorageGroup(deps: d),
      SettingsPage.account => AuthGroup(deps: d),
      SettingsPage.assistant => AssistantSettingsGroup(deps: d),
      SettingsPage.appearance => AppearanceGroup(deps: d),
      SettingsPage.audio => AudioDspGroup(deps: d),
      SettingsPage.haptics => HapticsGroup(deps: d),
      SettingsPage.metadata => switch (d.workbench) {
        final w? => MetadataPage(
          controller: w,
          library: d.library,
          facts: d.songFacts,
        ),
        null => const Center(child: Dim('The library is read-only.')),
      },
      SettingsPage.permissions => const PermissionsGroup(),
      SettingsPage.advanced => AdvancedGroup(deps: d),
      SettingsPage.updates when defaultTargetPlatform == TargetPlatform.iOS =>
        IPhoneUpdatesGroup(checker: d.iphoneUpdates, config: d.config),
      SettingsPage.updates => switch (d.sync?.updateChecker) {
        final c? => UpdatesGroup(checker: c, config: d.config),
        null => const Center(child: Dim('Updates install on Android.')),
      },
      SettingsPage.about => const AboutGroup(),
    };
  }
}

/// The back chevron and title over the group, in the
/// shared [PageHeader]. Scrolling groups pad by [HeaderInsets.topOf].
class SubpageFrame extends StatelessWidget {
  const SubpageFrame({
    super.key,
    required this.title,
    required this.onBack,
    required this.child,
  });

  final String title;
  final VoidCallback onBack;
  final Widget child;

  @override
  Widget build(BuildContext context) => PageHeader(
    title: title,
    leading: HeaderBackButton(onPressed: onBack),
    child: child,
  );
}

/// A sub-page's scrolling column of [SettingsSection]s.
class GroupBody extends StatelessWidget {
  const GroupBody({super.key, required this.children, this.spacing = 26});

  final List<Widget> children;
  final double spacing;

  @override
  Widget build(BuildContext context) {
    final hPad = Tokens.pagePad(context);
    return ListView(
      padding: EdgeInsets.fromLTRB(
        hPad,
        HeaderInsets.topOf(context) + 4,
        hPad,
        // Room to scroll the last row out from under [SaveForBar].
        AcrossScope.of(context)?.pending.isNotEmpty ?? false ? 190 : 100,
      ),
      children: [
        for (final (i, c) in children.indexed) ...[
          if (i > 0) SizedBox(height: spacing),
          c,
        ],
      ],
    );
  }
}

/// ui/widgets.py `OnyxButton`: an accent pill with dark text.
class OnyxButton extends StatelessWidget {
  const OnyxButton({
    super.key,
    required this.label,
    required this.onTap,
    this.icon,
    this.height = 44,
    this.width,
    this.textSize = 13,
  });

  final String label;
  final IconData? icon;
  final VoidCallback? onTap;
  final double height;
  final double? width;
  final double textSize;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return SizedBox(
      height: height,
      width: width,
      child: FilledButton(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: context.tones.bg,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Tokens.radiusPill),
          ),
        ),
        child: Row(
          mainAxisSize: width == null ? MainAxisSize.min : MainAxisSize.max,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: textSize < 13 ? 16 : 18),
              SizedBox(width: textSize < 13 ? 6 : 8),
            ],
            Text(
              label,
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: textSize),
            ),
          ],
        ),
      ),
    );
  }
}

class Dim extends StatelessWidget {
  const Dim(this.text, {super.key, this.size = 12, this.color});

  final String text;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(color: color ?? context.tones.dim, fontSize: size),
  );
}

/// A message from Settings, as an OS notification ([notifyText]); [problem]
/// marks a failure.
void notifySettings(
  String text, {
  bool problem = false,
  String title = 'Settings',
}) => notifyText(title, text, problem: problem);

// ---------------------------------------------------------------------------

/// `_render_hub_or_search`: the pages in four groups, or, while searching,
/// the matching pages and then the matching rows inside them.
class _Hub extends StatelessWidget {
  const _Hub({
    required this.search,
    required this.onOpen,
    required this.onOpenRow,
    required this.hasSync,
    this.hasFriends = false,
    this.hasParty = false,
    this.hasIPhoneSoulseek = false,
    this.hasSharing = false,
    this.hasWorkbench = false,
    this.highlight,
    this.updater,
    this.iphoneUpdates,
  });

  /// This app's updates (Android): the Updates page and the reminder card.
  final AppUpdater? updater;

  /// Newer iPhone builds on GitHub: the Updates page and reminder card.
  final IPhoneUpdateChecker? iphoneUpdates;

  final TextEditingController search;
  final ValueChanged<SettingsPage> onOpen;
  final ValueChanged<SettingRow> onOpenRow;
  final bool hasSync;
  final bool hasFriends;
  final bool hasParty;
  final bool hasIPhoneSoulseek;
  final bool hasSharing;
  bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;
  final bool hasWorkbench;

  /// Scrolled to and pulsed once (the header gear's entry).
  final SettingsPage? highlight;

  static String _anchorOf(SettingsPage p) => 'page:${p.name}';

  static SettingEntry _entry(SettingsPage p) =>
      kSettingEntries.firstWhere((e) => e.page == p);

  static Color _badgeColor(BuildContext context, SettingsPage p) {
    final palette = context.palette;
    return switch (p) {
      SettingsPage.appearance => palette.artist,
      SettingsPage.audio => palette.album,
      SettingsPage.haptics => palette.genre,
      SettingsPage.storage => palette.playlist,
      SettingsPage.metadata => palette.track,
      SettingsPage.companion => palette.decor(const Color(0xFF64D2FF)),
      SettingsPage.friends => palette.decor(const Color(0xFFFF9F0A)),
      SettingsPage.party => palette.decor(const Color(0xFFFF375F)),
      SettingsPage.account => palette.warning,
      SettingsPage.assistant => Theme.of(context).colorScheme.primary,
      SettingsPage.permissions => palette.success,
      SettingsPage.advanced => const Color(0xFF8E8E93),
      SettingsPage.updates => palette.decor(const Color(0xFF30D158)),
      SettingsPage.about => const Color(0xFF636366),
    };
  }

  static const _hiddenIosRows = {
    'account.download_device',
    'account.soulseek',
    'updates.engine',
    'companion.reachable',
  };

  bool _has(SettingsPage p) =>
      (hasSync || p != SettingsPage.companion) &&
      (hasFriends || p != SettingsPage.friends) &&
      (hasParty || p != SettingsPage.party) &&
      (hasWorkbench || p != SettingsPage.metadata) &&
      (_ios || updater != null || p != SettingsPage.updates);

  Widget _group(
    BuildContext context,
    String label,
    List<SettingEntry> entries, {
    bool searching = false,
  }) {
    return SettingsSection(
      header: label,
      children: [
        for (final e in entries)
          SettingsAnchor(
            id: searching ? 'search:${e.page.name}' : _anchorOf(e.page),
            child: SettingsTile.nav(
              leading: SettingsIcon(
                e.icon,
                color: _badgeColor(context, e.page),
              ),
              title: e.title,
              subtitle: _ios && e.page == SettingsPage.updates
                  ? (iphoneUpdates?.available == true
                        ? iphoneUpdateTitle(iphoneUpdates!)
                        : 'iPhone builds on GitHub')
                  : searching
                  ? '[${e.category}] ${e.subtitle}'
                  : e.subtitle,
              onTap: () => onOpen(e.page),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([search, ?updater, ?iphoneUpdates]),
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final query = search.text.trim().toLowerCase();
    final hPad = Tokens.pagePad(context);
    final children = <Widget>[];
    if (query.isEmpty) {
      // "Not now" on an update: a reminder until it's installed or waved
      // away.
      if (updater case final u? when u.deferred) {
        children.add(
          UpdateReminderCard(
            updater: u,
            onOpen: () => onOpen(SettingsPage.updates),
          ),
        );
      } else if (iphoneUpdates case final u? when u.deferred) {
        children.add(
          IPhoneUpdateReminderCard(
            checker: u,
            onOpen: () => onOpen(SettingsPage.updates),
          ),
        );
      }
      children.addAll([
        _group(context, 'Listening', [
          _entry(SettingsPage.audio),
          _entry(SettingsPage.haptics),
        ]),
        _group(context, 'Library', [
          _entry(SettingsPage.storage),
          if (hasWorkbench) _entry(SettingsPage.metadata),
        ]),
        _group(context, 'Services', [
          _entry(SettingsPage.account),
          _entry(SettingsPage.assistant),
        ]),
        _group(context, 'App', [
          _entry(SettingsPage.appearance),
          _entry(SettingsPage.permissions),
          if (_ios || updater != null) _entry(SettingsPage.updates),
          _entry(SettingsPage.advanced),
          _entry(SettingsPage.about),
        ]),
      ]);
    } else {
      final matches = [
        for (final e in searchSettings(query))
          if (_has(e.page)) e,
      ];
      final rows = [
        for (final r in searchSettingRows(query, kSettingRows, _ios))
          if (_has(r.page) &&
              (defaultTargetPlatform == TargetPlatform.iOS ||
                  r.id != 'appearance.theme_mode') &&
              (hasIPhoneSoulseek ||
                  r.id != 'account.soulseek_download_confirmation') &&
              (!_ios || !_hiddenIosRows.contains(r.id)) &&
              (!_ios || hasSharing || r.id != 'account.soulseek_sharing'))
            r,
      ];
      if (matches.isNotEmpty) {
        children.add(
          _group(
            context,
            'Search Results (${matches.length})',
            matches,
            searching: true,
          ),
        );
      }
      if (rows.isNotEmpty) {
        children.add(
          SettingsSection(
            header: 'Settings (${rows.length})',
            children: [
              for (final r in rows)
                SettingsTile.nav(
                  leading: SettingsIcon(
                    _entry(r.page).icon,
                    color: _badgeColor(context, r.page),
                  ),
                  title: r.title,
                  subtitle: r.page.title,
                  onTap: () => onOpenRow(r),
                ),
            ],
          ),
        );
      }
      if (matches.isEmpty && rows.isEmpty) {
        children.add(
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 30, horizontal: 16),
            child: Column(
              children: [
                Icon(
                  Icons.search_off_rounded,
                  color: context.tones.dim,
                  size: 36,
                ),
                const SizedBox(height: 6),
                Dim("No settings found matching '$query'", size: 13),
                const SizedBox(height: 14),
                OnyxButton(
                  label: 'CLEAR SEARCH',
                  icon: Icons.clear_rounded,
                  textSize: 12,
                  height: 38,
                  onTap: search.clear,
                ),
              ],
            ),
          ),
        );
      }
    }

    final navigator = Navigator.of(context);
    return PageHeader(
      title: 'Settings',
      leading: navigator.canPop()
          ? HeaderBackButton(onPressed: () => navigator.maybePop())
          : null,
      bottom: [
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 0, hPad, 8),
          child: GlassSearchBar(
            controller: search,
            hintText: 'Search settings…',
            clearTooltip: 'Clear',
          ),
        ),
      ],
      child: SettingsTarget(
        id: highlight == null ? null : _anchorOf(highlight!),
        child: Builder(
          builder: (context) => ListView(
            padding: EdgeInsets.fromLTRB(
              hPad,
              HeaderInsets.topOf(context) + 8,
              hPad,
              32,
            ),
            children: [
              for (final (i, c) in children.indexed) ...[
                if (i > 0) const SizedBox(height: 22),
                c,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
