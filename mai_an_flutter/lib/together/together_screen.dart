import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/friends.dart' show FriendActionRefused;
import 'package:mai_an_core/hub_lines.dart';

import '../assistant/assistant_controller.dart';
import '../assistant/assistant_screen.dart';
import '../core/notify.dart';
import '../network/hub_network.dart';
import '../settings/friend_playlists_ui.dart' show showSharedPlaylists;
import '../settings/friend_presets_ui.dart' show showFriendPresets;
import '../settings/friend_taste_ui.dart' show showFriendTaste;
import '../settings/settings_search.dart' show SettingsPage;
import '../sync/friends_phone.dart';
import '../sync/sync_manager.dart';
import '../ui/page_header.dart';
import '../ui/frost.dart' show ShellInsets;
import '../ui/tokens.dart';
import 'chat_page.dart';

/// The Hub tab (plan 5.3; was Together): friends' chats, Jarvis pinned on
/// top, what friends play, and the ways into Friends, Party and the link
/// to the Companion: each its own page here, no longer in Settings.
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

class TogetherScreenState extends State<TogetherScreen> {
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

  /// Opens friend [identity]'s chat (a notification's target).
  void openChat(String identity) {
    for (final x in (f?.state['friends'] as List?) ?? const []) {
      if (x is Map && x['identity'] == identity) {
        _openChat(identity, '${x['name']}');
        return;
      }
    }
  }

