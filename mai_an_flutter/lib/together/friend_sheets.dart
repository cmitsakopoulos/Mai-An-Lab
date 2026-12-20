import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/friends.dart' show FriendActionRefused;

import '../core/notify.dart';
import '../sync/friends_phone.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'chat_page.dart' show ago;

/// The match state of a friend's song here, as one short label and colour
/// (Together T3): "You have this", "Probably yours", "Not in your library".
({String label, Color color, bool has}) matchState(Object? match) {
  final m = match is Map ? match : const <String, Object?>{};
  final where = m['where'];
  final uid = m['song'] ?? m['song_uid'];
  if (uid == null && (where == null || where == 'none')) {
    return (label: 'Not in your library', color: Tokens.dim, has: false);
  }
  if (m['confidence'] == 'probable') {
    return (label: 'Probably yours', color: Tokens.amber, has: true);
  }
  return (label: 'You have this', color: Tokens.accentGreen, has: true);
}

/// A small pill with [matchState]'s label.
class MatchPill extends StatelessWidget {
  const MatchPill(this.match, {super.key});
  final Object? match;

  @override
  Widget build(BuildContext context) {
    final s = matchState(match);
    final color = s.has ? context.tones.ink(s.color) : context.tones.dim;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            s.has ? Icons.check_circle_rounded : Icons.search_rounded,
            size: 12,
            color: color,
          ),
          const SizedBox(width: 4),
          Text(
            s.label,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

// ── Songs you both have ─────────────────────────────────────────────────

/// One friend's taste next to yours: how alike, artists you both play,
/// how many of their songs you have, and their most played songs, each
/// with its match state. Only what their taste grant lets them share.
Future<void> showFriendOverlap(
  BuildContext context,
  PhoneFriends f, {
  required String identity,
  required String name,
}) => showFrostedSheet<void>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _Overlap(friends: f, identity: identity, name: name),
);

class _Overlap extends StatefulWidget {
  const _Overlap({
    required this.friends,
    required this.identity,
    required this.name,
  });
  final PhoneFriends friends;
  final String identity;
  final String name;

  @override
  State<_Overlap> createState() => _OverlapState();
}

class _OverlapState extends State<_Overlap> {
  PhoneFriends get f => widget.friends;
  Map<String, Object?>? _v;
  bool _busy = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load({bool refresh = false}) async {
    setState(() => _busy = true);
    try {
      final r = await f.act('taste', {'refresh': refresh});
      final t = (r['taste'] as Map?)?.cast<String, Object?>();
      Map<String, Object?>? mine;
      for (final x in (t?['friends'] as List?) ?? const []) {
        if (x is Map && x['identity'] == widget.identity) {
          mine = x.cast<String, Object?>();
        }
      }
      if (mounted) setState(() => _v = mine);
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    } catch (_) {}
    if (mounted) setState(() => _busy = false);
  }

