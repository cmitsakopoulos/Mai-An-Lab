/// iPhone Soulseek search text: one on-device policy for both the general
/// Search and the dedicated Public Search.
///
/// [tidySoulseekQuery] cleans pasted text on submit. It only collapses
/// spacing, drops invisible characters and standalone separators, and removes
/// a clearly extraneous trailing video label such as "(Official Video)". It
/// never touches letters, accents, other scripts, punctuation inside a word,
/// editions, live or remix labels, quotes, `-exclusions` or `*wildcards`.
///
/// [spellingChoices] offers "Did you mean?" choices from words already on
/// this iPhone (library artists, albums and songs) and from corrections the
/// user chose before that found files. Nothing here touches the network, and
/// nothing runs a corrected search: only an explicit tap does.
library;

import 'dart:math' as math;

import '../core/text_fold.dart';

// ── Tidy ─────────────────────────────────────────────────────────────────

/// What a submission will search for.
class QueryTidy {
  const QueryTidy._(
    this.original,
    this.query,
    this.problem, {
    this.verbatim = false,
    this.wire = '',
    this.asTypedWire = '',
  });

  /// The text as typed, without outer spaces.
  final String original;

  /// What goes to the Soulseek engine. Empty when [problem] is set.
  final String query;

  /// What the Soulseek server receives for [query]: the engine keeps only
  /// words longer than one character and puts exclusions last
  /// ([soulseekWireText]).
  final String wire;

  /// What the server would receive for [original] exactly as typed.
  final String asTypedWire;

  /// Why nothing can be sent for this text, or null.
  final String? problem;

  bool get searchable => problem == null;

  /// The user asked for the text exactly as typed.
  final bool verbatim;

  /// What Soulseek receives differs from what was typed by more than
  /// ordinary spaces, so the screen says what it actually searched.
  bool get showsChange => searchable && !_sameWords(wire, original);

  /// "Search as typed" would send different words than this search.
  bool get offersAsTyped =>
      searchable && !verbatim && asTypedWire.isNotEmpty && asTypedWire != wire;

  /// The same words in the same order and the same exclusions in any
  /// order: what the server matches on.
  static bool _sameWords(String a, String b) {
    ({List<String> terms, Set<String> out}) split(String text) {
      final tokens = text.split(_asciiSpaces).where((t) => t.isNotEmpty);
      bool excluded(String t) => t.startsWith('-') && t.length > 1;
      return (
        terms: [
          for (final t in tokens)
            if (!excluded(t)) t,
        ],
        out: {
          for (final t in tokens)
            if (excluded(t)) t.replaceFirst(RegExp(r'^-+'), ''),
        },
      );
    }

    final x = split(a);
    final y = split(b);
    return x.terms.join(' ') == y.terms.join(' ') &&
        x.out.length == y.out.length &&
        x.out.containsAll(y.out);
  }

  static final _asciiSpaces = RegExp(r'[ \t]+');
}

/// What the Soulseek server receives for [text], as the engine builds it
/// (Soulseek.NET `SearchQuery` and `SearchAsync`): split on ASCII spaces,
/// words of one UTF-16 unit dropped, exclusions de-duplicated and last.
String soulseekWireText(String text) {
  final tokens = text.split(' ');
  bool excluded(String t) => t.startsWith('-') && t.length > 1;
  final terms = [
    for (final t in tokens)
      if (!excluded(t) && t.length > 1) t,
  ];
  final exclusions = <String>{
    for (final t in tokens)
      if (excluded(t)) t.replaceFirst(RegExp(r'^-+'), ''),
  };
  return [...terms, for (final e in exclusions) '-$e'].join(' ');
}

/// The wire text has a word to find: not only exclusions or nothing.
bool _wireSearchable(String wire) => wire
    .split(' ')
    .any(
      (t) =>
          t.isNotEmpty &&
          !t.startsWith('-') &&
          t.replaceAll('*', '').isNotEmpty,
    );

