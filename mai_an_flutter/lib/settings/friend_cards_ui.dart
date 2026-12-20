import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/friends.dart'
    show FriendActionRefused, kSongCardNoteMax;

import '../core/notify.dart';
import '../sync/friends_phone.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import '../together/friend_sheets.dart' show MatchPill;
import 'settings_page.dart' show Dim;

/// Song cards (PLAN_FRIENDS F2) on the phone: Send to a friend…, and the
/// inbox of songs friends sent. The same as the Companion's.

String _clock(int ms) {
  final s = ms ~/ 1000;
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

String _ago(int ms) {
  final m = (DateTime.now().millisecondsSinceEpoch - ms) ~/ 60000;
  if (m < 1) return 'just now';
  if (m < 90) return '$m min ago';
  if (m < 2160) return '${(m / 60).round()} h ago';
  return '${(m / 1440).round()} d ago';
}

/// Friends who take song cards, from the page's state.
List<Map<String, Object?>> cardFriends(PhoneFriends f) => [
  for (final x in (f.state['friends'] as List?) ?? const [])
    if (x is Map && x['state'] == 'friend' && x['cards'] != false)
      x.cast<String, Object?>(),
];

/// Send to a friend…: the phone's file at [path], or the grey row of
/// [songUid]; from Now playing, [startMs] is where it was.
Future<void> sendToFriend(
  BuildContext context,
  PhoneFriends f, {
  String? path,
  String? songUid,
  required String what,
  int? startMs,
}) async {
  final fs = cardFriends(f);
  if (fs.isEmpty) {
    notify(
      'Friends',
      'Add a friend first: Settings → Friends',
      kind: NoticeKind.problem,
    );
    return;
  }
  await showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (ctx) => _SendSheet(
      friends: f,
      to: fs,
      // A grey or streamed row names its song; a file here, its path.
      body: {if (songUid != null) 'song_uid': songUid else 'path': path},
      what: what,
      startMs: startMs,
    ),
  );
}

class _SendSheet extends StatefulWidget {
  const _SendSheet({
    required this.friends,
    required this.to,
    required this.body,
    required this.what,
    this.startMs,
  });
  final PhoneFriends friends;
  final List<Map<String, Object?>> to;
  final Map<String, Object?> body;
  final String what;
  final int? startMs;

  @override
  State<_SendSheet> createState() => _SendSheetState();
}

