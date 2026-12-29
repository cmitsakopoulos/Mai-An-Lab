import 'dart:async';
import 'dart:io';

import '../convert/transcoder.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show DeviceRecord, DeviceRole, FormatProfile, StreamQuality, SyncStep;
import 'package:url_launcher/url_launcher.dart';

import '../core/notify.dart';
import '../data/library_repository.dart' show kFeaturesVersion;
import '../sync/companion_client.dart' show defaultCompanionPort;
import '../sync/dsp_offload.dart';
import '../sync/keep_here.dart' show SyncChoice;
import '../sync/known_computers.dart';
import '../sync/link_cost.dart';
import '../sync/offload_library.dart';
import '../sync/p2p_link.dart' show P2pLib;
import '../sync/problem_reports.dart';
import '../sync/qr_scan_page.dart';
import '../sync/reachability.dart';
import '../sync/server_setup.dart' show NearbyComputer;
import '../sync/server_setup_sheet.dart';
import '../sync/state_bundles.dart';
import '../stream/streamer.dart';
import '../sync/sync_manager.dart';
import '../library/free_up.dart';
import '../library/grey_actions.dart' show sizeLabel;
import '../library/library_dialogs.dart' show confirmDelete;
import '../network/forget_device.dart';
import '../ui/anchored_menu.dart';
import '../ui/tokens.dart';
import 'settings_kit.dart';
import 'settings_page.dart';

/// The Connection ⓘ on iPhone (5.3): how the link finds the Mac there,
/// naming the controls as they are now (Add a computer › Type its address).
/// Android keeps its own text.
const iosConnectionInfo =
    'Finds your computer by itself on the same Wi-Fi, and from anywhere '
    'once paired by QR code: directly when the two networks allow it, else '
    'through the relay. Over the cable, turn on Personal Hotspot and enter '
    'the Mac’s iPhone USB address under Add a computer › Type its address. In the '
    'background the link stays while music plays; opening Mai An brings it '
    'back.';

/// What "metered" covers on iPhone (5.3 stream quality), in the words of
/// iOS's own settings: what `NWPath` reports as expensive or constrained.
const iosMeteredWords =
    'A metered network is mobile data, a Personal Hotspot, or a Wi-Fi in '
    'Low Data Mode.';

/// The same on Android, as it was.
const _meteredWords =
    'A metered network is mobile data, or a Wi-Fi the phone marks '
    'as metered (a hotspot, a capped plan).';

/// Settings → Devices & Sync: the computer in use and its switch, the
/// household's devices with a menu each, what this phone holds, streaming,
/// Stay reachable, analysis on the computer, and reporting a problem
/// (docs/NETWORK_SETTINGS.md).
class SyncHubGroup extends StatefulWidget {
  const SyncHubGroup({
    super.key,
    required this.manager,
    this.bundles,
    this.library,
    this.freeUp,
    this.releasePath,
    this.openSoulseekLab,
  });
  final CompanionSyncManager manager;
  final VoidCallback? openSoulseekLab;

  /// The offload card's library; null leaves the card out (tests).
  final OffloadLibrary? library;

  /// The backup card's bundle; null leaves the card out (tests).
  final StateBundles? bundles;

  /// Free up space (5.0 D.5); null leaves it out.
  final FreeUpLibrary? freeUp;

  /// Lets the player go of a file before Free up space deletes it.
  final void Function(String path)? releasePath;

  @override
  State<SyncHubGroup> createState() => SyncHubGroupState();
}

@visibleForTesting
class SyncHubGroupState extends State<SyncHubGroup> {
  CompanionSyncManager get m => widget.manager;

  bool _finding = false;
  bool _manual = false;
  final _ip = TextEditingController();

  /// What's wrong with the typed address, under the field.
  String? _ipError;

  /// What the last Find Mac / manual connect learned, kept on screen: a
  /// snackbar is gone before anyone reads a network diagnosis.
  String _diag = '';
  bool _diagOk = false;

  // The offload card.
  String _dspText = 'Checking your songs…';
  int? _missing;
  bool _wasOffloading = false;

  /// The offload runner: the app's (it also starts on its own), else one
  /// made for this card's library.
  DspOffload? get _offload {
    final lib = widget.library;
    if (lib == null) return null;
    return m.offload ??= DspOffload(manager: m, library: lib);
  }

  bool get _offloading => _offload?.running ?? false;

  /// Live at the last manager change: the feature count is a library
  /// query, re-run only when the link comes up (as Flet's
  /// `_was_connected`), not on every change.
  bool _wasLive = false;

  @override
  void initState() {
    super.initState();
    m.addListener(_changed);
    m.remote?.addListener(_changed);
    _ip.addListener(() {
      if (_ipError != null) setState(() => _ipError = null);
    });
    final o = _offload;
    o?.addListener(_offloadChanged);
    if (_live) unawaited(refreshPending());
    unawaited(m.rememberCurrent());
    unawaited(m.refreshHousehold());
    _wasLive = _live;
    if (_live) unawaited(refreshDspStats());
  }

  @override
  void dispose() {
    m.removeListener(_changed);
    m.remote?.removeListener(_changed);
    m.offload?.removeListener(_offloadChanged);
    _ip.dispose();
    super.dispose();
  }

  bool get _live => m.enabled && !m.isAsleep && m.isConnected;

  /// `_on_manager_state_changed`: connected, the pending count is asked for
  /// again (as Flet does on every state change).
  void _changed() {
    if (!mounted) return;
    // The count lives on the manager (pokes and every check keep it): the
    // Mac is asked here only when the link comes up, not on every change.
    if (_live && !_wasLive) {
      _manual = false; // It connected: the address is done with.
      unawaited(refreshPending());
      unawaited(refreshDspStats());
    }
    _wasLive = _live;
    setState(() {});
  }

