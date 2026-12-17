import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/notify.dart';
import '../ui/frost.dart';
import '../ui/page_header.dart';
import '../ui/tokens.dart';
import 'soulseek_chat.dart';
import 'iphone_soulseek_transfer.dart';
import 'soulseek_engine.dart';
import 'soulseek_models.dart';
import 'soulseek_session.dart';
import 'soulseek_store.dart';

/// Where privileges are bought: the Soulseek website. Mai-An never takes
/// payments itself.
final _privilegesUrl = Uri.parse('https://www.slsknet.org/donate.php');

/// M4's entry points inside the Soulseek sheet (Q3: discreet, here only).
/// Messages, Rooms and Wishlist, each with its unread count, and the
/// privileges line while online.
class SoulseekChatSection extends StatelessWidget {
  const SoulseekChatSection({
    super.key,
    required this.session,
    this.onOpenDownloads,
    this.activeDownloads = 0,
  });

  final SoulseekSession session;
  final VoidCallback? onOpenDownloads;
  final int activeDownloads;

  @override
  Widget build(BuildContext context) {
    final chat = session.chat;
    return ListenableBuilder(
      listenable: Listenable.merge([session.listenable, chat.listenable]),
      builder: (context, _) {
        final unread = chat.store.unreadCount;
        final columns = onOpenDownloads == null ? 3 : 4;
        final stacked =
            session.isIPhone &&
            (MediaQuery.textScalerOf(context).scale(11) * 5.5 + 16) * columns >
                MediaQuery.sizeOf(context).width - 24;
        final links = <Widget>[
          _SheetIconTile(
            icon: Icons.chat_bubble_outline_rounded,
            label: 'Messages',
            badge: unread,
            onTap: () =>
                _push(context, session, SoulseekMessagesPage(session: session)),
          ),
          _SheetIconTile(
            icon: Icons.forum_outlined,
            label: 'Rooms',
            badge: chat.roomUnread,
            onTap: () =>
                _push(context, session, SoulseekRoomsPage(session: session)),
          ),
          _SheetIconTile(
            icon: Icons.bookmark_border_rounded,
            label: 'Wishlist',
            badge: chat.newHitCount,
            onTap: () =>
                _push(context, session, SoulseekWishlistPage(session: session)),
          ),
          if (onOpenDownloads != null)
            _SheetIconTile(
              icon: Icons.arrow_circle_down_rounded,
              label: 'Downloads',
              badge: activeDownloads,
              onTap: () {
                Navigator.of(context).pop();
                onOpenDownloads!();
              },
            ),
        ];
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const SizedBox(height: 12),
            if (stacked)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 8,
                children: links,
              )
            else
              Row(
                spacing: 8,
                children: [for (final link in links) Expanded(child: link)],
              ),
            if (session.isIPhone && session.communityAvailable)
              _NavRow(
                icon: Icons.folder_open,
                title: 'Browse a user',
                subtitle: 'Find shared files by Soulseek username',
                onTap: () async {
                  final route = session.connectedRoute;
                  final name = await _askName(
                    context,
                    'Browse a user',
                    'Soulseek username',
                  );
                  if (name != null &&
                      context.mounted &&
                      session.connectedRoute == route) {
                    await showSoulseekUserSheet(context, session, name);
                  }
                },
              ),
            if (session.isConnected && chat.privilegeDays != null)
              _PrivilegesRow(days: chat.privilegeDays!),
          ],
        );
      },
    );
  }
}

