import 'dart:async';
import '../library/library_controller.dart';
import 'iphone_soulseek_transfer.dart';
import 'soulseek_session.dart';
import 'soulseek_chat_ui.dart';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../settings/settings_kit.dart';
import '../ui/page_header.dart';
import '../ui/tokens.dart';

import '../search/search_cards.dart';
import 'companion_lab_engine.dart';
import 'soulseek_models.dart';
import 'soulseek_results.dart';

class CompanionLabPage extends StatefulWidget {
  const CompanionLabPage({
    super.key,
    required this.music,
    required this.pairing,
    required this.session,
    required this.library,
    required this.play,
    this.defaultQuality,
  });
  final CompanionLabPairing pairing;
  final SoulseekSession session;
  final String? defaultQuality;
  final LibraryController library;
  final Future<Directory> Function() music;
  final Future<void> Function(String) play;
  @override
  State<CompanionLabPage> createState() => _CompanionLabPageState();
}

class _CompanionLabPageState extends State<CompanionLabPage> {
  final pin = TextEditingController(), query = TextEditingController();
  CompanionLabPairing get pairing => widget.pairing;
  SoulseekSession get session => widget.session;
  bool get online => session.connectedRoute != null;
  StreamSubscription<SoulseekResponse>? searchSub;
  var results = SoulseekResultSet(includeAllFiles: true);
  bool paired = false, busy = false;
  String status = '';
  String? error;
  bool restoring = true;
  bool live = false;

  Future<void> restore() async {
    try {
      final saved = pairing.paired || await pairing.restore();
      if (mounted) setState(() => paired = saved);
    } on PlatformException {
      if (mounted) {
        setState(
          () => error =
              'Unlock this iPhone to use its saved pairing, or enter the current Mac code.',
        );
      }
    } finally {
      if (mounted) setState(() => restoring = false);
    }
  }

  @override
  void initState() {
    super.initState();
    live = session.publicCompanion;
    session.addListener(_sessionChanged);
    unawaited(restore());
  }

  void _sessionChanged() {
    if (!mounted) return;
    setState(() {
      if (!online && !session.retainsMacConnection) {
        results = SoulseekResultSet(includeAllFiles: true);
        status = '';
      }
    });
  }

  Future<void> stop() => session.goOffline(OfflineReason.user);

