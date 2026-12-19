import '../catalogue.dart';
import 'cards.dart';
import 'match.dart';
import 'presets.dart';
import 'protocol.dart';
import 'store.dart';

/// Longest text message, in characters (Together plan, section 4).
const kFriendTextMax = 2000;

/// A typed message to a friend: plain text and nothing else. No
/// attachments, no files, no sources (Together plan, section 2).
class FriendText {
  const FriendText(this.text, {this.sentAt});
  final String text;

  /// When the writer sent it, by their clock, ms (5.3 fixes C3). Older
  /// builds neither send nor keep it.
  final int? sentAt;

  Map<String, Object?> toJson() => {'text': text, 'sent_at': ?sentAt};

  /// Strict: unknown fields dropped, trimmed, capped. Null when empty.
  static FriendText? fromJson(Object? v) {
    if (v is! Map) return null;
    final t = v['text'];
    if (t is! String) return null;
    var s = t.trim();
    if (s.isEmpty) return null;
    if (s.length > kFriendTextMax) s = s.substring(0, kFriendTextMax);
    final at = v['sent_at'];
    return FriendText(s, sentAt: at is int && at > 0 ? at : null);
  }
}

/// What became of an outgoing chat item, as the pages show it (C1):
/// `sending` (not tried yet), `waiting` (tried, they weren't reached),
/// `needs_update` (their Mai An can't take this kind yet), `refused`
/// (they said no for good) or `delivered` (one of their devices has it).
String chatState(FriendMessageRecord m, FriendRecord? to) {
  if (m.delivered) return 'delivered';
  if (m.refused != null) return 'refused';
  final cap = FriendType.capFor(m.type);
  if (to != null &&
      cap != null &&
      to.caps.isNotEmpty &&
      !to.caps.contains(cap)) {
    return 'needs_update';
  }
  return m.tries == 0 ? 'sending' : 'waiting';
}

/// A refusal reason in words, for the sheet behind a problem bubble.
String chatRefusalText(String? reason) => switch (reason) {
  'not_allowed' => "They aren't taking messages and songs from you.",
  'too_many' => 'Their inbox is full.',
  'not_friends' || 'unknown_peer' => "You aren't friends any more.",
  'bad_card' || 'bad_preset' || 'bad_message' || 'malformed' =>
    "Their Mai An couldn't read it.",
  'too_large' => 'It was too long.',
  null => '',
  _ => 'They turned it down ($reason).',
};

/// The message types a chat shows, in one thread per friend.
const kChatTypes = {FriendType.message, FriendType.songCard, FriendType.preset};

/// The chats side of the friends store: one thread per friend made of
/// their messages, song cards and presets, both ways.
class FriendChats {
  FriendChats(this.store);
  final FriendStore store;

  Catalogue get _cat => store.cells.catalogue;

  /// Keeps a text that came from [f]. Returns false for a repeat. Throws
  /// [StateError] when the inbox is full of unread items (C2).
  bool receive(FriendRecord f, String id, FriendText t) =>
      store.receive(f.identity, FriendType.message, id, t.toJson());

  /// Queues [text] for [friend]. Throws [StateError] when it is empty or
  /// they aren't a friend.
  FriendMessageRecord queue(String friend, String text) {
    final t = FriendText.fromJson({'text': text});
    if (t == null) throw StateError('Type a message');
    final f = store.friend(friend);
    if (f == null || !f.isFriend) throw StateError('Not a friend');
    return store.queue(
      f.identity,
      FriendType.message,
      FriendText(t.text, sentAt: store.nowMs).toJson(),
    );
  }

  /// Unread incoming chat items, all friends or one.
  int unread([String? friend]) => store
      .messages(friend: friend, outgoing: false)
      .where((m) => !m.read && kChatTypes.contains(m.type))
      .length;

  /// One item of a thread as the pages show it, or null when it isn't a
  /// chat item or doesn't parse.
  Map<String, Object?>? item(FriendMessageRecord m, [FriendRecord? to]) {
    to ??= m.outgoing ? store.friend(m.friend) : null;
    final state = m.outgoing ? chatState(m, to) : null;
    final base = <String, Object?>{
      'key': m.key,
      'type': m.type,
      'out': m.outgoing,
      'at': m.at,
      if (!m.outgoing) 'read': m.read,
      'state': ?state,
      if (m.deliveredAt != null) 'delivered_at': m.deliveredAt,
      if (m.tries > 0) 'tries': m.tries,
      if (m.refused != null) 'reason': chatRefusalText(m.refused),
    };
    switch (m.type) {
      case FriendType.message:
        final t = FriendText.fromJson(m.body);
        if (t == null) return null;
        final spans = chatSpans(t.text);
        // The writer's time (C3), never later than it arrived here: their
        // clock may be ahead.
        final sent = t.sentAt;
        return {
          ...base,
          'text': t.text,
          if (!m.outgoing && sent != null) 'sent_at': sent < m.at ? sent : m.at,
          // Only with a link in it: which parts may be opened, by the same
          // rule everywhere (download links stay plain text).
          if (spans.any((x) => x.url != null))
            'spans': [
              for (final x in spans) {'text': x.text, 'url': ?x.url},
            ],
        };
      case FriendType.songCard:
        final card = FriendCards.of(m);
        if (card == null) return null;
        var match = matchForeign(_cat, card.song);
        if (m.body['not_uid'] case final String no when no == match.songUid) {
          match = ForeignMatch.none;
        }
        return {...base, ...card.toJson(), 'match': match.toJson()};
      case FriendType.preset:
        final p = FriendPresets.of(m);
        if (p == null) return null;
        return {...base, ...p.toJson()};
    }
    return null;
  }

