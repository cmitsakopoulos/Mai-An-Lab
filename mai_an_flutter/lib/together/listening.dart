import 'package:flutter/material.dart';

import '../core/notify.dart';
import '../sync/friends_phone.dart';
import '../ui/tokens.dart';
import 'package:mai_an_core/friends.dart' show friendErrorText;

/// Listening along as it is now, from the friends state: the same words in
/// the chat, the Hub and the player.
class ListenNow {
  const ListenNow({
    required this.friend,
    required this.name,
    this.joining = false,
    this.status = 'on',
    this.song,
    this.playing = false,
  });

  final String friend;
  final String name;

  /// Asked, no answer yet.
  final bool joining;

  /// The runtime's `ListenStatus`.
  final String status;
  final Map<Object?, Object?>? song;
  final bool playing;

  static ListenNow? of(Map<String, Object?> state) {
    final l = state['listen'];
    if (l is! Map) return null;
    if (l['following'] case final Map<Object?, Object?> x) {
      return ListenNow(
        friend: '${x['friend']}',
        name: '${x['name']}',
        status: '${x['status'] ?? 'on'}',
        song: x['song'] as Map<Object?, Object?>?,
        playing: x['playing'] == true,
      );
    }
    if (l['joining'] case final Map<Object?, Object?> x) {
      return ListenNow(
        friend: '${x['friend']}',
        name: '${x['name']}',
        joining: true,
      );
    }
    return null;
  }

  /// Who listens along with this phone.
  static List<String> withYou(Map<String, Object?> state) => [
    for (final x
        in ((state['listen'] as Map?)?['leading'] as List?) ?? const [])
      if (x is Map) '${x['name']}',
  ];

  static String songLine(Object? song) {
    if (song is! Map) return '';
    final a = song['artist'];
    return a is String && a.isNotEmpty
        ? '${song['title']} · $a'
        : '${song['title']}';
  }

  String get title => joining ? 'Joining $name…' : 'Listening along with $name';

  /// What goes on, in a few words.
  String get line {
    if (joining) return 'Asking their Mai An';
    if (song == null) return 'Nothing is playing yet';
    final s = '${song!['title']}';
    return switch (status) {
      'loading' => 'Getting $s ready…',
      'held' => '$s · paused here',
      'waiting' => "$s can't play here · waiting for the next song",
      _ => playing ? songLine(song) : '${songLine(song)} · $name paused',
    };
  }
}

/// In the player, under the names: whose songs these are and the way out, or
/// who listens with you.
class ListeningLine extends StatelessWidget {
  const ListeningLine({super.key, required this.accent});
  final Color accent;

  Future<void> _leave(PhoneFriends f) async {
    try {
      await f.act('listen/leave');
    } catch (e) {
      notify('Listening along', friendErrorText(e), kind: NoticeKind.problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    final f = PhoneFriends.active;
    if (f == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: f,
      builder: (context, _) {
        final now = ListenNow.of(f.state);
        final others = ListenNow.withYou(f.state);
        if (now == null && others.isEmpty) return const SizedBox.shrink();
        final text = now == null
            ? others.length == 1
                  ? '${others.single} is listening along'
                  : '${others.length} friends are listening along'
            : switch (now.status) {
                _ when now.joining => now.title,
                'loading' || 'held' || 'waiting' => now.line,
                _ => 'With ${now.name}',
              };
        return Row(
          children: [
            Icon(Icons.headphones_rounded, size: 16, color: accent),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: accent,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (now != null && !now.joining)
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: context.tones.text,
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () => _leave(f),
                child: const Text('Leave'),
              ),
          ],
        );
      },
    );
  }
}