/// Shown when the text has no word to look for.
const kQueryNeedsWord = 'Type an artist, album or song to search for.';

/// Shown when Soulseek would drop every word: it skips one-letter words.
const kQueryTooShort =
    'Soulseek skips one-letter words. Add a longer word to search for.';

/// Shown when every word is an exclusion: Soulseek would match nothing.
const kQueryOnlyExclusions =
    'Add a word to search for. Words starting with - only leave files out.';

/// Invisible characters that only come from pasting: zero-width space, word
/// joiner, byte order mark, soft hyphen and bidirectional controls. Joiners
/// that shape Arabic, Indic and emoji text (U+200C, U+200D) stay.
final _invisible = RegExp(
  '[\u200B\u2060\uFEFF\u00AD\u200E\u200F\u061C\u202A-\u202E\u2066-\u2069]',
);

/// Any Unicode space, including no-break and ideographic spaces.
final _anySpace = RegExp(r'\s+');

/// A word made only of separator marks: dashes, bars, bullets, slashes,
/// tildes or colons, standing alone between spaces.
final _separator = RegExp(
  '^[\\-\u2010\u2011\u2012\u2013\u2014\u2015\u2212\u2E3A\u2E3B'
  '|\u00A6\u2502\u2503/\\\\\u00B7\u2022\u2027\u2219\u30FB~\u301C:\u2236]+\$',
);

/// A bracketed group at the very end of the text.
final _trailingGroup = RegExp(
  r'\s*[\(\[\uFF08\u3010]([^\(\)\[\]\uFF08\uFF09\u3010\u3011]*)'
  r'[\)\]\uFF09\u3011]$',
);

/// Words a video label is made of. A label must use only these and contain
/// at least one of [_labelCore]: "(Live Video)" or "(Remix)" stay.
const _labelWords = {
  'official',
  'officiel',
  'oficial',
  'ufficiale',
  'offizielles',
  'offizielle',
  'music',
  'musik',
  'musical',
  'video',
  'videoclip',
  'clip',
  'audio',
  'lyric',
  'lyrics',
  'visualizer',
  'visualiser',
  'hd',
  'hq',
  '4k',
  'uhd',
  '1080p',
  '720p',
  'mv',
  'm/v',
  'full',
};
const _labelCore = {
  'video',
  'videoclip',
  'clip',
  'audio',
  'lyric',
  'lyrics',
  'visualizer',
  'visualiser',
  'hd',
  'hq',
  '4k',
  'uhd',
  '1080p',
  '720p',
  'mv',
  'm/v',
};

const _labelOfficial = {
  'official',
  'officiel',
  'oficial',
  'ufficiale',
  'offizielles',
  'offizielle',
};

/// Without brackets ("Song - Official Video") a label must say official, so
/// a song called "Video" stays.
bool _isLabel(String text, {bool bracketed = true}) {
  final words = fold(text)
      .split(RegExp(r'[\s\-\u2013\u2014|·•:]+'))
      .where((w) => w.isNotEmpty)
      .toList();
  return words.isNotEmpty &&
      words.every(_labelWords.contains) &&
      words.any(_labelCore.contains) &&
      (bracketed || words.any(_labelOfficial.contains));
}

bool _isExclusion(String word) =>
    word.length > 1 && word.startsWith('-') && !_separator.hasMatch(word);

/// A word that names something to find (not an exclusion or a bare `*`).
bool _isPositive(String word) =>
    !_isExclusion(word) && word.replaceAll('*', '').isNotEmpty;

/// Positive words keep at least two letters or digits between them, so a
/// removed label never leaves a one-character search.
bool _substantial(List<String> words) {
  final positive = words.where(_isPositive).join();
  return positive.runes
          .where((r) => !_separator.hasMatch(String.fromCharCode(r)))
          .length >=
      2;
}

