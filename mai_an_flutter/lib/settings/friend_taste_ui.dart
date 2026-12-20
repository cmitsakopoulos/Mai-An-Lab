import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/friends.dart' show FriendActionRefused;

import '../core/notify.dart';
import '../sync/friends_phone.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import '../together/friend_sheets.dart' show MatchPill;
import 'settings_page.dart' show Dim;

/// Taste (PLAN_FRIENDS F6) on the phone: how your tastes match each
/// friend's, the circle's shared favourites, and a walk through a friend's
/// most played songs. The same as the Companion's.

String _ago(int ms) {
  final m = (DateTime.now().millisecondsSinceEpoch - ms) ~/ 60000;
  if (m < 1) return 'just now';
  if (m < 90) return '$m min ago';
  if (m < 2160) return '${(m / 60).round()} h ago';
  return '${(m / 1440).round()} d ago';
}

List<Map<String, Object?>> _rows(Object? v) => [
  for (final x in (v as List?) ?? const [])
    if (x is Map) x.cast<String, Object?>(),
];

/// Taste: friends who share theirs, matched against this household's.
Future<void> showFriendTaste(BuildContext context, PhoneFriends f) =>
    showFrostedSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _Taste(friends: f),
    );

class _Taste extends StatefulWidget {
  const _Taste({required this.friends});
  final PhoneFriends friends;

  @override
  State<_Taste> createState() => _TasteState();
}

class _TasteState extends State<_Taste> {
  PhoneFriends get f => widget.friends;
  Map<String, Object?>? _v;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() => _busy = true);
    try {
      final r = await f.act('taste', {'refresh': refresh});
      if (mounted) {
        setState(() => _v = (r['taste'] as Map?)?.cast<String, Object?>());
      }
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    } catch (_) {
      // Shown as nothing to see.
    }
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _walk(Map<String, Object?> x) async {
    final play = f.playSongs;
    if (play == null) return;
    try {
      final r = await f.act('taste/walk', {'identity': x['identity']});
      final songs = [
        for (final u in (r['songs'] as List?) ?? const [])
          if (u is String) u,
      ];
      if (songs.isEmpty || !mounted) return;
      Navigator.of(context).pop();
      await play(songs, 0);
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    }
  }

  Future<void> _play(String uid) async {
    final play = f.playSongs;
    if (play == null) return;
    Navigator.of(context).pop();
    await play([uid], 0);
  }

  void _find(Map<String, Object?> t) {
    final q = [
      t['artist'],
      t['title'],
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' ');
    Navigator.of(context).pop();
    f.findOnline?.call(q);
  }

  TextStyle get _title => TextStyle(
    color: context.tones.text,
    fontSize: 15,
    fontWeight: FontWeight.w600,
  );

  List<Widget> _friend(Map<String, Object?> x) {
    final name = '${x['name']}';
    final match = (x['match'] as num?)?.toInt();
    final top = _rows(x['top']);
    final state = x['state'];
    final say = switch (state) {
      'not_shared' => "$name doesn't share their taste with you.",
      'old' => "$name's Mai An is too old for Taste.",
      'offline' => "Couldn't reach $name just now.",
      'error' => 'Something went wrong asking $name.',
      'waiting' => 'Not asked yet.',
      _ => null,
    };
    final artists = [
      for (final a in (x['artists'] as List?) ?? const [])
        if (a is String) a,
    ];
    final of = (x['of'] as num?)?.toInt() ?? 0;
    final common = (x['common'] as num?)?.toInt() ?? 0;
    final at = (x['at'] as num?)?.toInt();
    return [
      Padding(
        padding: const EdgeInsets.only(top: 14, bottom: 2),
        child: Text(
          match == null ? name : '$name · $match% match',
          style: _title,
        ),
      ),
      if (say != null && state != 'ok' && x['top'] == null)
        Dim(say, size: 13)
      else ...[
        if (state == 'offline' && at != null)
          Dim(
            "Couldn't reach them just now: this is from ${_ago(at)}.",
            size: 12,
          ),
        if (artists.isNotEmpty)
          Text(
            'You both play: ${artists.join(', ')}',
            style: TextStyle(color: context.tones.text, fontSize: 13),
          ),
        if (of > 0)
          Dim(
            'You have $common of '
            '${x['whole_list'] == true ? 'their $of songs' : 'the $of songs they played this year'}.',
            size: 12,
          ),
        if (top.isNotEmpty)
          Row(
            children: [
              const Expanded(child: Dim('Their most played', size: 12)),
              if (top.any((t) => t['song_uid'] != null))
                TextButton.icon(
                  icon: const Icon(Icons.play_arrow_rounded, size: 18),
                  label: const Text('Walk their taste'),
                  onPressed: f.playSongs == null ? null : () => _walk(x),
                ),
            ],
          ),
        for (final t in top.take(10)) _song(t),
      ],
    ];
  }

  Widget _song(Map<String, Object?> t) {
    final uid = t['song_uid'] as String?;
    final title = '${t['title'] ?? ''}';
    final artist = t['artist'] as String?;
    return Opacity(
      opacity: uid == null ? 0.75 : 1,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  artist == null || artist.isEmpty ? title : '$title · $artist',
                  style: TextStyle(color: context.tones.text, fontSize: 14),
                ),
                Dim('${t['plays'] ?? 0} plays', size: 12),
                const SizedBox(height: 2),
                MatchPill(t),
              ],
            ),
          ),
          if (uid != null)
            IconButton(
              tooltip: 'Play',
              icon: const Icon(Icons.play_arrow_rounded),
              onPressed: f.playSongs == null ? null : () => _play(uid),
            )
          else
            IconButton(
              tooltip: 'Find this',
              icon: const Icon(Icons.search_rounded),
              onPressed: f.findOnline == null ? null : () => _find(t),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final v = _v;
    final circle = _rows(v?['circle']);
    final friends = _rows(v?['friends']);
    final you = _rows(v?['you']);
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
              Text(
                'Taste',
                style: TextStyle(
                  color: context.tones.text,
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 2),
              const Dim(
                "Top artists and most played songs of the last year, from "
                'friends who share their taste. Names and counts only.',
                size: 13,
              ),
              const SizedBox(height: 6),
              Flexible(
                child: v == null
                    ? const Padding(
                        padding: EdgeInsets.all(16),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : ListView(
                        shrinkWrap: true,
                        children: [
                          if (circle.isNotEmpty) ...[
                            Padding(
                              padding: const EdgeInsets.only(top: 8, bottom: 2),
                              child: Text('Your circle plays', style: _title),
                            ),
                            for (final c in circle.take(10))
                              Dim(
                                '${c['name']} · '
                                '${(c['who'] as List?)?.join(', ') ?? ''}',
                                size: 13,
                              ),
                          ],
                          if (friends.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 16),
                              child: Dim('No friends yet.'),
                            ),
                          for (final x in friends) ..._friend(x),
                          Padding(
                            padding: const EdgeInsets.only(top: 14, bottom: 2),
                            child: Text('You', style: _title),
                          ),
                          Dim(
                            you.isEmpty
                                ? 'Nothing played this year yet.'
                                : you
                                      .map(
                                        (a) => '${a['name']} (${a['plays']})',
                                      )
                                      .join(', '),
                            size: 13,
                          ),
                        ],
                      ),
              ),
              TextButton(
                onPressed: _busy ? null : () => _load(refresh: true),
                child: Text(_busy ? 'Asking…' : 'Ask again'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
