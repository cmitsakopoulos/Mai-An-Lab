import 'dart:async';
import 'dart:io';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../core/haptics.dart';
import '../library/library_controller.dart';
import '../metadata/workbench_controller.dart';
import '../metadata/workbench_view.dart';
import '../player/player_controller.dart';
import '../sync/state_bundles.dart';
import '../sync/sync_manager.dart';
import '../ui/tokens.dart';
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
import '../ui/page_header.dart';
import '../ui/glass_search_bar.dart';
import '../soulseek/soulseek_shares.dart';
import '../soulseek/soulseek_session.dart';
import '../soulseek/soulseek_ui.dart';
import '../soulseek/iphone_sharing.dart' show IPhoneSharing;
import '../soulseek/iphone_sharing_page.dart' show showIPhoneSharing;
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
    this.bundles,
    this.workbench,
    this.soulseekShares,
    this.iphoneSoulseek,
    this.iphoneSoulseekMusic,
    this.iphoneSharing,
  });

  final String dataDir;
  final ConfigController config;
  final LibraryController library;
  final ValueListenable<PlayerController?> player;
  final Haptics haptics;

  /// The Companion manager; null leaves Companion & Sync out (tests).
  final CompanionSyncManager? sync;

  /// State bundles (export, import, the backup upload); null leaves them
  /// out (tests).
  final StateBundles? bundles;

  /// The metadata workbench; null leaves Settings → Metadata out (a
  /// read-only library, tests).
  final WorkbenchController? workbench;

  /// What Soulseek shares; null leaves the share settings out (tests).
  final ShareLibrary? soulseekShares;
  final SoulseekSession? iphoneSoulseek;
  final String? iphoneSoulseekMusic;

  /// Sharing on this iPhone; null elsewhere (and in tests).
  final IPhoneSharing? iphoneSharing;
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
        builder: (context) {
          final config = d.config.config;
          return Theme(
            data: Tokens.theme(
              brightness:
                  config.themeBrightness ??
                  MediaQuery.platformBrightnessOf(context),
              accentColor: config.accent ?? Tokens.accent,
              categoryStyle: config.libraryTabs.categoryStyle,
            ),
            child: IPhoneDirectSearch(
              session: d.iphoneSoulseek!,
              defaultQuality: config.sources.defaultQuality,
              library: d.library,
              play: (path) => _playSoulseekTrack(d, path),
            ),
          );
        },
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

/// main.py's Settings tab as a pushed page (it sits outside the tab bar in
/// Flet too): settings.py's hub with its search, and the sub-pages the port
/// has. [initial] opens one directly (`switch_to_settings(subpage)`).
/// [highlight] opens the hub and smoothly scrolls to + pulses that entry.
Future<void> openSettings(
  BuildContext context,
  SettingsDeps deps, {
  SettingsPage? initial,
  SettingsPage? highlight,
}) => initial != null && initial.inHub
    ? openHubPage(context, deps, initial)
    : Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => SettingsScreen(
            deps: deps,
            initial: initial,
            highlight: highlight,
          ),
        ),
      );

/// Friends, Party and the link to the Companion live in the Hub (5.3), not
/// Settings: each is its own page, pushed over whatever opened it. [target]
/// scrolls to and pulses a row (a Settings search result).
Future<void> openHubPage(
  BuildContext context,
  SettingsDeps deps,
  SettingsPage page, {
  String? target,
}) => Navigator.of(context).push(
  MaterialPageRoute<void>(
    builder: (ctx) => Scaffold(
      body: SafeArea(
        top: false,
        child: SettingsTarget(
          id: target,
          child: SubpageFrame(
            title: page.title,
            onBack: () => Navigator.of(ctx).maybePop(),
            child: hubPageBody(ctx, deps, page),
          ),
        ),
      ),
    ),
  ),
);

/// The body of a Hub page ([SettingsPage.inHub]).
Widget hubPageBody(BuildContext context, SettingsDeps d, SettingsPage p) =>
    switch (p) {
      SettingsPage.friends => switch (d.sync?.friends) {
        final f? => FriendsGroup(friends: f),
        null => const Center(child: Dim('Friends are not running.')),
      },
      SettingsPage.party => switch (d.sync?.party) {
        final p? => PartyGroup(party: p),
        null => const Center(child: Dim('The party queue is not running.')),
      },
      _ => switch (d.sync) {
        final m? => SyncHubGroup(
          manager: m,
          openSoulseekLab:
              Platform.isIOS &&
                  companionLabConfigured &&
                  d.iphoneSoulseek != null
              ? () => showSoulseekSheet(context, d.iphoneSoulseek!)
              : null,
          bundles: d.bundles,
          library: d.library,
          freeUp: d.library,
          releasePath: (p) => d.player.value?.removePath(p),
        ),
        null => const Center(child: Dim('Linking is not running.')),
      },
    };

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.deps,
    this.initial,
    this.highlight,
  });

  final SettingsDeps deps;
  final SettingsPage? initial;
  final SettingsPage? highlight;

  @override
  State<SettingsScreen> createState() => SettingsScreenState();
}

