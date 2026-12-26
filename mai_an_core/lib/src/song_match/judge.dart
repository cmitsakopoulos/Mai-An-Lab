import '../catalogue.dart' show Catalogue;
import '../credits.dart';
import 'names.dart';
import 'sources.dart';

/// How well a candidate fits a song.
enum Fit {
  /// Another song, or another take of it.
  none,

  /// Could be: something important is missing or a little off.
  maybe,

  /// Same title, artist and length; or a slip in the title, but the same
  /// album too.
  good,

  /// Its ISRC is the file's; or the same title on the same album, with a
  /// length that is the same, not known, or a little off (another edition).
  exact,
}

class Graded {
  const Graded(
    this.candidate,
    this.fit, {
    this.sameAlbum = false,
    this.sameIsrc = false,
    this.proven = false,
    this.title = 0,
    this.gap,
  });
  final Candidate candidate;
  final Fit fit;

  /// Whether it is this very recording, by its length or ISRC, and not only
  /// the song: its ids are the file's then.
  final bool proven;
  final bool sameAlbum, sameIsrc;

  /// [titleAgreement] with the song's title.
  final int title;

  /// Seconds between the lengths; null when one isn't known.
  final double? gap;
}

/// Two encodings of a recording, and a service's rounding, stay within this.
const kSameLength = 3.0;

/// Beyond this it is another recording, whatever it is called.
const kOtherLength = 8.0;

Graded grade(SongQuery q, Candidate c) {
  final title = titleAgreement(q.title, c.title);
  final artist = artistAgrees(q.artist, c.artist);
  final sameAlbum = albumAgrees(q.album, c.album);
  final sameIsrc = q.isrc != null && c.isrcs.contains(q.isrc);
  final a = q.seconds, b = c.seconds;
  final gap = a == null || b == null ? null : (a - b).abs();
  Graded as(Fit f) => Graded(
    c,
    f,
    sameAlbum: sameAlbum,
    sameIsrc: sameIsrc,
    proven: sameIsrc || (title == 2 && gap != null && gap <= kSameLength),
    title: title,
    gap: gap,
  );
  if (title == 0 || !artist) return as(Fit.none);
  final ours = takesOf(q.title, album: q.album);
  final theirs = takesOf(c.title, album: c.album, note: c.note);
  if (ours.length != theirs.length || !ours.containsAll(theirs)) {
    return as(Fit.none);
  }
  if (gap != null && gap > kOtherLength) return as(Fit.none);
  final sameLength = gap != null && gap <= kSameLength;
  if (title == 2 && (sameAlbum || sameIsrc)) return as(Fit.exact);
  if (!sameLength) return as(Fit.maybe);
  if (sameIsrc) return as(Fit.exact);
  return as(title == 2 || sameAlbum ? Fit.good : Fit.maybe);
}

/// The best of what one source offers.
Graded? bestOf(SongQuery q, Iterable<Candidate> found) {
  Graded? best;
  int rank(Graded g) =>
      g.fit.index * 100 +
      (g.sameAlbum ? 40 : 0) +
      (g.sameIsrc ? 20 : 0) -
      (g.gap ?? 5).clamp(0, 9).round();
  for (final c in found) {
    final g = grade(q, c);
    if (g.fit == Fit.none) continue;
    if (best == null || rank(g) > rank(best)) best = g;
  }
  return best;
}

/// What is known about which song this is.
enum Verdict {
  /// Independent witnesses agree. Safe to act on.
  sure,

  /// One witness fits exactly and nobody else could confirm it.
  oneWitness,

  /// Something was found, not enough to act on.
  unsure,

  /// Everybody answered and nobody knows it.
  unknown,

  /// Not settled, and a source couldn't be asked: try again later.
  later,
}

enum FieldAction {
  /// The song has nothing there: this would be filled in.
  fill,

  /// Witnesses agree on something else than the song says. Never applied by
  /// itself, and nobody is asked: only what is missing is filled in.
  ask,

  /// Offered, but not proven well enough to be used.
  hold,
}

class FieldFinding {
  const FieldFinding(
    this.field,
    this.action,
    this.value,
    this.why, {
    this.ours,
  });
  final String field, why;
  final FieldAction action;
  final Object value;
  final Object? ours;

  Map<String, Object?> toJson() => {
    'field': field,
    'action': action.name,
    'value': value,
    'ours': ?ours,
    'why': why,
  };
}

class SongFinding {
  const SongFinding({
    required this.query,
    required this.verdict,
    required this.fields,
    required this.best,
    required this.unavailable,
    this.covers = const [],
    this.artists = const {},
    this.parts = const {},
  });
  final SongQuery query;
  final Verdict verdict;
  final List<FieldFinding> fields;

  /// Each source's best, by its name.
  final Map<String, Graded> best;

  /// Sources that couldn't be asked, and why.
  final Map<String, String> unavailable;

  /// Where the album's cover may be, the likeliest first.
  final List<String> covers;

