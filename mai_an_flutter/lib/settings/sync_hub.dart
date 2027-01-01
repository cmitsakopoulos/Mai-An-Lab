import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:mai_an_core/shared_settings.dart' show DeviceStand;
import 'package:mai_an_core/catalogue.dart'
    show DeviceRecord, DeviceRole, SyncStep;
import 'package:url_launcher/url_launcher.dart';

import '../core/notify.dart';
import '../data/library_repository.dart' show kFeaturesVersion;
import '../sync/companion_client.dart' show defaultCompanionPort;
import '../sync/dsp_offload.dart';
import '../sync/known_computers.dart';
import '../sync/link_cost.dart';
import '../sync/offload_library.dart';
import '../sync/p2p_link.dart' show P2pLib;
import '../sync/qr_scan_page.dart';
import '../sync/reachability.dart';
import '../sync/server_setup.dart' show NearbyComputer;
import '../sync/server_setup_sheet.dart';
import '../sync/state_bundles.dart';
import '../sync/drive_here.dart';
import '../sync/sync_manager.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../network/forget_device.dart';
import '../ui/anchored_menu.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'across.dart';
import 'device_card.dart';
import 'keep_sections.dart';
import 'settings_kit.dart';
import 'settings_page.dart';

/// The Connection ⓘ on iPhone (5.3): how the link finds the Mac there,
/// naming the controls as they are now (Add a computer › Type its address).
/// Android keeps its own text.
const iosConnectionInfo =
    'Finds your computer by itself, at home and away once paired by QR code. For the cable, turn on Personal Hotspot and enter the Mac’s iPhone USB address under Add a computer › Type its address.';

/// Settings → Devices & Sync, in three parts: the household's devices, a
/// card each with its options inside; the music on this phone, which looks
/// after itself until it is opened; and what is rarely needed
/// (docs/NETWORK_SETTINGS.md).
class SyncHubGroup extends StatefulWidget {
  const SyncHubGroup({
    super.key,
    required this.manager,
    this.bundles,
    this.library,
    this.drive,
    this.openSoulseekLab,
  });
  final CompanionSyncManager manager;
  final VoidCallback? openSoulseekLab;

  /// The offload card's library; null leaves the card out (tests).
  final OffloadLibrary? library;

  /// The backup card's bundle; null leaves the card out (tests).
  final StateBundles? bundles;

