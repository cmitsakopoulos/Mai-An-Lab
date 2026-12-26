/// Who a song is by (5.3): the names in its artist, and the guests named in
/// its artist or title. The song's own words stay the truth; this only reads
/// them. Whether "Ann & Bo" is two people or one act no text can say: that is
/// kept on the name's own row in `artists` ([NameParts]), learned from where
/// the song is known or said by a person.
library;

import 'dart:convert';

import 'entities.dart';

/// What stands between two names. A slash only does beside a space or a
/// longer name: "Migos/Lil Uzi Vert" may be two, "AC/DC" is one.
final _joins = RegExp(
  r'\s*[;,]\s*|\s+/\s*|\s*/\s+|\s+(?:&|\+|x|×|·|vs\.?)\s+',
  caseSensitive: false,
);

/// "Ann feat. Bo", with or without a bracket.
final _guests = RegExp(
  r'(?:\s*[(\[]\s*|\s)(?:feat\.?|ft\.?|featuring)\s+',
  caseSensitive: false,
);

/// The pieces a joint name may come apart in, with where each begins and
/// ends; one for a name in one piece.
List<({int from, int to})> namePieces(String name) {
  final out = <({int from, int to})>[];
  void piece(int from, int to) {
    final p = name.substring(from, to), slash = p.indexOf('/');
    if (slash < 0 || !p.split('/').any((h) => h.trim().length > 3)) {
      if (p.trim().isNotEmpty) out.add((from: from, to: to));
      return;
    }
    piece(from, from + slash);
    piece(from + slash + 1, to);
  }

  var from = 0;
  for (final m in _joins.allMatches(name)) {
    piece(from, m.start);
    from = m.end;
  }
  piece(from, name.length);
  return out;
}

bool isJoint(String name) => namePieces(name).length > 1;

/// The names in [name], when it is several.
List<String> namesWritten(String name) => [
  for (final p in namePieces(name)) name.substring(p.from, p.to).trim(),
];

/// A song's artist and title as names: whom it is by, and its guests as they
/// are written, one string each time guests are named.
({String by, List<String> guests}) readCredit(String artist, String title) {
  final guests = <String>[];
  void take(String s) {
    var g = s;
    final end = g.indexOf(RegExp(r'[)\]]|\s[(\[]|\s[-–—]\s'));
    if (end >= 0) g = g.substring(0, end);
    g = g.trim();
    if (g.isNotEmpty) guests.add(g);
  }

  var by = artist.trim();
  if (_guests.firstMatch(by) case final m? when m.start > 0) {
    take(by.substring(m.end));
    by = by.substring(0, m.start).trim();
  }
  for (final m in _guests.allMatches(title)) {
    take(title.substring(m.end));
  }
  return (by: by, guests: guests);
}

/// Where [title] names guests: "(feat. Bo)", bracket and all.
List<({int from, int to})> _guestSpans(String title) => [
  for (final m in _guests.allMatches(title))
    (
      from: m.start,
      to: switch (title.indexOf(RegExp(r'[)\]]|\s[(\[]|\s[-–—]\s'), m.end)) {
        -1 => title.length,
        final i when ')]'.contains(title[i]) => i + 1,
        final i => i,
      },
    ),
];

/// [title] without its guests.
String bareTitle(String title) {
  var t = title;
  for (final s in _guestSpans(title).reversed) {
    t = t.replaceRange(s.from, s.to, '');
  }
  return t.trim();
}

/// [title] with [guests] in place of those it names; at its end when it names
/// none.
String titleWith(String title, String guests) {
  final spans = _guestSpans(title);
  if (guests.isEmpty || spans.isEmpty) {
    return [
      bareTitle(title),
      if (guests.isNotEmpty) '(feat. $guests)',
    ].join(' ');
  }
  var t = title;
  for (final (i, s) in spans.indexed.toList().reversed) {
    t = t.replaceRange(s.from, s.to, i == 0 ? ' (feat. $guests)' : '');
  }
  return t.trim();
}

/// [text] (an artist or a title) with guest [was] written as [now].
String renameGuest(String text, String was, String now) {
  var t = text;
  for (final s in _guestSpans(text).reversed) {
    final at = text.substring(0, s.to).lastIndexOf(was);
    if (at > s.from) t = t.replaceRange(at, at + was.length, now);
  }
  return t;
}

/// Several names as one: "Ann, Bo & Cy".
String joinNames(List<String> names) => names.length < 2
    ? names.join()
    : '${names.sublist(0, names.length - 1).join(', ')} & ${names.last}';

/// How joint [name] comes apart, given the acts that are [known]: every known
/// act in it is one, also when it is a joint name itself ("Ann & The Bobs, Cy"
/// is "Ann & The Bobs" and "Cy"). [name] alone when it is one act. Null when
/// that can't be told: nobody in it is known, or what is left may be a duo.
List<String>? partsOf(String name, bool Function(String act) known) {
  final pieces = namePieces(name);
  if (pieces.length < 2 || known(name)) return [name.trim()];
  String cut(int i, int j) =>
      name.substring(pieces[i].from, pieces[j].to).trim();
  final out = <String>[];
  var any = false, open = 0;
  for (var i = 0; i < pieces.length;) {
    var j = pieces.length - 1;
    while (j >= i && !known(cut(i, j))) {
      j--;
    }
    if (j >= i) {
      any = true;
      open = 0;
      out.add(cut(i, j));
      i = j + 1;
      continue;
    }
    // Two unknown names side by side: a list where a comma says so, else
    // maybe a duo.
    if (++open > 1 &&
        !name.substring(pieces[i - 1].to, pieces[i].from).contains(_listed)) {
      return null;
    }
    out.add(cut(i, i));
    i++;
  }
  return any ? _once(out) : null;
}

final _listed = RegExp('[,;/]');

/// What a name says by itself: ";" is how tags part several artists.
List<String>? partsByTag(String name) {
  if (!name.contains(';')) return null;
  return _once([
    for (final p in name.split(';'))
      if (p.trim().isNotEmpty) p.trim(),
  ]);
}

/// "Ann & The Bobs" is Ann's band, whoever else is known.
final _band = RegExp(
  r'(?:&|\+|\band)\s+(?:the|his|her|their|friends|co)\b',
  caseSensitive: false,
);

/// The best guess for [name] until somebody knows: it comes apart around the
/// acts the library [has] on their own.
List<String>? guessParts(String name, bool Function(String act) has) =>
    partsByTag(name) ?? (_band.hasMatch(name) ? null : partsOf(name, has));

List<String> _once(List<String> names) {
  final seen = <String>{};
  return [
    for (final n in names)
      if (seen.add(Entities.keyOf(n))) n,
  ];
}

/// How a joint name comes apart, as its row in `artists` keeps it: itself
/// alone when it is one act. `found` when it was learned online; a person's
/// word otherwise, which nothing found replaces.
class NameParts {
  const NameParts(this.names, {this.found = false});

  final List<String> names;
  final bool found;

  static NameParts? read(Object? json) {
    if (json is! String) return null;
    try {
      final j = jsonDecode(json);
      final l = j is Map ? j['found'] : j;
      if (l is! List) return null;
      final names = [
        for (final n in l)
          if (n is String && n.trim().isNotEmpty) n,
      ];
      return names.isEmpty ? null : NameParts(names, found: j is Map);
    } on FormatException {
      return null;
    }
  }

  String write() => jsonEncode(found ? {'found': names} : names);
}
