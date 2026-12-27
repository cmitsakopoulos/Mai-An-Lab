import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/friends.dart' show FriendActionRefused;

import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../sync/friends_phone.dart';
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import '../together/friend_sheets.dart' show MatchPill;
import 'settings_page.dart' show Dim;

/// Shared playlists (PLAN_FRIENDS F3) on the phone: Share with friends…,
/// playlists friends shared here, and adding a song to one they let this
/// household edit. The same as the Companion's.

List<Map<String, Object?>> _rows(Object? v) => [
  for (final x in (v as List?) ?? const [])
    if (x is Map) x.cast<String, Object?>(),
];

String _songs(int n) => n == 1 ? '1 song' : '$n songs';

void _problem(Object e) => notify(
  'Friends',
  e is FriendActionRefused ? e.message : '$e',
  kind: NoticeKind.problem,
);

TextStyle _title(BuildContext context) => TextStyle(
  color: context.tones.text,
  fontSize: 18,
  fontWeight: FontWeight.w600,
);

/// Whether any friend is around to share with.
bool canShare(PhoneFriends? f) =>
    f != null &&
    ((f.state['friends'] as List?) ?? const []).any(
      (x) => x is Map && x['state'] == 'friend',
    );

/// Whether a friend shared a playlist this household may add songs to.
bool canAddShared(PhoneFriends? f) => f?.state['can_add_shared'] == true;

/// Share with friends…: who gets playlist [id], and who may edit it.
Future<void> sharePlaylist(
  BuildContext context,
  PhoneFriends f,
  int id,
  String name,
) async {
  final Map<String, Object?> r;
  try {
    r = await f.act('share/get', {'playlist': id});
  } catch (e) {
    _problem(e);
    return;
  }
  final fs = _rows(r['friends']);
  if (fs.isEmpty) {
    notify(
      'Friends',
      'Add a friend first: Settings → Friends',
      kind: NoticeKind.problem,
    );
    return;
  }
  if (!context.mounted) return;
  await showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _ShareSheet(friends: f, id: id, name: name, info: r),
  );
}

class _ShareSheet extends StatefulWidget {
  const _ShareSheet({
    required this.friends,
    required this.id,
    required this.name,
    required this.info,
  });
  final PhoneFriends friends;
  final int id;
  final String name;
  final Map<String, Object?> info;

  @override
  State<_ShareSheet> createState() => _ShareSheetState();
}

class _ShareSheetState extends State<_ShareSheet> {
  late final List<Map<String, Object?>> _fs = _rows(widget.info['friends']);
  late final Set<String> _on = {
    for (final x in _fs)
      if (x['shared'] == true) '${x['identity']}',
  };
  late final Set<String> _edit = {
    for (final x in _fs)
      if (x['editable'] == true) '${x['identity']}',
  };
  bool _busy = false;
  bool get _smart => widget.info['smart'] == true;

