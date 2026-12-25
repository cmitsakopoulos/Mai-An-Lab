import 'dart:convert';

import '../catalogue.dart' show Catalogue;
import 'judge.dart';
import 'sources.dart';

/// A value that sources gave for a blank but that wasn't proven: it is only
/// shown, and used when a person says so (5.3).
class FactOffer {
  const FactOffer(this.value, this.sources);
  final Object value;

  /// Who says so, by [SongSource.name].
  final List<String> sources;

  Map<String, Object?> toJson() => {'value': value, 'from': sources};
}

/// What each source says of the fields people see, for the song's blanks:
/// what most of them say first. Empty while a source couldn't be asked, as
/// the song is looked up again soon.
Map<String, List<FactOffer>> offersOf(
  SongFinding f, {
  Set<String> fields = const {'track_no', 'year', 'genre'},
}) {
  if (f.verdict == Verdict.later) return const {};
  final fits = [
    for (final e in f.best.entries)
      if (e.value.fit.index >= Fit.good.index) (from: e.key, g: e.value),
  ];
  String? year(String? date) =>
      date == null || date.length < 4 ? null : date.substring(0, 4);
  Object? says(String field, Graded g) {
    final c = g.candidate;
    return switch (field) {
      'track_no' => g.sameAlbum ? c.trackNo : null,
      // Shops date the edition they sell: worth something for the song's own
      // album only.
      'year' => year(
        g.sameAlbum
            ? c.albumDate ?? c.firstDate
            : c.witness == Witness.community
            ? c.firstDate
            : null,
      ),
      'genre' => c.genres.where((x) => x.trim().isNotEmpty).firstOrNull,
      _ => null,
    };
  }

  final out = <String, List<FactOffer>>{};
  for (final x in f.fields) {
    if (!fields.contains(x.field) || x.action == FieldAction.ask) continue;
    final byValue = <String, FactOffer>{};
    for (final s in fits) {
      final v = says(x.field, s.g);
      if (v == null) continue;
      final o = byValue[Catalogue.fold('$v')] ??= FactOffer(v, []);
      o.sources.add(s.from);
    }
    if (byValue.isEmpty) continue;
    final all = byValue.values.toList();
    out[x.field] = [
      for (var n = fits.length; n > 0; n--)
        ...all.where((o) => o.sources.length == n),
    ];
  }
  return out;
}

String encodeOffers(Map<String, List<FactOffer>> offers) => jsonEncode({
  for (final e in offers.entries) e.key: [for (final o in e.value) o.toJson()],
});

/// What [encodeOffers] wrote; empty when it can't be read.
Map<String, List<FactOffer>> decodeOffers(Object? json) {
  if (json is! String) return const {};
  try {
    return {
      for (final e in (jsonDecode(json) as Map).entries)
        '${e.key}': [
          for (final o in e.value as List)
            FactOffer((o as Map)['value'] as Object, [
              for (final s in o['from'] as List) '$s',
            ]),
        ],
    };
  } catch (_) {
    return const {};
  }
}