class _SheetIconTile extends StatelessWidget {
  const _SheetIconTile({
    required this.icon,
    required this.label,
    required this.onTap,
    this.badge = 0,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final int badge;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Material(
      color: context.tones.surface2,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        side: BorderSide(color: context.tones.edge),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Badge(
                isLabelVisible: badge > 0,
                label: Text('$badge'),
                backgroundColor: accent,
                textColor: Theme.of(context).colorScheme.onPrimary,
                child: Icon(icon, size: 20, color: context.tones.text),
              ),
              const SizedBox(height: 4),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.tones.dim,
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Widget _communityView(SoulseekSession session, Widget page) {
  if (!session.isIPhone) return page;
  final owner = session.chat;
  return ListenableBuilder(
    listenable: session.listenable,
    builder: (_, _) {
      if (identical(owner, session.chat) && session.communityAvailable) {
        return page;
      }
      return Material(
        child: SafeArea(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const BackButton(),
              const Text('This Soulseek session ended. Go back to continue.'),
            ],
          ),
        ),
      );
    },
  );
}

Route<void> _communityRoute(SoulseekSession session, Widget page) {
  final guarded = _communityView(session, page);
  return MaterialPageRoute<void>(builder: (_) => guarded);
}

Future<void> _push(
  BuildContext context,
  SoulseekSession session,
  Widget page,
) => Navigator.of(context).push(_communityRoute(session, page));

/// Keep the same chat and session guards as Messages, Rooms and Wishlist.
/// Pushing leaves the public query, results and scroll position in place.
Future<void> openIPhoneCommunity(
  BuildContext context,
  SoulseekSession session,
) => _push(
  context,
  session,
  Theme(
    data: Theme.of(context),
    child: Scaffold(
      appBar: AppBar(title: const Text('Community')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          children: [SoulseekChatSection(session: session)],
        ),
      ),
    ),
  ),
);

class _NavRow extends StatelessWidget {
  const _NavRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    dense: true,
    leading: Icon(icon, color: context.tones.dim),
    title: Text(
      title,
      style: TextStyle(color: context.tones.text, fontSize: 14),
    ),
    subtitle: Text(
      subtitle,
      maxLines: context.isIPhone ? null : 2,
      overflow: context.isIPhone ? TextOverflow.visible : TextOverflow.ellipsis,
      style: TextStyle(color: context.tones.dim, fontSize: 12),
    ),
    trailing: Row(
      mainAxisSize: MainAxisSize.min,
      children: [Icon(Icons.chevron_right_rounded, color: context.tones.dim)],
    ),
    onTap: onTap,
  );
}

class _Badge extends StatelessWidget {
  const _Badge(this.count);
  final int count;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
    decoration: BoxDecoration(
      color: context.source('soulseek'),
      borderRadius: BorderRadius.circular(10),
    ),
    child: Text(
      count > 99 ? '99+' : '$count',
      style: TextStyle(
        color: Tokens.onAccent(context.source('soulseek')),
        fontSize: 11,
        fontWeight: FontWeight.w700,
      ),
    ),
  );
}

class _PrivilegesRow extends StatelessWidget {
  const _PrivilegesRow({required this.days});
  final int days;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    dense: true,
    leading: Icon(Icons.workspace_premium_outlined, color: context.tones.dim),
    title: Text(
      days > 0
          ? '$days day${days == 1 ? '' : 's'} of privileges'
          : 'No privileges',
      style: TextStyle(color: context.tones.text, fontSize: 14),
    ),
    subtitle: Text(
      'Privileged users go first in upload queues.',
      style: TextStyle(color: context.tones.dim, fontSize: 12),
    ),
    trailing: TextButton(
      onPressed: () => unawaited(
        launchUrl(_privilegesUrl, mode: LaunchMode.externalApplication),
      ),
      child: const Text('Get'),
    ),
  );
}

// ── Page frame ──────────────────────────────────────────────────────────

/// A pushed Soulseek page: the app's header with a back button over
/// [child]. [composer] sits at the bottom, above the keyboard.
class _Page extends StatelessWidget {
  const _Page({
    required this.title,
    required this.child,
    this.caption,
    this.actions = const [],
    this.composer,
  });

  final String title;
  final String? caption;
  final List<Widget> actions;
  final Widget child;
  final Widget? composer;

  @override
  Widget build(BuildContext context) {
    final nav = Navigator.of(context);
    return Scaffold(
      backgroundColor: context.tones.bg,
      body: Column(
        children: [
          Expanded(
            child: PageHeader(
              title: title,
              caption: caption,
              leading: HeaderBackButton(onPressed: () => nav.maybePop()),
              actions: actions,
              // Resolve the inset under this page's measured header. A list
              // built by its caller sees only the outer page's safe area.
              child: Builder(
                builder: (context) => Padding(
                  padding: EdgeInsets.only(top: HeaderInsets.topOf(context)),
                  child: child,
                ),
              ),
            ),
          ),
          ?composer,
        ],
      ),
    );
  }
}

/// Padding for a list under the header.
EdgeInsets _listPad(BuildContext context) {
  final h = Tokens.pagePad(context);
  return EdgeInsets.fromLTRB(h, 4, h, 24);
}

class _Empty extends StatelessWidget {
  const _Empty(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: _listPad(context),
    child: Text(text, style: TextStyle(color: context.tones.dim, fontSize: 13)),
  );
}

void _snack(BuildContext context, Object e) {
  final text = e is SoulseekEngineException
      ? e.message
      : e is SoulseekBlockedException
      ? e.message
      : '$e';
  notify('Soulseek', text, kind: NoticeKind.problem);
}