  @override
  void dispose() {
    session.removeListener(_sessionChanged);
    unawaited(searchSub?.cancel());
    pin.dispose();
    query.dispose();
    super.dispose();
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
        setState(
          () => error = switch (e) {
            FormatException(message: final m) => m,
            SoulseekBlockedException(message: final m) => m,
            HandshakeException() =>
              'This Mac’s certificate has changed. Use the private build configured for this Mac.',
            WebSocketException(httpStatusCode: 409) =>
              'Another iPhone is using this Mac. End that session and try again.',
            SocketException() || TimeoutException() =>
              live
                  ? 'Open Soulseek Live on the Mac, choose a VPN mode and enter your Soulseek account there. Then start this session again.'
                  : 'Cannot reach the Mac. Check Local Network access, Wi-Fi and the Private iPhone Companion service.',
            _ =>
              'The Mac session could not finish this action. Check the Mac and try again.',
          },
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> pair() async {
    FocusManager.instance.primaryFocus?.unfocus();
    try {
      await pairing.pair(pin.text.trim());
    } on FormatException {
      if (mounted) pin.clear();
      rethrow;
    }
    try {
      await pairing.remember();
    } on PlatformException {
      if (mounted) {
        setState(
          () => error =
              'Paired for this visit. Unlock this iPhone to save the pairing next time.',
        );
      }
    }
    if (!mounted) return;
    pin.clear();
    setState(() {
      paired = true;
      status = 'Paired. Choose a network to start a Mac session.';
    });
  }

  Future<void> start() async {
    final directory = await widget.music();
    if (!mounted) return;
    final mac = pairing;
    final publicNetwork = live;
    CompanionLabEngine makeEngine() =>
        CompanionLabEngine(mac, directory, live: publicNetwork);
    try {
      await session.startCompanion(
        makeEngine(),
        publicNetwork: publicNetwork,
        reopen: makeEngine,
      );
      if (mounted && online) {
        setState(() {
          status = live
              ? 'Online via Mac VPN · public Soulseek'
              : 'Online via Mac · local WireGuard';
        });
      }
    } on WebSocketException catch (e) {
      if (e.httpStatusCode == 403 && live) {
        throw const FormatException(
          'The live service could not verify this iPhone. On the Mac, check that Soulseek Live is using the current Private iPhone Companion pairing.',
        );
      }
      if (e.httpStatusCode == 403) {
        await pairing.forget();
        if (mounted) setState(() => paired = false);
        throw const FormatException(
          'The Mac no longer recognizes this pairing. Open Soulseek Pairing Code on your Mac to pair again.',
        );
      }
      rethrow;
    }
  }

  Future<void> search() async {
    final route = session.connectedRoute;
    final term = query.text.trim();
    if (term.isEmpty || route == null) return;
    setState(() {
      results = SoulseekResultSet(includeAllFiles: true);
      status = 'Searching…';
    });
    final stream = await session.search(term);
    if (!mounted || session.connectedRoute != route) {
      await stream.listen(null).cancel();
      return;
    }
    await searchSub?.cancel();
    if (!mounted) {
      await stream.listen(null).cancel();
      return;
    }
    searchSub = stream.listen(
      (r) {
        if (mounted && session.connectedRoute == route) {
          setState(() => results.add(r));
        }
      },
      onError: (Object e) {
        if (mounted) setState(() => error = 'The Mac search ended.');
      },
      onDone: () {
        if (mounted && session.connectedRoute == route) {
          setState(
            () => status =
                '${results.fileCount} file${results.fileCount == 1 ? '' : 's'}',
          );
        }
      },
    );
  }

  Future<void> download(Map<String, Object?> item) async {
    await downloadIPhoneResult(
      context,
      widget.session,
      item,
      widget.defaultQuality,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = theme.colorScheme.primary;
    final primary = FilledButton.styleFrom(
      backgroundColor: accent,
      foregroundColor:
          ThemeData.estimateBrightnessForColor(accent) == Brightness.light
          ? Colors.black
          : Colors.white,
      disabledBackgroundColor: Tokens.surface2,
      disabledForegroundColor: Tokens.dim,
    );
    Widget notice(String message) => Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Text(
          message,
          style: theme.textTheme.bodyMedium?.copyWith(color: context.danger),
        ),
      ),
    );
    return Scaffold(
      body: PageHeader(
        title: 'Soulseek via Companion',
        leading: HeaderBackButton(
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        child: Builder(
          builder: (context) => SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: ListView(
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: EdgeInsets.fromLTRB(
                    18,
                    HeaderInsets.topOf(context) + 12,
                    18,
                    24,
                  ),
                  children: [
                    SettingsSection(
                      header: 'Mac connection',
                      children: [
                        SettingsCustomTile(
                          child: Row(
                            children: [
                              ExcludeSemantics(
                                child: Container(
                                  padding: const EdgeInsets.all(12),
                                  decoration: BoxDecoration(
                                    color: accent.withValues(alpha: 0.13),
                                    borderRadius: BorderRadius.circular(14),
                                  ),
                                  child: Icon(
                                    Icons.desktop_mac_rounded,
                                    color: accent,
                                    size: 28,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 14),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      const String.fromEnvironment(
                                        'COMPANION_LAB_NAME',
                                        defaultValue: 'Private Mac Companion',
                                      ),
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    const SizedBox(height: 3),
                                    Text(
                                      companionLabHost,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(color: Tokens.dim),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      online
                                          ? (live
                                                ? 'Online · Mac VPN'
                                                : 'Online · WireGuard')
                                          : paired
                                          ? (session.macReconnectPending
                                                ? session.statusLine
                                                : 'Paired · Offline')
                                          : restoring
                                          ? 'Checking pairing…'
                                          : 'Ready to pair',
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(
                                            color: online
                                                ? context.success
                                                : accent,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    if (!restoring)
                      SettingsSection(
                        header: !paired
                            ? 'Pair this iPhone'
                            : online
                            ? 'Search via Mac'
                            : 'Session',
                        children: [
                          SettingsCustomTile(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (!paired) ...[
                                  Text(
                                    'On your Mac, open Soulseek Pairing Code in Spotlight. Enter the four digits shown for Mai An.',
                                    style: theme.textTheme.bodyLarge,
                                  ),
                                  const SizedBox(height: 20),
                                  TextField(
                                    controller: pin,
                                    decoration: const InputDecoration(
                                      labelText: 'Companion PIN',
                                      floatingLabelBehavior:
                                          FloatingLabelBehavior.always,
                                      border: OutlineInputBorder(),
                                    ),
                                    keyboardType: TextInputType.number,
                                    obscureText: true,
                                    textInputAction: TextInputAction.done,
                                    inputFormatters: [
                                      FilteringTextInputFormatter.digitsOnly,
                                      LengthLimitingTextInputFormatter(4),
                                    ],
                                    onSubmitted: (value) {
                                      if (value.length == 4 && !busy) {
                                        unawaited(run(pair));
                                      }
                                    },
                                  ),
                                  if (error case final message?)
                                    notice(message),
                                  const SizedBox(height: 18),
                                  ValueListenableBuilder<TextEditingValue>(
                                    valueListenable: pin,
                                    builder: (_, value, _) => FilledButton.icon(
                                      style: primary,
                                      onPressed: busy || value.text.length != 4
                                          ? null
                                          : () => run(pair),
                                      icon: const Icon(Icons.link_rounded),
                                      label: const Text('Pair iPhone'),
                                    ),
                                  ),
                                ] else ...[
                                  if (!online)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: 14,
                                      ),
                                      child: SegmentedButton<bool>(
                                        segments: const [
                                          ButtonSegment(
                                            value: false,
                                            label: Text('Private fixture'),
                                          ),
                                          ButtonSegment(
                                            value: true,
                                            label: Text('Public Soulseek'),
                                          ),
                                        ],
                                        selected: {live},
                                        onSelectionChanged: busy
                                            ? null
                                            : (value) => setState(() {
                                                live = value.single;
                                                error = null;
                                                status = '';
                                              }),
                                      ),
                                    ),
                                  if (!online)
                                    Text(
                                      live
                                          ? 'Open Soulseek Live on the Mac and enter your Soulseek account there. Outbound-only works with reachable peers. Peers see the Mac VPN address.'
                                          : 'Your paired Mac handles searches and transfers through its VPN.',
                                      style: theme.textTheme.bodyLarge,
                                    ),
                                  if (online)
                                    TextField(
                                      controller: query,
                                      decoration: InputDecoration(
                                        labelText: live
                                            ? 'Search public Soulseek'
                                            : 'Search the test share',
                                        border: OutlineInputBorder(),
                                      ),
                                      textInputAction: TextInputAction.search,
                                      onSubmitted: (_) => run(search),
                                    ),
                                  if (live)
                                    SwitchListTile.adaptive(
                                      contentPadding: EdgeInsets.zero,
                                      title: const Text(
                                        'Keep Mac session when locked',
                                      ),
                                      subtitle: const Text(
                                        'Keep the session when you switch apps or lock your iPhone. If Wi-Fi drops, Mai An can reconnect when open.',
                                      ),
                                      value: session.keepMacSession,
                                      onChanged: session.setKeepMacSession,
                                    ),
                                  const SizedBox(height: 14),
                                  FilledButton.icon(
                                    style: primary,
                                    onPressed: busy
                                        ? null
                                        : () => run(online ? search : start),
                                    icon: Icon(
                                      online
                                          ? Icons.search_rounded
                                          : Icons.play_arrow_rounded,
                                    ),
                                    label: Text(
                                      online
                                          ? 'Search'
                                          : live
                                          ? 'Start public Mac session'
                                          : 'Start Mac session',
                                    ),
                                  ),
                                  if (error case final message?)
                                    notice(message),
                                  if (online && status.isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 12),
                                      child: Semantics(
                                        liveRegion: true,
                                        child: Text(status),
                                      ),
                                    ),
                                  for (final item in results.tracks)
                                    SearchResultRow(
                                      item: item,
                                      depth: 0,
                                      selectionMode: false,
                                      selected: false,
                                      expanded: false,
                                      loadingChildren: false,
                                      loadingMore: false,
                                      playing: false,
                                      previewState: 'idle',
                                      onTap: () => run(() => download(item)),
                                      onDownload: () =>
                                          run(() => download(item)),
                                      onLongPress: () {
                                        if (session.communityAvailable) {
                                          showSoulseekUserSheet(
                                            context,
                                            session,
                                            item['username'] as String,
                                          );
                                        }
                                      },
                                      onLoadMore: () {},
                                    ),
                                  if (online && session.communityAvailable)
                                    SoulseekChatSection(session: session),
                                  if (online && !session.communityAvailable)
                                    Text(
                                      live
                                          ? 'Update the Mac helper to use rooms, messages, browsing and wishlist.'
                                          : 'The local test network supports search and transfers.',
                                    ),
                                  IPhoneSoulseekTransfers(
                                    session: session,
                                    library: widget.library,
                                    play: widget.play,
                                  ),
                                  if (online || session.macReconnectPending)
                                    TextButton(
                                      onPressed: stop,
                                      child: const Text('Go offline'),
                                    ),
                                ],
                              ],
                            ),
                          ),
                        ],
                      ),
                    TextButton.icon(
                      icon: const Icon(Icons.info_outline, size: 18),
                      onPressed: () => showLicensePage(
                        context: context,
                        applicationName: 'Mai An',
                      ),
                      label: const Text(
                        'Soulseek.NET licenses and additional terms',
                        semanticsLabel:
                            'Soulseek.NET by JP Dillingham. Read the GPL version 3 license and additional terms.',
                      ),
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
}