  void _openChat(String identity, String name) {
    final f = this.f;
    if (f == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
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
      MaterialPageRoute<void>(
        builder: (ctx) => Scaffold(
          backgroundColor: Tokens.bg,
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
    final listen = Listenable.merge([?f, ?widget.sync, ?widget.sync?.party]);
    return PageHeader(
      title: 'Hub',
      actions: [
        if (widget.onOpenPage != null && f != null)
          HeaderAction(
            icon: Icons.person_add_alt_1_rounded,
            tooltip: 'Add a friend',
            onPressed: () => _page(SettingsPage.friends),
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
          builder: (context, _) => ListView(
            padding: EdgeInsets.fromLTRB(
              0,
              HeaderInsets.topOf(context) + 4,
              0,
              ShellInsets.bottomOf(context) + 24,
            ),
            children: _sections(context),
          ),
        ),
      ),
    );
  }

  List<Widget> _sections(BuildContext context) {
    final s = f?.state ?? const <String, Object?>{'available': false};
    final starting = f != null && s['starting'] == true;
    final available = f != null && s['available'] != false && !starting;
    final named = s['name'] is String;
    final friends = [
      for (final x in (s['friends'] as List?) ?? const [])
        if (x is Map) x.cast<String, Object?>(),
    ];
    final asks = friends.where((x) => x['state'] == 'pendingIn').toList();
    final anyFriend = friends.any((x) => x['state'] == 'friend');
    return [
      if (starting)
        const _Note('Friends are starting…')
      else if (f != null && !available)
        const _Note(
          "Friends can't run on this phone: its link library is missing.",
        )
      else if (f != null && !named)
        _Prompt(
          icon: Icons.badge_rounded,
          title: 'Name your household to start',
          body:
              'Friends see this name. Then share an invite, or open one a '
              'friend sent you.',
          action: 'Set up',
          onTap: () => _page(SettingsPage.friends),
        ),
      if (s['error'] case final String e)
        _Note("The friend link isn't running: $e", color: Tokens.amber),
      if (widget.sync case final sync?)
        HubNetwork(
          manager: sync,
          onOpenDevices: widget.onOpenPage == null
              ? null
              : () => _page(SettingsPage.companion),
        ),
      ?_listening(s),
      if (asks.isNotEmpty) ...[
        const _Header('Asking to be friends'),
        for (final x in asks) _askTile(x),
      ],
      if (anyFriend) ...[
        const _Header('With friends'),
        _navTile(
          Icons.queue_music_rounded,
          'Shared playlists',
          switch ((s['shared_new'] as num?)?.toInt() ?? 0) {
            0 => 'Playlists friends shared, and yours',
            1 => '1 new or changed',
            final n => '$n new or changed',
          },
          () => showSharedPlaylists(context, f!),
        ),
        _navTile(
          Icons.insights_rounded,
          'Songs you both have',
          'Taste in common, one friend at a time',
          () => showFriendTaste(context, f!),
        ),
        _navTile(
          Icons.equalizer_rounded,
          'Presets',
          switch ((s['presets_new'] as num?)?.toInt() ?? 0) {
            0 => 'EQ and Punch settings friends sent',
            1 => '1 new preset',
            final n => '$n new presets',
          },
          () => showFriendPresets(context, f!),
        ),
      ],
      ..._household(),
    ];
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
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (ctx) => Scaffold(
          backgroundColor: Tokens.bg,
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

  List<Widget> _household() {
    final sync = widget.sync;
    final server = sync?.discoveredServer?['name'] as String?;
    final party = sync?.party;
    final s = f?.state ?? const <String, Object?>{};
    final all = [
      for (final x in (s['friends'] as List?) ?? const [])
        if (x is Map) x,
    ];
    final n = all.where((x) => x['state'] == 'friend').length;
    final asks = all.where((x) => x['state'] == 'pendingIn').length;
    return [
      const _Header('Your hub'),
      if (f != null)
        _navTile(
          Icons.people_alt_rounded,
          'Friends',
          hubFriendsLine(friends: n, requests: asks),
          () => _page(SettingsPage.friends),
        ),
      if (sync != null)
        _navTile(
          sync.isConnected
              ? Icons.devices_rounded
              : Icons.devices_other_rounded,
          sync.isConnected
              ? 'Linked${server == null ? '' : ' to $server'}'
              : 'Not linked',
          sync.isConnected
              ? 'Devices, the network and what syncs'
              : 'Link this phone to your Mac or server',
          () => _page(SettingsPage.companion),
          dot: sync.isConnected ? Tokens.accentGreen : Tokens.textTertiary,
        ),
      if (f != null || widget.assistant != null)
        _navTile(
          Icons.forum_rounded,
          'Messages',
          _messagesLine(),
          _openMessages,
        ),
      if (party != null)
        _navTile(
          Icons.celebration_rounded,
          hubPartyTitle(on: party.on),
          hubPartyLine(on: party.on),
          () => _page(SettingsPage.party),
          dot: party.on ? Tokens.accentGreen : null,
        ),
    ];
  }

  Widget _jarvisTile() {
    final accent = Theme.of(context).colorScheme.primary;
    return _Row(
      avatar: Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: accent.withValues(alpha: 0.18),
          border: Border.all(color: Tokens.tintEdge(accent)),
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
      avatar: FriendAvatar(name: name, size: 48),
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
              'waiting' => Icons.check_rounded,
              'delivered' => Icons.done_all_rounded,
              'refused' || 'needs_update' => Icons.error_outline_rounded,
              _ => null,
            },
      subIconColor:
          c['last_state'] == 'refused' || c['last_state'] == 'needs_update'
          ? Tokens.amber
          : null,
      trailing: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (at != null && at > 0)
            Text(
              chatTime(at),
              style: TextStyle(
                color: unread > 0 ? accent : Tokens.textTertiary,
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
          : () => _openChat(id, name),
    );
  }

  Widget _askTile(Map<String, Object?> x) {
    final name = '${x['name']}';
    final id = '${x['identity']}';
    return _Row(
      avatar: FriendAvatar(name: name, size: 48),
      title: name,
      subtitle: x['household'] is String && x['household'] != name
          ? 'From ${x['household']}'
          : 'Wants to be friends',
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: _busy ? null : () => _act('decline', {'identity': id}),
            child: const Text('Decline'),
          ),
          FilledButton(
            onPressed: _busy
                ? null
                : () async {
                    if (await _act('accept', {'identity': id}) != null) {
                      notify('Friends', 'You and $name are friends');
                    }
                  },
            child: const Text('Accept'),
          ),
        ],
      ),
    );
  }

  String _song(Object? song) {
    if (song is! Map) return '';
    final a = song['artist'];
    return a is String && a.isNotEmpty
        ? '${song['title']} · $a'
        : '${song['title']}';
  }

  /// What friends play, and listening along: each plays its own copy.
  Widget? _listening(Map<String, Object?> s) {
    final l = (s['listen'] as Map?) ?? const {};
    final following = l['following'] as Map?;
    final leading = [
      for (final x in (l['leading'] as List?) ?? const [])
        if (x is Map) x,
    ];
    final now = [
      for (final x in (s['now'] as List?) ?? const [])
        if (x is Map && x['friend'] != following?['friend']) x,
    ];
    if (following == null && leading.isEmpty && now.isEmpty) return null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Header('Playing now'),
        if (following != null)
          _Row(
            avatar: FriendAvatar(
              name: '${following['name']}',
              size: 48,
              icon: Icons.headphones_rounded,
            ),
            title: 'Listening along with ${following['name']}',
            subtitle:
                _song(following['song']) +
                (following['playing'] == true ? '' : ' · paused'),
            trailing: TextButton(
              onPressed: _busy ? null : () => _act('listen/leave'),
              child: const Text('Leave'),
            ),
          ),
        if (leading.isNotEmpty)
          _Row(
            avatar: const FriendAvatar(
              name: '+',
              size: 48,
              icon: Icons.group_rounded,
            ),
            title: leading.length == 1
                ? '${leading.single['name']} is listening along'
                : '${leading.length} friends are listening along',
            subtitle: 'They hear their own copy of what you play',
            trailing: TextButton(
              onPressed: _busy ? null : () => _act('listen/stop'),
              child: const Text('Stop'),
            ),
          ),
        for (final x in leading)
          if (x['can_hand_over'] == true)
            _Row(
              avatar: const SizedBox(width: 48),
              title: 'Let ${x['name']} choose the songs',
              trailing: TextButton(
                onPressed: _busy
                    ? null
                    : () => _act('listen/handover', {'device': x['device']}),
                child: const Text('Hand over'),
              ),
            ),
        for (final x in now) _nowTile(x),
      ],
    );
  }

  Widget _nowTile(Map<Object?, Object?> x) {
    final where = (x['match'] as Map?)?['where'];
    final has = where != null && where != 'none';
    return _Row(
      avatar: FriendAvatar(name: '${x['name']}', size: 48),
      title: '${x['name']} ${x['playing'] == true ? 'is playing' : 'paused'}',
      subtitle: _song(x['song']),
      extra: Text(
        has ? 'You have this' : 'Not in your library',
        style: TextStyle(
          color: has ? Tokens.accentGreen : Tokens.textTertiary,
          fontSize: 11,
        ),
      ),
      trailing: x['can_listen'] == true
          ? TextButton(
              onPressed: _busy
                  ? null
                  : () async {
                      if (await _act('listen/join', {'friend': x['friend']}) !=
                          null) {
                        unawaited(f!.report());
                      }
                    },
              child: const Text('Listen along'),
            )
          : null,
    );
  }

  Widget _navTile(
    IconData icon,
    String title,
    String subtitle,
    VoidCallback onTap, {
    Color? dot,
  }) => _Row(
    avatar: Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: Tokens.surface2,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Stack(
        children: [
          Center(child: Icon(icon, color: Tokens.text, size: 22)),
          if (dot != null)
            Positioned(
              right: 6,
              top: 6,
              child: Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
              ),
            ),
        ],
      ),
    ),
    title: title,
    subtitle: subtitle,
    trailing: const Icon(Icons.chevron_right_rounded, color: Tokens.dim),
    onTap: onTap,
  );
}

