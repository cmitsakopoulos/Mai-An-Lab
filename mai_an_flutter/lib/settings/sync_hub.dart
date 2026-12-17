import 'dart:async';
import 'dart:io';

import '../convert/transcoder.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        ActiveStream,
        DeviceRole,
        FormatProfile,
        KeepMode,
        parseDeviceKeepFormat;
import 'package:url_launcher/url_launcher.dart';

import '../core/notify.dart';
import '../data/library_repository.dart' show kFeaturesVersion;
import '../sync/app_update.dart';
import '../sync/app_update_view.dart';
import '../sync/backup_upload.dart';
import '../sync/companion_client.dart' show defaultCompanionPort;
import '../sync/dsp_offload.dart';
import '../sync/known_computers.dart';
import '../sync/link_cost.dart';
import '../sync/offload_library.dart';
import '../sync/p2p_link.dart' show P2pLib;
import '../sync/problem_reports.dart';
import '../sync/qr_scan_page.dart';
import '../sync/reachability.dart';
import '../sync/state_bundles.dart';
import '../stream/streamer.dart';
import '../sync/sync_manager.dart';
import '../library/free_up.dart';
import '../network/household_graph.dart';
import '../library/grey_actions.dart' show sizeLabel;
import '../library/library_dialogs.dart' show confirmDelete;
import '../ui/tokens.dart';
import 'settings_kit.dart';
import 'settings_page.dart';

