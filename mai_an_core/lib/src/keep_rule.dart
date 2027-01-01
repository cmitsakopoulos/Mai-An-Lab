import 'catalogue.dart';
import 'formats.dart';

// ── What a drive or a phone holds (5.3) ──
//
// One rule for each place songs are kept: a phone is a device with one
// place, a computer has one for each of its drives. The rule says which
// songs and in which quality; who brings them is the device's own matter.

/// Which songs a place holds, beside the ones put there by hand.
enum KeepFrom {
  /// Only the songs chosen: marked, or in a playlist kept there.
  chosen,

  /// Every song of the library.
  all,

  /// The songs another drive or device holds ([KeepRule.of]).
  same,
}

/// What an Immutable drive takes (5.3). The files on it are never converted
/// or swapped, and its quality can't be changed.
enum KeepFixed {
  /// Lossless files only. A song that has none is kept elsewhere.
  lossless,

  /// What comes in the quality it has now.
  quality;

  static KeepFixed? parse(Object? v) =>
      values.where((f) => f.name == v).firstOrNull;
}

class KeepRule {
  const KeepRule({
    this.from = KeepFrom.chosen,
    this.of,
    this.playlists = const {},
    this.format = FormatProfile.original,
  });

  final KeepFrom from;

  /// Under [KeepFrom.same]: whose songs, [place] or [device] of a uid.
  final String? of;

  /// Playlists whose songs are kept too, by uid: as they are now, so a song
  /// added later comes.
  final Set<String> playlists;
  final FormatProfile format;

  /// The names of [of]: a drive by the uid of its folder in the catalogue,
  /// or a whole device.
  static String place(String locationUid) => 'loc:$locationUid';
  static String device(String deviceUid) => 'dev:$deviceUid';

  /// Nothing comes by itself.
  bool get idle => from == KeepFrom.chosen && playlists.isEmpty;

  KeepRule copyWith({
    KeepFrom? from,
    String? of,
    Set<String>? playlists,
    FormatProfile? format,
  }) {
    final f = from ?? this.from;
    return KeepRule(
      from: f,
      of: f == KeepFrom.same ? of ?? this.of : null,
      playlists: playlists ?? this.playlists,
      format: format ?? this.format,
    );
  }

  /// A rule as stored or sent. Same as nothing in particular, and words of a
  /// later version, read as Songs I choose: that never brings a library
  /// nobody asked for.
  factory KeepRule.fromJson(Object? v) {
    final j = v is Map ? v : const <String, Object?>{};
    final of = j['of'];
    final known =
        of is String && (of.startsWith('loc:') || of.startsWith('dev:'));
    final from = switch (j['from']) {
      'all' => KeepFrom.all,
      'same' when known => KeepFrom.same,
      _ => KeepFrom.chosen,
    };
    return KeepRule(
      from: from,
      of: from == KeepFrom.same ? of as String : null,
      playlists: {
        if (j['playlists'] case final List<Object?> l)
          for (final p in l)
            if (p is String) p,
      },
      format: parseDeviceKeepFormat(j['format']),
    );
  }

  Map<String, Object?> toJson() => {
    'from': from.name,
    'of': ?of,
    if (playlists.isNotEmpty) 'playlists': [...playlists]..sort(),
    'format': format.wire,
  };

  @override
  bool operator ==(Object other) =>
      other is KeepRule &&
      other.from == from &&
      other.of == of &&
      other.format == format &&
      other.playlists.length == playlists.length &&
      other.playlists.containsAll(playlists);

  @override
  int get hashCode =>
      Object.hash(from, of, format, Object.hashAllUnordered(playlists));
}

/// The uids of the songs in the playlists [uids] now, in their order.
List<String> playlistSongs(Catalogue cat, Iterable<String> uids) => [
  for (final p in uids)
    for (final r in cat.db.select(
      'SELECT s.uid FROM playlist_entries e '
      'JOIN playlists p ON p.id = e.playlist_id '
      'JOIN songs s ON s.id = e.song_id '
      'WHERE p.uid = ? ORDER BY e.position, e.id',
      [p],
    ))
      r['uid'] as String,
];

/// The uids of the songs with a file at [of] ([KeepRule.of]). [folders] are
/// the folders' uids that make up that drive, when it has several.
Set<String> songsAt(Catalogue cat, String of, {Iterable<String>? folders}) {
  final uid = of.substring(4);
  final at = of.startsWith('dev:')
      ? (sql: 'COALESCE(l.device, l.uid) = ?', args: [uid])
      : (
          sql:
              'l.uid IN (${List.filled((folders ?? [uid]).length, '?').join(',')})',
          args: [
            ...folders ?? [uid],
          ],
        );
  return {
    for (final r in cat.db.select(
      'SELECT DISTINCT s.uid FROM files f '
      'JOIN locations l ON l.id = f.location_id '
      'JOIN songs s ON s.id = f.song_id WHERE ${at.sql}',
      at.args,
    ))
      r['uid'] as String,
  };
}

/// The songs [rule] asks for, with the [marked] ones; null for every song.
Set<String>? songsOfRule(
  Catalogue cat,
  KeepRule rule, {
  Iterable<String> marked = const [],
  Iterable<String>? Function(String of)? folders,
}) => rule.from == KeepFrom.all
    ? null
    : {
        ...marked,
        ...playlistSongs(cat, rule.playlists),
        if (rule.of case final of? when rule.from == KeepFrom.same)
          ...songsAt(cat, of, folders: folders?.call(of)),
      };