/// The search for [raw] under the one iPhone policy. Idempotent: tidying
/// the result again changes nothing.
QueryTidy tidySoulseekQuery(String raw) {
  final original = raw.trim();
  var text = raw.replaceAll(_invisible, '').replaceAll(_anySpace, ' ').trim();

  // Trailing video labels, bracketed or after a standalone separator.
  for (var guard = 0; guard < 4; guard++) {
    final m = _trailingGroup.firstMatch(text);
    if (m == null || !_isLabel(m.group(1)!)) break;
    final rest = text.substring(0, m.start).trim();
    if (!_substantial(_words(rest))) break;
    text = rest;
  }
  var words = _words(text);
  final lastSeparator = words.lastIndexWhere(_separator.hasMatch);
  if (lastSeparator > 0 && lastSeparator < words.length - 1) {
    final tail = words.sublist(lastSeparator + 1).join(' ');
    final head = words.sublist(0, lastSeparator);
    if (_isLabel(tail, bracketed: false) && _substantial(head)) words = head;
  }

  words = [
    for (final w in words)
      if (!_separator.hasMatch(w)) w,
  ];
  return _checked(original, words);
}

/// The text exactly as typed (outer spaces aside), for "Search as typed".
QueryTidy verbatimSoulseekQuery(String raw) {
  final original = raw.trim();
  return _checked(original, _words(original), verbatim: true);
}

QueryTidy _checked(
  String original,
  List<String> words, {
  bool verbatim = false,
}) {
  final meaningful = [
    for (final w in words)
      if (!_separator.hasMatch(w)) w,
  ];
  if (meaningful.isEmpty || meaningful.every((w) => !_isPositive(w))) {
    return QueryTidy._(
      original,
      '',
      meaningful.any(_isExclusion) ? kQueryOnlyExclusions : kQueryNeedsWord,
    );
  }
  final query = verbatim ? original : words.join(' ');
  final wire = soulseekWireText(query);
  if (!_wireSearchable(wire)) {
    return QueryTidy._(original, '', kQueryTooShort);
  }
  final asTypedWire = soulseekWireText(original);
  return QueryTidy._(
    original,
    query,
    null,
    verbatim: verbatim,
    wire: wire,
    asTypedWire: _wireSearchable(asTypedWire) ? asTypedWire : '',
  );
}

List<String> _words(String text) => [
  for (final w in text.split(_anySpace))
    if (w.isNotEmpty) w,
];

// ── Shared memory (this app run only) ──────────────────────────────────────

/// What both screens remember for the rest of this app run: texts the user
/// asked to search as typed, and corrections that found files. Kept in
/// memory only and never logged.
class SoulseekQueryMemory {
  SoulseekQueryMemory();

  /// The one instance both Search screens share.
  static final SoulseekQueryMemory shared = SoulseekQueryMemory();

  static const _limit = 32;
  // Insertion-ordered, oldest first.
  final _verbatim = <String>{};
  final _choices = <String, String>{};

  /// Bumped when a remembered choice changes the vocabulary.
  int revision = 0;

  /// The user chose "Search as typed" for [original]: later submissions of
  /// the same text stay as typed too, in either screen.
  void keepAsTyped(String original) {
    final key = original.trim();
    if (key.isEmpty) return;
    _verbatim
      ..remove(key)
      ..add(key);
    while (_verbatim.length > _limit) {
      _verbatim.remove(_verbatim.first);
    }
  }

  bool asTyped(String original) => _verbatim.contains(original.trim());

  /// A correction the user chose that found files.
  void rememberChoice(String from, String to) {
    final key = fold(from.trim());
    if (key.isEmpty || key == fold(to.trim())) return;
    _choices
      ..remove(key)
      ..[key] = to.trim();
    while (_choices.length > _limit) {
      _choices.remove(_choices.keys.first);
    }
    revision++;
  }

  String? choiceFor(String query) => _choices[fold(query.trim())];

  Iterable<String> get chosen => _choices.values;