@visibleForTesting
class SettingsScreenState extends State<SettingsScreen> {
  /// `_current_subpage_name`: null on the hub.
  late SettingsPage? page = widget.initial;
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  /// The anchor the open page brings into view and pulses (a row-level
  /// search result); null otherwise.
  String? _target;

  void open(SettingsPage p) {
    if (p.inHub) {
      openHubPage(context, widget.deps, p);
      return;
    }
    setState(() {
      page = p;
      _target = null;
    });
  }

  /// A row-level search result: its page, scrolled to the row.
  void openRow(SettingRow r) {
    if (r.page.inHub) {
      openHubPage(context, widget.deps, r.page, target: r.id);
      return;
    }
    setState(() {
      page = r.page;
      _target = r.id;
    });
  }

  /// `_show_hub`, keeping the search.
  void showHub() => setState(() {
    page = null;
    _target = null;
  });

  @override
  Widget build(BuildContext context) {
    // A Companion-only iPhone can have the local store but no Direct engine.
    // Match the Account page's capability gate before offering this shortcut.
    final d = widget.deps;
    final sharing = d.soulseekShares != null && d.iphoneSoulseek != null
        ? d.iphoneSharing
        : null;
    // main.py `navigate_back`: a sub-page goes back to the hub, the hub
    // leaves Settings.
    return PopScope(
      canPop: page == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        widget.deps.haptics.trigger('swipe_back');
        showHub();
      },
      child: Scaffold(
        body: SafeArea(
          top: false,
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 180),
            child: page == null
                ? _Hub(
                    key: const ValueKey('hub'),
                    search: _search,
                    onOpen: open,
                    onOpenRow: openRow,
                    sharing: sharing,
                    hasSync: widget.deps.sync != null,
                    hasIPhoneSoulseek: widget.deps.iphoneSoulseek != null,
                    hasFriends: widget.deps.sync?.friends != null,
                    hasParty: widget.deps.sync?.party != null,
                    hasWorkbench: widget.deps.workbench != null,
                    updater: widget.deps.sync?.updateChecker?.app,
                    highlight: widget.highlight,
                  )
                : KeyedSubtree(key: ValueKey(page), child: _subpage(page!)),
          ),
        ),
      ),
    );
  }

  Widget _subpage(SettingsPage p) {
    final d = widget.deps;
    final body = switch (p) {
      SettingsPage.companion ||
      SettingsPage.friends ||
      SettingsPage.party => hubPageBody(context, d, p),
      SettingsPage.storage => StorageGroup(deps: d),
      SettingsPage.account => AuthGroup(deps: d),
      SettingsPage.assistant => AssistantSettingsGroup(deps: d),
      SettingsPage.appearance => AppearanceGroup(deps: d),
      SettingsPage.audio => AudioDspGroup(deps: d),
      SettingsPage.haptics => HapticsGroup(deps: d),
      SettingsPage.metadata => switch (d.workbench) {
        final w? => _BelowHeader(child: WorkbenchPage(controller: w)),
        null => const Center(child: Dim('The library is read-only.')),
      },
      SettingsPage.permissions => const PermissionsGroup(),
      SettingsPage.database => DatabaseGroup(deps: d),
      SettingsPage.advanced => AdvancedGroup(deps: d),
      SettingsPage.updates => switch (d.sync?.updateChecker) {
        final c? => UpdatesGroup(checker: c, config: d.config),
        null => const Center(child: Dim('Updates install on Android.')),
      },
      SettingsPage.about => const AboutGroup(),
    };
    return SettingsTarget(
      id: _target,
      child: SubpageFrame(title: p.title, onBack: showHub, child: body),
    );
  }
}

/// `_show_sub_page`: the back chevron and title over the group, in the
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

