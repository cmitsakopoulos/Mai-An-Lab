import 'dart:async';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/friends.dart'
    show FriendActionRefused, PresetKind, chatSpans, friendErrorText;
import 'package:url_launcher/url_launcher.dart';

import '../core/haptics.dart';
import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../settings/friend_playlists_ui.dart' show showSharedPlaylists;
import '../sync/friends_phone.dart';
import '../ui/frost.dart';
import '../ui/iphone_sides.dart';
import '../ui/page_header.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'friend_sheets.dart';
import 'listening.dart';

/// One friend's chat (Together plan T2, redone in 5.3 fixes C6/C7):
/// messages, song cards and presets both ways, laid out like the chat apps
/// people know: day chips, bubbles grouped by sender, time and delivery
/// ticks inside each bubble, an unread divider and a jump-to-latest button.
/// Plain text and song identities only: download links show as text
/// (section 2).
class ChatPage extends StatefulWidget {
  const ChatPage({
    super.key,
    required this.friends,
    required this.identity,
    required this.name,
    this.onFriendSettings,
  });

  final PhoneFriends friends;
  final String identity;
  final String name;

  /// Opens Settings → Friends (what they may see, remove).
  final VoidCallback? onFriendSettings;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

/// One line of the thread as drawn: a day chip, the unread divider,
/// "Earlier messages", or an item with its place in a group.
sealed class _Line {
  const _Line();

  /// Keeps a line itself when others come before it: what it was doing goes
  /// on, and nothing is drawn anew.
  Key get key;
}

class _DayLine extends _Line {
  const _DayLine(this.label);
  final String label;
  @override
  Key get key => ValueKey('day:$label');
}

class _UnreadLine extends _Line {
  const _UnreadLine(this.count);
  final int count;
  @override
  Key get key => const ValueKey('unread');
}

class _EarlierLine extends _Line {
  const _EarlierLine();
  @override
  Key get key => const ValueKey('earlier');
}

class _ItemLine extends _Line {
  const _ItemLine(
    this.item, {
    required this.first,
    required this.last,
    this.status = false,
  });
  final Map<String, Object?> item;
  @override
  Key get key => ValueKey('${item['key']}');

  /// Your newest message with nothing after it: how it went is said under
  /// it in words.
  final bool status;

  /// First and last of a run from the same side: the last gets the tail
  /// and the larger gap after it.
  final bool first, last;
}

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  PhoneFriends get f => widget.friends;
  final _text = TextEditingController();
  final _scroll = ScrollController();
  List<Map<String, Object?>> _thread = const [];

  /// Sent here, not yet back from the runtime: shown at once (C6). Each
  /// already has the key it will be stored under, so it turns into the real
  /// message where it stands.
  final List<Map<String, Object?>> _pending = [];
  List<Map<String, Object?>> _shared = const [];
  bool _loaded = false;
  bool _more = false;
  int _limit = PhoneFriends.chatPage;

  /// The thread was read since the page opened. Until then it is as it was
  /// left, and what the first read adds was there before: it doesn't arrive.
  bool _read = false;

  /// Reading takes long enough to say so.
  bool _slow = false;
  Timer? _slowly;

  /// The thread's stamp in the friends state when it was last read. The
  /// state's moves on whenever anything in the thread does.
  Object? _stamp;
  bool _loading = false;
  bool _loadAgain = false;

  /// The thread could not be read: said instead of an empty chat.
  bool _failed = false;

  /// The app is in front. Behind another app, what arrives here has not
  /// been seen: it stays unread and is announced.
  bool _inSight = true;

  /// Keys seen; one that comes while the chat is watched makes its way in,
  /// once.
  final Set<String> _known = {};
  final Set<String> _fresh = {};

  /// Where the unread divider sits (the first unread item when the chat
  /// opened) and how many there were.
  String? _unreadFrom;
  int _unreadCount = 0;

  /// Scrolled up away from the newest: the jump button shows, with how
  /// many arrived meanwhile.
  bool _away = false;
  int _newBelow = 0;
  bool _hasText = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final now = WidgetsBinding.instance.lifecycleState;
    _inSight = now == null || now == AppLifecycleState.resumed;
    f.addListener(_changed);
    if (_inSight) f.chatOnScreen = widget.identity;
    _scroll.addListener(_onScroll);
    _text.text = f.drafts[widget.identity] ?? '';
    _hasText = _text.text.trim().isNotEmpty;
    _text.addListener(() {
      if (_text.text.trim().isEmpty) {
        f.drafts.remove(widget.identity);
      } else {
        f.drafts[widget.identity] = _text.text;
      }
      final has = _text.text.trim().isNotEmpty;
      if (has != _hasText) setState(() => _hasText = has);
    });
    if (f.threads[widget.identity] case final t?) {
      _thread = t.items;
      _more = t.more;
      _known.addAll([for (final x in t.items) '${x['key']}']);
      _markUnread(t.items);
      _loaded = true;
    } else {
      _slowly = Timer(const Duration(milliseconds: 400), () {
        if (!_loaded) setState(() => _slow = true);
      });
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _slowly?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    f.removeListener(_changed);
    if (f.chatOnScreen == widget.identity) f.chatOnScreen = null;
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final now = state == AppLifecycleState.resumed;
    if (now == _inSight) return;
    _inSight = now;
    if (now) {
      f.chatOnScreen = widget.identity;
      unawaited(_load());
    } else if (f.chatOnScreen == widget.identity) {
      f.chatOnScreen = null;
    }
  }