  /// See [KeepSections.drive].
  final DriveHere? drive;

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
    if (_live) {
      unawaited(refreshPending());
      unawaited(_askPage());
    }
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
      unawaited(_askPage());
      unawaited(refreshDspStats());
    }
    _wasLive = _live;
    setState(() {});
  }

  void _snack(String text, {SyncIcon? icon, bool red = false}) =>
      m.host.snack(text, icon: icon, red: red);

  bool _openingPage = false;

  /// The computer lets other devices open its page; asked when the link comes
  /// up and when this page opens.
  bool _pageOpen = false;

  Future<void> _askPage() async {
    final c = m.client;
    var open = false;
    try {
      open = await c?.pageOpen() ?? false;
    } catch (_) {}
    if (mounted && identical(c, m.client) && open != _pageOpen) {
      setState(() => _pageOpen = open);
    }
  }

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
        setState(() => _pageOpen = false);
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
        'No other computer answered. Open Mai An Companion on it, on the same Wi-Fi. If that does not help, type its address or scan its QR code.',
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
  Widget build(BuildContext context) => GroupBody(
    spacing: 26,
    children: [
      _devicesSection(),
      if (_hasComputer) KeepSections(manager: m, drive: widget.drive),
      ?_moreSection(),
    ],
  );

  /// Whether there is another device to share with. Without one, what is
  /// only about sharing isn't shown; the app does all the rest.
  bool get _hasComputer =>
      m.isPaired || m.isConnected || m.known.all.isNotEmpty;

  /// What is rarely needed, or looks after itself.
  Widget? _moreSection() {
    final reach = m.reachability;
    final rows = [
      if (reach != null && (_hasComputer || reach.on))
        ListenableBuilder(
          listenable: reach,
          builder: (context, _) => _reachable(reach),
        ),
      if (widget.library != null && _hasComputer) _analysis(),
      if (widget.openSoulseekLab != null)
        SettingsTile.nav(
          leading: const SettingsIcon(Icons.library_music),
          title: 'Soulseek via Companion',
          onTap: widget.openSoulseekLab,
        ),
    ];
    return rows.isEmpty
        ? null
        : SettingsSection(header: 'More', children: rows);
  }

  /// Analysis on the computer: by itself, or now.
  Widget _analysis() => SettingsAnchor(
    id: 'companion.offload',
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsDisclosure(
          key: const ValueKey('analysis'),
          anchorIds: const ['companion.offload', 'companion.auto_offload'],
          leading: const SettingsIcon(Icons.graphic_eq_rounded),
          title: 'Analysis on the computer',
          subtitle: _offloading ? _offload?.detail : _dspText,
          info:
              'Learns how each song sounds, for Auto-Play and mixes. The computer is much faster at it and spares this phone’s battery.',
          children: [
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
            if (_offloading)
              SettingsTile.action(
                title: 'Cancel',
                destructive: true,
                onTap: _cancelOffloadTap,
              )
            else
              SettingsTile.action(
                key: const ValueKey('offload'),
                title: 'Analyse now',
                // Not once the count says every track is analysed.
                onTap: _live && _missing != 0 ? startOffload : null,
              ),
          ],
        ),
        // Seen without opening it.
        if (_offloading)
          LinearProgressIndicator(
            value: _offload?.progress ?? 0,
            minHeight: 3,
            backgroundColor: context.tones.surface2,
          ),
      ],
    ),
  );

  /// The switch for reaching any computer at all.
  Widget _switch() => Semantics(
    label: 'Companion sync',
    child: AppSwitch(
      key: const ValueKey('sync-switch'),
      value: m.enabled,
      onChanged: _toggle,
    ),
  );

  /// When the library last synced, while the computer is connected.
  Widget? _syncText() {
    final sync = m.librarySync;
    if (sync == null || !_live) return null;
    return ValueListenableBuilder(
      valueListenable: sync.step,
      builder: (context, step, _) => switch (_syncLine(step)) {
        null => const SizedBox.shrink(),
        final l => Text(l, style: SettingsStyle.subtitle(context)),
      },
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

  /// How the computer in use is reached, for its icon and in words.
  (DeviceLink, String) _status() {
    // Without a computer there is nothing to have lost.
    final away = m.isPaired ? DeviceLink.lost : DeviceLink.idle;
    if (!m.enabled) {
      return (
        DeviceLink.idle,
        m.isPaired ? 'Off · turn it on to reach your computer' : _alone,
      );
    }
    if (m.isAsleep) {
      return (DeviceLink.idle, 'Paused · comes back when Mai An opens');
    }
    if (m.isConnected) {
      if (m.linkProblem case final p?) {
        return (DeviceLink.trouble, 'Paired, not syncing: $p');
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
        how = ip == '127.0.0.1' || ip == '::1'
            ? 'Connected over the cable'
            : 'Connected on this network';
      }
      final v = s?['features_version'];
      final old = v != null && v != 0 && v != kFeaturesVersion;
      return (
        DeviceLink.on,
        old
            ? '$how\nIt is on analysis v$v, this phone v$kFeaturesVersion: '
                  'update both'
            : how,
      );
    }
    if (m.computerSlept case final t?) {
      return (away, 'Asleep since ${_clockTime(t)} · connects when it wakes');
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
      return (away, m.lastError.isEmpty ? now : '${m.lastError} · $now');
    }
    return (
      away,
      'Not connected · looks for your computer when Mai An is open',
    );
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
          'Your devices link directly when their networks allow it. Otherwise an '
          'encrypted relay carries the library, and songs in lower quality.'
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

  /// Every device of the household but this phone: the computer in use, the
  /// other computers, then the rest. Each is a card with its options inside.
  Widget _devicesSection() {
    final cur = m.currentComputer?.token;
    final known = [...m.known.all]
      ..sort((a, b) => (a.token == cur ? 0 : 1) - (b.token == cur ? 0 : 1));
    final listed = {for (final k in known) ?_recordOf(k)?.uid};
    final rest = [
      for (final d in m.household)
        if (d.uid != m.selfUid && !listed.contains(d.uid)) d,
    ]..sort((a, b) => (a.isPhone ? 1 : 0) - (b.isPhone ? 1 : 0));
    // Its key isn't written down yet, or there is none: the card is there
    // all the same, for it has the switch.
    final bare = known.isEmpty || known.first.token != cur;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsHeader(
          'Devices',
          info: Platform.isIOS
              ? '$iosConnectionInfo\n\n$_whichComputer'
              : 'Finds your computer by itself, at home and away. In the background the link pauses to save battery, unless music plays at home, something moves or Stay reachable is on.\n\n$_whichComputer',
        ),
        if (bare) _mainCard(null, null),
        for (final (i, k) in known.indexed) ...[
          if (i > 0 || bare) const SizedBox(height: 10),
          if (k.token == cur)
            _mainCard(k, _recordOf(k))
          else
            _otherCard(k, _recordOf(k)),
        ],
        const SizedBox(height: 10),
        _addCard(known),
        if (rest.isNotEmpty) ...[const SizedBox(height: 10), _restCard(rest)],
        _selfCard(),
      ],
    );
  }

  static const _whichComputer =
      'If you have a server, this phone uses it first. Otherwise it uses the computer it was on last.';

  /// The icon picked for [d], else what it is.
  IconData _iconOf(KnownComputer? k, DeviceRecord? d, {bool? server}) {
    for (final x in _stands) {
      if (x.uid == (d?.uid ?? k?.uid)) return deviceIcon(x.icon);
    }
    return server ?? k?.isServer ?? d?.role == DeviceRole.server
        ? Icons.dns_rounded
        : k == null && d?.isPhone == true
        ? Icons.smartphone_rounded
        : Icons.computer_rounded;
  }

  List<DeviceStand> get _stands =>
      AcrossScope.of(context)?.across.devices ?? const [];

  /// This phone among the others: its icon is what they show for it.
  Widget _selfCard() {
    final bridge = AcrossScope.of(context), me = bridge?.across.here;
    if (bridge == null || me == null || bridge.across.devices.length < 2) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: SettingsSection(
        children: [
          SettingsTile(
            key: const ValueKey('device-self'),
            leading: SettingsIcon(deviceIcon(me.icon)),
            title: me.name,
            titleColor: context.tones.text,
            subtitle: 'This phone · tap to change its icon',
            onTap: () => unawaited(
              showDeviceIcons(context, bridge, uid: me.uid, name: me.name),
            ),
          ),
        ],
      ),
    );
  }

  /// The computer in use, with the switch and what it wants of the user.
  Widget _mainCard(KnownComputer? k, DeviceRecord? d) {
    final (link, line) = _status();
    final paired = k != null || m.isPaired || m.isConnected;
    return SettingsAnchor(
      id: 'companion.sync',
      child: DeviceCard(
        key: ValueKey('device-${d?.uid ?? k?.token ?? 'none'}'),
        icon: !paired
            ? Icons.smartphone_rounded
            : _iconOf(
                k,
                d,
                server: m.isConnected
                    ? m.computerRole == DeviceRole.server
                    : null,
              ),
        link: link,
        name: !paired
            ? 'Just this phone'
            : m.isConnected
            ? m.macName()
            : _deviceName(k, d),
        line: paired || m.enabled ? line : _alone,
        extra: [?_syncText(), ?_awayText()],
        pinned: k != null && k.token == m.pinnedToken,
        control: _switch(),
        moving: MovingLine(
          coming: m.coming,
          onTap: m.openDownloads == null ? null : () => m.openDownloads?.call(),
        ),
        notes: [?_setupTile(), ?_relayTile(), ?_waitingTile()],
        options: _options(k, d, live: m.isConnected),
      ),
    );
  }

  /// Without any computer: nothing is missing.
  static const _alone =
      'Mai An works fully on its own. Add a computer to share this library '
      'with it.';

  /// A device beside the one in use.
  Widget _otherCard(KnownComputer? k, DeviceRecord? d) => DeviceCard(
    key: ValueKey('device-${d?.uid ?? k!.token}'),
    icon: _iconOf(k, d),
    // The server is the one the others lean on; a laptop may be shut.
    link: k == null || !m.enabled
        ? DeviceLink.idle
        : k.isServer
        ? DeviceLink.lost
        : DeviceLink.away,
    name: _deviceName(k, d),
    line: k != null ? _computerLine(k) : _recordLine(d!),
    pinned: k != null && k.token == m.pinnedToken,
    options: _options(k, d, live: false),
  );

  /// The devices this phone never connects to itself, in one row.
  Widget _restCard(List<DeviceRecord> rest) => SettingsSection(
    children: [
      SettingsDisclosure(
        key: const ValueKey('rest'),
        title: 'Other devices',
        subtitle: [for (final d in rest) _deviceName(null, d)].join(', '),
        children: [
          for (final d in rest)
            SettingsTile(
              key: ValueKey('device-${d.uid}'),
              leading: SettingsIcon(_iconOf(null, d), color: context.tones.dim),
              title: _deviceName(null, d),
              titleColor: context.tones.text,
              subtitle: _recordLine(d),
              onTap: switch (AcrossScope.of(context)) {
                final b? => () => unawaited(
                  showDeviceIcons(
                    context,
                    b,
                    uid: d.uid,
                    name: _deviceName(null, d),
                  ),
                ),
                null => null,
              },
              trailing: !canForget(m, d.uid)
                  ? null
                  : IconButton(
                      tooltip: 'Forget ${_deviceName(null, d)}',
                      icon: const Icon(Icons.delete_outline_rounded, size: 20),
                      color: context.tones.dim,
                      onPressed: () => askForgetDevice(
                        context,
                        m,
                        uid: d.uid,
                        name: _deviceName(null, d),
                      ),
                    ),
            ),
        ],
      ),
    ],
  );

  /// The ways to add a computer, and what they found.
  Widget _addCard(List<KnownComputer> known) {
    final accent = Theme.of(context).colorScheme.primary;
    return SettingsSection(
      children: [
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

  /// What can be done with a device, inside its card.
  List<Widget> _options(
    KnownComputer? k,
    DeviceRecord? d, {
    required bool live,
  }) {
    final pinned = k != null && k.token == m.pinnedToken;
    final uid = d?.uid;
    final s = m.discoveredServer;
    return [
      if (live)
        QuickActions([
          QuickAction(
            Icons.sync_rounded,
            'Sync now',
            () async => _snack(await m.syncNow(), icon: SyncIcon.sync),
          ),
          if (_pageOpen)
            QuickAction(
              Icons.open_in_browser_rounded,
              'Manage in browser',
              _openingPage ? null : _openPage,
            ),
          QuickAction(
            Icons.network_check_rounded,
            'Test the link',
            _finding ? null : _find,
          ),
        ]),
      if (k != null && !live && k.token != m.currentComputer?.token)
        SettingsTile.action(
          leading: const SettingsIcon(Icons.swap_horiz_rounded),
          title: 'Use this computer',
          onTap: () => unawaited(m.useComputer(k)),
        ),
      // With a server there is nothing to choose between.
      if (k != null &&
          (pinned ||
              m.known.all.length > 1 && !m.known.all.any((c) => c.isServer)))
        SettingsTile.toggle(
          leading: const SettingsIcon(Icons.push_pin_rounded),
          title: 'Always use this one',
          subtitle: 'Whenever it answers',
          value: pinned,
          onChanged: (on) => unawaited(m.pinComputer(on ? k : null)),
        ),
      if (k != null)
        SettingsTile.action(
          leading: SettingsIcon(Icons.link_off_rounded, color: context.danger),
          title: 'Unpair from this phone',
          destructive: true,
          onTap: () => _confirmUnpair(k, k.token == m.currentComputer?.token),
        ),
      if (uid != null && canForget(m, uid))
        SettingsTile.action(
          leading: SettingsIcon(
            Icons.delete_outline_rounded,
            color: context.danger,
          ),
          title: 'Forget this device',
          subtitle: 'On all your devices',
          destructive: true,
          onTap: () =>
              askForgetDevice(context, m, uid: uid, name: _deviceName(k, d)),
        ),
      if (uid != null)
        if (AcrossScope.of(context) case final b?)
          SettingsTile.action(
            leading: const SettingsIcon(Icons.category_rounded),
            title: 'Change icon',
            onTap: () => unawaited(
              showDeviceIcons(context, b, uid: uid, name: _deviceName(k, d)),
            ),
          ),
      // For whoever sets up a router; the card itself says it in words.
      if (live)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
          child: Text(
            [
              if (m.computerRole == DeviceRole.server) 'Server' else 'Computer',
              ?m.computerOs,
              if (!m.viaRemote()) '${s?['ip'] ?? ''}',
            ].where((x) => x.isNotEmpty).join(' · '),
            style: SettingsStyle.subtitle(context),
          ),
        ),
    ];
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

  /// A computer this phone is paired with and doesn't use now.
  String _computerLine(KnownComputer k) {
    if (k.p2pMac.isNotEmpty && (m.remote?.refusedBy(k.p2pMac) ?? false)) {
      return "Doesn't know this phone any more · pair it again";
    }
    if (k.last == 0) return 'Not connected';
    return 'Not connected · last used '
        '${_daysAgo(DateTime.fromMillisecondsSinceEpoch(k.last))}';
  }

  /// While the Mac can't be reached (A7): why, when it last was, and what
  /// waits for it.
  Widget? _awayText() {
    if (m.isConnected || !m.enabled || m.isAsleep || !m.isPaired) return null;
    final lines = <String>[
      ?m.remoteTrouble,
      if (m.lastConnectedAt case final t?) 'Last connected ${_when(t)}',
    ];
    if (lines.isEmpty) return null;
    return Text(
      lines.join('\n'),
      key: const ValueKey('sync-away'),
      style: SettingsStyle.subtitle(context),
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
  Widget _reachable(Reachability r) {
    final can = m.canStayReachable;
    final until = r.until;
    final String sub;
    if (!can) {
      sub = 'Pair by QR code first';
    } else if (r.on) {
      sub = until == null
          ? 'On until you turn it off'
          : 'On until ${TimeOfDay.fromDateTime(until).format(context)}';
    } else {
      sub = r.offReasonText ?? 'Only while Mai An is open or playing';
    }
    return SettingsAnchor(
      id: 'companion.reachable',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SettingsTile.toggle(
            switchKey: const ValueKey('reachable-switch'),
            leading: const SettingsIcon(Icons.wifi_tethering_rounded),
            title: 'Stay reachable',
            subtitle: sub,
            info:
                'Your computer can reach this phone with Mai An closed. A notification shows while it is on.\n\nFor a quick switch, add the "Mai An Remote" tile to Quick Settings.\n\nIt turns off after the timer, with Battery Saver, or when the battery runs low.',
            value: r.on,
            onChanged: can || r.on
                ? (v) => unawaited(_setReachable(r, v))
                : null,
          ),
          // Its limits, while there is something to limit.
          Reveal(
            child: !r.on
                ? null
                : SettingsDisclosure(
                    title: 'When it turns off',
                    subtitle: [
                      if (r.timerMinutes > 0)
                        'After ${Reachability.timerLabel(r.timerMinutes)}',
                      if (r.batteryFloor > 0)
                        'Battery ${Reachability.floorLabel(r.batteryFloor).toLowerCase()}',
                      'Battery Saver',
                    ].join(' · '),
                    children: [
                      if (until != null)
                        SettingsTile.action(
                          title: '+1 hour',
                          onTap: () => unawaited(r.extend()),
                        ),
                      SettingsPickerTile<int>(
                        title: 'Turn off after',
                        value: r.timerMinutes,
                        options: [
                          for (final t in Reachability.timerChoices)
                            SettingsOption(t, Reachability.timerLabel(t)),
                        ],
                        onChanged: (t) =>
                            unawaited(r.configure(timerMinutes: t)),
                      ),
                      SettingsPickerTile<int>(
                        title: 'Turn off when the battery is',
                        value: r.batteryFloor,
                        options: [
                          for (final f in Reachability.floorChoices)
                            SettingsOption(f, Reachability.floorLabel(f)),
                        ],
                        onChanged: (f) =>
                            unawaited(r.configure(batteryFloor: f)),
                      ),
                    ],
                  ),
          ),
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