  Future<void> _save() async {
    setState(() => _busy = true);
    try {
      await widget.friends.act('share/set', {
        'playlist': widget.id,
        'friends': [
          for (final id in _on)
            {'identity': id, 'editable': _edit.contains(id)},
        ],
      });
      if (!mounted) return;
      Navigator.of(context).pop();
      notify(
        'Friends',
        _on.isEmpty
            ? 'No longer shared'
            : 'Shared with ${_on.length} ${_on.length == 1 ? 'friend' : 'friends'}',
      );
    } catch (e) {
      _problem(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Share with friends', style: _title(context)),
              const SizedBox(height: 2),
              Dim('“${widget.name}”', size: 13),
              const SizedBox(height: 8),
              for (final x in _fs) ..._friend(x),
              const SizedBox(height: 4),
              Dim(
                _smart
                    ? 'A smart playlist goes as its rule '
                          '(${widget.info['rule'] ?? 'smart'}) with the songs '
                          "it holds now. Friends can't edit it. Stop sharing "
                          'and they keep a copy marked No longer shared.'
                    : 'Friends get the song names and play them from their '
                          'own library. With Can edit, they may add, remove '
                          'and reorder songs and rename it. Stop sharing and '
                          'they keep a copy marked No longer shared.',
                size: 12,
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: _busy ? null : _save,
                child: const Text('Save'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _friend(Map<String, Object?> x) {
    final id = '${x['identity']}';
    final on = _on.contains(id);
    return [
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        value: on,
        title: Text('${x['name']}'),
        subtitle: Text(
          x['can'] != true
              ? "Their app can't take shared playlists yet: it goes once "
                    'they update'
              : on
              ? (x['sent'] == true ? 'Shared' : "Goes when they're online")
              : 'Not shared',
        ),
        onChanged: _busy
            ? null
            : (v) => setState(() => v ? _on.add(id) : _on.remove(id)),
      ),
      if (on && !_smart)
        CheckboxListTile(
          contentPadding: const EdgeInsets.only(left: 16),
          dense: true,
          value: _edit.contains(id),
          title: const Text('Can edit'),
          onChanged: _busy
              ? null
              : (v) => setState(
                  () => v == true ? _edit.add(id) : _edit.remove(id),
                ),
        ),
    ];
  }
}

/// Add to a friend's playlist…: this library's song (its [songUid], else
/// the file at [path]) onto a copy a friend lets this household edit.
Future<void> addToShared(
  BuildContext context,
  PhoneFriends f, {
  String? path,
  String? songUid,
  required String what,
}) async {
  final List<Map<String, Object?>> mine;
  try {
    mine = _rows(
      (await f.act('shared'))['incoming'],
    ).where((c) => c['editable'] == true && c['state'] == 'shared').toList();
  } catch (e) {
    _problem(e);
    return;
  }
  if (mine.isEmpty) {
    notify(
      'Friends',
      'No friend has shared a playlist you can edit',
      kind: NoticeKind.problem,
    );
    return;
  }
  if (!context.mounted) return;
  final c = await showFrostedSheet<Map<String, Object?>>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text("Add to a friend's playlist", style: _title(context)),
            Dim(what, size: 13),
            for (final c in mine)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.queue_music_rounded),
                title: Text('${c['title']}'),
                subtitle: Text(
                  '${c['from']} · ${_songs((c['count'] as num?)?.toInt() ?? 0)}',
                ),
                onTap: () => Navigator.pop(sheet, c),
              ),
          ],
        ),
      ),
    ),
  );
  if (c == null) return;
  try {
    await f.act('shared/edit', {
      'key': c['key'],
      'change': {
        'op': 'add',
        if (songUid != null) 'song_uid': songUid else 'path': path,
      },
    });
    notify('Friends', 'Added to “${c['title']}”');
  } catch (e) {
    _problem(e);
  }
}

/// Shared playlists: from friends, and this household's own.
Future<void> showSharedPlaylists(BuildContext context, PhoneFriends f) =>
    showFrostedSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => _Shared(friends: f),
    );

class _Shared extends StatefulWidget {
  const _Shared({required this.friends});
  final PhoneFriends friends;

  @override
  State<_Shared> createState() => _SharedState();
}

class _SharedState extends State<_Shared> {
  PhoneFriends get f => widget.friends;
  List<Map<String, Object?>> _in = const [], _out = const [];
  bool _yours = false, _loaded = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final r = await f.act('shared');
      if (!mounted) return;
      setState(() {
        _in = _rows(r['incoming']);
        _out = _rows(r['outgoing']);
        _loaded = true;
      });
    } catch (_) {
      if (mounted) setState(() => _loaded = true);
    }
  }

  Widget _copy(Map<String, Object?> c) {
    final ended = c['state'] == 'ended';
    final fresh = c['new'] == true && !ended;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(
        ended ? Icons.link_off_rounded : Icons.queue_music_rounded,
        color: ended ? context.tones.dim : null,
      ),
      title: Text(
        '${c['title']}',
        style: TextStyle(fontWeight: fresh ? FontWeight.w600 : FontWeight.w400),
      ),
      subtitle: Text(
        [
          'From ${c['from']}',
          _songs((c['count'] as num?)?.toInt() ?? 0),
          if (c['rule'] case final String r) r,
          if (ended) 'No longer shared',
          if (c['editable'] == true && !ended) 'you can edit',
          if (fresh) 'new',
        ].join(' · '),
      ),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: () async {
        await showFrostedSheet<void>(
          context: context,
          isScrollControlled: true,
          showDragHandle: true,
          builder: (_) => _Copy(friends: f, copyKey: '${c['key']}'),
        );
        await _load();
      },
    );
  }

  Widget _own(Map<String, Object?> o) => ListTile(
    contentPadding: EdgeInsets.zero,
    leading: const Icon(Icons.ios_share_rounded),
    title: Text('${o['title']}'),
    subtitle: Text(
      'With ${_rows(o['with']).map((w) => '${w['name']}${w['editable'] == true ? ' (can edit)' : ''}').join(', ')}',
    ),
    trailing: TextButton(
      onPressed: () async {
        final id = (o['id'] as num?)?.toInt();
        if (id == null) return;
        await sharePlaylist(context, f, id, '${o['title']}');
        await _load();
      },
      child: const Text('Change'),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final rows = _yours ? _out : _in;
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
              Text('Shared playlists', style: _title(context)),
              const SizedBox(height: 2),
              const Dim(
                'Songs play from your own library. Not there? Find them in '
                'Search.',
                size: 13,
              ),
              const SizedBox(height: 10),
              SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: false,
                    label: Text(
                      _in.isEmpty
                          ? 'From friends'
                          : 'From friends (${_in.length})',
                    ),
                  ),
                  ButtonSegment(
                    value: true,
                    label: Text(
                      _out.isEmpty ? 'Yours' : 'Yours (${_out.length})',
                    ),
                  ),
                ],
                selected: {_yours},
                showSelectedIcon: false,
                onSelectionChanged: (s) => setState(() => _yours = s.first),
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
                          _yours
                              ? 'Share one of your playlists from its menu: '
                                    'Share with friends.'
                              : 'Nothing yet. When a friend shares a '
                                    'playlist with you, it shows here.',
                        ),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (final c in rows) _yours ? _own(c) : _copy(c),
                        ],
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One playlist a friend shared, each song matched against this library.
class _Copy extends StatefulWidget {
  const _Copy({required this.friends, required this.copyKey});
  final PhoneFriends friends;
  final String copyKey;