  /// The friends state moved: the header and the strips follow it, and the
  /// thread is read again when it is the thread that moved.
  void _changed() {
    if (!mounted) return;
    setState(() {});
    final now = _friend?['chat'];
    if (now == null || now != _stamp) unawaited(_load());
    unawaited(_loadShared());
  }

  void _onScroll() {
    if (!_scroll.hasClients) return;
    final away = _scroll.offset > 320;
    if (away != _away || (!away && _newBelow > 0)) {
      setState(() {
        _away = away;
        if (!away) _newBelow = 0;
      });
    }
  }

  void _toLatest() {
    if (!_scroll.hasClients) return;
    unawaited(
      _scroll.animateTo(0, duration: Tokens.motionSlow, curve: Tokens.curveIn),
    );
  }

  /// Whether this friend's notifications are muted (the household's
  /// setting, so the Companion keeps quiet too).
  bool get _muted =>
      ((f.state['notify'] as Map?)?['muted'] as List?)?.contains(
        widget.identity,
      ) ??
      false;

  Future<void> _mute(bool on) async {
    try {
      await f.act('notify/mute', {'identity': widget.identity, 'on': on});
      notify(widget.name, on ? 'Notifications muted' : 'Notifications back on');
    } catch (e) {
      notify(widget.name, friendErrorText(e), kind: NoticeKind.problem);
    }
  }

  Map<String, Object?>? get _friend {
    for (final x in (f.state['friends'] as List?) ?? const []) {
      if (x is Map && x['identity'] == widget.identity) {
        return x.cast<String, Object?>();
      }
    }
    return null;
  }

  /// Takes a new thread from the runtime: marks what is new so it slides
  /// in, counts arrivals while scrolled away, places the unread divider on
  /// the first load.
  void _take(List<Map<String, Object?>> t, bool more) {
    final first = !_read;
    // Only what comes after everything seen is new. Earlier messages, and a
    // pile that waited behind another app, simply are there.
    final seen = t.lastIndexWhere((x) => _known.contains('${x['key']}'));
    final fresh = [
      for (final x in t.skip(seen + 1))
        if (!first) x,
    ];
    if (fresh.length <= 3 && _inSight) {
      _fresh.addAll([for (final x in fresh) '${x['key']}']);
    }
    final arrived = fresh.where((x) => x['out'] != true).length;
    _known.addAll([for (final x in t) '${x['key']}']);
    _read = true;
    f.threads[widget.identity] = (
      items: t.length > PhoneFriends.chatPage
          ? t.sublist(t.length - PhoneFriends.chatPage)
          : t,
      more: more || t.length > PhoneFriends.chatPage,
      stamp: f.chatStamp(widget.identity),
    );
    if (first) _markUnread(t);
    // Bubbles the runtime now holds are its own.
    if (_pending.isNotEmpty) {
      final held = {for (final x in t) x['key']};
      _pending.removeWhere((p) => held.contains(p['key']));
    }
    _thread = t;
    _more = more;
    if (_away && arrived > 0) _newBelow += arrived;
  }

  /// Places the unread divider, as the chat is when it opens.
  void _markUnread(List<Map<String, Object?>> t) {
    final unread = [
      for (final x in t)
        if (x['out'] != true && x['read'] == false) x,
    ];
    if (unread.isEmpty) return;
    _unreadFrom = '${unread.first['key']}';
    _unreadCount = unread.length;
  }

  /// Reads the thread. Asked while it is reading, it reads once more only if
  /// the thread moved on meanwhile.
  Future<void> _load() async {
    if (_loading) {
      _loadAgain = true;
      return;
    }
    _loading = true;
    try {
      do {
        _loadAgain = false;
        final r = await f.act('chat', {
          'identity': widget.identity,
          'limit': _limit,
        });
        if (!mounted) return;
        final t = PhoneFriends.threadOf(r);
        if (t == null) {
          // The library isn't open yet: the state that says it is brings
          // us back here.
          setState(() => _failed = _thread.isEmpty);
          return;
        }
        setState(() {
          _take(t, r['more'] == true);
          _stamp = _friend?['chat'];
          _failed = false;
        });
        if (_inSight && t.any((x) => x['out'] != true && x['read'] == false)) {
          await f.act('chat/read', {'identity': widget.identity});
          if (!mounted) return;
        }
      } while (_loadAgain &&
          (_friend?['chat'] == null || _friend?['chat'] != _stamp));
    } on FriendActionRefused catch (e) {
      if (e.status == 404) f.threads.remove(widget.identity);
      if (e.status == 404 && mounted) {
        unawaited(Navigator.of(context).maybePop());
      }
    } catch (_) {
      if (mounted) setState(() => _failed = _thread.isEmpty);
    } finally {
      _loading = false;
      if (mounted && !_loaded) {
        setState(() => _loaded = true);
        unawaited(_loadShared());
      }
    }
  }

  bool _loadingShared = false;

  Future<void> _loadShared() async {
    if (_loadingShared || !_loaded) return;
    _loadingShared = true;
    try {
      final sh = await f.act('shared');
      final mine = [
        for (final x in (sh['incoming'] as List?) ?? const [])
          if (x is Map && x['friend'] == widget.identity)
            x.cast<String, Object?>(),
      ];
      String sig(List<Map<String, Object?>> l) =>
          l.map((x) => '${x['key']}${x['new']}${x['count']}').join();
      if (mounted && sig(mine) != sig(_shared)) {
        setState(() => _shared = mine);
      }
    } catch (_) {
      // The strip stays as it was.
    } finally {
      _loadingShared = false;
    }
  }