  void clear() {
    _verbatim.clear();
    _choices.clear();
    revision++;
  }
}

// ── Spelling ───────────────────────────────────────────────────────────────

/// Where a suggested spelling comes from, strongest first.
enum SpellingEvidence {
  chosen('You chose this before'),
  artist('Artist in your library'),
  album('Album in your library'),
  track('Song in your library');

  const SpellingEvidence(this.label);
  final String label;
}

/// One "Did you mean?" choice: the whole search to run if tapped.
class SpellingChoice {
  const SpellingChoice(this.query, this.evidence, {required this.from});

  final String query;
  final SpellingEvidence evidence;

  /// The search it corrects.
  final String from;

  @override
  bool operator ==(Object other) =>
      other is SpellingChoice && other.query == query;

  @override
  int get hashCode => query.hashCode;

  @override
  String toString() => '$query (${evidence.name})';
}

class _Word {
  _Word(this.display, this.evidence);
  String display;
  SpellingEvidence evidence;
  int count = 0;
}

/// One multi-word name: its words as shown and folded.
class _Name {
  _Name(this.display, this.folded, this.evidence);
  final List<String> display;
  final List<String> folded;
  final SpellingEvidence evidence;
}

/// The words of names already on this iPhone, folded for comparison.
class SpellingVocabulary {
  SpellingVocabulary._(this._words, this._names);

  final Map<String, _Word> _words;

  /// Names of two to six words, to correct a phrase as a whole and to check
  /// that corrected words belong together.
  final List<_Name> _names;

  static final empty = SpellingVocabulary._(const {}, const []);

  bool get isEmpty => _words.isEmpty;

  /// [names] pairs a name with what it is. Corrections the user chose that
  /// found files come from [memory] or [chosen].
  factory SpellingVocabulary.build(
    Iterable<(String, SpellingEvidence)> names, {
    SoulseekQueryMemory? memory,
    Iterable<String> chosen = const [],
  }) {
    final words = <String, _Word>{};
    final phrases = <_Name>[];
    final seen = <String>{};
    void add(String name, SpellingEvidence evidence) {
      final display = [
        for (final raw in name.trim().split(_wordBreak))
          if (fold(raw).isNotEmpty) raw,
      ];
      if (display.isEmpty) return;
      final folded = [for (final raw in display) fold(raw)];
      for (var i = 0; i < display.length; i++) {
        final w = words.putIfAbsent(
          folded[i],
          () => _Word(display[i], evidence),
        );
        w.count++;
        if (evidence.index < w.evidence.index) {
          w.evidence = evidence;
          w.display = display[i];
        }
      }
      if (display.length > 1 &&
          display.length <= 6 &&
          seen.add(folded.join(' '))) {
        phrases.add(_Name(display, folded, evidence));
      }
    }

    for (final c in [...?memory?.chosen, ...chosen]) {
      add(c, SpellingEvidence.chosen);
    }
    for (final (name, evidence) in names) {
      add(name, evidence);
    }
    return SpellingVocabulary._(words, phrases);
  }

  bool knows(String word) => _words.containsKey(fold(word));

  bool together(Iterable<String> folded) {
    final set = folded.toSet();
    if (set.length < 2) return true;
    return _names.any((e) => e.folded.toSet().containsAll(set));
  }
}

/// Splits names into words: spaces and the punctuation around words, but not
/// apostrophes or punctuation inside a word ("AC/DC" stays one word).
final _wordBreak = RegExp(r'''[\s,;:!?()\[\]{}"“”«»]+''');