String _clock(DateTime t, DateTime now) {
  final hm =
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  if (t.year == now.year && t.month == now.month && t.day == now.day) {
    return hm;
  }
  return '${t.day}/${t.month} $hm';
}

/// A text field and a send button. Disabled with [disabledHint] when
/// [enabled] is false (offline).
class _Composer extends StatefulWidget {
  const _Composer({
    required this.onSend,
    required this.enabled,
    required this.hint,
    required this.disabledHint,
  });

  final Future<void> Function(String) onSend;
  final bool enabled;
  final String hint;
  final String disabledHint;

  @override
  State<_Composer> createState() => _ComposerState();
}

class _ComposerState extends State<_Composer> {
  final _text = TextEditingController();
  bool _sending = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final t = _text.text.trim();
    if (t.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      await widget.onSend(t);
      _text.clear();
    } catch (e) {
      if (mounted) _snack(context, e);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final h = Tokens.pagePad(context);
    return GlassSurface(
      radius: 0,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          h,
          8,
          h - 8,
          8 + MediaQuery.paddingOf(context).bottom,
        ),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _text,
                enabled: widget.enabled && !_sending,
                minLines: 1,
                maxLines: 4,
                maxLength: 2048,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => unawaited(_send()),
                decoration: InputDecoration(
                  hintText: widget.enabled ? widget.hint : widget.disabledHint,
                  counterText: '',
                  isDense: true,
                  border: InputBorder.none,
                ),
              ),
            ),
            IconButton(
              icon: const Icon(Icons.send_rounded),
              color: context.source('soulseek'),
              tooltip: 'Send',
              onPressed: widget.enabled && !_sending
                  ? () => unawaited(_send())
                  : null,
            ),
          ],
        ),
      ),
    );
  }
}

// ── Messages ────────────────────────────────────────────────────────────

class SoulseekMessagesPage extends StatelessWidget {
  const SoulseekMessagesPage({super.key, required this.session});
  final SoulseekSession session;

  @override
  Widget build(BuildContext context) {
    final store = session.chat.store;
    return _Page(
      title: 'Messages',
      actions: [
        HeaderAction(
          icon: Icons.edit_outlined,
          tooltip: 'New message',
          onPressed: () => unawaited(_newMessage(context)),
        ),
      ],
      child: ListenableBuilder(
        listenable: store.listenable,
        builder: (context, _) {
          final convs = store.conversations;
          if (convs.isEmpty) {
            return const _Empty(
              'No messages. Other Soulseek users can write to you while '
              "you're online; their messages appear here, quietly.",
            );
          }
          final now = DateTime.now();
          return ListView(
            padding: _listPad(context),
            children: [
              for (final c in convs)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(
                    c.username,
                    style: TextStyle(
                      color: context.tones.text,
                      fontWeight: c.unread > 0 ? FontWeight.w700 : null,
                    ),
                  ),
                  subtitle: Text(
                    '${c.last.incoming ? '' : 'You: '}${c.last.text}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.tones.dim, fontSize: 12),
                  ),
                  trailing: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(
                        _clock(c.last.time, now),
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 11,
                        ),
                      ),
                      if (c.unread > 0) ...[
                        const SizedBox(height: 4),
                        _Badge(c.unread),
                      ],
                    ],
                  ),
                  onTap: () => _push(
                    context,
                    session,
                    SoulseekThreadPage(session: session, username: c.username),
                  ),
                  onLongPress: () => unawaited(_delete(context, c.username)),
                ),
            ],
          );
        },
      ),
    );
  }

  Future<void> _newMessage(BuildContext context) async {
    final user = await _askName(context, 'New message', 'Soulseek username');
    if (user == null || !context.mounted) return;
    await _push(
      context,
      session,
      SoulseekThreadPage(session: session, username: user),
    );
  }

  Future<void> _delete(BuildContext context, String user) async {
    final store = session.chat.store;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete the conversation with $user?'),
        content: const Text('Only from this phone.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true && identical(store, session.chat.store)) {
      await store.deleteConversation(user);
    }
  }
}

Future<String?> _askName(BuildContext context, String title, String hint) {
  final text = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(title),
      content: TextField(
        controller: text,
        autofocus: true,
        maxLength: 64,
        decoration: InputDecoration(hintText: hint, counterText: ''),
        onSubmitted: (v) =>
            Navigator.pop(c, v.trim().isEmpty ? null : v.trim()),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(c),
          child: const Text('Cancel'),
        ),
        TextButton(
          onPressed: () {
            final v = text.text.trim();
            Navigator.pop(c, v.isEmpty ? null : v);
          },
          child: const Text('OK'),
        ),
      ],
    ),
  ).whenComplete(text.dispose);
}

