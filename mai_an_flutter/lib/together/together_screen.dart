import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderProxyBox;
import 'package:mai_an_core/catalogue.dart' show ActiveStream;
import 'package:mai_an_core/friends.dart' show FriendActionRefused;
import 'package:mai_an_core/hub_lines.dart';

import '../assistant/assistant_controller.dart';
import '../assistant/assistant_screen.dart';
import '../core/notify.dart';
import '../library/grey_actions.dart' show sizeLabel;
import '../network/household_graph.dart' show GraphLens;
import '../network/hub_network.dart';
import '../network/hub_stage.dart' show HubDisc;
import '../settings/friends_page.dart' show FriendsGroup, friendAddItems;
import '../settings/settings_search.dart' show SettingsPage;
import '../sync/friends_phone.dart';
import '../sync/sync_manager.dart';
import '../ui/page_header.dart';
import '../ui/anchored_menu.dart';
import '../ui/frost.dart' show ShellInsets, showFrostedSheet;
import '../ui/app_switch.dart';
import '../ui/sliding_segmented.dart';
import '../ui/swift_route.dart';
import '../ui/tokens.dart';
import 'chat_page.dart';
import 'friends_orbit.dart';
import 'hub_activity.dart';
import 'listening.dart';
import 'sync_pill.dart';

/// What the Hub's stage shows: the household's devices and how they are
/// linked, what each of them holds, or the friends.
enum HubView {
  devices('Devices', Icons.hub_rounded, 'links'),
  music('Music', Icons.library_music_rounded, 'music'),
  friends('Friends', Icons.people_alt_rounded, 'friends');

  const HubView(this.label, this.icon, this.pref);
  final String label;
  final IconData icon;

  /// The name it is remembered by; the first two were the graph's lenses.
  final String pref;

  static HubView parse(String? pref) =>
      values.where((v) => v.pref == pref).firstOrNull ?? devices;
}

/// The Hub tab (docs/HUB_REDESIGN.md; was Together): the network fills the
/// page, your devices or your friends around you, with what goes on right
/// now and the ways into Messages, Friends, Party and the link to the
/// Companion under it.
class TogetherScreen extends StatefulWidget {
  const TogetherScreen({
    super.key,
    this.friends,
    this.sync,
    this.assistant,
    this.onOpenSettings,
    this.onOpenPage,
  });

  final PhoneFriends? friends;
  final CompanionSyncManager? sync;

  /// Jarvis, shown as a pinned chat; null hides it.
  final AssistantController? assistant;
  final void Function([SettingsPage?])? onOpenSettings;

  /// Opens a Hub page: Friends, Party, or Devices & Sync.
  final void Function(SettingsPage)? onOpenPage;

  @override
  State<TogetherScreen> createState() => TogetherScreenState();
}