  @override
  State<_Copy> createState() => _CopyState();
}

class _CopyState extends State<_Copy> {
  PhoneFriends get f => widget.friends;
  Map<String, Object?>? _p;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      final r = await f.act('shared/open', {'key': widget.copyKey});
      if (mounted) setState(() => _p = r);
    } catch (e) {
      _problem(e);
      if (mounted) Navigator.of(context).pop();
    }
  }

  Future<void> _edit(Map<String, Object?> change) async {
    setState(() => _busy = true);
    try {
      final r = await f.act('shared/edit', {
        'key': widget.copyKey,
        'change': change,
      });
      if (mounted) setState(() => _p = r);
    } catch (e) {
      _problem(e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  List<String> get _matched => [
    for (final x in _rows(_p?['rows']))
      if ((x['match'] as Map?)?['song'] case final String uid) uid,
  ];

  Future<void> _play(int index) async {
    final play = f.playSongs;
    final uids = _matched;
    if (play == null || uids.isEmpty) return;
    Navigator.of(context).pop();
    await play(uids, index);
  }

  void _find(Map<String, Object?> x) {
    final q = [
      x['artist'],
      x['title'],
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' ');
    Navigator.of(context).pop();
    f.findOnline?.call(q);
  }

  Future<void> _rename() async {
    final p = _p!;
    final c = TextEditingController(text: '${p['title']}');
    final name = await showDialog<String>(
      context: context,
      builder: (d) => AlertDialog(
        title: const Text('Rename'),
        content: TextField(
          controller: c,
          autofocus: true,
          onSubmitted: (v) => Navigator.pop(d, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(d, c.text),
            child: const Text('Rename'),
          ),
        ],
      ),
    );
    c.dispose();
    final n = name?.trim() ?? '';
    if (n.isNotEmpty && n != p['title']) {
      await _edit({'op': 'title', 'title': n});
    }
  }

  Future<void> _save(bool asRule) async {
    try {
      await f.act('shared/save', {'key': widget.copyKey, 'as_rule': asRule});
      notify(
        'Friends',
        asRule
            ? 'Saved the rule as your own playlist'
            : 'Saved as your own playlist. Songs not in your library show '
                  'greyed, with Find this.',
      );
      if (_p?['state'] == 'ended' && mounted) Navigator.of(context).pop();
    } catch (e) {
      _problem(e);
    }
  }

  Future<void> _delete() async {
    final p = _p!;
    final ended = p['state'] == 'ended';
    final ok = await confirmDelete(
      context,
      title: ended ? 'Delete this copy?' : 'Remove this shared playlist?',
      message: ended
          ? 'Delete “${p['title']}”? Your own playlists stay as they are.'
          : 'Remove “${p['title']}” from here? ${p['from']} still shares it; '
                'it comes back only if they share it again.',
      confirmLabel: ended ? 'Delete' : 'Remove',
    );
    if (!ok || !mounted) return;
    try {
      await f.act('shared/delete', {'key': widget.copyKey});
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      _problem(e);
    }
  }

  Widget _row(Map<String, Object?> x, int i, int n, bool ed) {
    final m = (x['match'] as Map?)?.cast<String, Object?>() ?? const {};
    final uid = m['song'] as String?;
    final artist = x['artist'] as String?;
    final matched = _matched;
    return Opacity(
      opacity: uid == null ? 0.75 : 1,
      child: ListTile(
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: Text(
          artist == null || artist.isEmpty
              ? '${x['title']}'
              : '${x['title']} · $artist',
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (x['album'] case final String a) Text(a),
            const SizedBox(height: 2),
            MatchPill(m),
          ],
        ),
        onTap: uid != null
            ? () => _play(matched.indexOf(uid))
            : f.findOnline == null
            ? null
            : () => _find(x),
        trailing: ed
            ? AnchoredMenuButton<String>(
                tooltip: 'More',
                enabled: !_busy,
                onSelected: (v) => _edit(switch (v) {
                  'up' => {'op': 'move', 'id': x['id'], 'to': i - 1},
                  'down' => {'op': 'move', 'id': x['id'], 'to': i + 1},
                  _ => {'op': 'remove', 'id': x['id']},
                }),
                items: () => [
                  if (i > 0)
                    const AnchoredMenuItem(
                      value: 'up',
                      label: 'Move up',
                      leading: Icon(Icons.arrow_upward_rounded, size: 20),
                    ),
                  if (i < n - 1)
                    const AnchoredMenuItem(
                      value: 'down',
                      label: 'Move down',
                      leading: Icon(Icons.arrow_downward_rounded, size: 20),
                    ),
                  AnchoredMenuItem(
                    value: 'remove',
                    label: 'Remove',
                    leading: Icon(
                      Icons.delete_outline_rounded,
                      size: 20,
                      color: context.danger,
                    ),
                  ),
                ],
              )
            : uid == null
            ? const Icon(Icons.search_rounded, size: 18)
            : const Icon(Icons.play_arrow_rounded, size: 18),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = _p;
    if (p == null) {
      return const SafeArea(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Center(child: CircularProgressIndicator()),
        ),
      );
    }
    final rows = _rows(p['rows']);
    final ended = p['state'] == 'ended';
    final ed = p['editable'] == true && !ended;
    final matched = _matched.length;
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text('${p['title']}', style: _title(context)),
                  ),
                  if (ed)
                    IconButton(
                      tooltip: 'Rename',
                      icon: const Icon(Icons.edit_outlined, size: 20),
                      onPressed: _busy ? null : _rename,
                    ),
                ],
              ),
              Dim(
                [
                  'From ${p['from']}',
                  _songs(rows.length),
                  '$matched in your library',
                  if (p['rule'] case final String r) 'smart: $r',
                ].join(' · '),
                size: 13,
              ),
              if (ended)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Dim(
                    '${p['from']} stopped sharing it. Keep it as your own '
                    'playlist or delete it.',
                    color: context.tones.ink(Tokens.amber),
                    size: 12,
                  ),
                ),
              if (p['cut'] == true)
                Dim('Only the first ${rows.length} songs came.', size: 12),
              const SizedBox(height: 6),
              Flexible(
                child: rows.isEmpty
                    ? const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Dim('No songs on it yet.'),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          for (var i = 0; i < rows.length; i++)
                            _row(rows[i], i, rows.length, ed),
                        ],
                      ),
              ),
              if (ed)
                Dim(
                  "Add songs from the Library: a song's menu → Add to a "
                  "friend's playlist. Your changes go to ${p['from']}, whose "
                  'copy is the one everyone sees.',
                  size: 11,
                ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                alignment: WrapAlignment.end,
                children: [
                  TextButton(onPressed: _delete, child: const Text('Delete')),
                  if (p['rule'] != null)
                    TextButton(
                      onPressed: () => _save(true),
                      child: const Text('Save the rule'),
                    ),
                  OutlinedButton(
                    onPressed: () => _save(false),
                    child: const Text('Save as my playlist'),
                  ),
                  if (matched > 0)
                    FilledButton.icon(
                      onPressed: f.playSongs == null ? null : () => _play(0),
                      icon: const Icon(Icons.play_arrow_rounded, size: 18),
                      label: const Text('Play'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