/// Pads a non-scrolling sub-page body below the floating header.
class _BelowHeader extends StatelessWidget {
  const _BelowHeader({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.only(top: HeaderInsets.topOf(context)),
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
        100,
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
          foregroundColor: Tokens.bg,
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
  const Dim(this.text, {super.key, this.size = 12, this.color = Tokens.dim});

  final String text;
  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(color: color, fontSize: size),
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
    super.key,
    required this.search,
    required this.onOpen,
    required this.onOpenRow,
    required this.sharing,
    required this.hasSync,
    required this.hasIPhoneSoulseek,
    this.hasFriends = false,
    this.hasParty = false,
    this.hasWorkbench = false,
    this.highlight,
    this.updater,
  });

  /// This app's updates (Android): the Updates page and the reminder card.
  final AppUpdater? updater;

  final TextEditingController search;
  final ValueChanged<SettingsPage> onOpen;
  final ValueChanged<SettingRow> onOpenRow;
  final IPhoneSharing? sharing;
  final bool hasSync;
  final bool hasIPhoneSoulseek;
  final bool hasFriends;
  final bool hasParty;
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
      SettingsPage.database => palette.danger,
      SettingsPage.advanced => const Color(0xFF8E8E93),
      SettingsPage.updates => palette.decor(const Color(0xFF30D158)),
      SettingsPage.about => const Color(0xFF636366),
    };
  }

  static const _hiddenIosRows = {
    'account.soulseek',
    'permissions.access',
    'companion.reachable',
  };

  bool _has(SettingsPage p) =>
      (hasSync || p != SettingsPage.companion) &&
      (hasFriends || p != SettingsPage.friends) &&
      (hasParty || p != SettingsPage.party) &&
      (hasWorkbench || p != SettingsPage.metadata) &&
      (updater != null || p != SettingsPage.updates);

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
              subtitle: searching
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
    listenable: Listenable.merge([search, ?updater]),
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
      }
      children.addAll([
        _group(context, 'Listening', [
          _entry(SettingsPage.audio),
          _entry(SettingsPage.haptics),
        ]),
        _group(context, 'Library', [
          _entry(SettingsPage.storage),
          if (hasWorkbench) _entry(SettingsPage.metadata),
          _entry(SettingsPage.database),
        ]),
        SettingsSection(
          header: 'Accounts',
          children: [
            for (final e in [
              _entry(SettingsPage.account),
              _entry(SettingsPage.assistant),
            ])
              SettingsAnchor(
                id: _anchorOf(e.page),
                child: SettingsTile.nav(
                  leading: SettingsIcon(
                    e.icon,
                    color: _badgeColor(context, e.page),
                  ),
                  title: e.title,
                  subtitle: e.subtitle,
                  onTap: () => onOpen(e.page),
                ),
              ),
            if ((Platform.isIOS || context.isIPhone) &&
                sharing?.pickFolder != null)
              SettingsAnchor(
                id: 'account.soulseek_sharing',
                child: SettingsTile.nav(
                  leading: SettingsIcon(
                    Icons.ios_share_rounded,
                    color: _badgeColor(context, SettingsPage.account),
                  ),
                  title: 'Sharing',
                  subtitle: 'Soulseek',
                  onTap: () => showIPhoneSharing(
                    context,
                    sharing!,
                    pickFolder: sharing!.pickFolder!,
                  ),
                ),
              ),
          ],
        ),
        _group(context, 'App', [
          _entry(SettingsPage.appearance),
          _entry(SettingsPage.permissions),
          if (updater != null) _entry(SettingsPage.updates),
          _entry(SettingsPage.advanced),
          _entry(SettingsPage.about),
        ]),
      ]);
    } else {
      final phoneSharing = sharing;
      final picker = phoneSharing?.pickFolder;
      final openSharing = phoneSharing == null || picker == null
          ? null
          : () => showIPhoneSharing(context, phoneSharing, pickFolder: picker);
      bool sharingResult(SettingRow row) =>
          row.id == 'account.soulseek_sharing' &&
          (Platform.isIOS || context.isIPhone);
      final matches = [
        for (final e in searchSettings(query))
          if (_has(e.page)) e,
      ];
      final rows = [
        for (final r in searchSettingRows(query))
          if (_has(r.page) &&
              (!sharingResult(r) || openSharing != null) &&
              (hasIPhoneSoulseek ||
                  r.id != 'account.soulseek_download_confirmation') &&
              (!Platform.isIOS || !_hiddenIosRows.contains(r.id)))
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
                if (sharingResult(r))
                  SettingsTile.nav(
                    leading: SettingsIcon(
                      Icons.ios_share_rounded,
                      color: _badgeColor(context, r.page),
                    ),
                    title: 'Sharing',
                    subtitle: 'Soulseek',
                    onTap: openSharing,
                  )
                else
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
                const Icon(
                  Icons.search_off_rounded,
                  color: Tokens.dim,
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