/// ui/views/sync_hub.py, the Android view: Settings → Companion & Sync.
/// The connection card (the switch, its status, Find Mac / Test
/// Connection, Unpair, Manual IP and the last diagnosis), Transfers from
/// Mac, DSP Acoustic Offload, and Library State Backup.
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
  String _dspText = 'Checking library acoustic features...';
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
    _wasLive = _live;
    if (_live) unawaited(refreshDspStats());
  }

  @override
  void dispose() {
    m.removeListener(_changed);
    m.remote?.removeListener(_changed);
    m.offload?.removeListener(_offloadChanged);
    _netTimer?.cancel();
    _ip.dispose();
    super.dispose();
  }

  bool get _live => m.enabled && !m.isAsleep && m.isConnected;

  /// `_on_manager_state_changed`: connected, the pending count is asked for
  /// again (as Flet does on every state change).
  void _changed() {
    if (!mounted) return;
    setState(() {});
    // The count lives on the manager (pokes and every check keep it): the
    // Mac is asked here only when the link comes up, not on every change.
    if (_live && !_wasLive) {
      unawaited(refreshPending());
      unawaited(refreshDspStats());
    }
    _wasLive = _live;
  }

  void _snack(String text, {SyncIcon? icon, bool red = false}) =>
      m.host.snack(text, icon: icon, red: red);

  bool _openingPage = false;

  /// The household as the connected computer sees it (5.0 C2.3), for the
  /// client it came from; fetched when the screen shows a new connection.
  Map<String, Object?>? _net;
  Object? _netFor;
  bool _netLoading = false;

  Timer? _netTimer;

  Future<void> _loadNet({bool manual = false}) async {
    if (!mounted) return;
    final c = m.client;
    if (c == null || !m.isConnected || _netLoading) return;
    _netFor = c;
    _netLoading = true;
    if (manual) setState(() {});
    try {
      await m.refreshStreamCache(c);
      final n = await c.network();
      if (mounted && identical(m.client, c)) setState(() => _net = n);
    } catch (e) {
      if (mounted && identical(m.client, c)) _net = null;
      debugPrint('network: $e');
    } finally {
      if (mounted) {
        setState(() => _netLoading = false);
        if (m.isConnected) {
          _netTimer ??= Timer.periodic(const Duration(seconds: 5), (_) {
            if (TickerMode.valuesOf(context).enabled &&
                WidgetsBinding.instance.lifecycleState !=
                    AppLifecycleState.paused) {
              unawaited(_loadNet());
            }
          });
        }
      }
    }
  }

  /// "Server" or "Companion" (5.0 D2.1); a computer before 5.0 sends no
  /// role and is a Companion.
  static String _roleOf(Map<Object?, Object?> d) =>
      DeviceRole.parse(d['role']).label;

  static String _ms(Object? v) => v is num ? ' · ${v.round()} ms' : '';

  static String _amounts(Map<Object?, Object?> d) => [
    if (d['songs'] is num) '${d['songs']} songs',
    if (d['cache'] case final int bytes) _cacheLabel(bytes),
    if (d['free'] is num) '${sizeLabel((d['free'] as num).toInt())} free',
  ].join(' · ');

  static String _cacheLabel(int bytes) =>
      '${bytes < 1024 ? '$bytes B' : sizeLabel(bytes)} cached';

  /// Every device sharing the library (5.0 C2.3): the computer this phone
  /// is connected to, the others, and the phones.
  Widget? _networkSection() {
    if (!m.isConnected) {
      _netTimer?.cancel();
      _netTimer = null;
      _net = null;
      _netFor = null;
      return _householdSection();
    }
    if (!identical(_netFor, m.client)) {
      _net = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadNet());
    }
    final n = _net;
    if (n == null) return null;
    final me = (n['me'] as Map?) ?? const {};
    final computers = [
      for (final c in (n['computers'] as List?) ?? const [])
        if (c is Map) c,
    ];
    final phones = [
      for (final p in (n['phones'] as List?) ?? const [])
        if (p is Map) p,
    ];
    final self = m.client?.deviceName;
    bool isSelf(Map<Object?, Object?> p) =>
        p['self'] == null ? p['name'] == self : p['self'] == true;
    final streams = <String, ActiveStream>{
      for (final row in (n['streams'] as List?) ?? const [])
        if (row is Map<String, Object?> && row['id'] is String)
          row['id'] as String: ActiveStream.fromJson(row),
      for (final r in m.streamer?.activity.active() ?? const <ActiveStream>[])
        r.id: r,
    };
    String phoneLine(Map<Object?, Object?> p) {
      if (p['online'] == true) {
        final via = switch (p['via']) {
          'cable' => 'USB cable',
          'remote' => 'remote',
          _ => 'Wi-Fi',
        };
        return 'Online · $via${_ms(p['rtt'])}';
      }
      final seen = DateTime.tryParse('${p['seen'] ?? ''}');
      if (seen == null) return 'Offline';
      final days = DateTime.now().difference(seen).inDays;
      return 'Offline · seen ${days == 0
          ? 'today'
          : days == 1
          ? 'yesterday'
          : '$days days ago'}';
    }

    String? formatNote(Object? raw) => raw is String && raw.isNotEmpty
        ? 'Keeps ${parseDeviceKeepFormat(raw).shortLabel}'
        : null;

    Widget dotIcon(IconData i, bool on) =>
        SettingsIcon(i, color: on ? context.success : Tokens.dim);
    // 5.1 N6: the household as a graph, which takes the place of a row per
    // device (a tap on a device or a link says the rest).
    final graph = HouseholdModel.parse(n['graph']);
    return SettingsSection(
      header: 'Network',
      info:
          'Every device that shares your library, as the computer this phone '
          'is connected to sees it: how each is reached, what it holds and '
          'how far behind it is. Tap a device or a link for more. The delay '
          'is the time for one round trip. '
          "Remove a device on the computer's page, Network.",
      children: [
        SettingsTile(
          leading: dotIcon(Icons.computer_rounded, true),
          title: '${me['name'] ?? 'This computer'}',
          subtitle: [
            _roleOf(me),
            'Connected',
            ?formatNote(me['keep_format']),
            if (_amounts(me).isNotEmpty) _amounts(me),
          ].join(' · '),
          trailing: _netLoading
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : IconButton(
                  icon: const Icon(Icons.refresh_rounded, size: 20),
                  tooltip: 'Look again',
                  onPressed: () => _loadNet(manual: true),
                ),
        ),
        if (graph != null)
          HouseholdGraph(model: graph, selfName: self, useComputer: _useTap),
        if (graph == null)
          for (final c in computers)
            SettingsTile(
              leading: dotIcon(Icons.computer_rounded, c['online'] == true),
              title: '${c['name'] ?? 'Computer'}',
              onTap: _useTap(c['uid']),
              subtitle: c['error'] is String
                  ? 'Not reached: ${c['error']}'
                  : [
                          _roleOf(c),
                          c['online'] == true ? 'Online' : 'Not synced lately',
                          ?formatNote(c['keep_format']),
                          if (_amounts(c).isNotEmpty) _amounts(c),
                        ].join(' · ') +
                        _ms(c['rtt']),
            ),
        if (graph == null)
          for (final p in phones)
            SettingsTile(
              leading: dotIcon(Icons.smartphone_rounded, p['online'] == true),
              title:
                  '${p['name'] ?? 'Phone'}${isSelf(p) ? ' (this phone)' : ''}',
              subtitle: [
                phoneLine(p),
                ?formatNote(
                  isSelf(p) ? m.keepHere.format.wire : p['keep_format'],
                ),
                if ((isSelf(p) && m.streamer != null
                        ? m.client?.streamCacheBytes
                        : p['cache'])
                    case final int bytes)
                  _cacheLabel(bytes),
              ].join(' · '),
            ),
        for (final r in streams.values)
          SettingsTile(
            leading: const SettingsIcon(Icons.graphic_eq_rounded),
            title: r.song,
            subtitle: [
              'Streaming now',
              if (r.artist case final artist? when artist.isNotEmpty) artist,
              '${r.from} → ${r.to}',
              ?r.format,
              '${r.rate < 1024 ? '${r.rate} B' : sizeLabel(r.rate)}/s',
            ].join(' · '),
          ),
      ],
    );
  }

  /// The paired computer with catalogue id [uid], if this phone has a key
  /// for it.
  KnownComputer? _knownBy(Object? uid) {
    if (uid is! String || uid.isEmpty) return null;
    for (final k in m.known.all) {
      if (k.uid == uid) return k;
    }
    return null;
  }

  /// Moving to the computer [uid] names, when this phone is paired with it
  /// and isn't on it already.
  VoidCallback? _useTap(Object? uid) {
    final k = _knownBy(uid);
    if (k == null || (k.token == m.currentComputer?.token && m.isConnected)) {
      return null;
    }
    return () => unawaited(m.useComputer(k));
  }

  /// Not connected: the household as this phone's library knows it (5.0
  /// D2.2), each device as it last said it was.
  Widget? _householdSection() {
    final devices = m.household;
    if (devices.length < 2) return null;
    return SettingsSection(
      header: 'Network',
      info:
          'Every device that shares your library, as this phone last heard '
          'of them. Tap a computer this phone is paired with to use it.',
      children: [
        for (final d in devices)
          SettingsTile(
            leading: SettingsIcon(
              d.isPhone ? Icons.smartphone_rounded : Icons.computer_rounded,
              color: Tokens.dim,
            ),
            title: d.name.isEmpty ? (d.isPhone ? 'Phone' : 'Computer') : d.name,
            subtitle: [
              d.role.label,
              if (d.seen case final t?) 'Last heard of ${_when(t)}',
            ].join(' · '),
            onTap: d.isPhone ? null : _useTap(d.uid),
          ),
      ],
    );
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

  String get _transfersText {
    if (!m.isConnected) {
      return 'Connect to the computer to check pending transfers.';
    }
    final n = m.pendingFromMac;
    return n == 0
        ? 'No transfers waiting from the computer.'
        : '$n track${n != 1 ? 's' : ''} ready to download from the computer.';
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
          ? 'All tracks analyzed. Similarity walks and auto-play are ready.'
          : '$missing track${missing != 1 ? 's' : ''} require acoustic '
                'analysis.';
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

  /// `_do_upload_bundle` ([BackupUpload]). A second tap while one runs
  /// (here or started from the Mac) does nothing.
  Future<void> uploadBundle() async {
    final bundles = widget.bundles;
    if (bundles == null || BackupUpload.running) return;
    try {
      // The upload's notification says where it went, or why it failed.
      await BackupUpload.run(manager: m, bundles: bundles);
    } on BackupRefused catch (e) {
      if (!e.busy) notify('Backup', e.message, kind: NoticeKind.problem);
    } catch (_) {
      // Said by the upload's notification.
    }
  }

  void _showDiagnosis(String text, {bool ok = false}) => setState(() {
    _diag = text;
    _diagOk = ok;
  });

  bool get _found => m.isConnected || m.pinPromptOpen;

  /// `_do_find`.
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
    final enabled = m.enabled;
    final asleep = m.isAsleep;
    final connected = m.isConnected;

    Color dot = Tokens.dim;
    var status = 'Off · turn on Companion Sync to reach your computer';
    var linked = false;
    if (enabled && asleep) {
      status = 'Paused after 15 min idle · tap Find computer to resume';
    } else if (!enabled) {
      // Off
    } else if (connected) {
      linked = true;
      dot = context.success;
      final s = m.discoveredServer;
      final name = '${s?['name'] ?? 'Mai An Companion'}';
      final ip = '${s?['ip'] ?? ''}';
      final via = m.viaRemote()
          ? 'remote, ${m.remote?.pathLabel ?? 'connecting'}'
          : (ip == '127.0.0.1' || ip == '::1')
          ? 'USB'
          : ip;
      final os = m.computerOs;
      final server = m.computerRole == DeviceRole.server;
      status =
          'Connected · $name${server ? ', the server' : ''}'
          '${os == null ? '' : ', $os'} ($via)';
      if (m.linkProblem case final p?) {
        dot = context.warning;
        status = 'Paired with $name, not syncing: $p';
      }
      final macFv = s?['features_version'];
      if (macFv != null && macFv != 0 && macFv != kFeaturesVersion) {
        status +=
            ' · Companion is on analysis v$macFv, this phone '
            'v$kFeaturesVersion: update both';
      }
    } else if (m.isSearching) {
      // What was actually tried and what each path said, not a bare
      // "Searching": the last round's findings, or the path being tried
      // before the first round is over.
      dot = context.warning;
      final err = m.lastError;
      final now =
          m.searchDetail ??
          (m.trying != null
              ? 'Trying ${m.trying}…'
              : 'Looking for your computer…');
      status = err.isNotEmpty ? '$err · $now' : now;
    } else {
      status = 'Not connected · looks for your computer when Mai An is open';
    }

    final findLabel = _finding
        ? 'Searching…'
        : (connected ? 'Test Connection' : 'Find computer');
    final spinner = SizedBox(
      width: 18,
      height: 18,
      child: CircularProgressIndicator(strokeWidth: 2, color: accent),
    );

    final connection = SettingsSection(
      header: 'Connection',
      info: Platform.isIOS
          ? 'Connect over Wi-Fi, or enable Personal Hotspot over USB and enter the Mac’s iPhone USB address under Manual IP Connection.'
          : 'Automatically discovers your Mai An Companion over Wi-Fi, hotspot, '
                'or USB to sync tracks and offload acoustic analysis. Pauses after '
                '15 minutes without use to save battery.',
      children: [
        SettingsAnchor(
          id: 'companion.sync',
          child: SettingsTile.toggle(
            switchKey: const ValueKey('sync-switch'),
            leading: const SettingsIcon(Icons.phonelink_setup_rounded),
            title: 'Companion Sync',
            value: enabled,
            onChanged: _toggle,
          ),
        ),
        SettingsCustomTile(
          child: Row(
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
              const SizedBox(width: 10),
              Expanded(child: Text(status, style: SettingsStyle.value)),
            ],
          ),
        ),
        ?_awayTile(),
        if (widget.openSoulseekLab != null)
          SettingsTile(
            leading: const SettingsIcon(Icons.library_music),
            title: 'Soulseek via Companion',
            onTap: widget.openSoulseekLab,
          ),
        SettingsTile(
          leading: const SettingsIcon(Icons.radar_rounded),
          title: findLabel,
          titleColor: accent,
          trailing: _finding ? spinner : null,
          onTap: _finding ? null : _find,
        ),
        if (m.remote?.lib case final lib?)
          SettingsTile(
            leading: const SettingsIcon(Icons.qr_code_scanner_rounded),
            title: 'Scan QR code',
            subtitle:
                "Pair with the code on your computer's page, from anywhere",
            titleColor: accent,
            onTap: _finding ? null : () => _scanQr(lib),
          ),
        if (linked)
          SettingsTile(
            leading: const SettingsIcon(Icons.open_in_browser_rounded),
            title: "Open the computer's page",
            subtitle: 'In this phone\'s browser, signed in',
            titleColor: accent,
            trailing: _openingPage ? spinner : null,
            onTap: _openingPage ? null : _openPage,
          ),
        if (linked)
          SettingsTile.action(
            leading: SettingsIcon(
              Icons.link_off_rounded,
              color: context.danger,
            ),
            title: 'Unpair Device',
            destructive: true,
            onTap: _confirmUnpair,
          ),
        SettingsAnchor(
          id: 'companion.manual_ip',
          child: SettingsTile(
            leading: const SettingsIcon(Icons.router_rounded),
            title: _manual ? 'Hide Manual IP' : 'Manual IP Connection…',
            titleColor: accent,
            trailing: AnimatedRotation(
              turns: _manual ? 0.25 : 0,
              duration: Tokens.motionFast,
              child: Icon(
                Icons.chevron_right_rounded,
                color: Tokens.dim.withValues(alpha: 0.6),
                size: 20,
              ),
            ),
            onTap: () => setState(() => _manual = !_manual),
          ),
        ),
        if (_manual) ...[
          SettingsCustomTile(
            child: ModernTextField(
              fieldKey: const ValueKey('manual-ip'),
              label: "Computer's IP address",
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
        ],
        if (_diag.isNotEmpty)
          SettingsCustomTile(
            child: SelectableText(
              _diag,
              style: SettingsStyle.subtitle.copyWith(
                color: _diagOk ? context.success : Tokens.dim,
              ),
            ),
          ),
      ],
    );

    final transfers = SettingsSection(
      header: 'Transfers from the computer',
      info:
          'To send the other way, long-press a track or album and choose '
          'Send to your computer.',
      children: [
        SettingsTile.action(
          leading: SettingsIcon(
            Icons.download_for_offline_rounded,
            color: context.success,
          ),
          title: m.pendingFromMac > 0
              ? 'Download (${m.pendingFromMac}) from the computer'
              : 'Download from the computer',
          subtitle: m.heldForHome > 0
              ? '${m.heldForHome} track${m.heldForHome != 1 ? 's' : ''} '
                    'waiting for your home network or USB.'
              : _transfersText,
          // With nothing known to wait, a tap asks the Mac again (it used
          // to be a separate Check Pending row).
          onTap: linked ? _downloadTransfers : null,
        ),
        SettingsAnchor(
          id: 'companion.ask',
          child: SettingsTile.toggle(
            switchKey: const ValueKey('ask-switch'),
            title: 'Ask before downloading',
            subtitle:
                'Off: tracks sent from the computer download on their own',
            value: m.askBeforeDownload,
            onChanged: (v) => unawaited(m.setAskBeforeDownload(v)),
          ),
        ),
        SettingsAnchor(
          id: 'companion.heavy',
          child: SettingsPickerTile<HeavyAway>(
            leading: const SettingsIcon(Icons.network_check_rounded),
            title: 'Heavy jobs away from home',
            info:
                'Away from home the remote link may run through a relay '
                '(slower) or over mobile data. Tracks, app updates, Send to '
                'the computer and analysis on the computer move a lot of data.\n\n'
                'Ask each time: they say how much and wait for your OK. '
                'Tracks the computer sends are offered instead of downloaded.\n\n'
                'Always: they go ahead.\n\n'
                'Only on home network or USB: tracks the computer sends and '
                'automatic analysis wait until the phone is home. What you '
                'start yourself still asks.\n\n'
                'At home, over USB, or on a direct path over Wi-Fi, nothing '
                'is asked.',
            value: m.heavyAway,
            options: [
              for (final h in HeavyAway.values) SettingsOption(h, h.label),
            ],
            onChanged: (h) => unawaited(m.setHeavyAway(h)),
          ),
        ),
      ],
    );

    final offload = SettingsAnchor(
      id: 'companion.offload',
      child: SettingsSection(
        header: 'DSP Acoustic Offload',
        info:
            'Offload acoustic feature extraction (BPM, timbre, key) to your '
            'computer for high-speed batch processing.',
        children: [
          SettingsTile.action(
            key: const ValueKey('offload'),
            leading: SettingsIcon(Icons.bolt_rounded, color: context.warning),
            title: 'Offload to computer',
            subtitle: _dspText,
            // Never while one runs (a second would race it), nor once the
            // count says every track is analysed.
            onTap: linked && !_offloading && _missing != 0
                ? startOffload
                : null,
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
                      backgroundColor: Tokens.surface2,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(_offload?.detail ?? '', style: SettingsStyle.subtitle),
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

    final backup = SettingsAnchor(
      id: 'companion.backup',
      child: SettingsSection(
        header: 'Library State Backup',
        info:
            'Back up your library database, playback history, and similarity '
            'graph to your computer.',
        children: [
          SettingsTile.action(
            leading: const SettingsIcon(Icons.cloud_upload_rounded),
            title: 'Send Backup to computer',
            onTap: linked ? uploadBundle : null,
          ),
        ],
      ),
    );

    final updater = m.updater;
    final appUpdate = updater == null
        ? null
        : ListenableBuilder(
            listenable: Listenable.merge([updater, ?updater.engine]),
            builder: (context, _) {
              final u = updater;
              final hot =
                  u.state != AppUpdateState.none &&
                  u.state != AppUpdateState.upToDate;
              // The engine on its own card when the app's doesn't carry it.
              final e = u.engine;
              final engineHot =
                  e != null &&
                  !u.chaining &&
                  engineAlongText(u) == null &&
                  e.state != AppUpdateState.none &&
                  e.state != AppUpdateState.upToDate;
              return SettingsAnchor(
                id: 'companion.updates',
                child: SettingsSection(
                  header: 'App Updates',
                  info:
                      'Builds you make on your computer (flutter build apk, or an '
                      'APK dropped on the Companion page) install from here, '
                      'and so do releases from GitHub. Each update says '
                      'where it comes from.',
                  headerTrailing: hot
                      ? Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primary,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: Text(
                            u.offerLabel,
                            style: const TextStyle(
                              color: Tokens.bg,
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        )
                      : null,
                  children: [
                    if (!linked && !hot)
                      SettingsTile(
                        leading: const SettingsIcon(
                          Icons.system_update_rounded,
                          color: Tokens.dim,
                        ),
                        title:
                            'This phone runs '
                            '${u.build?.label ?? 'an unknown build'}',
                      )
                    else
                      SettingsCustomTile(child: AppUpdatePanel(updater: u)),
                    if (engineHot)
                      SettingsCustomTile(child: AppUpdatePanel(updater: e)),
                  ],
                ),
              );
            },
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
                      leading: const SettingsIcon(
                        Icons.bug_report_rounded,
                        color: Tokens.dim,
                      ),
                      title: 'Report a Problem',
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
        ?_networkSection(),
        ?_computersSection(),
        ?reachable,
        ?appUpdate,
        transfers,
        ?_keepSection(),
        ?_streamSection(),
        if (widget.library != null) offload,
        if (widget.bundles != null) backup,
        ?problems,
      ],
    );
  }

  /// How your library works (5.0 D.3): what this phone keeps of it.
  Widget? _keepSection() {
    if (m.known.all.isEmpty && !m.isConnected) return null;
    final mode = m.keepHere.mode;
    final format = m.keepHere.format;
    final kept = m.keepHere.keep.length;
    Widget choice(KeepMode k, IconData icon, String title, String line) =>
        SettingsTile(
          leading: SettingsIcon(
            k == mode ? Icons.radio_button_checked : Icons.radio_button_off,
            color: k == mode ? null : Tokens.dim,
          ),
          title: title,
          subtitle: line,
          onTap: k == mode
              ? null
              : () async {
                  await m.keepHere.setMode(k);
                  if (mounted) setState(() {});
                  unawaited(m.fillKeep());
                },
        );
    return SettingsSection(
      header: 'How your library works',
      info:
          'Every device sees every song; this is which files this phone '
          'keeps. Songs come from the computer, on Wi-Fi or the cable only, '
          'never over mobile data or the remote link. Each device chooses '
          'for itself: for a server that holds everything, choose Everything '
          "on the server's page and What I mark here.",
      children: [
        choice(
          KeepMode.own,
          Icons.phone_android_rounded,
          'What I put here',
          'Nothing comes on its own. Download grey songs when you want them.',
        ),
        choice(
          KeepMode.picked,
          Icons.push_pin_rounded,
          'What I mark',
          kept == 0
              ? 'Songs you mark Keep on this phone come on their own. None yet.'
              : '$kept song${kept == 1 ? '' : 's'} marked: they come on '
                    'their own.',
        ),
        choice(
          KeepMode.all,
          Icons.library_music_rounded,
          'Everything',
          'Every song in the library comes to this phone.',
        ),
        SettingsPickerTile<FormatProfile>(
          leading: const SettingsIcon(Icons.high_quality_rounded),
          title: 'Keep files here as',
          subtitle:
              '${format.shortLabel} · ${Platform.isIOS ? TranscodeCapabilities.forPlatform().deviceOptionSubtitle(format) : format.subtitle}',
          value: format,
          options: [
            for (final f in FormatProfile.deviceFormats)
              SettingsOption(
                f,
                f.shortLabel,
                subtitle: Platform.isIOS
                    ? TranscodeCapabilities.forPlatform().deviceOptionSubtitle(
                        f,
                      )
                    : f.subtitle,
              ),
          ],
          onChanged: (f) async {
            await m.setKeepFormat(f);
            if (mounted) setState(() {});
          },
        ),
        if (widget.freeUp case final lib?)
          SettingsTile(
            leading: const SettingsIcon(Icons.cleaning_services_rounded),
            title: 'Free up space',
            subtitle: mode == KeepMode.all
                ? 'Not while this phone keeps everything: what went would '
                      'come back.'
                : 'Removes music another device holds the very same file '
                      'of, the longest unplayed first.',
            onTap: mode == KeepMode.all
                ? null
                : () => freeUpSpace(
                    context,
                    lib,
                    keep: m.keepHere.keep,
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
      builder: (context, _) => SettingsSection(
        header: 'Streaming',
        info:
            'A song this phone hasn\'t got can play from the computer that '
            'has it: tap a grey song, then Play. It plays as it arrives, the '
            'best copy on Wi-Fi and the smallest on mobile data, and is kept '
            'here so the next play needs no network. Over the remote link it '
            'says what it costs first, as other heavy jobs do. A song kept '
            'whole plays even when streaming is off.',
        children: [
          SettingsPickerTile<StreamMode>(
            leading: const SettingsIcon(Icons.podcasts_rounded),
            title: 'Stream songs',
            subtitle: st.mode.line,
            value: st.mode,
            options: [
              for (final x in StreamMode.values)
                SettingsOption(x, x.label, subtitle: x.line),
            ],
            onChanged: (x) => unawaited(st.setMode(x)),
          ),
          SettingsPickerTile<int>(
            leading: const SettingsIcon(Icons.sd_storage_rounded),
            title: 'Keep at most',
            subtitle: 'What played longest ago goes first',
            value: st.limit,
            options: [
              for (final b in streamCacheLimits)
                SettingsOption(b, sizeLabel(b)),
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
      ),
    );
  }

  /// The computers this phone is paired with (5.0 C.4), when there are
  /// several: which is in use, moving to another, forgetting one.
  Widget? _computersSection() {
    final all = m.known.all;
    if (all.length < 2) return null;
    final current = m.currentComputer?.token;
    return SettingsSection(
      header: 'Computers',
      info:
          'Every computer this phone is paired with. They share one library, '
          'so any of them will do: the phone goes to the server when it '
          'reaches it, else to the one it used last. Pin one to always use '
          'it when it answers. Pair another with Manual IP or Scan QR code.',
      children: [
        for (final k in all)
          SettingsTile(
            leading: SettingsIcon(
              k.token == current
                  ? Icons.check_circle_rounded
                  : Icons.computer_rounded,
            ),
            title: k.name.isEmpty ? 'Mai An Companion' : k.name,
            subtitle: _computerLine(k, k.token == current),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: Icon(
                    k.token == m.pinnedToken
                        ? Icons.push_pin_rounded
                        : Icons.push_pin_outlined,
                    size: 20,
                  ),
                  color: k.token == m.pinnedToken
                      ? Theme.of(context).colorScheme.primary
                      : null,
                  tooltip: k.token == m.pinnedToken
                      ? 'Stop always using it'
                      : 'Always use this one',
                  onPressed: () => unawaited(
                    m.pinComputer(k.token == m.pinnedToken ? null : k),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.delete_outline_rounded, size: 20),
                  color: context.danger,
                  tooltip: 'Forget this computer',
                  onPressed: () => _confirmForget(k),
                ),
              ],
            ),
            onTap: k.token == current && m.isConnected
                ? null
                : () => unawaited(m.useComputer(k)),
          ),
      ],
    );
  }

  String _computerLine(KnownComputer k, bool inUse) {
    final where = [
      if (k.isServer) ' · the server',
      if (k.token == m.pinnedToken) ' · always used',
      if (k.host.isNotEmpty) ' · ${k.host}',
    ].join();
    if (inUse) {
      return (m.isConnected ? 'In use' : 'Chosen, not reached yet') + where;
    }
    if (k.last == 0) return 'Tap to use it$where';
    final d = DateTime.fromMillisecondsSinceEpoch(k.last);
    final days = DateTime.now().difference(d).inDays;
    final when = days == 0
        ? 'today'
        : days == 1
        ? 'yesterday'
        : '$days days ago';
    return 'Last used $when · tap to use it$where';
  }

  Future<void> _confirmForget(KnownComputer k) async {
    final ok = await confirmDelete(
      context,
      title: 'Forget ${k.name.isEmpty ? 'this computer' : k.name}?',
      message:
          'This phone stops using it. Pairing again needs the PIN shown on '
          'that computer. The others stay paired.',
      confirmLabel: 'Forget',
    );
    if (ok && mounted) unawaited(m.forgetComputer(k));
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
        padding: const EdgeInsets.only(left: 20),
        child: Text(lines.join('\n'), style: SettingsStyle.subtitle),
      ),
    );
  }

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
        header: 'Stay reachable',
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
          // Its limits only matter once it can run.
          if (can || r.on) ...[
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
              sheetTitle: 'Turn off when the battery falls',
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

  Future<void> _confirmUnpair() async {
    final ok = await confirmDelete(
      context,
      title: 'Unpair this phone?',
      message:
          'The computer forgets this phone. Pairing again needs the PIN shown on '
          'the computer.',
      confirmLabel: 'Unpair',
    );
    if (ok && mounted) unawaited(m.unpair());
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
            foregroundColor: Tokens.bg,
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