class TogetherScreenState extends State<TogetherScreen>
    with SingleTickerProviderStateMixin {
  final _network = GlobalKey<HubNetworkState>();
  final _sync = GlobalKey<SyncPillState>();
  final _streams = ValueNotifier<List<ActiveStream>>(const []);

  /// The devices fold into the middle while the friends open out of it;
  /// back the other way. They overlap, so it is one move, not two. The
  /// middle never moves.
  late final _fold =
      AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 800),
      )..addStatusListener((s) {
        if (!s.isAnimating && mounted && _opened) setState(() {});
      });
  static const _folded = 0.5, _opens = 0.3;
  late final _devicesShow = ReverseAnimation(
    CurvedAnimation(parent: _fold, curve: const Interval(0, _folded)),
  );
  late final _friendsShow = CurvedAnimation(
    parent: _fold,
    curve: const Interval(_opens, 1),
  );
  HubView? _picked;

  /// How the devices looked last: they fold away as they were.
  HubView _last = HubView.devices;

  /// The view on screen: the last one picked, of those there are.
  HubView get _view {
    if (widget.sync == null) return HubView.friends;
    final v = _picked ??= HubView.parse(widget.sync!.graphMemory.lens);
    return v == HubView.friends && f == null ? HubView.devices : v;
  }

  void _pick(HubView v) {
    if (v == _view) return;
    setState(() {
      if (_view != HubView.friends) _last = _view;
      _picked = v;
    });
    widget.sync?.graphMemory.lens = v.pref;
    _turn();
  }

  void _turn() {
    final to = _view == HubView.friends ? 1.0 : 0.0;
    if (MediaQuery.disableAnimationsOf(context)) {
      _fold.value = to;
    } else {
      unawaited(_fold.animateTo(to));
    }
  }

  bool _opened = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_opened) return;
    // The view it opens on comes out of the middle; the other is away.
    _fold.value = _view == HubView.friends ? _opens : _folded;
    _turn();
    _opened = true;
  }

  PhoneFriends? get f => widget.friends;
  List<Map<String, Object?>> _chats = const [];

  /// Bumped when [_chats] changes: the Messages page listens to it.
  final _chatsRev = ValueNotifier<int>(0);
  bool _busy = false;
  String? _sig;

  @override
  void initState() {
    super.initState();
    f?.addListener(_changed);
    if (f case final f?) unawaited(f.tick());
    unawaited(_loadChats());
  }

  @override
  void didUpdateWidget(TogetherScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.friends != widget.friends) {
      oldWidget.friends?.removeListener(_changed);
      widget.friends?.addListener(_changed);
      unawaited(_loadChats());
    }
  }

  @override
  void dispose() {
    f?.removeListener(_changed);
    _chatsRev.dispose();
    _fold.dispose();
    _streams.dispose();
    super.dispose();
  }

  void _changed() => unawaited(_loadChats());

  Future<void> _loadChats() async {
    final f = this.f;
    if (f == null ||
        f.state['available'] == false ||
        f.state['starting'] == true) {
      return;
    }
    try {
      final r = await f.act('chats');
      final list = [
        for (final x in (r['chats'] as List?) ?? const [])
          if (x is Map) x.cast<String, Object?>(),
      ];
      final sig = list
          .map(
            (x) =>
                '${x['identity']}${x['at']}${x['unread']}${x['state']}'
                '${x['last_state']}',
          )
          .join();
      if (mounted && sig != _sig) {
        setState(() {
          _chats = list;
          _sig = sig;
        });
        _chatsRev.value++;
      }
    } catch (_) {}
  }

  Future<Map<String, Object?>?> _act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    final f = this.f;
    if (f == null || _busy) return null;
    setState(() => _busy = true);
    try {
      return await f.act(action, body);
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
      return null;
    } catch (e) {
      notify('Friends', '$e', kind: NoticeKind.problem);
      return null;
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _settings([SettingsPage? page]) => widget.onOpenSettings?.call(page);

  void _page(SettingsPage page) => widget.onOpenPage?.call(page);

  final _addKey = GlobalKey();

  /// The + : the same three ways as the Friends page's "Add a friend", in
  /// a dropdown; the pick runs on the Friends page (5.3 fixes S1).
  Future<void> _addFriend() async {
    final at = _addKey.currentContext;
    if (at == null) return _page(SettingsPage.friends);
    final how = await showAnchoredMenu<String>(
      at,
      items: friendAddItems(canScan: f?.lib != null),
    );
    if (how == null || !mounted) return;
    FriendsGroup.pendingAdd = how;
    _page(SettingsPage.friends);
  }

  /// Opens friend [identity]'s chat (a notification's target).
  void openChat(String identity) {
    for (final x in (f?.state['friends'] as List?) ?? const []) {
      if (x is Map && x['identity'] == identity) {
        unawaited(_openChat(identity, '${x['name']}'));
        return;
      }
    }
  }

  bool _opening = false;

  /// The chat opens with its messages there. They were mostly read ahead; if
  /// not, a moment is waited for them, never longer.
  Future<void> _openChat(String identity, String name) async {
    final f = this.f;
    if (f == null || _opening) return;
    _opening = true;
    try {
      await f
          .readAhead(identity)
          .timeout(const Duration(milliseconds: 150), onTimeout: () {});
    } finally {
      _opening = false;
    }
    if (!mounted) return;
    await Navigator.of(context).push(
      SwiftPageRoute<void>(
        builder: (_) => ChatPage(
          friends: f,
          identity: identity,
          name: name,
          onFriendSettings: widget.onOpenPage == null
              ? null
              : () => _page(SettingsPage.friends),
        ),
      ),
    );
  }

  Future<void> _openJarvis() async {
    final a = widget.assistant;
    if (a == null) return;
    unawaited(a.onShow());
    await Navigator.of(context).push(
      SwiftPageRoute<void>(
        builder: (ctx) => Scaffold(
          backgroundColor: ctx.tones.bg,
          body: SafeArea(
            top: false,
            child: AssistantScreen(
              controller: a,
              onOpenSettings: widget.onOpenSettings,
              leading: HeaderBackButton(
                onPressed: () => Navigator.of(ctx).maybePop(),
              ),
            ),
          ),
        ),
      ),
    );
    a.onHide();
  }

  @override
  Widget build(BuildContext context) {
    final listen = Listenable.merge([
      ?f,
      ?widget.sync,
      ?widget.sync?.party,
      _streams,
    ]);
    return PageHeader(
      title: 'Hub',
      actions: [
        if (widget.onOpenPage != null && f != null)
          HeaderAction(
            key: _addKey,
            icon: Icons.person_add_alt_1_rounded,
            tooltip: 'Add a friend',
            onPressed: _addFriend,
          ),
        if (widget.onOpenSettings != null)
          HeaderAction(
            icon: Icons.settings_outlined,
            tooltip: 'Settings',
            onPressed: () => _settings(),
          ),
      ],
      child: Builder(
        builder: (context) => ListenableBuilder(
          listenable: listen,
          builder: (context, _) => _body(context),
        ),
      ),
    );
  }

  /// The page pulled down: the devices sync now, then the graph is asked for
  /// again. The spinner doesn't wait for a long sync: the pill under the
  /// stage and the arrows on the link go on saying how it goes.
  Future<void> _refresh() async {
    final sync = _sync.currentState?.sync();
    Future<void> all() async {
      await Future.wait([?sync, ?f?.tick()]);
      await _network.currentState?.refresh();
    }

    await all().timeout(const Duration(seconds: 4), onTimeout: () {});
  }

  /// The page is as tall as the screen: the stage takes what the rest
  /// leaves. Only when that is too little does it scroll.
  Widget _body(BuildContext context) {
    final top = HeaderInsets.topOf(context) + 4;
    final bottom = ShellInsets.bottomOf(context) + 10;
    final pad = Tokens.pagePad(context);
    return LayoutBuilder(
      builder: (context, box) {
        final room = box.maxHeight - top - bottom;
        final wide = box.maxWidth > 640 && box.maxWidth > box.maxHeight;
        // Below this the stage would be a tangle: the page scrolls instead.
        final least = MediaQuery.textScalerOf(
          context,
        ).scale(190).clamp(190.0, 300.0);
        // A phone on its side: the title leaves the stage's side free, so
        // the stage starts at the top of the screen.
        final lift = wide && room < 300
            ? top - MediaQuery.paddingOf(context).top
            : 0.0;
        final tall = room + lift;
        final under = _under(context);
        // Cards and rows stay a readable width on a tablet.
        Widget slim(Widget child) => Padding(
          padding: EdgeInsets.symmetric(horizontal: pad),
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: child,
            ),
          ),
        );
        return RefreshIndicator(
          edgeOffset: top,
          onRefresh: _refresh,
          child: SingleChildScrollView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(top: top - lift, bottom: bottom),
            child: wide
                ? SizedBox(
                    height: tall < least ? least : tall,
                    child: Row(
                      children: [
                        Expanded(child: _stage(context)),
                        SizedBox(
                          width: 320,
                          child: SingleChildScrollView(
                            padding: EdgeInsets.only(top: lift),
                            child: Column(
                              children: [
                                for (final w in [?_switch(context), ...under])
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 10),
                                    child: slim(w),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                : ConstrainedBox(
                    constraints: BoxConstraints(minHeight: room),
                    child: IntrinsicHeight(
                      child: Column(
                        children: [
                          if (_switch(context) case final s?) slim(s),
                          Expanded(
                            child: Padding(
                              padding: const EdgeInsets.symmetric(vertical: 8),
                              child: _AtLeast(
                                height: least,
                                child: _stage(context),
                              ),
                            ),
                          ),
                          for (final (i, w) in under.indexed) ...[
                            if (i > 0) const SizedBox(height: 8),
                            slim(w),
                          ],
                        ],
                      ),
                    ),
                  ),
          ),
        );
      },
    );
  }

  Widget? _switch(BuildContext context) {
    final views = [
      if (widget.sync != null) ...[HubView.devices, HubView.music],
      if (f != null) HubView.friends,
    ];
    if (views.length < 2) return null;
    final asks = _friends.where((x) => x.asks).length;
    return MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: SlidingSegmented<HubView>(
        segments: [
          for (final v in views)
            Segment(
              value: v,
              label: v.label,
              icon: v.icon,
              badge: v == HubView.friends ? asks : 0,
            ),
        ],
        selected: _view,
        onSelect: _pick,
        accent: Theme.of(context).colorScheme.primary,
        height: 40,
        fontSize: 12.5,
        iconSize: 16,
        frosted: false,
      ),
    );
  }

  List<HubFriend> get _friends => HubFriend.read(f?.state ?? const {}, _chats);

  /// Devices and friends share the stage; the hidden one is off it. Built
  /// when a move starts and when it ends, never on the way.
  Widget _stage(BuildContext context) {
    final friends = _view == HubView.friends;
    final moving = _fold.isAnimating;
    final away = friends && !moving;
    return Stack(
      fit: StackFit.expand,
      children: [
        if (widget.sync case final sync?)
          Offstage(
            offstage: away,
            child: TickerMode(
              enabled: !away,
              child: IgnorePointer(
                ignoring: friends,
                child: HubNetwork(
                  key: _network,
                  manager: sync,
                  lens: (friends ? _last : _view) == HubView.music
                      ? GraphLens.music
                      : GraphLens.links,
                  show: _devicesShow,
                  streams: _streams,
                  asks: TickerMode.valuesOf(this.context).enabled,
                  onOpenDevices: widget.onOpenPage == null
                      ? null
                      : () => _page(SettingsPage.companion),
                ),
              ),
            ),
          ),
        if (f != null && (friends || moving))
          IgnorePointer(ignoring: !friends, child: _friendsStage(context)),
      ],
    );
  }

  Widget _friendsStage(BuildContext context) {
    final s = f?.state ?? const <String, Object?>{'available': false};
    Widget said(Widget child) => Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: SingleChildScrollView(child: child),
      ),
    );
    if (s['starting'] == true) {
      return said(const _Note('Friends are starting…'));
    }
    if (s['available'] == false) {
      return said(
        const _Note(
          "Friends can't run on this phone: its link library is missing.",
        ),
      );
    }
    if (s['name'] is! String) {
      return said(
        _Prompt(
          icon: Icons.badge_rounded,
          title: 'Name your household to start',
          body:
              'Friends see this name. Then share an invite, or open one a '
              'friend sent you.',
          action: 'Set up',
          onTap: () => _page(SettingsPage.friends),
        ),
      );
    }
    return Column(
      children: [
        if (s['error'] case final String e)
          _Note(
            "The friend link isn't running: $e",
            color: context.tones.ink(Tokens.amber),
          ),
        Expanded(
          child: FriendsOrbit(
            friends: _friends,
            show: _friendsShow,
            onOpen: _openFriend,
            onAll: () => _page(SettingsPage.friends),
            onAdd: _addFriend,
          ),
        ),
      ],
    );
  }

  /// Under the stage: what goes on right now, and the ways on.
  List<Widget> _under(BuildContext context) {
    final s = f?.state ?? const <String, Object?>{};
    final items = [
      ..._asks([
        for (final x in (s['friends'] as List?) ?? const [])
          if (x is Map && x['state'] == 'pendingIn') x.cast<String, Object?>(),
      ]),
      ..._listening(s),
      ..._streaming(),
    ];
    final sync = widget.sync;
    return [
      // On every view: the middle of the stage stays where it is.
      if (sync != null && sync.isPaired && sync.enabled)
        SyncPill(
          key: _sync,
          manager: sync,
          onOpenDevices: widget.onOpenPage == null
              ? null
              : () => _page(SettingsPage.companion),
        ),
      AnimatedSize(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : Tokens.motionSlow,
        curve: Tokens.curveIn,
        child: items.isEmpty
            ? const SizedBox(width: double.infinity)
            : HubActivityCard(
                items: items,
                onTap: widget.onOpenPage == null
                    ? null
                    : () => _page(SettingsPage.friends),
              ),
      ),
      _shortcuts(context),
    ];
  }

  /// A friend, tapped: what they do, and what you can do with them.
  void _openFriend(HubFriend x) {
    final f = this.f;
    if (f == null) return;
    showFrostedSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => ListenableBuilder(
        listenable: Listenable.merge([f, _chatsRev]),
        builder: (ctx, _) {
          final now = _friends.where((y) => y.id == x.id).firstOrNull ?? x;
          final row = [
            for (final y in (f.state['now'] as List?) ?? const [])
              if (y is Map && y['friend'] == x.id) y,
          ].firstOrNull;
          final where = (row?['match'] as Map?)?['where'];
          void then(Future<void> Function() run) {
            Navigator.pop(ctx);
            unawaited(run());
          }

          final song = _song(row?['song']);
          return SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      FriendAvatar(name: now.name, size: 52),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              now.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: Theme.of(ctx).textTheme.titleMedium,
                            ),
                            const SizedBox(height: 2),
                            Text(
                              now.leads || now.follows ? now.line : now.about,
                              style: TextStyle(color: ctx.tones.dim),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  if (song.isNotEmpty) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        LibraryDisk(have: where != null && where != 'none'),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            now.playing ? song : '$song · paused',
                            style: TextStyle(color: ctx.tones.text),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 18),
                  if (now.asks) ...[
                    FilledButton(
                      onPressed: () => then(() => _accept(now.id, now.name)),
                      child: const Text('Accept'),
                    ),
                    TextButton(
                      onPressed: () =>
                          then(() => _act('decline', {'identity': now.id})),
                      child: const Text('Decline'),
                    ),
                  ] else ...[
                    if (now.leads)
                      FilledButton.icon(
                        onPressed: () => then(() => _act('listen/leave')),
                        icon: const Icon(Icons.stop_rounded, size: 18),
                        label: const Text('Stop listening along'),
                      )
                    else if (row?['can_listen'] == true)
                      FilledButton.icon(
                        onPressed: () => then(() => _join(now.id)),
                        icon: const Icon(Icons.headphones_rounded, size: 18),
                        label: const Text('Listen along'),
                      ),
                    if (!now.invited) _letIn(ctx, now),
                    if (!now.invited)
                      FilledButton.tonalIcon(
                        onPressed: () {
                          Navigator.pop(ctx);
                          unawaited(_openChat(now.id, now.name));
                        },
                        icon: const Icon(Icons.forum_rounded, size: 18),
                        label: Text(
                          now.unread > 0
                              ? 'Messages (${now.unread} new)'
                              : 'Message',
                        ),
                      ),
                    TextButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        _page(SettingsPage.friends);
                      },
                      child: const Text('What they may see, and more'),
                    ),
                  ],
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  /// Whether they may join in with what plays here. Off until allowed, and
  /// without it neither side would find out that this exists.
  Widget _letIn(BuildContext ctx, HubFriend x) {
    final grants = [
      for (final y in (f?.state['friends'] as List?) ?? const [])
        if (y is Map && y['identity'] == x.id) y['grants'] as Map?,
    ].firstOrNull;
    if (grants == null) return const SizedBox.shrink();
    final on = grants['now_playing'] == true && grants['listen_along'] == true;
    void set(bool v) => unawaited(
      _act('grants', {
        'identity': x.id,
        'listen_along': v,
        if (v) 'now_playing': true,
      }),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: MergeSemantics(
        child: InkWell(
          onTap: () => set(!on),
          borderRadius: BorderRadius.circular(Tokens.radiusControl),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Let ${x.name} listen along',
                        style: TextStyle(color: ctx.tones.text),
                      ),
                      Text(
                        'They see what you play and can join in',
                        style: TextStyle(color: ctx.tones.dim, fontSize: 12.5),
                      ),
                    ],
                  ),
                ),
                AppSwitch(value: on, onChanged: set),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _accept(String id, String name) async {
    if (await _act('accept', {'identity': id}) != null) {
      notify('Friends', 'You and $name are friends');
    }
  }

  Future<void> _join(String id) async {
    if (await _act('listen/join', {'friend': id}) != null) {
      unawaited(f!.report());
    }
  }

  /// Every chat, newest first, with Jarvis pinned on top and friends not
  /// yet written to at the end: the Messages page.
  List<Widget> _chatRows() {
    final friends = [
      for (final x in (f?.state['friends'] as List?) ?? const [])
        if (x is Map) x.cast<String, Object?>(),
    ];
    final chatted = {for (final c in _chats) c['identity']};
    return [
      if (widget.assistant != null) _jarvisTile(),
      for (final c in _chats) _chatTile(c),
      for (final x in friends)
        if (x['state'] == 'friend' && !chatted.contains(x['identity']))
          _chatTile({
            'identity': x['identity'],
            'name': x['name'],
            'state': x['state'],
            'last_seen': x['last_seen'],
            'last': null,
            'unread': 0,
          }),
    ];
  }

  /// Messages (5.3): the chats on a page of their own, kept up to date
  /// while it is open.
  void _openMessages() {
    final listen = Listenable.merge([?f, _chatsRev]);
    unawaited(_readAhead());
    Navigator.of(context).push(
      SwiftPageRoute<void>(
        builder: (ctx) => Scaffold(
          backgroundColor: ctx.tones.bg,
          body: SafeArea(
            top: false,
            child: PageHeader(
              title: 'Messages',
              leading: HeaderBackButton(
                onPressed: () => Navigator.of(ctx).maybePop(),
              ),
              child: Builder(
                builder: (context) => ListenableBuilder(
                  listenable: listen,
                  builder: (context, _) {
                    final rows = _chatRows();
                    return ListView(
                      padding: EdgeInsets.fromLTRB(
                        0,
                        HeaderInsets.topOf(context) + 4,
                        0,
                        24,
                      ),
                      children: rows.isEmpty
                          ? [
                              _Prompt(
                                icon: Icons.forum_rounded,
                                title: 'No messages yet',
                                body:
                                    'Chats with friends show here. Friends '
                                    'swap messages, song names and presets: '
                                    'never music or files.',
                                action: 'Add a friend',
                                onTap: () => _page(SettingsPage.friends),
                              ),
                            ]
                          : rows,
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// The chats most likely to be opened next, one after another.
  Future<void> _readAhead() async {
    for (final c in _chats.take(6).toList()) {
      if (!mounted || c['last'] == null) return;
      await f?.readAhead('${c['identity']}');
    }
  }

  String _messagesLine() {
    final unread = _chats.fold<int>(
      0,
      (n, c) => n + ((c['unread'] as num?)?.toInt() ?? 0),
    );
    for (final c in _chats) {
      if (c['last'] case final String last when last.isNotEmpty) {
        return hubMessagesLine(
          unread: unread,
          lastName: '${c['name']}',
          last: last,
        );
      }
    }
    return hubMessagesLine(unread: unread, jarvis: widget.assistant != null);
  }

  /// The ways on: Messages, the page behind the view shown, and Party.
  Widget _shortcuts(BuildContext context) {
    final sync = widget.sync;
    final server = sync?.discoveredServer?['name'] as String?;
    final party = sync?.party;
    final all = _friends;
    final n = all.where((x) => !x.asks && !x.invited).length;
    final asks = all.where((x) => x.asks).length;
    final unread = _chats.fold<int>(
      0,
      (n, c) => n + ((c['unread'] as num?)?.toInt() ?? 0),
    );
    final green = context.tones.ink(Tokens.accentGreen);
    return Row(
      children: [
        for (final w in [
          if (f != null || widget.assistant != null)
            HubShortcut(
              icon: Icons.forum_rounded,
              title: 'Messages',
              detail: _messagesLine(),
              count: unread,
              onTap: _openMessages,
            ),
          if (_view == HubView.friends)
            HubShortcut(
              icon: Icons.manage_accounts_rounded,
              title: 'All friends',
              detail:
                  Theme.of(context).platform == TargetPlatform.iOS && asks == 0
                  ? 'Invitations while open'
                  : hubFriendsLine(friends: n, requests: asks),
              count: asks,
              onTap: () => _page(SettingsPage.friends),
            )
          else if (sync != null)
            HubShortcut(
              icon: sync.isConnected
                  ? Icons.devices_rounded
                  : Icons.devices_other_rounded,
              title: SettingsPage.companion.title,
              detail: sync.isConnected
                  ? (server == null ? 'Linked' : 'Linked to $server')
                  : 'Not linked. Link to your Mac or server',
              dot: sync.isConnected ? green : context.tones.textTertiary,
              onTap: () => _page(SettingsPage.companion),
            ),
          if (party != null)
            HubShortcut(
              icon: Icons.celebration_rounded,
              title: 'Party',
              detail: hubPartyLine(on: party.on),
              dot: party.on ? green : null,
              onTap: () => _page(SettingsPage.party),
            ),
        ])
          Expanded(child: w),
      ],
    );
  }

  /// What streams between the devices, for the activity card.
  List<HubActivity> _streaming() => [
    for (final r in _streams.value)
      HubActivity(
        id: 'stream:${r.id}',
        avatar: Builder(
          builder: (context) => SizedBox.square(
            dimension: 40,
            child: HubDisc(
              icon: Icons.graphic_eq_rounded,
              r: 20,
              tint: Theme.of(context).colorScheme.primary,
            ),
          ),
        ),
        title: r.song,
        subtitle: [
          '${r.from} → ${r.to}',
          ?r.format,
          '${r.rate < 1024 ? '${r.rate} B' : sizeLabel(r.rate)}/s',
        ].join(' · '),
        onTap: () => _page(SettingsPage.companion),
      ),
  ];

  Widget _jarvisTile() {
    final accent = Theme.of(context).colorScheme.primary;
    return _Row(
      avatar: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: accent.withValues(alpha: 0.18),
          border: Border.all(color: context.tones.tintEdge(accent)),
        ),
        // A bot, not a pin: Jarvis is the assistant, not a person (5.3 fixes H4).
        child: Icon(Icons.smart_toy_rounded, color: accent, size: 24),
      ),
      title: 'Jarvis',
      subtitle: 'Your library assistant',
      onTap: _openJarvis,
    );
  }

  Widget _chatTile(Map<String, Object?> c) {
    final name = '${c['name'] ?? ''}';
    final id = '${c['identity']}';
    final unread = (c['unread'] as num?)?.toInt() ?? 0;
    final at = (c['at'] as num?)?.toInt();
    final last = c['last'] as String?;
    final accent = Theme.of(context).colorScheme.primary;
    final pending = c['state'] == 'pendingOut';
    return _Row(
      avatar: Hero(
        tag: FriendAvatar.chatTag(id),
        child: FriendAvatar(name: name, size: 48),
      ),
      title: name,
      subtitle: pending
          ? 'Waiting for them to accept'
          : last == null
          ? friendSeen(c)
          : (c['last_out'] == true ? 'You: $last' : last),
      bold: unread > 0,
      subIcon: pending || last == null || c['last_out'] != true
          ? null
          : switch (c['last_state']) {
              'sending' => Icons.schedule_rounded,
              'waiting' => Icons.schedule_rounded,
              'delivered' => Icons.done_all_rounded,
              'refused' || 'needs_update' => Icons.error_outline_rounded,
              _ => null,
            },
      subIconColor:
          c['last_state'] == 'refused' || c['last_state'] == 'needs_update'
          ? context.tones.ink(Tokens.amber)
          : null,
      trailing: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (at != null && at > 0)
            Text(
              chatTime(at),
              style: TextStyle(
                color: unread > 0 ? accent : context.tones.textTertiary,
                fontSize: 11,
              ),
            ),
          if (unread > 0) ...[
            const SizedBox(height: 4),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '$unread',
                style: TextStyle(
                  color: Tokens.onAccent(accent),
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
      onTap: pending
          ? () => _page(SettingsPage.friends)
          : () => unawaited(_openChat(id, name)),
    );
  }

  /// Friend requests, for the activity card: answer without leaving.
  List<HubActivity> _asks(List<Map<String, Object?>> asks) => [
    for (final x in asks)
      HubActivity(
        id: 'ask:${x['identity']}',
        avatar: FriendAvatar(name: '${x['name']}', size: 40),
        title: '${x['name']}',
        subtitle: x['household'] is String && x['household'] != x['name']
            ? 'From ${x['household']} · wants to be friends'
            : 'Wants to be friends',
        actions: [
          IconButton(
            icon: const Icon(Icons.close_rounded, size: 20),
            tooltip: 'Decline',
            visualDensity: VisualDensity.compact,
            onPressed: _busy
                ? null
                : () => _act('decline', {'identity': x['identity']}),
          ),
          HubActivityButton(
            'Accept',
            filled: true,
            onPressed: _busy
                ? null
                : () => _accept('${x['identity']}', '${x['name']}'),
          ),
        ],
      ),
  ];

  String _song(Object? song) => ListenNow.songLine(song);

  /// What friends play, and listening along (each plays its own copy),
  /// for the activity card.
  List<HubActivity> _listening(Map<String, Object?> s) {
    final l = (s['listen'] as Map?) ?? const {};
    final along = ListenNow.of(s);
    final leading = [
      for (final x in (l['leading'] as List?) ?? const [])
        if (x is Map) x,
    ];
    final now = [
      for (final x in (s['now'] as List?) ?? const [])
        if (x is Map && x['friend'] != along?.friend) x,
    ];
    return [
      if (along != null)
        HubActivity(
          id: 'following',
          stays: true,
          avatar: FriendAvatar(
            name: along.name,
            size: 40,
            icon: Icons.headphones_rounded,
          ),
          title: along.title,
          subtitle: along.line,
          actions: [
            if (!along.joining)
              HubActivityButton(
                'Leave',
                onPressed: _busy ? null : () => _act('listen/leave'),
              ),
          ],
        ),
      if (leading.isNotEmpty)
        HubActivity(
          id: 'leading',
          avatar: const FriendAvatar(
            name: '+',
            size: 40,
            icon: Icons.group_rounded,
          ),
          title: leading.length == 1
              ? '${leading.single['name']} is listening along'
              : '${leading.length} friends are listening along',
          subtitle: 'Each hears their own copy',
          actions: [
            HubActivityButton(
              'Stop',
              onPressed: _busy ? null : () => _act('listen/stop'),
            ),
          ],
        ),
      for (final x in leading)
        if (x['can_hand_over'] == true)
          HubActivity(
            id: 'handover:${x['device']}',
            avatar: FriendAvatar(name: '${x['name']}', size: 40),
            title: 'Let ${x['name']} choose',
            subtitle: 'They pick the songs, you keep listening',
            actions: [
              HubActivityButton(
                'Hand over',
                onPressed: _busy
                    ? null
                    : () => _act('listen/handover', {'device': x['device']}),
              ),
            ],
          ),
      for (final x in now) _nowItem(x),
    ];
  }

  HubActivity _nowItem(Map<Object?, Object?> x) {
    final where = (x['match'] as Map?)?['where'];
    return HubActivity(
      id: 'now:${x['friend']}',
      avatar: FriendAvatar(name: '${x['name']}', size: 40),
      title: '${x['name']} ${x['playing'] == true ? 'is playing' : 'paused'}',
      subtitle: _song(x['song']),
      // A floppy, not "You have this" (5.3 fixes round 5).
      mark: LibraryDisk(have: where != null && where != 'none'),
      actions: [
        if (x['can_listen'] == true)
          HubActivityButton(
            'Listen',
            onPressed: _busy ? null : () => _join('${x['friend']}'),
          ),
      ],
    );
  }
}

/// Takes the room it gets, and asks for [height] at least: what is in it
/// is never measured, so it may lay itself out by its size.
class _AtLeast extends SingleChildRenderObjectWidget {
  const _AtLeast({required this.height, required super.child});
  final double height;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderAtLeast(height);

  @override
  void updateRenderObject(BuildContext context, _RenderAtLeast renderObject) =>
      renderObject.height = height;
}

class _RenderAtLeast extends RenderProxyBox {
  _RenderAtLeast(this._height);
  double _height;
  set height(double v) {
    if (v == _height) return;
    _height = v;
    markNeedsLayout();
  }

  @override
  double computeMinIntrinsicWidth(double height) => 0;
  @override
  double computeMaxIntrinsicWidth(double height) => 0;
  @override
  double computeMinIntrinsicHeight(double width) => _height;
  @override
  double computeMaxIntrinsicHeight(double width) => _height;
}

class _Row extends StatelessWidget {
  const _Row({
    required this.avatar,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
    this.bold = false,
    this.subIcon,
    this.subIconColor,
  });

  final Widget avatar;
  final String title;
  final String? subtitle;

  /// A small mark before the subtitle: how your last message fared.
  final IconData? subIcon;
  final Color? subIconColor;
  final Widget? trailing;
  final VoidCallback? onTap;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    final hPad = Tokens.pagePad(context);
    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: EdgeInsets.fromLTRB(hPad, 8, hPad - 4, 8),
        child: Row(
          children: [
            avatar,
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.tones.text,
                      fontSize: 16,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (subtitle case final sub? when sub.isNotEmpty)
                    Text.rich(
                      TextSpan(
                        children: [
                          if (subIcon case final ic?)
                            WidgetSpan(
                              alignment: PlaceholderAlignment.middle,
                              child: Padding(
                                padding: const EdgeInsets.only(right: 4),
                                child: Icon(
                                  ic,
                                  size: 15,
                                  color: subIconColor ?? context.tones.dim,
                                ),
                              ),
                            ),
                          TextSpan(text: sub),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: bold ? context.tones.text : context.tones.dim,
                        fontWeight: bold ? FontWeight.w600 : null,
                        fontSize: 13,
                      ),
                    ),
                ],
              ),
            ),
            if (trailing case final t?) ...[const SizedBox(width: 8), t],
          ],
        ),
      ),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text, {this.color});
  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      Tokens.pagePad(context),
      12,
      Tokens.pagePad(context),
      4,
    ),
    child: Text(text, style: TextStyle(color: color ?? context.tones.dim)),
  );
}

class _Prompt extends StatelessWidget {
  const _Prompt({
    required this.icon,
    required this.title,
    required this.body,
    required this.action,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String body;
  final String action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final hPad = Tokens.pagePad(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 4),
      child: Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: context.tones.surface,
          borderRadius: BorderRadius.circular(Tokens.radiusCard + 4),
          border: Border.all(color: context.tones.edge),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: accent),
            const SizedBox(height: 8),
            Text(
              title,
              style: TextStyle(
                color: context.tones.text,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(body, style: TextStyle(color: context.tones.dim)),
            const SizedBox(height: 10),
            FilledButton(onPressed: onTap, child: Text(action)),
          ],
        ),
      ),
    );
  }
}