class _Row extends StatelessWidget {
  const _Row({
    required this.avatar,
    required this.title,
    this.subtitle,
    this.extra,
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
  final Widget? extra;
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
                    style: const TextStyle(
                      color: Tokens.text,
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
                                  color: subIconColor ?? Tokens.dim,
                                ),
                              ),
                            ),
                          TextSpan(text: sub),
                        ],
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: bold ? Tokens.text : Tokens.dim,
                        fontWeight: bold ? FontWeight.w600 : null,
                        fontSize: 13,
                      ),
                    ),
                  ?extra,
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

class _Header extends StatelessWidget {
  const _Header(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final hPad = Tokens.pagePad(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(hPad, 18, hPad, 4),
      child: Text(
        text.toUpperCase(),
        style: const TextStyle(
          color: Tokens.dim,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.6,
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
    child: Text(text, style: TextStyle(color: color ?? Tokens.dim)),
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
          color: Tokens.surface,
          borderRadius: BorderRadius.circular(Tokens.radiusCard + 4),
          border: Border.all(color: Tokens.edge),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, color: accent),
            const SizedBox(height: 8),
            Text(
              title,
              style: const TextStyle(
                color: Tokens.text,
                fontSize: 16,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(body, style: const TextStyle(color: Tokens.dim)),
            const SizedBox(height: 10),
            FilledButton(onPressed: onTap, child: Text(action)),
          ],
        ),
      ),
    );
  }
}
