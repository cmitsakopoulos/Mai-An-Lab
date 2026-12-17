import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mai_an_core/friends.dart'
    show FriendActionRefused, PresetKind, chatSpans;
import 'package:url_launcher/url_launcher.dart';

import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../settings/friend_taste_ui.dart' show showFriendTaste;
import '../sync/friends_phone.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';

/// One friend's chat (Together plan T2): messages, song cards and presets
/// both ways, oldest at the top. Plain text and song identities only:
/// download links show as text (section 2).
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

class _ChatPageState extends State<ChatPage> {
  PhoneFriends get f => widget.friends;
  final _text = TextEditingController();
  final _scroll = ScrollController();
  List<Map<String, Object?>> _thread = const [];
  bool _loaded = false;
  bool _sending = false;
  String? _seen;

  @override
  void initState() {
    super.initState();
    f.addListener(_changed);
    unawaited(_load());
  }

  @override
  void dispose() {
    f.removeListener(_changed);
    _text.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() => unawaited(_load());

  Map<String, Object?>? get _friend {
    for (final x in (f.state['friends'] as List?) ?? const []) {
      if (x is Map && x['identity'] == widget.identity) {
        return x.cast<String, Object?>();
      }
    }
    return null;
  }

  Future<void> _load() async {
    try {
      final r = await f.act('chat', {'identity': widget.identity});
      final t = [
        for (final x in (r['thread'] as List?) ?? const [])
          if (x is Map) x.cast<String, Object?>(),
      ];
      if (!mounted) return;
      final sig = t.map((x) => '${x['key']}${x['state']}${x['read']}').join();
      if (sig != _seen) {
        setState(() {
          _thread = t;
          _seen = sig;
        });
      }
      if (t.any((x) => x['out'] != true && x['read'] == false)) {
        await f.act('chat/read', {'identity': widget.identity});
      }
    } on FriendActionRefused catch (e) {
      if (e.status == 404 && mounted) Navigator.of(context).maybePop();
    } catch (_) {
    } finally {
      if (mounted && !_loaded) setState(() => _loaded = true);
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

  Future<void> _send() async {
    final text = _text.text.trim();
    if (text.isEmpty || _sending) return;
    setState(() => _sending = true);
    try {
      final r = await f.act('chat/send', {
        'identity': widget.identity,
        'text': text,
      });
      _text.clear();
      if (r['sent'] != true) {
        notify('Friends', "It goes when they're online.");
      }
      await _load();
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// Sends what plays now as a song card, from where it is.
  Future<void> _sendPlaying() async {
    final now = f.playerNow?.call();
    if (now == null || (now.path.isEmpty && now.songUid == null)) {
      notify('Friends', 'Play a song first, then send it from here.');
      return;
    }
    try {
      await f.act('send', {
        'to': [widget.identity],
        if (now.songUid != null) 'song_uid': now.songUid else 'path': now.path,
        'start_ms': now.posMs > 5000 ? now.posMs : null,
      });
      await _load();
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

  Future<void> _itemMenu(Map<String, Object?> x) async {
    final text = x['text'] as String?;
    final picked = await showFrostedSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (text != null)
              ListTile(
                leading: const Icon(Icons.copy_rounded),
                title: const Text('Copy'),
                onTap: () => Navigator.pop(ctx, 'copy'),
              ),
            ListTile(
              leading: const Icon(Icons.delete_outline_rounded),
              title: Text(
                x['out'] == true && x['state'] == 'waiting'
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
    } else if (picked == 'delete') {
      await _do('chat/delete', {'key': x['key']});
    }
  }

  @override
  Widget build(BuildContext context) {
    final friend = _friend;
    final canMessage = friend?['messages'] == true;
    final accent = Theme.of(context).colorScheme.primary;
    return Scaffold(
      backgroundColor: Tokens.bg,
      appBar: AppBar(
        backgroundColor: Tokens.bg,
        surfaceTintColor: Colors.transparent,
        titleSpacing: 0,
        title: Row(
          children: [
            FriendAvatar(name: widget.name, size: 34),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    friendSeen(friend),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(color: Tokens.dim, fontSize: 12),
                  ),
                ],
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.insights_rounded),
            tooltip: 'Songs you both have',
            onPressed: () => showFriendTaste(context, f),
          ),
          if (widget.onFriendSettings case final open?)
            IconButton(
              icon: const Icon(Icons.tune_rounded),
              tooltip: 'What ${widget.name} can see',
              onPressed: open,
            ),
        ],
      ),
      body: Column(
        children: [
          if (friend != null && friend['state'] == 'friend' && !canMessage)
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
              color: Tokens.surface2,
              child: Text(
                "${widget.name}'s Mai An is older: messages wait until they "
                'update. Songs still go.',
                style: const TextStyle(color: Tokens.dim, fontSize: 12),
              ),
            ),
          Expanded(
            child: !_loaded
                ? const Center(child: CircularProgressIndicator())
                : _thread.isEmpty
                ? Center(
                    child: Padding(
                      padding: const EdgeInsets.all(32),
                      child: Text(
                        'Say hello, or send ${widget.name} a song.\n'
                        'Only words and song names travel: never music '
                        'or files.',
                        textAlign: TextAlign.center,
                        style: const TextStyle(color: Tokens.dim),
                      ),
                    ),
                  )
                : ListView.builder(
                    controller: _scroll,
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                    itemCount: _thread.length,
                    itemBuilder: (context, i) {
                      final x = _thread[_thread.length - 1 - i];
                      return _item(x, accent);
                    },
                  ),
          ),
          _composer(accent, enabled: friend?['state'] == 'friend'),
        ],
      ),
    );
  }

  Widget _composer(Color accent, {required bool enabled}) => SafeArea(
    top: false,
    child: Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          IconButton(
            icon: const Icon(Icons.music_note_rounded),
            tooltip: "Send what's playing",
            color: accent,
            onPressed: enabled ? _sendPlaying : null,
          ),
          Expanded(
            child: TextField(
              controller: _text,
              enabled: enabled,
              minLines: 1,
              maxLines: 5,
              maxLength: 2000,
              textCapitalization: TextCapitalization.sentences,
              decoration: InputDecoration(
                hintText: enabled ? 'Message' : 'Not friends yet',
                counterText: '',
                filled: true,
                fillColor: Tokens.surface2,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(22),
                  borderSide: BorderSide.none,
                ),
              ),
              onSubmitted: (_) => _send(),
            ),
          ),
          const SizedBox(width: 4),
          IconButton.filled(
            style: IconButton.styleFrom(
              backgroundColor: accent,
              foregroundColor: Tokens.onAccent(accent),
            ),
            icon: _sending
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.send_rounded, size: 20),
            tooltip: 'Send',
            onPressed: enabled && !_sending ? _send : null,
          ),
        ],
      ),
    ),
  );

  Widget _item(Map<String, Object?> x, Color accent) {
    final out = x['out'] == true;
    final child = switch (x['type']) {
      'message' => _textBubble(x, out, accent),
      'song_card' => _cardBubble(x, out, accent),
      'preset' => _presetBubble(x, out, accent),
      _ => const SizedBox.shrink(),
    };
    return Align(
      alignment: out ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.8,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: GestureDetector(
            onLongPress: () => _itemMenu(x),
            child: Column(
              crossAxisAlignment: out
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: [
                child,
                Padding(
                  padding: const EdgeInsets.fromLTRB(6, 2, 6, 4),
                  child: Text(
                    [
                      chatTime((x['at'] as num?)?.toInt() ?? 0),
                      if (out)
                        switch (x['state']) {
                          'waiting' => 'waiting to go',
                          'refused' => "they don't take these",
                          _ => 'delivered',
                        },
                    ].join(' · '),
                    style: const TextStyle(
                      color: Tokens.textTertiary,
                      fontSize: 10,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  BoxDecoration _bubble(bool out, Color accent) => BoxDecoration(
    color: out ? accent.withValues(alpha: 0.22) : Tokens.surface2,
    borderRadius: BorderRadius.only(
      topLeft: const Radius.circular(18),
      topRight: const Radius.circular(18),
      bottomLeft: Radius.circular(out ? 18 : 4),
      bottomRight: Radius.circular(out ? 4 : 18),
    ),
    border: Border.all(color: out ? Tokens.tintEdge(accent) : Tokens.edge),
  );

  Widget _textBubble(Map<String, Object?> x, bool out, Color accent) {
    final spans = chatSpans('${x['text'] ?? ''}');
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      decoration: _bubble(out, accent),
      child: Text.rich(
        TextSpan(
          style: const TextStyle(color: Tokens.text, fontSize: 15),
          children: [
            for (final s in spans)
              if (s.url case final url?)
                TextSpan(
                  text: s.text,
                  style: TextStyle(
                    color: accent,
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
    );
  }

  Widget _cardBubble(Map<String, Object?> x, bool out, Color accent) {
    final song = (x['song'] as Map?)?.cast<String, Object?>() ?? const {};
    final m = (x['match'] as Map?)?.cast<String, Object?>() ?? const {};
    final uid = m['song'] as String?;
    final probable = m['confidence'] == 'probable';
    final start = (x['start_ms'] as num?)?.toInt();
    final title = '${song['title'] ?? ''}';
    final artist = song['artist'] as String?;
    final (label, color) = out
        ? ('You sent a song', Tokens.dim)
        : uid == null
        ? ('Not in your library', Tokens.dim)
        : probable
        ? ('Probably yours', Tokens.amber)
        : ('You have this', Tokens.accentGreen);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      decoration: _bubble(out, accent),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(Icons.music_note_rounded, color: accent),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Tokens.text,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (artist != null && artist.isNotEmpty)
                      Text(
                        artist,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Tokens.dim, fontSize: 12),
                      ),
                    Text(
                      start == null ? label : '$label · from ${clock(start)}',
                      style: TextStyle(color: color, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (x['note'] case final String note when note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                note,
                style: const TextStyle(color: Tokens.text, fontSize: 14),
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
        ],
      ),
    );
  }

  Widget _presetBubble(Map<String, Object?> x, bool out, Color accent) {
    final eq = x['kind'] == PresetKind.eq;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
      decoration: _bubble(out, accent),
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
                  style: const TextStyle(
                    color: Tokens.text,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          if (x['note'] case final String note when note.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(note, style: const TextStyle(color: Tokens.text)),
            ),
          if (!out)
            TextButton(
              onPressed: f.usePreset == null ? null : () => _usePreset(x, eq),
              child: Text(eq ? 'Save to my presets' : 'Use these settings'),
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

/// A friend's round initial, coloured from their name.
class FriendAvatar extends StatelessWidget {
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