  /// The thread with [friend], oldest first, the last [limit] items.
  List<Map<String, Object?>> thread(String friend, {int limit = 300}) =>
      page(friend, limit: limit).items;

  /// The last [limit] items of the thread with [friend], oldest first, and
  /// whether earlier ones exist (C5).
  ({List<Map<String, Object?>> items, bool more}) page(
    String friend, {
    int limit = 300,
  }) {
    final to = store.friend(friend);
    final all = store.messages(friend: friend); // newest first
    final out = <Map<String, Object?>>[];
    var more = false;
    for (final m in all) {
      if (!kChatTypes.contains(m.type)) continue;
      if (out.length >= limit) {
        more = true;
        break;
      }
      final i = item(m, to);
      if (i != null) out.add(i);
    }
    return (items: out.reversed.toList(), more: more);
  }

  /// One row per friend (pending ones too), newest activity first: the
  /// last item in words and the unread count.
  List<Map<String, Object?>> list() {
    final rows = <Map<String, Object?>>[];
    for (final f in store.friends) {
      FriendMessageRecord? last;
      var unread = 0;
      for (final m in store.messages(friend: f.identity)) {
        if (!kChatTypes.contains(m.type)) continue;
        last ??= m;
        if (!m.outgoing && !m.read) unread++;
      }
      rows.add({
        'identity': f.identity,
        'name': f.name,
        'state': f.state.name,
        'last_seen': f.lastSeen,
        'at': last?.at ?? f.addedAt,
        'last': last == null ? null : preview(last),
        'last_out': last?.outgoing ?? false,
        // How the last item fared when it was yours (C9).
        if (last != null && last.outgoing) 'last_state': chatState(last, f),
        'last_type': last?.type,
        // A song card they sent that is surely in the library: the
        // notification can offer Play (T5).
        'last_play': last != null && !last.outgoing
            ? _sureSong(last)
            : null,
        'unread': unread,
      });
    }
    rows.sort((a, b) => (b['at'] as int).compareTo(a['at'] as int));
    return rows;
  }

  String? _sureSong(FriendMessageRecord m) {
    if (m.type != FriendType.songCard) return null;
    final match = item(m)?['match'];
    if (match is! Map || match['confidence'] == 'probable') return null;
    return match['song'] as String?;
  }

  /// [m] in a few words, for a chat row or a notification.
  static String preview(FriendMessageRecord m) => switch (m.type) {
    FriendType.message => FriendText.fromJson(m.body)?.text ?? '',
    FriendType.songCard => switch (FriendCards.of(m)) {
      final c? => '♪ ${c.song.title}${c.note == null ? '' : ' · ${c.note}'}',
      null => '♪ A song',
    },
    FriendType.preset => switch (FriendPresets.of(m)) {
      final p? => 'Preset: ${p.name}',
      null => 'A preset',
    },
    _ => '',
  };

  /// Marks everything from [friend] in the chat as read.
  void markRead(String friend) {
    for (final m in store.messages(friend: friend, outgoing: false)) {
      if (!m.read && kChatTypes.contains(m.type)) store.markRead(m);
    }
  }

  /// Deletes one chat item, either way (a waiting one then never goes).
  void delete(String key) {
    for (final m in store.messages()) {
      if (m.key == key && kChatTypes.contains(m.type)) {
        store.deleteMessage(m);
        return;
      }
    }
  }
}

/// A piece of a chat message: plain text, or a link the pages may open.
class ChatSpan {
  const ChatSpan(this.text, {this.url});
  final String text;

  /// Set only for links that may be tapped; null for plain text, including
  /// download links shown as text (section 2).
  final String? url;

  Map<String, Object?> toJson() => {'text': text, 'url': ?url};
}

final _linkRe = RegExp(
  r'''(?:https?://|magnet:\?|slsk://|ed2k://)[^\s<>"']+''',
  caseSensitive: false,
);

/// Whether [url] leads to a download Mai An won't hand on: torrents,
/// magnets, Soulseek and other file-sharing links.
bool isDownloadLink(String url) {
  final u = url.toLowerCase();
  if (u.startsWith('magnet:') ||
      u.startsWith('slsk:') ||
      u.startsWith('ed2k:')) {
    return true;
  }
  final path = u.split(RegExp('[?#]')).first;
  return path.endsWith('.torrent');
}

/// [text] split into spans: ordinary https links may be tapped; download
/// links stay plain text. Nothing here fetches anything (no previews).
List<ChatSpan> chatSpans(String text) {
  final out = <ChatSpan>[];
  var at = 0;
  for (final m in _linkRe.allMatches(text)) {
    var url = m.group(0)!;
    // A sentence's full stop or bracket isn't part of the link.
    final trail = RegExp(r'[.,;:!?)\]]+$').firstMatch(url);
    final end = m.end - (trail?.group(0)?.length ?? 0);
    url = text.substring(m.start, end);
    if (m.start > at) out.add(ChatSpan(text.substring(at, m.start)));
    out.add(ChatSpan(url, url: isDownloadLink(url) ? null : url));
    at = end;
  }
  if (at < text.length) out.add(ChatSpan(text.substring(at)));
  // Merge neighbouring plain spans.
  final merged = <ChatSpan>[];
  for (final s in out) {
    if (merged.isNotEmpty && merged.last.url == null && s.url == null) {
      merged[merged.length - 1] = ChatSpan(merged.last.text + s.text);
    } else {
      merged.add(s);
    }
  }
  return merged;
}