  Future<void> _do(String action, Map<String, Object?> body) async {
    try {
      await f.act(action, body);
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    }
    await _load();
  }

  static final _random = Random.secure();

  /// A message id (24 hex digits), as the runtime makes them.
  static String _newId() => [
    for (var i = 0; i < 12; i++)
      _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();

  /// Sends what is typed: the bubble shows at once with a clock, and how it
  /// goes follows as it happens (C4/C6). Nothing waits for the network.
  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty) return;
    unawaited(Haptics.current?.trigger('select'));
    final id = _newId();
    final local = <String, Object?>{
      'key': 'out:$id',
      'type': 'message',
      'out': true,
      'at': DateTime.now().millisecondsSinceEpoch,
      'state': 'sending',
      'text': text,
    };
    setState(() {
      _pending.add(local);
      _known.add('out:$id');
      _fresh.add('out:$id');
      _unreadFrom = null;
      _text.clear();
    });
    _toLatest();
    String? why;
    try {
      final r = await f.act('chat/send', {
        'identity': widget.identity,
        'text': text,
        'wait': false,
        'id': id,
        'limit': _limit,
      });
      final t = PhoneFriends.threadOf(r);
      if (t != null) {
        if (mounted) {
          setState(() {
            _take(t, r['more'] == true);
            _stamp = _friend?['chat'];
          });
        }
        return;
      }
      why = 'Mai An is still opening your library. Try again in a moment.';
    } on FriendActionRefused catch (e) {
      why = e.message;
    } catch (e) {
      why = friendErrorText(e);
    }
    // Not kept: give the words back, so nothing typed is lost.
    if (mounted) {
      setState(() {
        _pending.remove(local);
        if (_text.text.isEmpty) _text.text = text;
      });
    } else {
      f.drafts.putIfAbsent(widget.identity, () => text);
    }
    notify('Friends', why, kind: NoticeKind.problem);
  }

  /// Sends a song card: what plays now (from where it is) or a song
  /// picked from the library. Song names only, never the file.
  Future<void> _sendSong() async {
    final body = await pickSongToSend(context, f);
    if (body == null) return;
    try {
      final note = _text.text.trim();
      await f.act('send', {
        ...body,
        'to': [widget.identity],
        if (note.isNotEmpty) 'note': note,
        'wait': false,
      });
      if (note.isNotEmpty) _text.clear();
      _unreadFrom = null;
      await _load();
      _toLatest();
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    }
  }

  Future<void> _openLink(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) return;
    try {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      notify('Friends', "Couldn't open that link", kind: NoticeKind.problem);
    }
  }

  bool _isLocal(Map<String, Object?> x) => _pending.contains(x);

  /// Copy, delivery details and Delete (long press).
  Future<void> _itemMenu(Map<String, Object?> x) async {
    if (_isLocal(x)) return;
    unawaited(Haptics.current?.trigger('long_press'));
    final text = x['text'] as String?;
    final out = x['out'] == true;
    final picked = await showFrostedSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(_stateIcon(x) ?? Icons.schedule_rounded),
              title: Text(_stateTitle(x)),
              subtitle: Text(_details(x)),
            ),
            const Divider(height: 1),
            if (text != null)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy'),
                onTap: () => Navigator.pop(ctx, 'copy'),
              ),
            if (out && _canRetry(x))
              ListTile(
                leading: const Icon(Icons.refresh_rounded),
                title: const Text('Try again now'),
                onTap: () => Navigator.pop(ctx, 'retry'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(
                out && x['state'] != 'delivered' && x['state'] != 'refused'
                    ? "Delete (it won't go)"
                    : 'Delete here',
              ),
              subtitle: const Text("From this household's devices only"),
              onTap: () => Navigator.pop(ctx, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (picked == 'copy' && text != null) {
      await Clipboard.setData(ClipboardData(text: text));
      notify('Friends', 'Copied');
    } else if (picked == 'retry') {
      await _retry();
    } else if (picked == 'delete') {
      await _do('chat/delete', {'key': x['key']});
    }
  }

  Future<void> _retry() async {
    await _do('chat/retry', {'identity': widget.identity});
    notify('Friends', 'Trying ${widget.name} again…');
  }

  bool _canRetry(Map<String, Object?> x) =>
      x['state'] == 'waiting' || x['state'] == 'sending';

  /// A tap on a bubble that hasn't been delivered: what happened, in
  /// words, and what can be done (C6).
  void _tapItem(Map<String, Object?> x) {
    if (x['out'] != true || _isLocal(x)) return;
    if (x['state'] == 'delivered') return;
    unawaited(_itemMenu(x));
  }

  String _stateTitle(Map<String, Object?> x) {
    if (x['out'] != true) return 'Received ${_fullTime(_shownAt(x))}';
    return switch (x['state']) {
      'delivered' => 'Delivered',
      'sending' => 'Sending…',
      'waiting' => 'Not delivered yet',
      'needs_update' => 'Waiting for ${widget.name} to update',
      'refused' => 'Not delivered',
      _ => '',
    };
  }

  String _details(Map<String, Object?> x) {
    final name = widget.name;
    if (x['out'] != true) {
      final sent = (x['sent_at'] as num?)?.toInt();
      final at = (x['at'] as num?)?.toInt() ?? 0;
      return sent != null && at - sent > 120000
          ? 'Written ${_fullTime(sent)}, arrived ${_fullTime(at)}'
          : 'From $name';
    }
    final sent = 'Sent ${_fullTime((x['at'] as num?)?.toInt() ?? 0)}';
    return switch (x['state']) {
      'delivered' =>
        '$sent · reached $name ${_fullTime((x['delivered_at'] as num?)?.toInt() ?? 0)}',
      'sending' => '$sent · going now',
      'waiting' =>
        "$sent · $name wasn't reachable. It goes as soon as Mai An is on "
            'at both ends: yours on any of your devices.',
      'needs_update' =>
        "$sent · $name's Mai An can't take messages yet. It goes on its own "
            'once they update.',
      'refused' => '$sent · ${x['reason'] ?? 'They turned it down.'}',
      _ => sent,
    };
  }

  int _shownAt(Map<String, Object?> x) =>
      (x['sent_at'] as num?)?.toInt() ?? (x['at'] as num?)?.toInt() ?? 0;

  /// The thread as lines, oldest first.
  List<_Line> _lines() {
    final items = [..._thread, ..._pending];
    final out = <_Line>[if (_more) const _EarlierLine()];
    String? day;
    for (var i = 0; i < items.length; i++) {
      final x = items[i];
      final at = _shownAt(x);
      final d = chatDay(at);
      if (d != day) {
        out.add(_DayLine(d));
        day = d;
      }
      if (_unreadFrom != null && x['key'] == _unreadFrom) {
        out.add(_UnreadLine(_unreadCount));
      }
      bool joins(Map<String, Object?>? a, Map<String, Object?>? b) =>
          a != null &&
          b != null &&
          a['out'] == b['out'] &&
          chatDay(_shownAt(a)) == chatDay(_shownAt(b)) &&
          (_shownAt(b) - _shownAt(a)).abs() < 180000 &&
          b['key'] != _unreadFrom;
      final prev = i > 0 ? items[i - 1] : null;
      final next = i + 1 < items.length ? items[i + 1] : null;
      out.add(
        _ItemLine(
          x,
          first: !joins(prev, x),
          last: !joins(x, next),
          status: next == null && x['out'] == true,
        ),
      );
    }
    return out;
  }

  @override
  Widget build(BuildContext context) => IPhoneSides(child: _page(context));

  Widget _page(BuildContext context) {
    final friend = _friend;
    // False only when their build is known to lack messages (C1).
    final tooOld = friend?['messages'] == false;
    final accent = Theme.of(context).colorScheme.primary;
    final lines = _loaded ? _lines() : const <_Line>[];
    return Scaffold(
      backgroundColor: context.tones.bg,
      body: PageHeader(
        title: widget.name,
        titleLeading: Hero(
          tag: FriendAvatar.chatTag(widget.identity),
          child: FriendAvatar(name: widget.name, size: 34),
        ),
        caption: friendSeen(friend),
        captionBelow: true,
        // A conversation starts at the bottom: no large title.
        largeTitle: false,
        leading: HeaderBackButton(
          onPressed: () => Navigator.of(context).maybePop(),
        ),
        actions: [
          HeaderAction(
            icon: Icons.insights_rounded,
            tooltip: 'Songs you both have',
            onPressed: () => showFriendOverlap(
              context,
              f,
              identity: widget.identity,
              name: widget.name,
            ),
          ),
          PopupMenuButton<String>(
            tooltip: 'More',
            style: HeaderAction.style,
            icon: Icon(
              Icons.more_vert_rounded,
              size: HeaderAction.iconSize,
              color: context.tones.dim,
            ),
            onSelected: (v) {
              if (v == 'see') widget.onFriendSettings?.call();
              if (v == 'mute') unawaited(_mute(!_muted));
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                value: 'mute',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _muted
                        ? Icons.notifications_active_outlined
                        : Icons.notifications_off_outlined,
                  ),
                  title: Text(_muted ? 'Unmute' : 'Mute notifications'),
                ),
              ),
              if (widget.onFriendSettings != null)
                PopupMenuItem(
                  value: 'see',
                  child: ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.tune_rounded),
                    title: Text('What ${widget.name} can see'),
                  ),
                ),
            ],
          ),
        ],
        child: Builder(
          builder: (context) => Padding(
            padding: EdgeInsets.only(top: HeaderInsets.topOf(context)),
            child: Column(
              children: [
                if (friend != null && friend['state'] == 'friend' && tooOld)
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                    color: context.tones.surface,
                    child: Text(
                      "${widget.name}'s Mai An is older: messages wait until they "
                      'update. Songs still go.',
                      style: TextStyle(color: context.tones.dim, fontSize: 12),
                    ),
                  ),
                Reveal(child: _live(accent)),
                Reveal(child: _shared.isEmpty ? null : _sharedStrip(accent)),
                Expanded(
                  child: !_loaded
                      ? _slow
                            ? const Center(child: CircularProgressIndicator())
                            : const SizedBox.expand()
                      : lines.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(32),
                            child: Text(
                              _failed
                                  ? "This chat couldn't be opened yet. It "
                                        'shows here once your library is open.'
                                  : 'Say hello, or send ${widget.name} a '
                                        'song.\nOnly words and song names '
                                        'travel: never music or files.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: context.tones.dim),
                            ),
                          ),
                        )
                      : Stack(
                          children: [
                            ListView.builder(
                              controller: _scroll,
                              reverse: true,
                              keyboardDismissBehavior:
                                  ScrollViewKeyboardDismissBehavior.onDrag,
                              padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
                              itemCount: lines.length,
                              findChildIndexCallback: (key) {
                                final i = lines.indexWhere((l) => l.key == key);
                                return i < 0 ? null : lines.length - 1 - i;
                              },
                              itemBuilder: (context, i) {
                                final l = lines[lines.length - 1 - i];
                                return KeyedSubtree(
                                  key: l.key,
                                  child: _line(l, accent),
                                );
                              },
                            ),
                            Positioned(
                              right: 12,
                              bottom: 10,
                              child: _jumpButton(accent),
                            ),
                          ],
                        ),
                ),
                _composer(accent, enabled: friend?['state'] == 'friend'),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The round "to the newest" button, with how many arrived meanwhile.
  Widget _jumpButton(Color accent) => AnimatedScale(
    scale: _away ? 1 : 0,
    duration: Tokens.motionBase,
    curve: Tokens.curveIn,
    child: Stack(
      clipBehavior: Clip.none,
      children: [
        Material(
          color: context.tones.surfaceElevated,
          shape: const CircleBorder(),
          elevation: 3,
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: _toLatest,
            child: Padding(
              padding: EdgeInsets.all(8),
              child: Icon(
                Icons.keyboard_double_arrow_down_rounded,
                color: context.tones.text,
                size: 22,
              ),
            ),
          ),
        ),
        if (_newBelow > 0)
          Positioned(
            top: -6,
            right: -4,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
              decoration: BoxDecoration(
                color: accent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                '$_newBelow',
                style: TextStyle(
                  color: Tokens.onAccent(accent),
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _line(_Line l, Color accent) => switch (l) {
    _DayLine(:final label) => _chip(label),
    _UnreadLine(:final count) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 5),
        color: accent.withValues(alpha: 0.10),
        alignment: Alignment.center,
        child: Text(
          count == 1 ? '1 unread message' : '$count unread messages',
          style: TextStyle(
            color: accent,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
    _EarlierLine() => Center(
      child: TextButton.icon(
        icon: const Icon(Icons.history_rounded, size: 18),
        label: const Text('Earlier messages'),
        onPressed: () {
          _limit += 200;
          unawaited(_load());
        },
      ),
    ),
    _ItemLine() => _item(l, accent),
  };

  Widget _chip(String label) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 10),
    child: Center(
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        decoration: BoxDecoration(
          color: context.tones.surface,
          borderRadius: BorderRadius.circular(Tokens.radiusChip),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: context.tones.dim,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    ),
  );

  /// "Alex is playing Song" with Listen along while it's live (T3).
  Widget? _live(Color accent) {
    final along = ListenNow.of(f.state);
    if (along != null && along.friend == widget.identity) {
      return _strip(
        accent,
        icon: Icons.headphones_rounded,
        text: along.joining ? along.title : 'Listening along · ${along.line}',
        action: along.joining ? null : 'Leave',
        onTap: () => _listen('listen/leave', const {}),
      );
    }
    for (final x in (f.state['now'] as List?) ?? const []) {
      if (x is! Map || x['friend'] != widget.identity) continue;
      final has = matchState(x['match']).has;
      return _strip(
        accent,
        icon: Icons.music_note_rounded,
        text:
            '${x['playing'] == true ? 'Playing' : 'Paused'} · '
            '${ListenNow.songLine(x['song'])}',
        pill: MatchPill(x['match']),
        action: x['can_listen'] == true && has ? 'Listen along' : null,
        onTap: () => _listen('listen/join', {'friend': x['friend']}),
      );
    }
    return null;
  }

  /// Joins or leaves; how it goes shows in the strip.
  Future<void> _listen(String action, Map<String, Object?> body) async {
    try {
      await f.act(action, body);
    } catch (e) {
      notify('Listening along', friendErrorText(e), kind: NoticeKind.problem);
    }
  }

  Widget _strip(
    Color accent, {
    required IconData icon,
    required String text,
    Widget? pill,
    String? action,
    VoidCallback? onTap,
  }) => Container(
    margin: const EdgeInsets.fromLTRB(12, 6, 12, 0),
    padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
    decoration: BoxDecoration(
      color: accent.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(Tokens.radiusCard),
      border: Border.all(color: context.tones.tintEdge(accent)),
    ),
    child: Row(
      children: [
        Icon(icon, color: accent, size: 20),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.tones.text, fontSize: 13),
              ),
              if (pill != null) ...[const SizedBox(height: 4), pill],
            ],
          ),
        ),
        if (action != null) TextButton(onPressed: onTap, child: Text(action)),
      ],
    ),
  );

  /// Playlists this friend shares with you, newest first (T3).
  Widget _sharedStrip(Color accent) => SizedBox(
    height: 44,
    child: ListView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(12, 6, 12, 0),
      children: [
        for (final x in _shared)
          Padding(
            padding: const EdgeInsets.only(right: 6),
            child: ActionChip(
              avatar: Icon(
                Icons.queue_music_rounded,
                size: 16,
                color: x['new'] == true ? accent : context.tones.dim,
              ),
              label: Text('${x['title']}${x['new'] == true ? ' · new' : ''}'),
              onPressed: () async {
                await showSharedPlaylists(context, f);
                unawaited(_load());
              },
            ),
          ),
      ],
    ),
  );

  /// One rounded field with the song button inside it; the send button
  /// grows in once there is something to send (C7).
  Widget _composer(Color accent, {required bool enabled}) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                color: context.tones.surface,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  IconButton(
                    icon: const Icon(Icons.music_note_rounded),
                    tooltip: 'Send a song (with the text as its note)',
                    color: accent,
                    onPressed: enabled ? _sendSong : null,
                  ),
                  Expanded(
                    child: TextField(
                      controller: _text,
                      enabled: enabled,
                      minLines: 1,
                      maxLines: 6,
                      maxLength: 2000,
                      textCapitalization: TextCapitalization.sentences,
                      style: const TextStyle(fontSize: 16),
                      decoration: InputDecoration(
                        hintText: enabled ? 'Message' : 'Not friends yet',
                        counterText: '',
                        isDense: true,
                        border: InputBorder.none,
                        contentPadding: const EdgeInsets.fromLTRB(
                          0,
                          12,
                          14,
                          12,
                        ),
                      ),
                      onSubmitted: (_) => _send(),
                    ),
                  ),
                ],
              ),
            ),
          ),
          AnimatedSize(
            duration: Tokens.motionBase,
            curve: Tokens.curveIn,
            child: _hasText && enabled
                ? Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: TweenAnimationBuilder<double>(
                      tween: Tween(begin: 0.6, end: 1),
                      duration: Tokens.motionBase,
                      curve: Curves.easeOutBack,
                      builder: (_, v, child) =>
                          Transform.scale(scale: v, child: child),
                      child: IconButton.filled(
                        style: IconButton.styleFrom(
                          backgroundColor: accent,
                          foregroundColor: Tokens.onAccent(accent),
                          minimumSize: const Size(48, 48),
                        ),
                        icon: const Icon(Icons.send_rounded, size: 22),
                        tooltip: 'Send',
                        onPressed: _send,
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    ),
  );

  Widget _item(_ItemLine l, Color accent) {
    final x = l.item;
    final out = x['out'] == true;
    final key = '${x['key']}';
    final child = switch (x['type']) {
      'message' => _textBubble(x, out, accent, tail: l.last),
      'song_card' => _cardBubble(x, out, accent, tail: l.last),
      'preset' => _presetBubble(x, out, accent, tail: l.last),
      _ => const SizedBox.shrink(),
    };
    final row = Align(
      alignment: out ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.8,
        ),
        child: Padding(
          padding: EdgeInsets.only(top: l.first ? 6 : 1, bottom: 1),
          child: GestureDetector(
            onTap: () => _tapItem(x),
            onLongPress: () => _itemMenu(x),
            child: out ? _withStatus(child, x, shown: l.status) : child,
          ),
        ),
      ),
    );
    return _Arrives(
      arriving: _fresh.contains(key),
      out: out,
      onStart: () => _fresh.remove(key),
      child: row,
    );
  }

  /// How your newest message went, in words under it.
  /// The words fold away once another message is the newest.
  Widget _withStatus(
    Widget bubble,
    Map<String, Object?> x, {
    required bool shown,
  }) {
    final still = MediaQuery.disableAnimationsOf(context);
    final name = widget.name;
    final words = switch (x['state']) {
      'sending' => 'Sending…',
      'waiting' => 'Pending · goes when $name is online',
      'delivered' => 'Delivered',
      'needs_update' => 'Pending · $name needs to update Mai An',
      'refused' => 'Not delivered · tap to see why',
      _ => '',
    };
    final problem = x['state'] == 'refused' || x['state'] == 'needs_update';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        bubble,
        AnimatedSize(
          duration: still ? Duration.zero : Tokens.motionSlow,
          curve: Tokens.curveIn,
          alignment: Alignment.topRight,
          child: !shown
              ? const SizedBox.shrink()
              : Padding(
                  padding: const EdgeInsets.fromLTRB(6, 3, 4, 2),
                  child: Semantics(
                    liveRegion: true,
                    child: AnimatedSwitcher(
                      duration: still ? Duration.zero : Tokens.motionBase,
                      child: Text(
                        words,
                        key: ValueKey(words),
                        style: TextStyle(
                          color: problem
                              ? context.tones.ink(Tokens.amber)
                              : context.tones.dim,
                          fontSize: 11.5,
                        ),
                      ),
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Color _fill(bool out, Color accent) => out
      ? Color.alphaBlend(accent.withValues(alpha: 0.26), context.tones.surface)
      : context.tones.surface;

  BoxDecoration _bubble(bool out, Color accent, {required bool tail}) =>
      BoxDecoration(
        color: _fill(out, accent),
        borderRadius: BorderRadius.only(
          topLeft: const Radius.circular(18),
          topRight: const Radius.circular(18),
          bottomLeft: Radius.circular(!out && tail ? 4 : 18),
          bottomRight: Radius.circular(out && tail ? 4 : 18),
        ),
      );

  IconData? _stateIcon(Map<String, Object?> x) {
    if (x['out'] != true) return null;
    return switch (x['state']) {
      'sending' || 'waiting' => Icons.schedule_rounded,
      'delivered' => Icons.done_all_rounded,
      _ => Icons.error_outline_rounded,
    };
  }

  /// Time and, for yours, the delivery mark: 🕓 not there yet, ✓✓ delivered,
  /// ⚠ won't go as it is.
  Widget _meta(Map<String, Object?> x) {
    final icon = _stateIcon(x);
    final problem = x['state'] == 'refused' || x['state'] == 'needs_update';
    return Padding(
      padding: const EdgeInsets.only(left: 8, top: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            hourMinute(_shownAt(x)),
            style: TextStyle(
              color: context.tones.text.withValues(alpha: 0.55),
              fontSize: 11,
            ),
          ),
          if (icon != null) ...[
            const SizedBox(width: 3),
            AnimatedSwitcher(
              duration: Tokens.motionBase,
              transitionBuilder: (c, a) => ScaleTransition(scale: a, child: c),
              child: Icon(
                icon,
                key: ValueKey(icon),
                size: 15,
                color: problem
                    ? context.tones.ink(Tokens.amber)
                    : x['state'] == 'delivered'
                    ? context.tones.text.withValues(alpha: 0.9)
                    : context.tones.text.withValues(alpha: 0.55),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _textBubble(
    Map<String, Object?> x,
    bool out,
    Color accent, {
    required bool tail,
  }) {
    final spans = chatSpans('${x['text'] ?? ''}');
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 7, 10, 6),
      decoration: _bubble(out, accent, tail: tail),
      child: Wrap(
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.end,
        children: [
          Text.rich(
            TextSpan(
              style: TextStyle(
                color: context.tones.text,
                fontSize: 15.5,
                height: 1.3,
              ),
              children: [
                for (final s in spans)
                  if (s.url case final url?)
                    TextSpan(
                      text: s.text,
                      style: TextStyle(
                        color: Tokens.legibleAccent(accent),
                        decoration: TextDecoration.underline,
                      ),
                      recognizer: TapGestureRecognizer()
                        ..onTap = () => _openLink(url),
                    )
                  else
                    TextSpan(text: s.text),
              ],
            ),
          ),
          _meta(x),
        ],
      ),
    );
  }

  Widget _cardBubble(
    Map<String, Object?> x,
    bool out,
    Color accent, {
    required bool tail,
  }) {
    final song = (x['song'] as Map?)?.cast<String, Object?>() ?? const {};
    final m = (x['match'] as Map?)?.cast<String, Object?>() ?? const {};
    final uid = m['song'] as String?;
    final probable = m['confidence'] == 'probable';
    final start = (x['start_ms'] as num?)?.toInt();
    final title = '${song['title'] ?? ''}';
    final artist = song['artist'] as String?;
    return Container(
      width: 280,
      padding: const EdgeInsets.fromLTRB(8, 8, 10, 6),
      decoration: _bubble(out, accent, tail: tail),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.22),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: accent.withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(Icons.music_note_rounded, color: accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.text,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (artist != null && artist.isNotEmpty)
                        Text(
                          artist,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.tones.dim,
                            fontSize: 12,
                          ),
                        ),
                      const SizedBox(height: 4),
                      if (out)
                        Text(
                          start == null
                              ? 'You sent this'
                              : 'You sent this · from ${clock(start)}',
                          style: TextStyle(
                            color: context.tones.dim,
                            fontSize: 11,
                          ),
                        )
                      else
                        Wrap(
                          spacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            MatchPill(m),
                            if (start != null)
                              Text(
                                'from ${clock(start)}',
                                style: TextStyle(
                                  color: context.tones.dim,
                                  fontSize: 11,
                                ),
                              ),
                          ],
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (!out)
            Wrap(
              spacing: 2,
              children: [
                if (uid != null)
                  TextButton.icon(
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: Text(start == null ? 'Play' : 'Play from there'),
                    onPressed: f.playSong == null
                        ? null
                        : () => f.playSong!(uid, start),
                  )
                else
                  TextButton.icon(
                    icon: const Icon(Icons.search_rounded, size: 18),
                    label: const Text('Find it'),
                    onPressed: f.findOnline == null
                        ? null
                        : () => f.findOnline!(
                            [artist, title]
                                .whereType<String>()
                                .where((s) => s.trim().isNotEmpty)
                                .join(' '),
                          ),
                  ),
                if (probable)
                  TextButton(
                    onPressed: () => _do('inbox/not_this', {'key': x['key']}),
                    child: const Text('Not this one'),
                  ),
              ],
            ),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.end,
            children: [
              if (x['note'] case final String note when note.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 6, 0, 0),
                  child: Text(
                    note,
                    style: TextStyle(color: context.tones.text, fontSize: 15),
                  ),
                ),
              _meta(x),
            ],
          ),
        ],
      ),
    );
  }

  Widget _presetBubble(
    Map<String, Object?> x,
    bool out,
    Color accent, {
    required bool tail,
  }) {
    final eq = x['kind'] == PresetKind.eq;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 6),
      decoration: _bubble(out, accent, tail: tail),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.equalizer_rounded, color: accent),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  '${eq ? 'EQ' : 'Punch'} preset: ${x['name'] ?? ''}',
                  style: TextStyle(
                    color: context.tones.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (x['note'] case final String note when note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(note, style: TextStyle(color: context.tones.text)),
            ),
          Wrap(
            alignment: WrapAlignment.end,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (!out)
                TextButton(
                  onPressed: f.usePreset == null
                      ? null
                      : () => _usePreset(x, eq),
                  child: Text(eq ? 'Save to my presets' : 'Use these settings'),
                ),
              _meta(x),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _usePreset(Map<String, Object?> p, bool eq) async {
    if (!eq &&
        !await confirmDelete(
          context,
          title: "Use ${widget.name}'s Punch settings?",
          message:
              'They replace your Punch settings here. Punch stays on or '
              'off as it is.',
          confirmLabel: 'Use them',
        )) {
      return;
    }
    try {
      await f.usePreset!(p);
      notify(
        'Presets',
        eq ? 'Saved to your EQ presets: “${p['name']}”' : 'Punch settings used',
      );
    } catch (e) {
      notify('Presets', '$e', kind: NoticeKind.problem);
    }
  }
}

String _two(int n) => n.toString().padLeft(2, '0');

/// "14:05".
String hourMinute(int ms) {
  if (ms <= 0) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  return '${_two(t.hour)}:${_two(t.minute)}';
}

const _weekdays = [
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', //
  'Saturday', 'Sunday',
];
const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// The day chip over a thread: "Today", "Yesterday", "Monday" this week,
/// "15 Dec" this year, "15 Dec 2025" before.
String chatDay(int ms) {
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days <= 0) return 'Today';
  if (days == 1) return 'Yesterday';
  if (days < 7) return _weekdays[t.weekday - 1];
  final dm = '${t.day} ${_months[t.month - 1]}';
  return t.year == now.year ? dm : '$dm ${t.year}';
}

/// "Today 14:05", "Yesterday 09:12", "15 Dec 14:05".
String _fullTime(int ms) => ms <= 0 ? '' : '${chatDay(ms)} ${hourMinute(ms)}';

/// A friend's round initial, coloured from their name.
class FriendAvatar extends StatelessWidget {
  /// Their picture in Messages goes to the top of the chat, and back.
  static String chatTag(String identity) => 'chat:$identity';

  const FriendAvatar({
    super.key,
    required this.name,
    this.size = 44,
    this.icon,
  });
  final String name;
  final double size;
  final IconData? icon;

  static const _hues = [210.0, 160.0, 30.0, 280.0, 340.0, 50.0, 190.0, 120.0];

  @override
  Widget build(BuildContext context) {
    final h = _hues[name.codeUnits.fold(0, (a, b) => a + b) % _hues.length];
    final c = HSLColor.fromAHSL(1, h, 0.55, 0.55).toColor();
    final letter = name.trim().isEmpty
        ? '?'
        : name.trim().characters.first.toUpperCase();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: c.withValues(alpha: 0.22),
        border: Border.all(color: c.withValues(alpha: 0.5)),
      ),
      child: icon != null
          ? Icon(icon, color: c, size: size * 0.5)
          : Text(
              letter,
              style: TextStyle(
                color: c,
                fontSize: size * 0.42,
                fontWeight: FontWeight.w700,
              ),
            ),
    );
  }
}