class SoulseekThreadPage extends StatefulWidget {
  const SoulseekThreadPage({
    super.key,
    required this.session,
    required this.username,
  });

  final SoulseekSession session;
  final String username;

  @override
  State<SoulseekThreadPage> createState() => _ThreadPageState();
}

class _ThreadPageState extends State<SoulseekThreadPage> {
  SoulseekStore get _store => widget.session.chat.store;

  @override
  void initState() {
    super.initState();
    _store.addListener(_markRead);
    // After this frame: marking read notifies the pages underneath, which
    // mustn't rebuild in the middle of this one's build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _markRead();
    });
  }

  @override
  void dispose() {
    _store.removeListener(_markRead);
    super.dispose();
  }

  /// Open on screen: what arrives is read.
  void _markRead() =>
      unawaited(_store.markRead(widget.username, DateTime.now()));

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    return ListenableBuilder(
      listenable: Listenable.merge([s.listenable, _store.listenable]),
      builder: (context, _) {
        final msgs = _store.thread(widget.username).reversed.toList();
        final now = DateTime.now();
        return _Page(
          title: widget.username,
          actions: [
            if (s.isIPhone && s.communityAvailable)
              HeaderAction(
                icon: Icons.folder_open_rounded,
                tooltip: 'Browse files',
                onPressed: () =>
                    _browse(Navigator.of(context), s, widget.username),
              ),
            HeaderAction(
              icon: Icons.person_outline_rounded,
              tooltip: 'About ${widget.username}',
              onPressed: () =>
                  unawaited(showSoulseekUserSheet(context, s, widget.username)),
            ),
          ],
          composer: _Composer(
            enabled: s.isConnected,
            hint: 'Message ${widget.username}',
            disabledHint: 'Go online in Soulseek to send',
            onSend: (t) => s.chat.sendMessage(widget.username, t),
          ),
          child: msgs.isEmpty
              ? const _Empty('No messages yet.')
              : ListView.builder(
                  reverse: true,
                  padding: _listPad(context).copyWith(top: 12, bottom: 4),
                  itemCount: msgs.length,
                  itemBuilder: (context, i) =>
                      _Bubble(message: msgs[i], now: now),
                ),
        );
      },
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.now});
  final SoulseekMessage message;
  final DateTime now;

  @override
  Widget build(BuildContext context) {
    final mine = !message.incoming;
    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.78,
        ),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
          decoration: BoxDecoration(
            color: mine
                ? context.source('soulseek').withValues(alpha: 0.18)
                : context.tones.surface2,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              SelectableText(
                message.text,
                style: TextStyle(color: context.tones.text, fontSize: 14),
              ),
              const SizedBox(height: 2),
              Text(
                _clock(message.time, now),
                style: TextStyle(color: context.tones.dim, fontSize: 10),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ── Rooms ───────────────────────────────────────────────────────────────

class SoulseekRoomsPage extends StatefulWidget {
  const SoulseekRoomsPage({super.key, required this.session});
  final SoulseekSession session;

  @override
  State<SoulseekRoomsPage> createState() => _RoomsPageState();
}

class _RoomsPageState extends State<SoulseekRoomsPage> {
  final _filter = TextEditingController();
  bool _loading = false;
  String? _error;

  SoulseekChat get _chat => widget.session.chat;

  @override
  void initState() {
    super.initState();
    if (widget.session.isConnected) unawaited(_load(force: false));
  }

  @override
  void dispose() {
    _filter.dispose();
    super.dispose();
  }

  Future<void> _load({required bool force}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      await _chat.refreshRooms(force: force);
    } catch (e) {
      _error = e is SoulseekEngineException ? e.message : '$e';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _join(String room) async {
    try {
      if (_chat.joinedRoom != room) await _chat.joinRoom(room);
      if (mounted) {
        await _push(
          context,
          widget.session,
          SoulseekRoomPage(session: widget.session),
        );
      }
    } catch (e) {
      if (mounted) _snack(context, e);
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    return ListenableBuilder(
      listenable: Listenable.merge([s.listenable, _chat.listenable, _filter]),
      builder: (context, _) {
        final q = _filter.text.trim().toLowerCase();
        final rooms = _chat.rooms
            .where((r) => q.isEmpty || r.name.toLowerCase().contains(q))
            .toList();
        final joined = _chat.joinedRoom;
        return _Page(
          title: 'Rooms',
          actions: [
            if (s.isConnected)
              HeaderAction(
                icon: Icons.refresh_rounded,
                tooltip: 'Refresh',
                onPressed: () => unawaited(_load(force: true)),
              ),
          ],
          child: !s.isConnected
              ? const _Empty(
                  'Go online in Soulseek to see the rooms. Mai-An joins one '
                  'room at a time, and leaves it when you go offline.',
                )
              : ListView(
                  padding: _listPad(context),
                  children: [
                    TextField(
                      controller: _filter,
                      decoration: const InputDecoration(
                        hintText: 'Find a room',
                        prefixIcon: Icon(Icons.search_rounded),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (joined != null)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          Icons.forum_rounded,
                          color: context.source('soulseek'),
                        ),
                        title: Text(
                          joined,
                          style: TextStyle(
                            color: context.source('soulseek'),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        subtitle: Text(
                          "You're here · ${_chat.roomUserCount} people",
                          style: TextStyle(
                            color: context.tones.dim,
                            fontSize: 12,
                          ),
                        ),
                        trailing: _chat.roomUnread > 0
                            ? _Badge(_chat.roomUnread)
                            : null,
                        onTap: () => unawaited(_join(joined)),
                      ),
                    if (_loading)
                      const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      ),
                    if (_error case final why?)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Text(
                          why,
                          style: TextStyle(color: context.danger),
                        ),
                      ),
                    for (final r in rooms)
                      if (r.name != joined)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: Text(
                            r.name,
                            style: TextStyle(color: context.tones.text),
                          ),
                          trailing: Text(
                            '${r.users}',
                            style: TextStyle(color: context.tones.dim),
                          ),
                          onTap: () => unawaited(_join(r.name)),
                        ),
                  ],
                ),
        );
      },
    );
  }
}

class SoulseekRoomPage extends StatefulWidget {
  const SoulseekRoomPage({super.key, required this.session});
  final SoulseekSession session;

  @override
  State<SoulseekRoomPage> createState() => _RoomPageState();
}

class _RoomPageState extends State<SoulseekRoomPage> {
  SoulseekChat get _chat => widget.session.chat;

  @override
  void initState() {
    super.initState();
    _chat.roomPageOpen(true);
  }

  @override
  void dispose() {
    _chat.roomPageOpen(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    return ListenableBuilder(
      listenable: Listenable.merge([s.listenable, _chat.listenable]),
      builder: (context, _) {
        final room = _chat.joinedRoom;
        final lines = _chat.roomLines.reversed.toList();
        final now = DateTime.now();
        return _Page(
          title: room ?? 'Room',
          caption: room == null ? null : '${_chat.roomUserCount} people',
          actions: [
            if (room != null)
              HeaderAction(
                icon: Icons.logout_rounded,
                tooltip: 'Leave $room',
                onPressed: () {
                  unawaited(_chat.leaveRoom());
                  Navigator.of(context).maybePop();
                },
              ),
          ],
          composer: room == null
              ? null
              : _Composer(
                  enabled: s.isConnected,
                  hint: 'Say something in $room',
                  disabledHint: 'Go online in Soulseek to talk',
                  onSend: _chat.sayInRoom,
                ),
          child: room == null
              ? const _Empty(
                  "You're not in a room. Soulseek went offline, or you left.",
                )
              : lines.isEmpty
              ? const _Empty('Nothing said yet since you joined.')
              : ListView.builder(
                  reverse: true,
                  padding: _listPad(context).copyWith(top: 12, bottom: 4),
                  itemCount: lines.length,
                  itemBuilder: (context, i) {
                    final l = lines[i];
                    if (l.joined != null) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 2),
                        child: Text(
                          '${l.username} ${l.joined! ? 'joined' : 'left'}',
                          style: TextStyle(
                            color: context.tones.textTertiary,
                            fontSize: 11,
                          ),
                        ),
                      );
                    }
                    return Padding(
                      padding: const EdgeInsets.symmetric(vertical: 3),
                      child: Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(
                              text: '${_clock(l.time, now)}  ',
                              style: TextStyle(
                                color: context.tones.dim,
                                fontSize: 11,
                              ),
                            ),
                            TextSpan(
                              text: '${l.username}  ',
                              style: TextStyle(
                                color: context.source('soulseek'),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            TextSpan(text: l.text),
                          ],
                        ),
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 14,
                        ),
                      ),
                    );
                  },
                ),
        );
      },
    );
  }
}