class _SendSheetState extends State<_SendSheet> {
  late final Set<String> _picked = {
    if (widget.to.length == 1) '${widget.to.first['identity']}',
  };
  final _note = TextEditingController();
  late bool _from = (widget.startMs ?? 0) > 5000;
  bool _busy = false;

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    if (_picked.isEmpty) {
      notify('Friends', 'Pick a friend', kind: NoticeKind.problem);
      return;
    }
    setState(() => _busy = true);
    try {
      final r = await widget.friends.act('send', {
        ...widget.body,
        'to': _picked.toList(),
        'note': _note.text,
        'start_ms': _from ? widget.startMs : null,
      });
      if (!mounted) return;
      Navigator.of(context).pop();
      final held = (r['held'] as num?)?.toInt() ?? 0;
      final sent = (r['sent'] as num?)?.toInt() ?? 0;
      notify(
        'Friends',
        held == 0
            ? 'Sent'
            : sent > 0
            ? "Sent. It goes to the others when they're online."
            : "It goes when they're online.",
      );
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    } catch (e) {
      notify('Friends', '$e', kind: NoticeKind.problem);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final start = widget.startMs ?? 0;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Send to a friend',
                style: TextStyle(
                  color: context.tones.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              Dim(widget.what, size: 13),
              const SizedBox(height: 8),
              for (final x in widget.to)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _picked.contains('${x['identity']}'),
                  title: Text('${x['name']}'),
                  onChanged: _busy
                      ? null
                      : (on) => setState(() {
                          final id = '${x['identity']}';
                          on == true ? _picked.add(id) : _picked.remove(id);
                        }),
                ),
              TextField(
                controller: _note,
                maxLength: kSongCardNoteMax,
                minLines: 1,
                maxLines: 4,
                decoration: const InputDecoration(
                  hintText: 'A note (optional)',
                ),
              ),
              if (start > 5000)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: _from,
                  title: Text('Start from ${_clock(start)}'),
                  onChanged: _busy ? null : (v) => setState(() => _from = v),
                ),
              const SizedBox(height: 4),
              const Dim(
                "They get the song's name and artist, and play it from "
                'their own library or find it themselves. The music itself '
                'never leaves your household.',
                size: 12,
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                onPressed: _busy ? null : _send,
                icon: const Icon(Icons.send_rounded, size: 18),
                label: const Text('Send'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Songs from friends: what they sent, and what this household sent.
Future<void> showFriendInbox(BuildContext context, PhoneFriends f) =>
    showFrostedSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _Inbox(friends: f),
    );

class _Inbox extends StatefulWidget {
  const _Inbox({required this.friends});
  final PhoneFriends friends;

  @override
  State<_Inbox> createState() => _InboxState();
}

class _InboxState extends State<_Inbox> {
  PhoneFriends get f => widget.friends;
  List<Map<String, Object?>> _in = const [], _out = const [];
  bool _sent = false, _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  List<Map<String, Object?>> _rows(Object? v) => [
    for (final x in (v as List?) ?? const [])
      if (x is Map) x.cast<String, Object?>(),
  ];

  Future<void> _load() async {
    try {
      final r = await f.act('inbox');
      if (!mounted) return;
      setState(() {
        _in = _rows(r['inbox']);
        _out = _rows(r['sent']);
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Future<void> _do(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    try {
      await f.act(action, body);
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    }
    await _load();
  }

  Future<void> _play(Map<String, Object?> c, String uid) async {
    unawaited(_do('inbox/read', {'key': c['key']}));
    final play = f.playSong;
    if (play == null) return;
    Navigator.of(context).pop();
    await play(uid, (c['start_ms'] as num?)?.toInt());
  }

  void _find(Map<String, Object?> song, Map<String, Object?> c) {
    unawaited(_do('inbox/read', {'key': c['key']}));
    final q = [
      song['artist'],
      song['title'],
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' ');
    Navigator.of(context).pop();
    f.findOnline?.call(q);
  }

  Widget _card(Map<String, Object?> c) {
    final song = (c['song'] as Map?)?.cast<String, Object?>() ?? const {};
    final m = (c['match'] as Map?)?.cast<String, Object?>() ?? const {};
    final uid = m['song'] as String?;
    final probable = m['confidence'] == 'probable';
    final start = (c['start_ms'] as num?)?.toInt();
    final title = '${song['title'] ?? ''}';
    final artist = song['artist'] as String?;
    final read = c['read'] == true;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Opacity(
        opacity: uid == null ? 0.8 : 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              artist == null || artist.isEmpty ? title : '$title · $artist',
              style: TextStyle(
                color: context.tones.text,
                fontSize: 15,
                fontWeight: read ? FontWeight.w400 : FontWeight.w600,
              ),
            ),
            Dim(
              [
                'From ${c['from']}',
                _ago((c['at'] as num?)?.toInt() ?? 0),
                if (start != null) 'from ${_clock(start)}',
              ].join(' · '),
              size: 12,
            ),
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: MatchPill(m),
            ),
            if (c['note'] case final String note when note.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '“$note”',
                  style: TextStyle(color: context.tones.text, fontSize: 13),
                ),
              ),
            Wrap(
              spacing: 4,
              children: [
                if (uid != null)
                  TextButton.icon(
                    icon: const Icon(Icons.play_arrow_rounded, size: 18),
                    label: const Text('Play'),
                    onPressed: f.playSong == null ? null : () => _play(c, uid),
                  )
                else
                  TextButton.icon(
                    icon: const Icon(Icons.search_rounded, size: 18),
                    label: const Text('Find this'),
                    onPressed: f.findOnline == null
                        ? null
                        : () => _find(song, c),
                  ),
                if (probable)
                  TextButton(
                    onPressed: () => _do('inbox/not_this', {'key': c['key']}),
                    child: const Text('Not this one'),
                  ),
                TextButton(
                  onPressed: () => _do('inbox/delete', {'key': c['key']}),
                  child: const Text('Delete'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _sentRow(Map<String, Object?> c) {
    final state = c['state'];
    final artist = c['artist'] as String?;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(
        artist == null || artist.isEmpty
            ? '${c['title']}'
            : '${c['title']} · $artist',
      ),
      subtitle: Text(
        [
          'To ${c['to']}',
          _ago((c['at'] as num?)?.toInt() ?? 0),
          switch (state) {
            'delivered' => 'delivered',
            'refused' => "they don't take song cards",
            _ => "goes when they're online",
          },
        ].join(' · '),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = _sent ? _out : _in;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.8,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Songs from friends',
                style: TextStyle(
                  color: context.tones.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              const Dim(
                'Each plays from your own library. Not there? Find it in '
                'Search.',
                size: 13,
              ),
              const SizedBox(height: 10),
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: false,
                    label: Text(
                      _in.isEmpty ? 'Received' : 'Received (${_in.length})',
                    ),
                  ),
                  ButtonSegment(
                    value: true,
                    label: Text(
                      _out.isEmpty ? 'Sent' : 'Sent (${_out.length})',
                    ),
                  ),
                ],
                selected: {_sent},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => _sent = s.first),
              ),
              const SizedBox(height: 6),
              Flexible(
                child: !_loaded
                    ? const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : rows.isEmpty
                    ? Padding(
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        child: Dim(
                          _sent
                              ? 'Send a song from its menu in the Library: '
                                    'Send to a friend.'
                              : 'Nothing yet. When a friend sends you a song, '
                                    'it shows here.',
                        ),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final c in rows) _sent ? _sentRow(c) : _card(c),
                        ],
                      ),
              ),
              if (!_sent && _in.any((c) => c['read'] != true))
                TextButton(
                  onPressed: () => _do('inbox/read'),
                  child: const Text('Mark all read'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