  /// Of the artists asked for ([SongQuery.artists]), by uid: MusicBrainz's id,
  /// once the song is proven (a song tells namesakes apart, a name doesn't),
  /// and where a picture is.
  final Map<String, ({String? id, String? picture})> artists;

  /// The acts each of [SongQuery.joint] stands for, where a source says.
  final Map<String, List<String>> parts;

  Map<String, Object?> toJson() => {
    'song': query.id,
    'title': query.title,
    'artist': query.artist,
    'album': query.album,
    'verdict': verdict.name,
    'fields': [for (final f in fields) f.toJson()],
    'best': {
      for (final e in best.entries)
        e.key: {
          'id': e.value.candidate.id,
          'title': e.value.candidate.title,
          'artist': e.value.candidate.artist,
          'album': e.value.candidate.album,
          'fit': e.value.fit.name,
          'gap': e.value.gap,
          'sameAlbum': e.value.sameAlbum,
          'sameIsrc': e.value.sameIsrc,
        },
    },
    if (unavailable.isNotEmpty) 'unavailable': unavailable,
    if (covers.isNotEmpty) 'covers': covers,
    if (artists.isNotEmpty)
      'artists': {
        for (final e in artists.entries)
          e.key: {'id': ?e.value.id, 'picture': ?e.value.picture},
      },
    if (parts.isNotEmpty) 'parts': parts,
  };
}

/// Whether [best] settles the song: witnesses of different kinds fit, and one
/// of them exactly, or a shop and people both by title, artist and length (on
/// another album, that is: what belongs to an album stays open then, see
/// [judge]); or a source has the file's own ISRC beside its title, artist and
/// length (the file is then the second witness).
Verdict verdictOf(Map<String, Graded> best, {required bool allAnswered}) {
  final good = best.values.where((g) => g.fit.index >= Fit.good.index);
  final exact = good.where((g) => g.fit == Fit.exact);
  final kinds = {for (final g in good) g.candidate.witness};
  if (exact.isNotEmpty && (kinds.length > 1 || exact.any((g) => g.sameIsrc))) {
    return Verdict.sure;
  }
  if ({
        for (final g in good)
          if (g.title == 2 && g.proven) g.candidate.witness,
      }.length >
      1) {
    return Verdict.sure;
  }
  if (!allAnswered) return Verdict.later;
  if (exact.isNotEmpty) return Verdict.oneWitness;
  return best.isEmpty ? Verdict.unknown : Verdict.unsure;
}

String? _year(String? date) => date?.substring(0, 4);