// ── Wishlist ────────────────────────────────────────────────────────────

class SoulseekWishlistPage extends StatefulWidget {
  const SoulseekWishlistPage({super.key, required this.session});
  final SoulseekSession session;

  @override
  State<SoulseekWishlistPage> createState() => _WishlistPageState();
}

class _WishlistPageState extends State<SoulseekWishlistPage> {
  final _text = TextEditingController();

  SoulseekChat get _chat => widget.session.chat;

  @override
  void initState() {
    super.initState();
    unawaited(_chat.store.load());
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    final why = await _chat.addWishlist(_text.text);
    if (!mounted) return;
    if (why != null) {
      _snack(context, why);
    } else {
      _text.clear();
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _chat.listenable,
      builder: (context, _) {
        final terms = _chat.store.wishlist;
        return _Page(
          title: 'Wishlist',
          child: ListView(
            padding: _listPad(context),
            children: [
              Text(
                'While you\'re online, Soulseek searches one of these for you '
                'every few minutes (the server sets the pace). What it finds '
                'shows here.',
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _text,
                      maxLength: SoulseekStore.maxWishlistTermLength,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => unawaited(_add()),
                      decoration: const InputDecoration(
                        hintText: 'Artist, album or track…',
                        counterText: '',
                        isDense: true,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.add_rounded),
                    tooltip: 'Add to wishlist',
                    color: context.source('soulseek'),
                    onPressed: () => unawaited(_add()),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              for (final t in terms)
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(t, style: TextStyle(color: context.tones.text)),
                  subtitle: Text(
                    _hitsLine(_chat.hitsFor(t)),
                    style: TextStyle(color: context.tones.dim, fontSize: 12),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (_chat.newHitsFor(t) > 0) _Badge(_chat.newHitsFor(t)),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 18),
                        color: context.tones.dim,
                        tooltip: 'Remove',
                        onPressed: () => unawaited(_chat.removeWishlist(t)),
                      ),
                    ],
                  ),
                  onTap: () {
                    _chat.sawHits(t);
                    unawaited(
                      _push(
                        context,
                        widget.session,
                        SoulseekFilesPage(
                          session: widget.session,
                          title: t,
                          responses: _chat.hitsFor(t),
                          emptyText:
                              'Nothing found yet. Soulseek keeps looking while '
                              "you're online.",
                        ),
                      ),
                    );
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  static String _hitsLine(List<SoulseekResponse> hits) {
    final files = hits.fold(0, (n, r) => n + r.files.length);
    if (files == 0) return 'Nothing found yet';
    return '$files file${files == 1 ? '' : 's'} from ${hits.length} '
        'user${hits.length == 1 ? '' : 's'}';
  }
}

// ── Files (a browse, or wishlist hits) ──────────────────────────────────

void _browse(NavigatorState nav, SoulseekSession session, String username) {
  if (!session.communityAvailable || !session.isConnected) return;
  unawaited(
    nav.push(
      _communityRoute(
        session,
        SoulseekFilesPage(
          session: session,
          title: username,
          stream: session.chat.browse(username),
          emptyText: '$username shares no music Mai-An can play.',
        ),
      ),
    ),
  );
}

/// Files grouped by user and folder, each with a download button: another
/// user's whole share (from [stream]) or what the wishlist found
/// ([responses]).
class SoulseekFilesPage extends StatefulWidget {
  const SoulseekFilesPage({
    super.key,
    required this.session,
    required this.title,
    this.responses = const [],
    this.stream,
    this.emptyText = 'No files.',
  });

  final SoulseekSession session;
  final String title;
  final List<SoulseekResponse> responses;
  final Stream<SoulseekResponse>? stream;
  final String emptyText;

  @override
  State<SoulseekFilesPage> createState() => _FilesPageState();
}

class _FilesPageState extends State<SoulseekFilesPage> {
  /// "user\u0000folder" → files, in arrival order.
  final _folders = <String, List<SoulseekFile>>{};
  int _files = 0;
  StreamSubscription<SoulseekResponse>? _sub;
  bool _loading = false;
  String? _error;
  final _open = <String>{};

  static const _maxFiles = 25000;

  @override
  void initState() {
    super.initState();
    _sourceRoute = widget.session.connectedRoute;
    widget.responses.forEach(_add);
    if (widget.stream case final s?) {
      _loading = true;
      _sub = s.listen(
        (r) => setState(() => _add(r)),
        onError: (Object e) => setState(
          () => _error = e is SoulseekEngineException ? e.message : '$e',
        ),
        onDone: () {
          if (mounted) setState(() => _loading = false);
        },
      );
    }
    // A single folder starts open.
    if (_folders.length == 1) _open.add(_folders.keys.first);
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    super.dispose();
  }

  void _add(SoulseekResponse r) {
    for (final f in r.files) {
      if (_files >= _maxFiles) return;
      _folders.putIfAbsent('${r.username}\u0000${f.folder}', () => []).add(f);
      _files++;
    }
  }

  late final Object? _sourceRoute;
  Future<void> _download(String user, List<SoulseekFile> files) async {
    final s = widget.session;
    if (s.isIPhone &&
        (_sourceRoute == null ||
            s.connectedRoute != _sourceRoute ||
            !await confirmSoulseekDownload(context, s, files, user) ||
            !mounted)) {
      return;
    }
    var queued = 0;
    try {
      for (final f in files) {
        if (s.isIPhone && s.connectedRoute != _sourceRoute) return;
        if (await s.download(user, f)) queued++;
      }
    } catch (e) {
      if (mounted) _snack(context, e);
      return;
    }
    if (!mounted) return;
    _snack(
      context,
      queued == 0
          ? 'Already downloading.'
          : 'Downloading $queued file${queued == 1 ? '' : 's'} from $user.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final keys = _folders.keys.toList()..sort();
    return _Page(
      title: widget.title,
      caption: _files == 0
          ? null
          : _files == 1
          ? '1 file'
          : '$_files files',
      child: ListView(
        padding: _listPad(context),
        children: [
          if (_loading)
            LinearProgressIndicator(color: context.source('soulseek')),
          if (_error case final why?)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(why, style: TextStyle(color: context.danger)),
              ),
            ),
          if (!_loading && _error == null && keys.isEmpty)
            Text(
              widget.emptyText,
              style: TextStyle(color: context.tones.dim, fontSize: 13),
            ),
          for (final k in keys) ..._folder(k),
        ],
      ),
    );
  }

  List<Widget> _folder(String key) {
    final sep = key.indexOf('\u0000');
    final user = key.substring(0, sep);
    final folder = key.substring(sep + 1);
    final files = [..._folders[key]!]
      ..sort((a, b) => a.basename.compareTo(b.basename));
    final open = _open.contains(key);
    final name = folder.split(RegExp(r'[\\/]')).where((s) => s.isNotEmpty);
    return [
      ListTile(
        contentPadding: EdgeInsets.zero,
        leading: Icon(
          open ? Icons.folder_open_rounded : Icons.folder_rounded,
          color: context.tones.dim,
        ),
        title: Text(
          name.isEmpty ? folder : name.last,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: context.tones.text, fontSize: 14),
        ),
        subtitle: Text(
          '$user · ${files.length} file${files.length == 1 ? '' : 's'}',
          style: TextStyle(color: context.tones.dim, fontSize: 12),
        ),
        trailing: IconButton(
          icon: const Icon(Icons.download_rounded),
          color: context.source('soulseek'),
          tooltip: 'Download folder',
          onPressed: () => unawaited(_download(user, files)),
        ),
        onTap: () => setState(() => open ? _open.remove(key) : _open.add(key)),
      ),
      if (open)
        for (final f in files)
          ListTile(
            contentPadding: const EdgeInsets.only(left: 40),
            dense: true,
            title: Text(
              f.basename,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: context.tones.text, fontSize: 13),
            ),
            subtitle: Text(
              _fileLine(f),
              style: TextStyle(color: context.tones.dim, fontSize: 11),
            ),
            trailing: IconButton(
              icon: const Icon(Icons.download_rounded, size: 20),
              color: context.tones.dim,
              tooltip: 'Download',
              onPressed: () => unawaited(_download(user, [f])),
            ),
          ),
    ];
  }

  static String _fileLine(SoulseekFile f) {
    final parts = <String>[f.extension.toUpperCase()];
    if (f.bitDepth != null && f.sampleRate != null) {
      parts.add('${f.bitDepth}/${(f.sampleRate! / 1000).toStringAsFixed(1)}');
    } else if (f.bitRate != null) {
      parts.add('${f.bitRate} kbps');
    }
    parts.add('${(f.size / (1 << 20)).toStringAsFixed(1)} MB');
    return parts.where((p) => p.isNotEmpty).join(' · ');
  }
}

// ── A user ──────────────────────────────────────────────────────────────

/// Another user: their status and description, and buttons to message
/// them or browse their files.
Future<void> showSoulseekUserSheet(
  BuildContext context,
  SoulseekSession session,
  String username,
) {
  final guarded = _communityView(
    session,
    _UserSheet(session: session, username: username),
  );
  return showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => SingleChildScrollView(child: guarded),
  );
}

class _UserSheet extends StatefulWidget {
  const _UserSheet({required this.session, required this.username});
  final SoulseekSession session;
  final String username;

