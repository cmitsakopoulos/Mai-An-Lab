import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show ActiveStream, DeviceRole, parseDeviceKeepFormat, staleGraph;

import '../library/grey_actions.dart' show sizeLabel;
import '../settings/settings_kit.dart';
import '../sync/known_computers.dart';
import '../sync/sync_manager.dart';
import '../ui/tokens.dart';
import 'household_graph.dart';

/// The household's network on the Hub (5.3; was the Network card in
/// Settings → Companion & Sync): the animated graph of every device that
/// shares the library, as the computer this phone is connected to sees
/// it, and what streams between them now. Not connected: each device as
/// this phone last heard of it. Nothing when there is nothing to draw.
class HubNetwork extends StatefulWidget {
  const HubNetwork({super.key, required this.manager, this.onOpenDevices});

  final CompanionSyncManager manager;

  /// Hub → Devices & Sync, from the card's header.
  final VoidCallback? onOpenDevices;

  @override
  State<HubNetwork> createState() => _HubNetworkState();
}

class _HubNetworkState extends State<HubNetwork> {
  CompanionSyncManager get m => widget.manager;

  /// The household as the connected computer sees it (5.0 C2.3), for the
  /// client it came from; fetched when a new connection shows.
  Map<String, Object?>? _net;
  Object? _netFor;
  String? _selfUid;
  int _revision = 0;
  bool _netLoading = false;
  Timer? _netTimer;

  /// The remembered graph as it stood when the link went, made once per
  /// memory (so a rebuild plays no cue).
  Map<String, Object?>? _stale;
  Object? _staleFor;

  @override
  void initState() {
    super.initState();
    m.addListener(_changed);
  }

  @override
  void didUpdateWidget(HubNetwork old) {
    super.didUpdateWidget(old);
    if (!identical(old.manager, widget.manager)) {
      old.manager.removeListener(_changed);
      widget.manager.addListener(_changed);
    }
  }