/// What would be done to the song. Nothing is ever cleared or replaced: a
/// blank is filled, a clear disagreement becomes a question.
SongFinding judge(
  SongQuery q,
  Map<String, Graded> best, {
  Map<String, String> unavailable = const {},
}) {
  final verdict = verdictOf(best, allAnswered: unavailable.isEmpty);
  final good = [
    for (final g in best.values)
      if (g.fit.index >= Fit.good.index) g,
  ]..sort((a, b) => b.fit.index.compareTo(a.fit.index));
  final fields = <FieldFinding>[];
  final sure = verdict == Verdict.sure;

  void offer(
    String field,
    Object? ours,
    Object? value,
    String why, {
    bool proven = true,
  }) {
    if (value == null || '$value'.isEmpty) return;
    if (ours != null && '$ours'.trim().isNotEmpty) return;
    if (q.locked.contains(field)) return;
    fields.add(
      FieldFinding(
        field,
        sure && proven ? FieldAction.fill : FieldAction.hold,
        value,
        why,
      ),
    );
  }

  Iterable<Graded> of(Witness w) => good.where((g) => g.candidate.witness == w);
  final people = of(Witness.community).firstOrNull;
  final label = of(Witness.label);
  final onAlbum = good.where((g) => g.sameAlbum);

  offer(
    'mb_recording',
    q.mbRecording,
    people?.candidate.id,
    'MusicBrainz recording',
    // The same name and length on another release is the same song, but may
    // be another recording of it.
    proven: people?.fit == Fit.exact && people!.proven,
  );

  // An ISRC belongs to a recording, but re-releases get their own: the one
  // from the song's own album, or one two witnesses give.
  final known = people?.candidate.isrcs ?? const <String>{};
  final isrc =
      label
          .expand((g) => g.candidate.isrcs)
          .where(known.contains)
          .firstOrNull ??
      label
          .where((g) => g.sameAlbum)
          .expand((g) => g.candidate.isrcs)
          .firstOrNull ??
      (known.length == 1 ? known.first : null);
  offer(
    'isrc',
    q.isrc,
    isrc,
    known.contains(isrc) ? 'known to MusicBrainz' : 'from the same album',
    // MusicBrainz alone, matched on another release, may mean another
    // recording.
    proven:
        (people?.fit == Fit.exact && people!.proven) ||
        label.any((g) => g.proven && g.candidate.isrcs.contains(isrc)),
  );

  offer(
    'track_no',
    q.trackNo,
    onAlbum.map((g) => g.candidate.trackNo).nonNulls.firstOrNull,
    'from the same album',
  );
  // A shop has one broad word for the whole album: it takes people to say so
  // too.
  final shops = label.expand((g) => g.candidate.genres);
  final agreed = shops
      .where((g) => genreAgrees(g, people?.candidate.genres ?? const []))
      .firstOrNull;
  offer(
    'genre',
    q.genre,
    agreed ?? shops.firstOrNull,
    agreed == null ? 'one shop’s genre' : 'a shop and MusicBrainz agree',
    proven: agreed != null,
  );

  // Shops date an album by the edition they sell ("Nevermind", 2011), so a
  // year is only proven by people, who keep the first release.
  final byPeople = _year(
    people?.candidate.albumDate ?? people?.candidate.firstDate,
  );
  final byShop = label
      .where((g) => g.sameAlbum)
      .map((g) => _year(g.candidate.albumDate))
      .nonNulls
      .fold<String?>(null, (a, b) => a == null || b.compareTo(a) < 0 ? b : a);
  final year = byPeople == null
      ? byShop
      : byShop != null && byShop.compareTo(byPeople) < 0
      ? byShop
      : byPeople;
  offer(
    'year',
    q.year,
    year,
    byPeople == null
        ? 'a shop’s date: may be a reissue'
        : people!.sameAlbum
        ? 'first release of the album'
        : 'from another release',
    proven: byPeople != null && people!.sameAlbum,
  );

  // Questions: only where two witnesses say the same, unlike the song.
  if (sure) {
    final ours = _year(
      q.year != null && RegExp(r'^\d{4}').hasMatch(q.year!) ? q.year : null,
    );
    if (ours != null &&
        byPeople != null &&
        people!.sameAlbum &&
        byPeople == byShop &&
        (int.parse(ours) - int.parse(byPeople)).abs() > 1 &&
        !q.locked.contains('year')) {
      fields.add(
        FieldFinding(
          'year',
          FieldAction.ask,
          byPeople,
          'MusicBrainz and a shop agree',
          ours: q.year,
        ),
      );
    }
    // A slip in the title: the file's ISRC found the song under another
    // spelling.
    final slip = good.where((g) => g.title == 1 && g.sameIsrc).firstOrNull;
    if (slip != null) {
      final t = cleanTitle(slip.candidate.title);
      if (Catalogue.fold(t) != Catalogue.fold(cleanTitle(q.title))) {
        fields.add(
          FieldFinding(
            'title',
            FieldAction.ask,
            t,
            'the file’s ISRC has this spelling',
            ours: q.title,
          ),
        );
      }
    }
  }

  final trusted = sure || verdict == Verdict.oneWitness;
  return SongFinding(
    query: q,
    verdict: verdict,
    fields: fields,
    best: best,
    unavailable: unavailable,
    covers: [
      if (trusted)
        for (final w in Witness.values)
          for (final g in onAlbum)
            if (g.candidate.witness == w) ?g.candidate.cover,
    ],
    artists: {
      for (final w in q.artists)
        w.uid: _actOf(w, good, people: sure ? people : null, trusted: trusted),
    },
    parts: {for (final n in q.joint) n: ?_partsBy(n, good)},
  );
}

/// Who [w] is to the sources: the act they name the same way. One proven song
/// is enough to know whose id it is.
({String? id, String? picture}) _actOf(
  ArtistWant w,
  List<Graded> good, {
  required Graded? people,
  required bool trusted,
}) {
  final names = {for (final n in w.names) Catalogue.fold(n)}..remove('');
  bool called(String n) => names.contains(Catalogue.fold(n));
  final by = people?.candidate.credits ?? const [];
  return (
    id: by
        .where(
          (a) =>
              a.id.isNotEmpty &&
              (called(a.name) ||
                  by.length == 1 && called(people!.candidate.artist)),
        )
        .firstOrNull
        ?.id,
    picture: !trusted
        ? null
        : good
              .expand(
                (g) => [
                  for (final a in g.candidate.credits)
                    if (called(a.name)) a.picture,
                  if (called(g.candidate.artist)) g.candidate.artistPicture,
                ],
              )
              .nonNulls
              .firstOrNull,
  );
}

/// The acts that joint [name] stands for, by those who know the song: people
/// before shops, then both together. Null when they don't have all of it.
List<String>? _partsBy(String name, List<Graded> good) {
  Set<String> acts(Witness? w) => {
    for (final g in good)
      if (w == null || g.candidate.witness == w)
        for (final a in g.candidate.credits) Catalogue.fold(a.name),
  }..remove('');
  for (final w in [Witness.community, Witness.label, null]) {
    final known = acts(w);
    final parts = partsOf(name, (n) => known.contains(Catalogue.fold(n)));
    if (parts != null &&
        parts.every((n) => known.contains(Catalogue.fold(n)))) {
      return parts;
    }
  }
  return null;
}