  Future<void> _walk() async {
    final play = f.playSongs;
    if (play == null) return;
    try {
      final r = await f.act('taste/walk', {'identity': widget.identity});
      final songs = [
        for (final u in (r['songs'] as List?) ?? const [])
          if (u is String) u,
      ];
      if (!mounted) return;
      if (songs.isEmpty) {
        notify('Friends', "None of their favourites are in your library yet");
        return;
      }
      Navigator.of(context).pop();
      await play(songs, 0);
    } on FriendActionRefused catch (e) {
      notify('Friends', e.message, kind: NoticeKind.problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _v;
    final accent = Theme.of(context).colorScheme.primary;
    final state = v?['state'];
    final top = [
      for (final x in (v?['top'] as List?) ?? const [])
        if (x is Map) x.cast<String, Object?>(),
    ];
    final artists = [
      for (final a in (v?['artists'] as List?) ?? const [])
        if (a is String) a,
    ];
    final match = (v?['match'] as num?)?.toInt();
    final common = (v?['common'] as num?)?.toInt() ?? 0;
    final of = (v?['of'] as num?)?.toInt() ?? 0;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.75,
      maxChildSize: 0.95,
      builder: (context, scroll) => ListView(
        controller: scroll,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'You and ${widget.name}',
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.refresh_rounded),
                tooltip: 'Ask again',
                onPressed: _busy ? null : () => _load(refresh: true),
              ),
            ],
          ),
          if (_busy && v == null)
            const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (v == null || state == 'not_shared')
            _quiet(
              "${widget.name} doesn't share their taste. They can turn it "
              'on in what you may see.',
            )
          else if (state == 'offline' && top.isEmpty)
            _quiet("${widget.name} isn't reachable right now. Try later.")
          else if (state == 'error' && top.isEmpty)
            _quiet("Couldn't ask ${widget.name}. Try again later.")
          else if (state == 'waiting' && top.isEmpty)
            _quiet('Asking ${widget.name}…')
          else ...[
            if (v['at'] case final int at)
              Text(
                'As of ${ago(at)}',
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            const SizedBox(height: 12),
            Row(
              children: [
                _stat(match == null ? '–' : '$match%', 'alike', accent),
                const SizedBox(width: 10),
                _stat('$common', 'of their $of songs you have', accent),
              ],
            ),
            if (artists.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text(
                'ARTISTS YOU BOTH PLAY',
                style: TextStyle(
                  color: context.tones.dim,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.6,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final a in artists)
                    Chip(label: Text(a), visualDensity: VisualDensity.compact),
                ],
              ),
            ],
            if (top.isNotEmpty) ...[
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      "${widget.name.toUpperCase()}'S MOST PLAYED",
                      style: TextStyle(
                        color: context.tones.dim,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.6,
                      ),
                    ),
                  ),
                  if (f.playSongs != null)
                    TextButton.icon(
                      icon: const Icon(Icons.shuffle_rounded, size: 18),
                      label: const Text('Play the ones you have'),
                      onPressed: _walk,
                    ),
                ],
              ),
              for (final t in top) _song(t),
            ],
          ],
        ],
      ),
    );
  }

  Widget _quiet(String text) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 24),
    child: Text(text, style: TextStyle(color: context.tones.dim)),
  );

  Widget _stat(String big, String small, Color accent) => Expanded(
    child: Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: context.tones.surface2,
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            big,
            style: TextStyle(
              color: accent,
              fontSize: 24,
              fontWeight: FontWeight.w800,
            ),
          ),
          Text(small, style: TextStyle(color: context.tones.dim, fontSize: 12)),
        ],
      ),
    ),
  );

  Widget _song(Map<String, Object?> t) {
    final uid = t['song_uid'] as String?;
    final artist = t['artist'] as String?;
    final title = '${t['title'] ?? ''}';
    return ListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (artist != null && artist.isNotEmpty)
            Text(artist, maxLines: 1, overflow: TextOverflow.ellipsis),
          const SizedBox(height: 3),
          MatchPill(t),
        ],
      ),
      trailing: uid != null
          ? IconButton(
              icon: const Icon(Icons.play_arrow_rounded),
              tooltip: 'Play',
              onPressed: f.playSongs == null
                  ? null
                  : () {
                      Navigator.of(context).pop();
                      unawaited(f.playSongs!([uid], 0));
                    },
            )
          : IconButton(
              icon: const Icon(Icons.search_rounded),
              tooltip: 'Find it',
              onPressed: f.findOnline == null
                  ? null
                  : () {
                      Navigator.of(context).pop();
                      f.findOnline!(
                        [artist, title]
                            .whereType<String>()
                            .where((s) => s.trim().isNotEmpty)
                            .join(' '),
                      );
                    },
            ),
    );
  }
}

// ── Send a song ─────────────────────────────────────────────────────────

/// What to send from the chat composer: what plays now, or a song from
/// this library. The body for the `send` action (`path` or `song_uid`,
/// `start_ms`); null when cancelled.
Future<Map<String, Object?>?> pickSongToSend(
  BuildContext context,
  PhoneFriends f,
) => showFrostedSheet<Map<String, Object?>>(
  context: context,
  isScrollControlled: true,
  showDragHandle: true,
  builder: (_) => _Picker(friends: f),
);

class _Picker extends StatefulWidget {
  const _Picker({required this.friends});
  final PhoneFriends friends;

  @override
  State<_Picker> createState() => _PickerState();
}

class _PickerState extends State<_Picker> {
  final _q = TextEditingController();
  List<Map<String, Object?>> _rows = const [];
  Timer? _debounce;
  int _gen = 0;

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _changed(String q) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 250), () => _search(q));
  }

  Future<void> _search(String q) async {
    final repo = widget.friends.repository();
    final gen = ++_gen;
    if (repo == null || q.trim().isEmpty) {
      setState(() => _rows = const []);
      return;
    }
    try {
      final rows = await repo.searchTracksSimple(q, limit: 30);
      if (mounted && gen == _gen) setState(() => _rows = rows);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final now = widget.friends.playerNow?.call();
    final playing = now != null && (now.path.isNotEmpty || now.songUid != null);
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.7,
        child: Column(
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'Send a song',
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ),
            if (playing)
              ListTile(
                leading: Icon(Icons.graphic_eq_rounded, color: accent),
                title: const Text("What's playing"),
                subtitle: now.posMs > 5000
                    ? const Text('From where it is now')
                    : null,
                onTap: () => Navigator.pop(context, {
                  if (now.songUid != null)
                    'song_uid': now.songUid
                  else
                    'path': now.path,
                  'start_ms': now.posMs > 5000 ? now.posMs : null,
                }),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
              child: TextField(
                controller: _q,
                autofocus: !playing,
                onChanged: _changed,
                decoration: InputDecoration(
                  hintText: 'Search your library',
                  prefixIcon: const Icon(Icons.search_rounded),
                  filled: true,
                  fillColor: context.tones.surface2,
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(22),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView(
                children: [
                  for (final r in _rows)
                    ListTile(
                      leading: const Icon(Icons.music_note_rounded),
                      title: Text(
                        '${r['title'] ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text(
                        [r['artist'], r['album']]
                            .whereType<String>()
                            .where((s) => s.isNotEmpty)
                            .join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => Navigator.pop(context, {'path': r['path']}),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