/// "In touch 5 min ago", "Waiting for them to accept".
String friendSeen(Map<String, Object?>? x) {
  if (x == null) return '';
  switch (x['state']) {
    case 'pendingOut':
      return 'Waiting for them to accept';
    case 'pendingIn':
      return 'Wants to be friends';
  }
  final at = (x['last_seen'] as num?)?.toInt();
  return at == null ? 'Not in touch yet' : 'In touch ${ago(at)}';
}

String ago(int ms) {
  final s = DateTime.now().millisecondsSinceEpoch - ms;
  final m = s ~/ 60000;
  if (m < 1) return 'just now';
  if (m < 90) return '$m min ago';
  if (m < 2160) return '${(m / 60).round()} h ago';
  return '${(m / 1440).round()} d ago';
}

/// "14:05" today, "Tue 14:05" this week, "3 Dec" before.
String chatTime(int ms) {
  if (ms <= 0) return '';
  final t = DateTime.fromMillisecondsSinceEpoch(ms);
  final now = DateTime.now();
  String two(int n) => n.toString().padLeft(2, '0');
  final hm = '${two(t.hour)}:${two(t.minute)}';
  final days = DateTime(
    now.year,
    now.month,
    now.day,
  ).difference(DateTime(t.year, t.month, t.day)).inDays;
  if (days == 0) return hm;
  const wd = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  if (days < 7) return '${wd[t.weekday - 1]} $hm';
  const mo = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  return '${t.day} ${mo[t.month - 1]}';
}