/// Up to three "Did you mean?" choices for [query], each with its evidence.
/// Words already known on this iPhone, short words, exclusions, wildcards,
/// quoted words and words with digits are never corrected, and a word with
/// several equally close candidates is left alone rather than guessed. A
/// whole known name typed with small slips ("Pinc Floid") is corrected as
/// one phrase.
List<SpellingChoice> spellingChoices(
  String query,
  SpellingVocabulary vocabulary, {
  SoulseekQueryMemory? memory,
}) {
  final out = <SpellingChoice>[];
  void add(SpellingChoice c) {
    if (c.query != query && !out.contains(c)) out.add(c);
  }

  final remembered = memory?.choiceFor(query);
  if (remembered != null) {
    add(SpellingChoice(remembered, SpellingEvidence.chosen, from: query));
  }
  if (vocabulary.isEmpty) return out;

  final words = query.split(' ');
  final phrases = _phraseChoices(query, words, vocabulary);
  if (phrases.isNotEmpty) {
    phrases.forEach(add);
    return out.take(3).toList();
  }

  // index → candidates at the best distance (at most two).
  final fixes = <int, List<_Word>>{};
  for (var i = 0; i < words.length; i++) {
    final word = words[i];
    if (!_correctable(word) || vocabulary.knows(word)) continue;
    final found = _candidates(fold(word), vocabulary);
    if (found.isNotEmpty) fixes[i] = found;
  }
  if (fixes.isEmpty) return out;

  String build(Map<int, _Word> pick) => [
    for (var i = 0; i < words.length; i++) pick[i]?.display ?? words[i],
  ].join(' ');

  SpellingEvidence strongest(Iterable<_Word> picked) => picked
      .map((w) => w.evidence)
      .reduce((a, b) => a.index <= b.index ? a : b);

  void offer(Map<int, _Word> pick) {
    if (!vocabulary.together(pick.values.map((w) => fold(w.display)))) return;
    add(SpellingChoice(build(pick), strongest(pick.values), from: query));
  }

  final best = {for (final e in fixes.entries) e.key: e.value.first};
  offer(best);
  for (final e in fixes.entries) {
    for (final alt in e.value.skip(1)) {
      offer({...best, e.key: alt});
    }
  }
  return out.take(3).toList();
}

/// Consecutive query words that spell a known multi-word name with at most
/// one slip per word (two in long words). Every word must start with the
/// same letter as the name's word, and every changed word must be four
/// letters or more and not already a known word.
List<SpellingChoice> _phraseChoices(
  String query,
  List<String> words,
  SpellingVocabulary vocabulary,
) {
  final folded = [for (final w in words) fold(w)];
  final found = <(int, SpellingChoice)>[];
  for (final name in vocabulary._names) {
    final k = name.folded.length;
    for (var at = 0; at + k <= words.length; at++) {
      var slips = 0;
      var ok = true;
      for (var j = 0; j < k && ok; j++) {
        final typed = folded[at + j];
        final known = name.folded[j];
        if (typed == known) continue;
        final len = math.min(typed.runes.length, known.runes.length);
        if (!_letters.hasMatch(words[at + j]) ||
            len < 4 ||
            typed.runes.first != known.runes.first ||
            known.startsWith(typed) ||
            typed.startsWith(known) ||
            vocabulary.knows(typed)) {
          ok = false;
          break;
        }
        final d = _distance(typed, known, 2);
        if (d > (len >= 8 ? 2 : 1)) ok = false;
        slips += d;
      }
      if (!ok || slips == 0) continue;
      final fixed = [...words]..replaceRange(at, at + k, name.display);
      found.add((
        slips,
        SpellingChoice(fixed.join(' '), name.evidence, from: query),
      ));
    }
  }
  found.sort((a, b) {
    final s = a.$1.compareTo(b.$1);
    return s != 0 ? s : a.$2.evidence.index.compareTo(b.$2.evidence.index);
  });
  final unique = <SpellingChoice>[];
  for (final (_, c) in found) {
    if (!unique.contains(c)) unique.add(c);
  }
  // Several different names equally close: not a deliberate choice.
  if (unique.length > 2 && found[0].$1 == found[2].$1) return const [];
  return unique.take(2).toList();
}