  void _snack(String text, {SyncIcon? icon, bool red = false}) =>
      m.host.snack(text, icon: icon, red: red);

  bool _openingPage = false;

  /// The computer's control page in the browser (5.0 B2.3), signed in with
  /// a one-time code the computer gives a paired phone.
  Future<void> _openPage() async {
    final c = m.client;
    if (c == null || !m.isConnected) return;
    setState(() => _openingPage = true);
    try {
      final uri = await c.pageLink();
      if (!mounted) return;
      if (uri == null) {
        _snack(
          "The computer's page is closed to other devices. Open it in "
          'Settings → Other devices on the computer',
          red: true,
        );
        return;
      }
      if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
        _snack('No browser to open it in', red: true);
      }
    } catch (e) {
      if (mounted) _snack('$e', red: true);
    } finally {
      if (mounted) setState(() => _openingPage = false);
    }
  }

  Future<void> _reportProblem(ProblemReporter reporter) async {
    final text = await showDialog<String>(
      context: context,
      builder: (context) => const _ReportDialog(),
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    final sent = await reporter.report(text);
    if (!mounted) return;
    _snack(
      sent
          ? 'Sent to your computer'
          : 'Saved: it goes to your computer when it connects',
      icon: sent ? SyncIcon.check : SyncIcon.upload,
    );
  }

  /// `_refresh_pending_transfers`: the manager keeps the count.
  Future<void> refreshPending() async {
    if (m.isConnected) await m.checkPendingTransfers();
  }

  Future<void> _downloadTransfers() async {
    if (!m.isConnected) return;
    final transfers = await m.checkPendingTransfers();
    if (!mounted) return;
    if (transfers.isEmpty) {
      _snack('No pending transfers found on the computer.');
      return;
    }
    // Over a relay or mobile data: the dialog says what they'd move.
    await m.refreshLinkCost();
    if (m.heavy(automatic: false) != HeavyVerdict.go) {
      m.promptTransfers(transfers);
      return;
    }
    final n = m.downloadTransfers(transfers);
    final noun = '$n track${n != 1 ? 's' : ''}';
    _snack('Queued $noun in Download Dock', icon: SyncIcon.check);
  }

  /// `_refresh_dsp_stats`: how many tracks lack current features.
  Future<void> refreshDspStats() async {
    final library = widget.library;
    if (library == null) return;
    String text;
    int? missing;
    try {
      final paths = await library.tracksMissingFeatures();
      if (paths == null) return;
      missing = paths.length;
      text = missing == 0
          ? 'Every song is analysed'
          : '$missing song${missing != 1 ? 's' : ''} to analyse';
    } catch (e) {
      debugPrint('Failed to refresh DSP stats: $e');
      text = 'Status check unavailable: $e';
    }
    if (!mounted) return;
    setState(() {
      _dspText = text;
      _missing = missing;
    });
  }

  /// `_do_start_offload`, now [DspOffload.run]: the tracks without
  /// current features sent to the Mac, their features stored as they
  /// come, then the similarity graph rebuilt.
  Future<void> startOffload() async {
    final o = _offload;
    if (m.client == null || !m.isConnected) {
      notifySettings(
        'Connect and pair with your computer first',
        problem: true,
      );
      return;
    }
    if (o == null || o.running) return;
    final r = await o.run();
    if (r.end == OffloadEnd.nothing) {
      notifySettings(r.summary);
    }
    await refreshDspStats();
  }

  void _offloadChanged() {
    if (!mounted) return;
    final now = _offloading;
    // An automatic run ended: the count changed.
    if (_wasOffloading && !now) unawaited(refreshDspStats());
    _wasOffloading = now;
    setState(() {});
  }

  // The offload's notification says how it ended.
  void _cancelOffloadTap() => _offload?.cancel();

  void _showDiagnosis(String text, {bool ok = false}) => setState(() {
    _diag = text;
    _diagOk = ok;
  });

  bool get _found => m.isConnected || m.pinPromptOpen;

  /// The computers [_findNearby] found, until one is added.
  List<NearbyComputer> _nearby = const [];

  /// Looks for one more computer, beside those this phone has: a new server,
  /// say. Which one is up to the user.
  Future<void> _findNearby() async {
    if (_finding) return;
    setState(() {
      _finding = true;
      _nearby = const [];
      _diag = '';
    });
    List<NearbyComputer> found;
    try {
      found = await m.findNearby();
    } catch (e) {
      debugPrint('Find nearby failed: $e');
      found = const [];
    }
    if (!mounted) return;
    _finding = false;
    _nearby = found;
    if (found.isEmpty) {
      _showDiagnosis(
        'No other computer answered. Mai An Companion has to run on it, on '
        'the same Wi-Fi as this phone. Some networks keep devices apart: then '
        'type its address, or scan its QR code.',
      );
    }
    setState(() {});
  }

  Future<void> _pairNearby(NearbyComputer c) async {
    final said = await m.connectManual(c.host, c.port);
    if (mounted && !m.pinPromptOpen && !m.isConnected) _showDiagnosis(said);
  }

  /// The ways to add a computer, in one dropdown.
  Future<void> _addComputer(BuildContext row) async {
    final lib = widget.manager.remote?.lib;
    final more = m.isConnected || m.known.all.isNotEmpty;
    final pick = await showAnchoredMenu<String>(
      row,
      width: 300,
      alignRight: false,
      items: [
        if (lib != null)
          const AnchoredMenuItem(
            value: 'qr',
            label: 'Scan its QR code',
            subtitle: 'On the computer’s page. Works from anywhere',
            leading: Icon(Icons.qr_code_scanner_rounded, size: 20),
          ),
        AnchoredMenuItem(
          value: 'find',
          label: 'Find it nearby',
          subtitle: more || Theme.of(context).platform == TargetPlatform.iOS
              ? 'On this network'
              : 'On this network or the cable',
          leading: const Icon(Icons.radar_rounded, size: 20),
        ),
        const AnchoredMenuItem(
          value: 'ip',
          label: 'Type its address',
          subtitle: 'Such as 192.168.1.50',
          leading: Icon(Icons.keyboard_rounded, size: 20),
        ),
      ],
    );
    if (!mounted) return;
    switch (pick) {
      case 'qr' when lib != null && !_finding:
        await _scanQr(lib);
      case 'find':
        await (more ? _findNearby() : _find());
      case 'ip':
        setState(() => _manual = true);
    }
  }

  /// `_do_find`: looks for a computer, or measures the link to the one
  /// connected.
  Future<void> _find() async {
    if (_finding) return;
    setState(() => _finding = true);
    _showDiagnosis(
      Platform.isIOS
          ? 'Looking for your Mac on the local network…'
          : 'Trying USB, the last known address, a broadcast query, then a scan '
                'of this network…',
    );
    String result;
    try {
      result = await m.findMac();
    } catch (e) {
      debugPrint('Find Mac failed: $e');
      result = 'Search failed: $e';
    }
    if (!mounted) return;
    _finding = false;
    _showDiagnosis(result, ok: _found);
    if (!_found && !_manual) setState(() => _manual = true);
  }

  /// Pair by the Mac's QR code: from anywhere, over the remote link.
  Future<void> _scanQr(P2pLib lib) async {
    final code = await QrScanPage.open(context, lib);
    if (code == null || !mounted) return;
    final mac = code.name ?? 'your computer';
    setState(() => _finding = true);
    _showDiagnosis('Pairing with $mac over the internet…');
    final err = await m.pairByCode(code);
    if (!mounted) return;
    _finding = false;
    _showDiagnosis(
      err ??
          (m.isConnected
              ? 'Paired with $mac.'
              : 'Paired with $mac. Connecting…'),
      ok: err == null,
    );
  }

  Future<void> _toggle(bool on) async {
    if (on) {
      // The status line under the switch says what it's doing.
      await m.start();
    } else {
      await m.stop();
    }
  }

  /// `_on_manual_connect_click` and `_do_manual_connect`.
  Future<void> _connectManual() async {
    final ip = _ip.text.trim();
    if (ip.isEmpty) {
      setState(() => _ipError = 'Enter an IP address');
      return;
    }
    final i = ip.indexOf(':');
    final host = i < 0 ? ip : ip.substring(0, i);
    final portText = i < 0 ? '' : ip.substring(i + 1);
    final port = portText.isEmpty
        ? defaultCompanionPort
        : int.tryParse(portText.trim());
    if (port == null) {
      setState(() => _ipError = "The part after ':' should be a port number");
      return;
    }
    _showDiagnosis('Connecting to $host:$port…');
    final result = await m.connectManual(host, port);
    if (!mounted) return;
    _showDiagnosis(result, ok: _found);
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final connection = SettingsSection(
      header: 'Connection',
      info: Platform.isIOS
          ? iosConnectionInfo
          : 'Finds your computer by itself: over USB, Wi-Fi or a hotspot at '
                'home, and from anywhere when you are away. While Mai '
                'An is open the link stays. In the background it stays while '
                'something moves, a song streams or Stay reachable is on, '
                'and at home while music plays. Otherwise it pauses to save '
                'battery; opening Mai An, or the Companion, brings it back.',
      children: [
        SettingsAnchor(id: 'companion.sync', child: _statusTile()),
        ?_awayTile(),
        ?_setupTile(),
        ?_relayTile(),
        ?_waitingTile(),
        if (widget.openSoulseekLab != null)
          SettingsTile(
            leading: const SettingsIcon(Icons.library_music),
            title: 'Soulseek via Companion',
            onTap: widget.openSoulseekLab,
          ),
      ],
    );

    final offload = SettingsAnchor(
      id: 'companion.offload',
      child: SettingsSection(
        header: 'Analysis on the computer',
        info:
            'Auto-Play, mixes and the roadmap need each song’s tempo, key and '
            'sound. Your computer works them out many times faster than this '
            'phone, and spares its battery.',
        children: [
          SettingsTile.action(
            key: const ValueKey('offload'),
            leading: SettingsIcon(Icons.bolt_rounded, color: context.warning),
            title: 'Analyse now',
            subtitle: _dspText,
            // Never while one runs (a second would race it), nor once the
            // count says every track is analysed.
            onTap: _live && !_offloading && _missing != 0 ? startOffload : null,
          ),
          if (_offload case final o?)
            SettingsAnchor(
              id: 'companion.auto_offload',
              child: SettingsTile.toggle(
                switchKey: const ValueKey('auto-offload-switch'),
                title: 'Analyse on the computer automatically',
                subtitle:
                    'While charging, with Mai An open or playing and the computer '
                    'connected',
                value: o.autoEnabled,
                onChanged: (v) => unawaited(o.setAuto(v)),
              ),
            ),
          if (_offloading) ...[
            SettingsCustomTile(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(
                      value: _offload?.progress ?? 0,
                      minHeight: 4,
                      color: accent,
                      backgroundColor: context.tones.surface2,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _offload?.detail ?? '',
                    style: SettingsStyle.subtitle(context),
                  ),
                ],
              ),
            ),
            SettingsTile.action(
              title: 'Cancel',
              destructive: true,
              onTap: _cancelOffloadTap,
            ),
          ],
        ],
      ),
    );

    final reach = m.reachability;
    final reachable = reach == null
        ? null
        : ListenableBuilder(
            listenable: reach,
            builder: (context, _) => _reachableSection(reach),
          );

    final reporter = m.reporter;
    final problems = reporter == null
        ? null
        : ListenableBuilder(
            listenable: reporter,
            builder: (context, _) {
              final waiting = reporter.pending.length;
              return SettingsSection(
                header: 'Support',
                footer:
                    'Describe what went wrong; the app\'s recent log goes '
                    'with it to the Companion page on your computer. Errors the '
                    'app catches are sent there on their own.',
                children: [
                  SettingsAnchor(
                    id: 'companion.report',
                    child: SettingsTile.nav(
                      leading: SettingsIcon(
                        Icons.bug_report_rounded,
                        color: context.tones.dim,
                      ),
                      title: 'Report a problem',
                      value: waiting == 0 ? null : '$waiting waiting',
                      onTap: () => _reportProblem(reporter),
                    ),
                  ),
                ],
              );
            },
          );

    return GroupBody(
      spacing: 26,
      children: [
        connection,
        _devicesSection(),
        ?reachable,
        ?_keepSection(),
        ?_streamSection(),
        if (widget.library != null) offload,
        ?problems,
      ],
    );
  }

  /// The computer in use, how it is reached, when the library last synced,
  /// and the switch for all of it.
  Widget _statusTile() {
    final (tone, line) = _status();
    final paired = m.isPaired || m.isConnected;
    final server = m.computerRole == DeviceRole.server;
    final sync = m.librarySync;
    return SettingsCustomTile(
      child: Row(
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              color: tone.withValues(alpha: 0.16),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: tone.withValues(alpha: 0.45)),
            ),
            child: Icon(
              server ? Icons.dns_rounded : Icons.computer_rounded,
              color: tone,
              size: 24,
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  paired ? m.macName() : 'No computer yet',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SettingsStyle.title(
                    context,
                  ).copyWith(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(line, style: SettingsStyle.subtitle(context)),
                if (sync != null && _live)
                  ValueListenableBuilder(
                    valueListenable: sync.step,
                    builder: (context, step, _) => switch (_syncLine(step)) {
                      null => const SizedBox.shrink(),
                      final l => Text(
                        l,
                        style: SettingsStyle.subtitle(context),
                      ),
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Semantics(
            label: 'Companion sync',
            child: AppSwitch(
              key: const ValueKey('sync-switch'),
              value: m.enabled,
              onChanged: _toggle,
            ),
          ),
        ],
      ),
    );
  }

  String? _syncLine(SyncStep? step) {
    final sync = m.librarySync!;
    if (step != null) return step.said;
    if (sync.lastError != null) {
      return 'The last library sync failed. It tries again by itself.';
    }
    final at = sync.lastAt;
    return at == null ? null : 'Library synced ${_when(at)}';
  }

  /// How the link is, as a colour and in words.
  (Color, String) _status() {
    final dim = context.tones.dim;
    if (!m.enabled) {
      return (
        dim,
        m.isPaired
            ? 'Off · turn it on to reach your computer'
            : 'Off · turn it on, then add your computer below',
      );
    }
    if (m.isAsleep) return (dim, 'Paused · comes back when Mai An opens');
    if (m.isConnected) {
      if (m.linkProblem case final p?) {
        return (context.warning, 'Paired, not syncing: $p');
      }
      final s = m.discoveredServer;
      final ip = '${s?['ip'] ?? ''}';
      final String how;
      if (m.viaRemote()) {
        // Over the tunnel: one plain line on how it got there (5.3 direct
        // first), with the round trip.
        // With a tip below, that says why and what to do.
        final dial = m.relayTip == null ? m.dialLine : 'Through the relay';
        final ms = m.remote?.pathLabel?.split(' · ').skip(1).firstOrNull;
        how = dial == null
            ? 'Connecting…'
            : 'Connected\n$dial${ms == null ? '' : ' · $ms'}';
      } else {
        how = [
          'Connected',
          if (m.computerRole == DeviceRole.server) 'the server',
          ?m.computerOs,
          ip == '127.0.0.1' || ip == '::1' ? 'USB' : ip,
        ].join(' · ');
      }
      final v = s?['features_version'];
      final old = v != null && v != 0 && v != kFeaturesVersion;
      return (
        context.success,
        old
            ? '$how\nIt is on analysis v$v, this phone v$kFeaturesVersion: '
                  'update both'
            : how,
      );
    }
    if (m.computerSlept case final t?) {
      return (dim, 'Asleep since ${_clockTime(t)} · connects when it wakes');
    }
    if (m.isSearching) {
      // What was actually tried and what each path said, not a bare
      // "Searching": the last round's findings, or the path being tried
      // before the first round is over.
      final now =
          m.searchDetail ??
          (m.trying != null
              ? 'Trying ${m.trying}…'
              : 'Looking for your computer…');
      return (
        context.warning,
        m.lastError.isEmpty ? now : '${m.lastError} · $now',
      );
    }
    return (dim, 'Not connected · looks for your computer when Mai An is open');
  }

  /// The server still asks what it keeps, and where.
  Widget? _setupTile() => !m.serverAsks
      ? null
      : SettingsTile.nav(
          key: const ValueKey('server-setup'),
          leading: SettingsIcon(Icons.dns_rounded, color: context.warning),
          title: 'Set up ${m.macName('the server')}',
          subtitle: 'It keeps no songs until you say which',
          onTap: () => showServerSetupSheet(context, m),
        );

  /// The network leaves only the slow relay: why, and what gets past it.
  Widget? _relayTile() {
    final tip = m.relayTip;
    if (tip == null) return null;
    final line = m.dialLine;
    return SettingsTile(
      key: const ValueKey('relay-tip'),
      leading: SettingsIcon(Icons.speed_rounded, color: context.warning),
      title: tip.title,
      subtitle: tip.detail,
      info:
          'Your devices find each other through a relay, then link '
          'directly. That works across different networks too, mostly '
          'without changing anything on a router. Some networks don\'t '
          'allow it; then the relay carries the library and playlists, and '
          'songs in lower quality. It can\'t read any of it.'
          '${line == null ? '' : '\n\nRight now: $line.'}',
    );
  }

  /// A cable alone carries nothing on an iPhone: Personal Hotspot does.
  bool get _iphone => Theme.of(context).platform == TargetPlatform.iOS;

  /// The songs the computer has waiting for this phone, while there are any.
  Widget? _waitingTile() {
    final n = m.pendingFromMac, held = m.heldForHome;
    if (!_live || (n == 0 && held == 0)) return null;
    final songs = n > 0 ? n : held;
    return SettingsTile.action(
      leading: SettingsIcon(
        Icons.download_for_offline_rounded,
        color: context.success,
      ),
      title: 'Download $songs song${songs == 1 ? '' : 's'}',
      subtitle: held > 0
          ? 'Waiting for a free connection: home, '
                '${_iphone ? 'the computer on your Personal Hotspot' : 'the cable'}, '
                'or a direct path on Wi-Fi'
          : 'Ready on the computer',
      onTap: _downloadTransfers,
    );
  }

  /// Sync this phone (5.3 H2): Mirror, Mirror at lower res or Independent,
  /// what this phone holds. Stream songs below decides alone whether the
  /// rest streams, and on mobile data.
  Widget? _keepSection() {
    if (m.known.all.isEmpty && !m.isConnected) return null;
    final st = m.streamer;
    if (st == null) return _keepBody(null);
    return ListenableBuilder(
      listenable: st,
      builder: (context, _) => _keepBody(st),
    );
  }

  String _formatLine(FormatProfile f) => Platform.isIOS
      ? TranscodeCapabilities.forPlatform().deviceOptionSubtitle(f)
      : f.subtitle;

  Widget _keepBody(SongStreamer? st) {
    final keep = m.keepHere;
    final now = keep.choice;
    final kept = keep.keep.length;
    Future<void> choose(SyncChoice c, {FormatProfile? lower}) async {
      await m.setSyncChoice(c, lower: lower);
      if (mounted) setState(() {});
    }

    Widget choice(SyncChoice c) => SettingsTile(
      leading: SettingsIcon(
        c == now ? Icons.radio_button_checked : Icons.radio_button_off,
        color: c == now ? null : context.tones.dim,
      ),
      title: c.label,
      // The one picked stands out, not the two that can be tapped.
      titleColor: c == now
          ? Theme.of(context).colorScheme.primary
          : context.tones.text,
      subtitle: switch (c) {
        SyncChoice.mirrorLower when c == now =>
          'Every song in the library, kept here as '
              '${keep.storedFormat.shortLabel}.',
        SyncChoice.independent when c == now =>
          '${c.line} ${kept == 0 ? 'None marked yet.' : '$kept song${kept == 1 ? '' : 's'} marked.'}',
        _ => c.line,
      },
      onTap: c == now ? null : () => choose(c),
    );
    return SettingsSection(
      header: 'Sync this phone',
      info:
          'Every device sees every song; this is which files this phone '
          'holds. Mirror holds every song as the original file. Mirror at '
          'lower res holds every song converted smaller, in the quality you '
          'pick. Independent holds what you add here and the songs you mark '
          '(their ⋯ menu, Keep on this phone); the rest is grey and streams. '
          'Songs come on Wi-Fi or '
          '${_iphone ? 'with the computer on your Personal Hotspot' : 'the cable'} '
          'only, never over mobile data. '
          'Changing this never deletes a song: Free up space does that, and '
          'never removes a song you marked. Whether songs stream, and over '
          'mobile data, is Stream songs alone. Each device chooses for '
          'itself.',
      children: [
        for (final c in SyncChoice.values) choice(c),
        if (now == SyncChoice.mirrorLower)
          SettingsPickerTile<FormatProfile>(
            leading: const SettingsIcon(Icons.high_quality_rounded),
            title: 'Quality',
            subtitle:
                '${keep.storedFormat.shortLabel} · ${_formatLine(keep.storedFormat)}',
            value: keep.storedFormat,
            options: [
              for (final f in SyncChoice.lowerFormats)
                SettingsOption(f, f.shortLabel, subtitle: _formatLine(f)),
            ],
            onChanged: (f) => choose(SyncChoice.mirrorLower, lower: f),
          ),
        if (widget.freeUp case final lib?)
          SettingsTile(
            leading: const SettingsIcon(Icons.cleaning_services_rounded),
            title: 'Free up space',
            subtitle: now != SyncChoice.independent
                ? 'Not while this phone mirrors the library: what went would '
                      'come back.'
                : 'Removes music another device holds the very same file '
                      'of, the longest unplayed first. Marked songs stay.',
            onTap: now != SyncChoice.independent
                ? null
                : () => freeUpSpace(
                    context,
                    lib,
                    keep: keep.keep,
                    release: widget.releasePath,
                  ),
          ),
      ],
    );
  }

  /// Streaming (5.0 D2.5): whether songs this phone hasn't got play from
  /// the device that has them, and the cache of what streamed.
  Widget? _streamSection() {
    final st = m.streamer;
    if (st == null || (m.known.all.isEmpty && !m.isConnected)) return null;
    return ListenableBuilder(
      listenable: st,
      builder: (context, _) => _streamSettings(st, st.quality),
    );
  }

  Widget _streamSettings(SongStreamer st, StreamQuality q) => SettingsSection(
    header: 'Streaming',
    info:
        'A song this phone hasn\'t got can play from the computer that '
        'has it: tap a grey song, then Play. It plays as it arrives and '
        'is kept here so the next play needs no network. The '
        'household\'s server is asked first when it has the song, else '
        'the device with the best copy; set one to always be used under Devices '
        'to prefer it.\n\n'
        '${Platform.isIOS ? iosMeteredWords : _meteredWords} On other networks songs '
        'stream as the original. On a metered one, or when only the relay '
        'connects the two, they stream Optimised: made smaller by the '
        'computer, so they start sooner and don\'t pause. A file already '
        'that small plays as it is. The quality on the player changes it '
        'for the songs after, until the network changes.\n\n'
        'Stream songs alone decides whether songs stream over mobile '
        'data, to this phone and from it to a computer: Always streams '
        'there without asking, Wi-Fi only never does. A song kept whole '
        'plays even when streaming is off.',
    children: [
      SettingsPickerTile<StreamMode>(
        leading: const SettingsIcon(Icons.wifi_rounded),
        title: 'Stream songs',
        subtitle: st.mode.line,
        value: st.mode,
        options: [
          for (final x in StreamMode.values)
            SettingsOption(x, x.label, subtitle: x.line),
        ],
        onChanged: (x) => unawaited(st.setMode(x)),
      ),
      SettingsTile.toggle(
        leading: const SettingsIcon(Icons.signal_cellular_alt_rounded),
        title: 'Stream originals on metered networks',
        subtitle: q.originalsMetered
            ? 'Files as they are, on mobile data too'
            : 'Optimised on mobile data and metered Wi-Fi',
        value: q.originalsMetered,
        onChanged: (on) => unawaited(st.setOriginalsMetered(on)),
      ),
      SettingsPickerTile<int>(
        leading: const SettingsIcon(Icons.sd_storage_rounded),
        title: 'Keep at most',
        subtitle: 'What played longest ago goes first',
        value: st.limit,
        options: [
          for (final b in streamCacheLimits) SettingsOption(b, sizeLabel(b)),
        ],
        onChanged: (b) => unawaited(st.setLimit(b)),
      ),
      FutureBuilder<int>(
        future: st.usage(),
        builder: (context, snap) {
          final used = snap.data;
          return SettingsTile(
            leading: const SettingsIcon(Icons.delete_sweep_rounded),
            title: 'Clear streamed songs',
            subtitle: switch (used) {
              null when snap.hasError => 'Usage unavailable',
              null => 'Checking cache usage…',
              0 => 'Nothing kept',
              _ => '${sizeLabel(used)} kept on this phone',
            },
            onTap: used == null || used == 0
                ? null
                : () async {
                    final ok = await confirmDelete(
                      context,
                      title: 'Clear streamed songs?',
                      message:
                          'They play from the computer again next time. '
                          'Your library is not touched.',
                      confirmLabel: 'Clear',
                    );
                    if (ok) await st.clear();
                  },
          );
        },
      ),
    ],
  );

  /// Every device of the household but this phone, computers first: which
  /// one this phone uses, and letting go of one.
  Widget _devicesSection() {
    final known = m.known.all;
    final rows = <(KnownComputer?, DeviceRecord?)>[
      for (final k in known) (k, _recordOf(k)),
    ];
    final listed = {for (final (_, d) in rows) ?d?.uid};
    final rest = [
      for (final d in m.household)
        if (d.uid != m.selfUid && !listed.contains(d.uid)) d,
    ]..sort((a, b) => (a.isPhone ? 1 : 0) - (b.isPhone ? 1 : 0));
    rows.addAll([for (final d in rest) (null, d)]);
    final accent = Theme.of(context).colorScheme.primary;
    return SettingsSection(
      header: 'Devices',
      info:
          'The devices that share your library; tap one for what you can do '
          'with it. The phone goes to the server when it reaches it, else to '
          'the computer it used last, unless you set one to always be used.',
      children: [
        for (final (k, d) in rows)
          Builder(
            builder: (row) {
              final inUse = k != null && k.token == m.currentComputer?.token;
              return SettingsTile(
                key: ValueKey('device-${d?.uid ?? k!.token}'),
                leading: SettingsIcon(
                  k == null && d!.isPhone
                      ? Icons.smartphone_rounded
                      : Icons.computer_rounded,
                  color: inUse && m.isConnected
                      ? context.success
                      : context.tones.dim,
                ),
                title: _deviceName(k, d),
                subtitle: k != null ? _computerLine(k, inUse) : _recordLine(d!),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (k != null && k.token == m.pinnedToken)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: Icon(
                          Icons.push_pin_rounded,
                          size: 18,
                          color: accent,
                        ),
                      ),
                    Icon(
                      Icons.more_horiz_rounded,
                      size: 20,
                      color: context.tones.dim,
                    ),
                  ],
                ),
                onTap: () => _deviceMenu(row, k, d, inUse),
              );
            },
          ),
        SettingsAnchor(
          id: 'companion.manual_ip',
          child: Builder(
            builder: (row) => SettingsTile(
              leading: const SettingsIcon(Icons.add_rounded),
              title: _finding ? 'Searching…' : 'Add a computer',
              titleColor: accent,
              subtitle: known.isEmpty
                  ? 'Open Mai An Companion on it first'
                  : null,
              trailing: _finding
                  ? SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: accent,
                      ),
                    )
                  : null,
              onTap: _finding ? null : () => _addComputer(row),
            ),
          ),
        ),
        for (final c in _nearby)
          if (!known.any((k) => k.host == c.host && k.port == c.port))
            SettingsTile(
              key: ValueKey('nearby-${c.host}'),
              leading: SettingsIcon(
                c.role == DeviceRole.server
                    ? Icons.dns_rounded
                    : Icons.computer_rounded,
                color: context.success,
              ),
              title: c.name,
              subtitle: '${c.what} · ${c.host}\nTap to add it with its PIN',
              onTap: () => _pairNearby(c),
            ),
        if (_manual) ...[
          SettingsCustomTile(
            child: ModernTextField(
              fieldKey: const ValueKey('manual-ip'),
              label: "Computer's address",
              controller: _ip,
              hint: 'e.g. 192.168.1.50 or 192.168.1.50:8946',
              error: _ipError,
            ),
          ),
          SettingsTile.action(
            leading: const SettingsIcon(Icons.link_rounded),
            title: 'Connect',
            onTap: _connectManual,
          ),
          SettingsTile(
            leading: SettingsIcon(
              Icons.close_rounded,
              color: context.tones.dim,
            ),
            title: 'Close',
            titleColor: context.tones.dim,
            onTap: () => setState(() => _manual = false),
          ),
        ],
        if (_diag.isNotEmpty)
          SettingsCustomTile(
            child: SelectableText(
              _diag,
              style: SettingsStyle.subtitle(
                context,
              ).copyWith(color: _diagOk ? context.success : context.tones.dim),
            ),
          ),
      ],
    );
  }

  /// What the household says of [k]; by name when the phone was paired
  /// before computers said their id.
  DeviceRecord? _recordOf(KnownComputer k) {
    for (final d in m.household) {
      if (d.isPhone) continue;
      if (k.uid.isEmpty ? d.name == k.name : d.uid == k.uid) return d;
    }
    return null;
  }

  static String _deviceName(KnownComputer? k, DeviceRecord? d) {
    for (final n in [k?.name, d?.name]) {
      if (n != null && n.isNotEmpty) return n;
    }
    return d?.isPhone == true ? 'Phone' : 'Mai An Companion';
  }

  Future<void> _deviceMenu(
    BuildContext row,
    KnownComputer? k,
    DeviceRecord? d,
    bool inUse,
  ) async {
    final pinned = k != null && k.token == m.pinnedToken;
    final live = inUse && m.isConnected;
    final uid = d?.uid;
    final pick = await showAnchoredMenu<String>(
      row,
      alignRight: true,
      width: 280,
      items: [
        if (live) ...[
          const AnchoredMenuItem(
            value: 'sync',
            label: 'Sync now',
            leading: Icon(Icons.sync_rounded, size: 20),
          ),
          const AnchoredMenuItem(
            value: 'page',
            label: 'Open its page',
            subtitle: 'In this phone’s browser, signed in',
            leading: Icon(Icons.open_in_browser_rounded, size: 20),
          ),
          const AnchoredMenuItem(
            value: 'test',
            label: 'Test the connection',
            leading: Icon(Icons.network_check_rounded, size: 20),
          ),
        ],
        if (k != null && !live)
          const AnchoredMenuItem(
            value: 'use',
            label: 'Use this computer',
            leading: Icon(Icons.swap_horiz_rounded, size: 20),
          ),
        if (k != null && (pinned || m.known.all.length > 1))
          AnchoredMenuItem(
            value: 'pin',
            label: 'Always use this one',
            subtitle: 'Whenever it answers',
            checked: pinned,
            leading: const Icon(Icons.push_pin_outlined, size: 20),
          ),
        if (k != null)
          AnchoredMenuItem(
            value: 'unpair',
            label: 'Unpair from this phone',
            dividerBefore: true,
            leading: const Icon(Icons.link_off_rounded, size: 20),
          ),
        if (uid != null && canForget(m, uid))
          AnchoredMenuItem(
            value: 'forget',
            label: 'Forget this device',
            subtitle: 'On all your devices',
            leading: Icon(
              Icons.delete_outline_rounded,
              size: 20,
              color: context.danger,
            ),
          ),
      ],
    );
    if (!mounted) return;
    switch (pick) {
      case 'sync':
        _snack(await m.syncNow(), icon: SyncIcon.sync);
      case 'page' when !_openingPage:
        await _openPage();
      case 'test':
        await _find();
      case 'use':
        unawaited(m.useComputer(k!));
      case 'pin':
        unawaited(m.pinComputer(pinned ? null : k));
      case 'unpair':
        await _confirmUnpair(k!, inUse);
      case 'forget':
        await askForgetDevice(context, m, uid: uid!, name: _deviceName(k, d));
    }
  }

  String _recordLine(DeviceRecord d) => [
    if (d.isPhone)
      'Phone'
    else if (m.joining.waitsFor(d.uid))
      '${d.role.label} · connects by itself when it is on this network'
    else
      '${d.role.label} · not paired with this phone',
    if (d.seen case final t?) 'last heard of ${_daysAgo(t)}',
  ].join(' · ');

  static String _daysAgo(DateTime d) =>
      switch (DateTime.now().difference(d).inDays) {
        <= 0 => 'today',
        1 => 'yesterday',
        final n => '$n days ago',
      };

  String _computerLine(KnownComputer k, bool inUse) {
    final where = [
      if (k.isServer) ' · the server',
      if (k.host.isNotEmpty && !(inUse && m.isConnected)) ' · ${k.host}',
    ].join();
    if (!(inUse && m.isConnected) &&
        k.p2pMac.isNotEmpty &&
        (m.remote?.refusedBy(k.p2pMac) ?? false)) {
      return "Doesn't know this phone any more · pair it again";
    }
    if (inUse) {
      return (m.isConnected ? 'In use' : 'Chosen, not reached yet') + where;
    }
    if (k.last == 0) return 'Paired$where';
    return 'Last used '
        '${_daysAgo(DateTime.fromMillisecondsSinceEpoch(k.last))}$where';
  }

  /// While the Mac can't be reached (A7): why, when it last was, and what
  /// waits for it.
  Widget? _awayTile() {
    if (m.isConnected || !m.enabled || m.isAsleep || !m.isPaired) return null;
    final lines = <String>[
      ?m.remoteTrouble,
      if (m.lastConnectedAt case final t?) 'Last connected ${_when(t)}',
      if (m.reporter?.pending.length case final n? when n > 0)
        'Waiting for the computer: $n problem ${n == 1 ? 'report' : 'reports'}',
    ];
    if (lines.isEmpty) return null;
    return SettingsCustomTile(
      key: const ValueKey('sync-away'),
      child: Padding(
        padding: const EdgeInsets.only(left: 60),
        child: Text(lines.join('\n'), style: SettingsStyle.subtitle(context)),
      ),
    );
  }

  /// "14:32", with the day when it isn't today.
  String _clockTime(DateTime t) =>
      _when(t).replaceFirst(RegExp('^(at|on) '), '');

  String _when(DateTime t) {
    final now = DateTime.now();
    final time = TimeOfDay.fromDateTime(t).format(context);
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return 'at $time';
    }
    final day = MaterialLocalizations.of(context).formatShortMonthDay(t);
    return 'on $day, $time';
  }

  /// Stay reachable (A4): the same switch as the Quick Settings tile.
  Widget _reachableSection(Reachability r) {
    final can = m.canStayReachable;
    final until = r.until;
    final String sub;
    if (!can) {
      sub =
          'Pair by QR code first: the computer reaches this phone over the '
          'remote link';
    } else if (r.on) {
      sub = until == null
          ? 'On until you turn it off'
          : 'On until ${TimeOfDay.fromDateTime(until).format(context)}';
    } else {
      sub =
          r.offReasonText ??
          'Your computer reaches this phone only while Mai An is open or playing';
    }
    return SettingsAnchor(
      id: 'companion.reachable',
      child: SettingsSection(
        header: 'When Mai An is closed',
        info:
            'While on, your computer can reach this phone from anywhere with Mai An '
            'closed: playlist edits, tracks and updates arrive at once. A '
            'notification shows while it runs.\n\n'
            'The quickest switch is the "Mai An Remote" tile in Quick '
            'Settings: edit the tiles (the pencil) and drag it up. Long-press '
            'the tile to come here.\n\n'
            'It turns itself off after the timer, when Battery Saver comes '
            'on, or when the battery runs low, whichever comes first.',
        children: [
          SettingsTile.toggle(
            switchKey: const ValueKey('reachable-switch'),
            leading: const SettingsIcon(Icons.wifi_tethering_rounded),
            title: 'Stay reachable',
            subtitle: sub,
            value: r.on,
            onChanged: can || r.on
                ? (v) => unawaited(_setReachable(r, v))
                : null,
          ),
          if (r.on && until != null)
            SettingsTile.action(
              leading: const SettingsIcon(Icons.more_time_rounded),
              title: '+1 hour',
              onTap: () => unawaited(r.extend()),
            ),
          // Its limits, while there is something to limit.
          if (r.on) ...[
            SettingsPickerTile<int>(
              leading: const SettingsIcon(Icons.timer_outlined),
              title: 'Turn off after',
              value: r.timerMinutes,
              options: [
                for (final t in Reachability.timerChoices)
                  SettingsOption(t, Reachability.timerLabel(t)),
              ],
              onChanged: (t) => unawaited(r.configure(timerMinutes: t)),
            ),
            SettingsPickerTile<int>(
              leading: const SettingsIcon(Icons.battery_alert_rounded),
              title: 'Turn off when the battery is',
              value: r.batteryFloor,
              options: [
                for (final f in Reachability.floorChoices)
                  SettingsOption(f, Reachability.floorLabel(f)),
              ],
              onChanged: (f) => unawaited(r.configure(batteryFloor: f)),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _setReachable(Reachability r, bool on) async {
    if (!on) return r.turnOff();
    if (!await r.turnOn() && mounted) {
      notify(
        'Stay reachable',
        "Android didn't let Mai An stay reachable.",
        kind: NoticeKind.problem,
      );
    }
  }

  Future<void> _confirmUnpair(KnownComputer k, bool inUse) async {
    final name = _deviceName(k, null);
    final last = m.known.all.length < 2;
    final ok = await confirmDelete(
      context,
      title: 'Unpair from $name?',
      message: [
        'This phone stops using it. Pairing again needs the PIN shown on '
            'that computer.',
        last
            ? 'Songs on this phone stay; the ones only on your computer '
                  'won’t play until you pair again.'
            : 'Your other computers stay paired.',
        if (!(inUse && m.isConnected))
          'It is not connected, so it lists this phone until you forget the '
              'phone there.',
      ].join('\n\n'),
      confirmLabel: 'Unpair',
    );
    if (ok && mounted) unawaited(m.unpairFrom(k));
  }
}

/// What went wrong, in the user's words.
class _ReportDialog extends StatefulWidget {
  const _ReportDialog();

  @override
  State<_ReportDialog> createState() => _ReportDialogState();
}

class _ReportDialogState extends State<_ReportDialog> {
  final _text = TextEditingController();

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text(
        'Report a Problem',
        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
      ),
      content: SizedBox(
        width: math.min(380.0, MediaQuery.sizeOf(context).width - 48),
        child: TextField(
          key: const ValueKey('report-text'),
          controller: _text,
          autofocus: true,
          minLines: 4,
          maxLines: 8,
          textCapitalization: TextCapitalization.sentences,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            hintText: 'What happened, and what were you doing?',
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: Theme.of(context).colorScheme.primary,
            foregroundColor: context.tones.bg,
          ),
          onPressed: _text.text.trim().isEmpty
              ? null
              : () => Navigator.pop(context, _text.text),
          child: const Text('Send'),
        ),
      ],
    );
  }
}