  @override
  void dispose() {
    m.removeListener(_changed);
    _netTimer?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _loadNet({bool manual = false}) async {
    if (!mounted) return;
    final c = m.client;
    if (c == null || !m.isConnected || _netLoading) return;
    _netFor = c;
    _netLoading = true;
    final revision = _revision;
    if (manual) setState(() {});
    try {
      await m.refreshStreamCache(c);
      final n = await c.network();
      final self = n?['can_hide'] == true
          ? _selfUid ?? await m.librarySync?.deviceUid()
          : null;
      if (mounted && identical(m.client, c) && revision == _revision) {
        _selfUid = self;
        if (n != null) m.graphMemory.remember(n, self: c.deviceName);
        setState(() => _net = n);
      }
    } catch (e) {
      if (mounted && identical(m.client, c) && revision == _revision) {
        _net = null;
      }
      debugPrint('network: $e');
    } finally {
      if (mounted) {
        setState(() => _netLoading = false);
        if (m.isConnected) {
          _netTimer ??= Timer.periodic(const Duration(seconds: 5), (_) {
            if (mounted &&
                TickerMode.valuesOf(context).enabled &&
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

  String _when(DateTime t) {
    final now = DateTime.now();
    final time = TimeOfDay.fromDateTime(t).format(context);
    if (t.year == now.year && t.month == now.month && t.day == now.day) {
      return 'at $time';
    }
    final day = MaterialLocalizations.of(context).formatShortMonthDay(t);
    return 'on $day, $time';
  }

  /// When the graph shown was last true, as a chip.
  Widget _asOf(DateTime t) => Container(
    margin: const EdgeInsets.symmetric(horizontal: 6),
    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
    decoration: BoxDecoration(
      color: context.tones.dim.withValues(alpha: 0.14),
      borderRadius: BorderRadius.circular(99),
    ),
    child: Text(
      'as of ${_when(t)}',
      style: TextStyle(fontSize: 11.5, color: context.tones.dim),
    ),
  );

  Widget _framed(Widget section) => Padding(
    padding: EdgeInsets.fromLTRB(
      Tokens.pagePad(context),
      12,
      Tokens.pagePad(context),
      4,
    ),
    child: section,
  );

  Widget? get _open => widget.onOpenDevices == null
      ? null
      : IconButton(
          icon: const Icon(Icons.chevron_right_rounded, size: 22),
          tooltip: 'Devices & Sync',
          onPressed: widget.onOpenDevices,
        );

  @override
  Widget build(BuildContext context) {
    if (!m.isConnected) {
      _netTimer?.cancel();
      _netTimer = null;
      _net = null;
      _netFor = null;
      _selfUid = null;
      // The graph as it was when the link went, dimmed (5.3 hub polish);
      // the list of devices only when no graph was ever seen.
      final mem = m.graphMemory;
      if (mem.net case final last? when last['graph'] is Map) {
        return _framed(_networkSection(last, staleAt: mem.at, self: mem.self));
      }
      final section = _householdSection();
      return section == null ? const SizedBox.shrink() : _framed(section);
    }
    if (!identical(_netFor, m.client)) {
      _net = null;
      _selfUid = null;
      _netFor = m.client;
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadNet());
    }
    // Drawn at once from memory while the first answer comes.
    final n = _net ?? m.graphMemory.net;
    if (n == null) return const SizedBox.shrink();
    return _framed(_networkSection(n));
  }

  /// Every device sharing the library (5.0 C2.3): the computer this phone
  /// is connected to, the others, and the phones.
  Widget _networkSection(
    Map<String, Object?> n, {
    DateTime? staleAt,
    String? self,
  }) {
    final stale = staleAt != null;
    final me = (n['me'] as Map?) ?? const {};
    final computers = [
      for (final c in (n['computers'] as List?) ?? const [])
        if (c is Map) c,
    ];
    final phones = [
      for (final p in (n['phones'] as List?) ?? const [])
        if (p is Map) p,
    ];
    self = stale ? (self ?? m.client?.deviceName) : m.client?.deviceName;
    final wired = !stale && m.wiredIPhoneLan;
    bool isSelf(Map<Object?, Object?> p) =>
        p['self'] == null ? p['name'] == self : p['self'] == true;
    final streams = stale
        ? const <String, ActiveStream>{}
        : <String, ActiveStream>{
            for (final row in (n['streams'] as List?) ?? const [])
              if (row is Map<String, Object?> && row['id'] is String)
                row['id'] as String: ActiveStream.fromJson(row),
            for (final r
                in m.streamer?.activity.active() ?? const <ActiveStream>[])
              r.id: r,
          };
    String phoneLine(Map<Object?, Object?> p) {
      if (p['online'] == true) {
        final via = switch (p['via']) {
          'cable' => 'USB cable',
          'remote' => 'remote',
          _ => wired && isSelf(p) ? 'Wired' : 'Wi-Fi',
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
        SettingsIcon(i, color: on ? context.success : context.tones.dim);
    // 5.1 N6: the household as a graph, which takes the place of a row per
    // device (a tap on a device or a link says the rest).
    var graphJson = n['graph'];
    if (stale && graphJson is Map) {
      if (!identical(_staleFor, graphJson)) {
        _staleFor = graphJson;
        _stale = staleGraph(
          graphJson.cast<String, Object?>(),
          selfName: self,
          at: staleAt,
        );
      }
      graphJson = _stale;
    }
    final graph = HouseholdModel.parse(
      graphJson,
      wiredPhone: wired ? self : null,
    );
    final client = m.client;
    final uid = _selfUid;
    // Never act on graph memory, including while the first poll is pending.
    final live = !stale && identical(n, _net) && n['can_hide'] == true;
    Future<void> hide(GNode node) async {
      if (!mounted || client == null || graph == null || uid == null) return;
      try {
        final current = await m.librarySync?.deviceUid();
        if (!mounted) return;
        if (!m.isConnected ||
            !identical(client, m.client) ||
            current != uid ||
            current == node.uid ||
            _net?['graph'] is! Map ||
            (_net!['graph'] as Map)['here'] != graph.here) {
          throw StateError('The connection changed');
        }
        final updated = await client.hideHubPhone(
          here: graph.here,
          self: uid,
          uid: node.uid,
          name: node.name,
          songs: node.songs,
          seen: node.hideSeen!,
        );
        if (!mounted || !identical(client, m.client)) return;
        _revision++; // Ignore a poll that started before the change.
        final next = {...?_net, 'graph': updated};
        m.graphMemory.remember(next, self: client.deviceName);
        setState(() => _net = next);
      } catch (_) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not confirm the change. Check the Hub again.'),
          ),
        );
        unawaited(_loadNet());
      }
    }

    return SettingsSection(
      header: 'Network',
      headerTrailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (stale)
            _asOf(staleAt)
          else if (_netLoading)
            const Padding(
              padding: EdgeInsets.all(12),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          else
            IconButton(
              icon: const Icon(Icons.refresh_rounded, size: 20),
              tooltip: 'Look again',
              onPressed: () => _loadNet(manual: true),
            ),
          ?_open,
        ],
      ),
      info: stale
          ? 'As the computer last saw it. It comes alive again when this '
                'phone links.'
          : 'How each device is reached and what it holds. Tap a device or '
                'a link for more.',
      children: [
        if (graph == null)
          SettingsTile(
            leading: dotIcon(Icons.computer_rounded, true),
            title: '${me['name'] ?? 'This computer'}',
            subtitle: [
              _roleOf(me),
              if (stale)
                'Not connected · as of ${_when(staleAt)}'
              else
                'Connected',
              ?formatNote(me['keep_format']),
              if (_amounts(me).isNotEmpty) _amounts(me),
            ].join(' · '),
            onTap: widget.onOpenDevices,
          ),
        if (graph != null)
          HouseholdGraph(
            model: graph,
            selfName: self,
            selfUid: live ? uid : null,
            onHide: live ? hide : null,
            useComputer: _useTap,
            stale: stale,
            initialLens: m.graphMemory.lens,
            onLens: (l) => m.graphMemory.lens = l,
            syncing: m.librarySync?.busy,
          ),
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

  /// Not connected: the household as this phone's library knows it (5.0
  /// D2.2), each device as it last said it was.
  Widget? _householdSection() {
    final devices = m.household;
    if (devices.length < 2) return null;
    return SettingsSection(
      header: 'Network',
      headerTrailing: _open,
      info:
          'Every device that shares your library, as this phone last heard '
          'of them. Tap a computer this phone is paired with to use it.',
      children: [
        for (final d in devices)
          SettingsTile(
            leading: SettingsIcon(
              d.isPhone ? Icons.smartphone_rounded : Icons.computer_rounded,
              color: context.tones.dim,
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
}