/// Only plain words of five letters or more: never exclusions, wildcards,
/// quoted words, names with punctuation inside or words with digits.
bool _correctable(String word) =>
    word.runes.length >= 5 && _letters.hasMatch(word);

final _letters = RegExp(r'^[\p{L}\p{M}]+$', unicode: true);

/// The closest known words to [folded]: same first letter, not a prefix or
/// extension of it, within one edit (two for long words; songs' words need
/// one letter more), sorted by evidence then frequency. More than two
/// equally close candidates is ambiguous, so none.
List<_Word> _candidates(String folded, SpellingVocabulary vocabulary) {
  final len = folded.runes.length;
  final first = folded.runes.first;
  var bestDistance = 3;
  var found = <_Word>[];
  for (final MapEntry(key: key, value: w) in vocabulary._words.entries) {
    final klen = key.runes.length;
    if ((klen - len).abs() > 2 || key.runes.first != first) continue;
    if (key.startsWith(folded) || folded.startsWith(key)) continue;
    final minLen = math.min(len, klen);
    final song = w.evidence == SpellingEvidence.track;
    final allowed = minLen >= (song ? 9 : 8)
        ? 2
        : minLen >= (song ? 6 : 5)
        ? 1
        : 0;
    if (allowed == 0) continue;
    final d = _distance(folded, key, bestDistance);
    if (d > allowed || d > bestDistance) continue;
    if (d < bestDistance) {
      bestDistance = d;
      found = [w];
    } else {
      found.add(w);
    }
  }
  if (found.length > 2) return const [];
  found.sort((a, b) {
    final e = a.evidence.index.compareTo(b.evidence.index);
    return e != 0 ? e : b.count.compareTo(a.count);
  });
  return found;
}

/// Optimal string alignment distance (Levenshtein plus adjacent
/// transposition) on Unicode scalar values, stopping early above [limit].
int _distance(String a, String b, int limit) {
  final s = a.runes.toList(growable: false);
  final t = b.runes.toList(growable: false);
  var prev2 = List<int>.filled(t.length + 1, 0);
  var prev = List<int>.generate(t.length + 1, (j) => j);
  for (var i = 1; i <= s.length; i++) {
    final cur = List<int>.filled(t.length + 1, 0)..[0] = i;
    var rowMin = cur[0];
    for (var j = 1; j <= t.length; j++) {
      final cost = s[i - 1] == t[j - 1] ? 0 : 1;
      var v = math.min(
        math.min(prev[j] + 1, cur[j - 1] + 1),
        prev[j - 1] + cost,
      );
      if (i > 1 && j > 1 && s[i - 1] == t[j - 2] && s[i - 2] == t[j - 1]) {
        v = math.min(v, prev2[j - 2] + 1);
      }
      cur[j] = v;
      rowMin = math.min(rowMin, v);
    }
    if (rowMin > limit) return limit + 1;
    prev2 = prev;
    prev = cur;
  }
  return prev[t.length];
}

// ── Outcome hints ──────────────────────────────────────────────────────────

/// What follows "No replies received this time." for a quiet Direct search
/// window, from the search text alone. Silence is never called a ban or a
/// missing artist.
String soulseekQuietNote(String query) {
  final words = query.split(_anySpace).where((w) => w.isNotEmpty);
  return [
    'That doesn’t mean nobody has it.',
    if (words.where(_isPositive).length >= 4)
      'Fewer words can match more files.',
    if (words.any(_isExclusion))
      'Words starting with - leave matching files out.',
  ].join(' ');
}

/// Short lines that explain a finished Direct search with results: [locked]
/// files offered but not shown, [hidden] results the local filters hide.
List<String> soulseekSearchHints({int locked = 0, int hidden = 0}) {
  return [
    if (locked > 0)
      locked == 1
          ? '1 locked file isn’t shown.'
          : '$locked locked files aren’t shown.',
    if (hidden > 0)
      hidden == 1
          ? 'Your filters hide 1 result.'
          : 'Your filters hide $hidden results.',
  ];
}