  @override
  State<_UserSheet> createState() => _UserSheetState();
}

/// "1,234 files in 56 folders · 1.2 MB/s", or null when the server knows
/// nothing about their share.
String? _shareLine(SoulseekUserInfo i) {
  final files = i.files, folders = i.folders, speed = i.averageSpeed;
  final parts = <String>[
    if (files != null && files > 0)
      '${_grouped(files)} file${files == 1 ? '' : 's'}'
          '${folders != null && folders > 0 ? ' in ${_grouped(folders)} folder${folders == 1 ? '' : 's'}' : ''}'
    else if (files == 0)
      'Shares nothing',
    if (speed != null && speed > 0) _speed(speed),
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

String _grouped(int n) =>
    n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+(?!\d))'), (_) => ',');

String _speed(int bytesPerSecond) => bytesPerSecond >= 1024 * 1024
    ? '${(bytesPerSecond / (1024 * 1024)).toStringAsFixed(1)} MB/s'
    : '${(bytesPerSecond / 1024).round()} KB/s';

class _UserSheetState extends State<_UserSheet> {
  SoulseekUserInfo? _info;
  String? _error;

  @override
  void initState() {
    super.initState();
    if (widget.session.isConnected) {
      widget.session.chat
          .userInfo(widget.username)
          .then(
            (i) => mounted ? setState(() => _info = i) : null,
            onError: (Object e) => mounted
                ? setState(
                    () => _error = e is SoulseekEngineException
                        ? e.message
                        : '$e',
                  )
                : null,
          );
    } else {
      _error = 'Go online in Soulseek to see who this is.';
    }
  }

  @override
  Widget build(BuildContext context) {
    final i = _info;
    final s = widget.session;
    return Padding(
      padding: EdgeInsets.fromLTRB(
        20,
        4,
        20,
        20 + MediaQuery.paddingOf(context).bottom,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.person_rounded, color: context.source('soulseek')),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  widget.username,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (i?.privileged ?? false)
                Tooltip(
                  message: 'Privileged',
                  child: Icon(
                    Icons.workspace_premium_rounded,
                    color: context.source('soulseek'),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (i == null && _error == null)
            LinearProgressIndicator(color: context.source('soulseek')),
          if (_error case final why?)
            Text(why, style: TextStyle(color: context.tones.dim, fontSize: 13)),
          if (i != null) ...[
            Text(
              switch (i.presence) {
                'online' => 'Online',
                'away' => 'Away',
                _ => 'Offline',
              },
              style: TextStyle(
                color: i.presence == 'online'
                    ? context.success
                    : context.tones.dim,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (_shareLine(i) case final line?)
              Text(
                line,
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            if (i.uploadSlots != null)
              Text(
                '${i.uploadSlots} upload slot${i.uploadSlots == 1 ? '' : 's'} · '
                'queue ${i.queueLength ?? 0} · '
                '${i.hasFreeUploadSlot == true ? 'a slot is free' : 'no free slot'}',
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            if (i.infoError case final why?)
              Text(
                why,
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            if (i.description case final d? when d.trim().isNotEmpty) ...[
              const SizedBox(height: 10),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: SingleChildScrollView(
                  child: SelectableText(
                    d.trim(),
                    style: TextStyle(color: context.tones.text, fontSize: 13),
                  ),
                ),
              ),
            ],
          ],
          const SizedBox(height: 14),
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              OutlinedButton.icon(
                icon: const Icon(Icons.chat_bubble_outline_rounded),
                label: const Text('Message'),
                onPressed: () {
                  final nav = Navigator.of(context)..pop();
                  unawaited(
                    nav.push(
                      _communityRoute(
                        s,
                        SoulseekThreadPage(
                          session: s,
                          username: widget.username,
                        ),
                      ),
                    ),
                  );
                },
              ),
              const SizedBox(height: 10),
              OutlinedButton.icon(
                icon: const Icon(Icons.folder_open_rounded),
                label: const Text('Browse files'),
                onPressed: s.isConnected && i?.presence != 'offline'
                    ? () {
                        final nav = Navigator.of(context)..pop();
                        _browse(nav, s, widget.username);
                      }
                    : null,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
