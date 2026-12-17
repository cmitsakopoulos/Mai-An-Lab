import '../catalogue.dart';
import 'match.dart';
import 'protocol.dart';
import 'store.dart';

/// Longest note on a card, in characters.
const kSongCardNoteMax = 500;

/// A song sent to a friend (Friends plan, "Send a song", F2): the song's
/// identity, an optional note and an optional place to start. Never a file,
/// a stream, cover art or lyrics: each side plays from its own sources.
class SongCard {
  const SongCard(this.song, {this.note, this.startMs});

  final ForeignSong song;
  final String? note;

  /// "Listen from 1:42", in milliseconds.
  final int? startMs;

  Map<String, Object?> toJson() => {
    'song': song.toJson(),
    if (note != null) 'note': note,
    if (startMs != null) 'start_ms': startMs,
  };

  /// Strict, like [ForeignSong.fromJson]: unknown fields dropped, sizes
  /// capped. Null when there is no song.
  static SongCard? fromJson(Object? v) {
    if (v is! Map) return null;
    final song = ForeignSong.fromJson(v['song']);
    if (song == null) return null;
    final n = v['note'];
    var note = n is String ? n.trim() : null;
    if (note != null && note.isEmpty) note = null;
    if (note != null && note.length > kSongCardNoteMax) {
      note = note.substring(0, kSongCardNoteMax);
    }
    final s = v['start_ms'];
    final dur = song.duration;
    final start =
        s is num && s > 0 && s < 36000000 && (dur == null || s / 1000 < dur)
        ? s.toInt()
        : null;
    return SongCard(song, note: note, startMs: start);
  }
}

/// The song cards side of the friends store: what the inbox and the sent
/// list show, with each card matched against this household's library.
class FriendCards {
  FriendCards(this.store);
  final FriendStore store;

  Catalogue get _cat => store.cells.catalogue;

  /// The card in [m], when it is one.
  static SongCard? of(FriendMessageRecord m) =>
      m.type == FriendType.songCard ? SongCard.fromJson(m.body) : null;

  /// Keeps a card that came from [f]. Returns false for a repeat.
  bool receive(FriendRecord f, String id, SongCard card) =>
      store.receive(f.identity, FriendType.songCard, id, card.toJson());

  /// Queues [songUid] for each friend in [friends]. Throws [StateError]
  /// when the song or a friend isn't there.
  List<FriendMessageRecord> queue(
    List<String> friends,
    String songUid, {
    String? note,
    int? startMs,
  }) {
    final song = ForeignSong.fromCatalogue(_cat, songUid);
    if (song == null) throw StateError('That song is no longer in the library');
    final card = SongCard.fromJson(
      SongCard(song, note: note, startMs: startMs).toJson(),
    )!;
    final who = <FriendRecord>[];
    for (final id in friends.toSet()) {
      final f = store.friend(id);
      if (f == null || !f.isFriend) throw StateError('Not a friend');
      who.add(f);
    }
    if (who.isEmpty) throw StateError('Pick a friend');
    return [
      for (final f in who)
        store.queue(f.identity, FriendType.songCard, card.toJson()),
    ];
  }

  List<FriendMessageRecord> get _incoming => [
    for (final m in store.messages(outgoing: false))
      if (m.type == FriendType.songCard) m,
  ];

  int get unread => _incoming.where((m) => !m.read).length;

  /// The inbox, newest first, each card matched (a "not this one" turns a
  /// probable match into none).
  List<Map<String, Object?>> inbox({int limit = 200}) {
    final names = {for (final f in store.friends) f.identity: f.name};
    final out = <Map<String, Object?>>[];
    for (final m in _incoming.take(limit)) {
      final card = of(m);
      if (card == null) continue;
      var match = matchForeign(_cat, card.song);
      if (m.body['not_uid'] case final String no when no == match.songUid) {
        match = ForeignMatch.none;
      }
      out.add({
        'key': m.key,
        'friend': m.friend,
        'from': names[m.friend] ?? 'A former friend',
        'at': m.at,
        'read': m.read,
        ...card.toJson(),
        'match': match.toJson(),
      });
    }
    return out;
  }

  /// Cards this household sent, newest first, with how they went.
  List<Map<String, Object?>> sent({int limit = 50}) {
    final names = {for (final f in store.friends) f.identity: f.name};
    return [
      for (final m in store.messages(outgoing: true))
        if (m.type == FriendType.songCard)
          if (of(m) case final card?)
            {
              'key': m.key,
              'friend': m.friend,
              'to': names[m.friend] ?? 'A former friend',
              'at': m.at,
              'title': card.song.title,
              'artist': card.song.artist,
              'note': ?card.note,
              'state': m.delivered
                  ? 'delivered'
                  : m.refused != null
                  ? 'refused'
                  : 'waiting',
              'tries': m.tries,
              'refused': ?m.refused,
            },
    ].take(limit).toList();
  }

  FriendMessageRecord? _find(String key) {
    for (final m in store.messages()) {
      if (m.key == key && m.type == FriendType.songCard) return m;
    }
    return null;
  }

  void markRead(String key) {
    final m = _find(key);
    if (m != null && !m.outgoing && !m.read) store.markRead(m);
  }

  void markAllRead() {
    for (final m in _incoming.where((m) => !m.read)) {
      store.markRead(m);
    }
  }

  /// "Not this one": the probable match was wrong.
  void notThis(String key) {
    final m = _find(key);
    if (m == null || m.outgoing) return;
    final card = of(m);
    if (card == null) return;
    final match = matchForeign(_cat, card.song);
    if (match.songUid == null) return;
    store.cells.write(FriendEntity.message, m.key, {
      ...m.toJson(),
      'body': {...m.body, 'not_uid': match.songUid},
      'read': true,
    });
  }

  /// Deletes one card, incoming or sent (a sent one not yet delivered then
  /// never goes).
  void delete(String key) {
    final m = _find(key);
    if (m != null) store.deleteMessage(m);
  }
}