/// "1:42".
String clock(int ms) {
  final s = ms ~/ 1000;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

/// A message that comes while the chat is watched: it rises out of the field
/// below, and those above move up with it. Any other is just its child.
class _Arrives extends StatefulWidget {
  const _Arrives({
    required this.arriving,
    required this.out,
    required this.onStart,
    required this.child,
  });

  /// Looked at once, when the message is first drawn.
  final bool arriving;
  final bool out;
  final VoidCallback onStart;
  final Widget child;

  @override
  State<_Arrives> createState() => _ArrivesState();
}

class _ArrivesState extends State<_Arrives>
    with SingleTickerProviderStateMixin {
  AnimationController? _in;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!widget.arriving || _in != null) return;
    widget.onStart();
    if (MediaQuery.disableAnimationsOf(context)) return;
    _in = AnimationController(vsync: this, duration: Tokens.motionSlow)
      ..forward();
  }

  @override
  void dispose() {
    _in?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = _in;
    return AnimatedBuilder(
      animation: c ?? kAlwaysCompleteAnimation,
      child: widget.child,
      builder: (context, child) {
        final v = Tokens.curveIn.transform(c?.value ?? 1);
        return ClipRect(
          clipBehavior: v == 1 ? Clip.none : Clip.hardEdge,
          child: Align(
            alignment: widget.out ? Alignment.topRight : Alignment.topLeft,
            heightFactor: v,
            child: Opacity(opacity: v, child: child),
          ),
        );
      },
    );
  }
}
