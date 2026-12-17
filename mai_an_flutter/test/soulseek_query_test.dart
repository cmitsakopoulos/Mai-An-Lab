// The iPhone Soulseek search text policy: tidy on submit and "Did you
// mean?" choices from on-device names only. Synthetic names throughout.
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/search/soulseek_query.dart';
import 'package:mai_an_lab/search/soulseek_query_ui.dart';

void main() {
  group('tidySoulseekQuery', () {
    String tidy(String raw) => tidySoulseekQuery(raw).query;

    test('collapses spacing and drops standalone separators', () {
      expect(tidy('Radiohead  —  Creep'), 'Radiohead Creep');
      expect(tidy('Artist – Song'), 'Artist Song');
      expect(tidy('Artist - Song'), 'Artist Song');
      expect(tidy('Artist | Song / Live'), 'Artist Song Live');
      expect(tidy('  Artist • Song  '), 'Artist Song');
      expect(tidy('Artist -- Song :: Edit'), 'Artist Song Edit');
      expect(tidy('Artist ― Song −'), 'Artist Song');
    });

    test('normalizes Unicode spaces and pasted invisible characters', () {
      expect(tidy('Artist\u00A0\u00A0Song'), 'Artist Song');
      expect(tidy('Artist\u2003Song\u3000Live'), 'Artist Song Live');
      expect(tidy('Artist\u202FSong\t\nB'), 'Artist Song B');
      expect(tidy('\uFEFFArtist\u200B Song\u00AD'), 'Artist Song');
      expect(tidy('\u200EArtist\u200F Song'), 'Artist Song');
    });

    test('removes only clear trailing video labels', () {
      expect(tidy('Artist – Song (Official Video)'), 'Artist Song');
      expect(tidy('Artist - Song [Official Music Video]'), 'Artist Song');
      expect(tidy('Artist - Song (Official Audio) [HD]'), 'Artist Song');
      expect(tidy('Artist - Song (Lyric Video)'), 'Artist Song');
      expect(tidy('Artist - Song (Lyrics)'), 'Artist Song');
      expect(tidy('Artist - Song (Official Visualizer)'), 'Artist Song');
      expect(tidy('Artist - Song (Vídeo Oficial)'), 'Artist Song');
      expect(tidy('Artist - Song 【MV】'), 'Artist Song');
      expect(tidy('Artist - Song - Official Music Video'), 'Artist Song');
      expect(tidy('Artist - Song | Official Video HD'), 'Artist Song');
      expect(tidy('Artist - Song - Lyric Video'), 'Artist Song Lyric Video');
    });

    test('keeps editions, live, remix and other meaningful labels', () {
      for (final keep in [
        'Artist - Song (Live)',
        'Artist - Song (Live Video)',
        'Artist - Song (Remix)',
        'Artist - Song (Club Remix)',
        'Artist - Album (Deluxe Edition)',
        'Artist - Album (Remastered 2011)',
        'Artist - Song (Acoustic)',
        'Artist - Song (Official Remix)',
        'Artist - Song (Video Edit)',
        'Artist - Video',
        'Artist - Album [Full Album]',
      ]) {
        final kept = tidy(keep);
        expect(
          kept,
          keep.replaceAll(' - ', ' '),
          reason: 'only the separator goes from "$keep"',
        );
      }
    });

    test('preserves accents, other scripts, punctuation, short names and '
        'search syntax', () {
      for (final keep in [
        'Björk Jóga',
        'Sigur Rós Ágætis byrjun',
        'Αγάπη μου',
        '坂本龍一 戦場のメリークリスマス',
        'Фантом Лес',
        'AC/DC',
        'Guns N\' Roses',
        'P!nk',
        'Mötley Crüe',
        'U2',
        'M83',
        '"Exact Words" Artist',
        'Artist -live -remix',
        '*adiohead creep',
        'Artist & Friends',
        'Simon + Garfunkel',
        'Song?',
        'نجوى كرم',
        'मेरा गाना',
        'a\u200Db',
        'سلام\u200Cها',
      ]) {
        expect(tidy(keep), keep, reason: keep);
        // Only the engine's own one-letter rule changes what Soulseek gets.
        final t = tidySoulseekQuery(keep);
        expect(t.wire, soulseekWireText(keep), reason: keep);
        expect(t.offersAsTyped, isFalse, reason: keep);
      }
    });

    test('never empties or broadens: labels stay when nothing else would', () {
      expect(tidy('(Official Video)'), '(Official Video)');
      expect(tidy('A (Official Video)'), 'A (Official Video)');
      expect(tidy('U2 (Official Video)'), 'U2');
      final dashes = tidySoulseekQuery(' — – | ');
      expect(dashes.searchable, isFalse);
      expect(dashes.problem, kQueryNeedsWord);
      expect(dashes.query, isEmpty);
      final exclusions = tidySoulseekQuery('-live — -remix');
      expect(exclusions.searchable, isFalse);
      expect(exclusions.problem, kQueryOnlyExclusions);
      expect(tidySoulseekQuery('\u00A0\u200B').searchable, isFalse);
      expect(tidySoulseekQuery('*').searchable, isFalse);
    });

    test('says what changed only when more than ordinary spaces changed', () {
      expect(tidySoulseekQuery('Artist  Song').showsChange, isFalse);
      expect(tidySoulseekQuery('Artist - Song').showsChange, isTrue);
      expect(tidySoulseekQuery('Artist\u00A0Song').showsChange, isTrue);
      // The engine already drops one-character words such as a lone dash,
      // so searching as typed would send the same words: not offered.
      final dash = tidySoulseekQuery('Radiohead  —  Creep');
      expect(dash.wire, 'Radiohead Creep');
      expect(dash.asTypedWire, 'Radiohead Creep');
      expect(dash.offersAsTyped, isFalse);
      final label = tidySoulseekQuery('Artist – Song (Official Video)');
      expect(label.wire, 'Artist Song');
      expect(label.asTypedWire, 'Artist Song (Official Video)');
      expect(label.offersAsTyped, isTrue);
      final nbsp = tidySoulseekQuery('Artist\u00A0Song');
      expect(nbsp.wire, 'Artist Song');
      expect(nbsp.asTypedWire, 'Artist\u00A0Song', reason: 'one word');
      expect(nbsp.offersAsTyped, isTrue);
      final t = tidySoulseekQuery('  Artist – Song (Official Video) ');
      expect(t.original, 'Artist – Song (Official Video)');
      expect(t.query, 'Artist Song');
    });

    test('mirrors the engine: one-letter words never reach Soulseek', () {
      expect(soulseekWireText('Radiohead  —  Creep'), 'Radiohead Creep');
      expect(
        soulseekWireText('FiXture    x -skip  alpha'),
        'FiXture alpha -skip',
      );
      expect(soulseekWireText('a -b -b --c d'), '-b -c');
      final ryx = tidySoulseekQuery('Ry X');
      expect(ryx.query, 'Ry X', reason: 'the text sent to the engine');
      expect(ryx.wire, 'Ry');
      expect(ryx.showsChange, isTrue, reason: 'says what was searched');
      for (final text in ['B', 'B -live', 'x — y', '坂 -本龍']) {
        final t = tidySoulseekQuery(text);
        expect(t.searchable, isFalse, reason: text);
        expect(t.problem, kQueryTooShort, reason: text);
        expect(verbatimSoulseekQuery(text).searchable, isFalse);
      }
      expect(tidySoulseekQuery('坂本 龍一').wire, '坂本 龍一');
      expect(tidySoulseekQuery('U2').searchable, isTrue);
    });

    test('is idempotent', () {
      for (final raw in [
        'Radiohead  —  Creep',
        'Artist – Song (Official Video) [HD]',
        'Artist - Song (Live)',
        'Artist -live — x',
        '坂本龍一 — 戦場',
      ]) {
        final once = tidy(raw);
        expect(tidy(once), once, reason: raw);
      }
    });

    test('verbatim keeps the text exactly and never offers itself', () {
      final v = verbatimSoulseekQuery('  Radiohead  —  Creep ');
      expect(v.query, 'Radiohead  —  Creep');
      expect(v.wire, 'Radiohead Creep');
      expect(v.showsChange, isTrue, reason: 'the engine drops the dash');
      expect(v.offersAsTyped, isFalse);
      expect(verbatimSoulseekQuery('Artist Song').showsChange, isFalse);
      expect(verbatimSoulseekQuery(' — ').searchable, isFalse);
      expect(verbatimSoulseekQuery('-x').problem, kQueryOnlyExclusions);
    });
  });

  group('spellingChoices', () {
    late SoulseekQueryMemory memory;
    setUp(() => memory = SoulseekQueryMemory());

    SpellingVocabulary vocab([List<(String, SpellingEvidence)>? extra]) =>
        SpellingVocabulary.build([
          ('Radiohead', SpellingEvidence.artist),
          ('Creep', SpellingEvidence.track),
          ('Pink Floyd', SpellingEvidence.artist),
          ('Wish You Were Here', SpellingEvidence.album),
          ('Björk', SpellingEvidence.artist),
          ('Sigur Rós', SpellingEvidence.artist),
          ('Queens of the Stone Age', SpellingEvidence.artist),
          ('Heard It Through the Grapevine', SpellingEvidence.track),
          ('Blue Monday', SpellingEvidence.track),
          ('Αγάπη', SpellingEvidence.track),
          ...?extra,
        ], memory: memory);

    List<String> choices(String q, [SpellingVocabulary? v]) => [
      for (final c in spellingChoices(q, v ?? vocab(), memory: memory)) c.query,
    ];

    test('Radiohed → Radiohead with library evidence', () {
      final got = spellingChoices('Radiohed', vocab(), memory: memory);
      expect(got.map((c) => c.query), ['Radiohead']);
      expect(got.single.evidence, SpellingEvidence.artist);
      expect(got.single.from, 'Radiohed');
      expect(choices('Raidohead creep'), ['Radiohead creep']);
      expect(choices('Pink Floid'), ['Pink Floyd']);
    });

    test('correct names, accents and short words are never changed', () {
      expect(choices('Radiohead'), isEmpty);
      expect(choices('Bjork'), isEmpty, reason: 'accent-folded match');
      expect(choices('Sigur Ros'), isEmpty);
      expect(choices('Blur'), isEmpty, reason: 'four letters');
      expect(choices('Queen'), isEmpty, reason: 'a prefix, not a typo');
      expect(choices('Muse'), isEmpty);
      expect(choices('Totally Unrelated Words'), isEmpty);
      expect(choices('Αγαπη'), isEmpty);
    });

    test(
      'songs need stronger evidence than artists: no common-word guesses',
      () {
        expect(
          choices('heart'),
          isEmpty,
          reason: 'heard is a five-letter song word',
        );
        expect(choices('Blue Mondey'), ['Blue Monday']);
        expect(choices('Grapevin'), isEmpty, reason: 'a prefix');
        expect(choices('Grapefine'), ['Grapevine']);
      },
    );

    test('syntax, digits and punctuated names are left alone', () {
      expect(choices('-Radiohed'), isEmpty);
      expect(choices('Radiohed*'), isEmpty);
      expect(choices('"Radiohed"'), isEmpty);
      expect(choices('Radiohed2'), isEmpty);
      expect(choices('Radiohed -live'), ['Radiohead -live']);
    });

    test('ambiguous candidates are not guessed', () {
      final v = vocab([
        ('Maxon', SpellingEvidence.artist),
        ('Mixon', SpellingEvidence.artist),
        ('Moxon', SpellingEvidence.artist),
      ]);
      expect(choices('Muxon', v), isEmpty);
      final two = vocab([
        ('Maxon', SpellingEvidence.artist),
        ('Mixon', SpellingEvidence.album),
      ]);
      expect(choices('Muxon', two), ['Maxon', 'Mixon']);
    });

    test('several corrected words must belong to one name', () {
      expect(choices('Pinc Floid'), ['Pink Floyd'], reason: 'one known name');
      expect(choices('Pinc Floid live'), ['Pink Floyd live']);
      expect(
        choices('Blur Floid'),
        ['Blur Floyd'],
        reason: 'not the phrase: Blur is not a slip of Pink; Floid alone is',
      );
      final v = vocab([
        ('Stereolab', SpellingEvidence.artist),
        ('Moonlight Sonata', SpellingEvidence.track),
      ]);
      expect(choices('Stereolub Sonatta', v), isEmpty);
      expect(choices('Moonlihgt Sonatta', v), ['Moonlight Sonata']);
      expect(choices('Moonlite Sonatta', v), ['Moonlite Sonata']);
    });

    test('prior successful choices are offered first, this run only', () {
      memory.rememberChoice('Radiohed', 'Radiohead');
      final got = spellingChoices(
        'radiohed',
        SpellingVocabulary.empty,
        memory: memory,
      );
      expect(got.single.query, 'Radiohead');
      expect(got.single.evidence, SpellingEvidence.chosen);
      memory.rememberChoice('Fixture Bnad', 'Fixture Band');
      expect(
        choices('Fixture Bnads', vocab()),
        isEmpty,
        reason: 'only five letters and a prefix-free typo qualify',
      );
      expect(SoulseekQueryMemory().choiceFor('radiohed'), isNull);
    });

    test('search as typed is shared and bounded', () {
      memory.keepAsTyped(' A — B ');
      expect(memory.asTyped('A — B'), isTrue);
      for (var i = 0; i < 40; i++) {
        memory.keepAsTyped('text $i');
      }
      expect(memory.asTyped('A — B'), isFalse);
      expect(memory.asTyped('text 39'), isTrue);
    });
  });

  group('soulseekSearchHints', () {
    test('quiet, locked and filtered outcomes say only what is known', () {
      expect(soulseekSearchHints(query: 'Artist Song'), isEmpty);
      expect(soulseekSearchHints(query: 'Artist Song', quiet: true), [
        "No replies isn't proof that nobody has it.",
      ]);
      expect(
        soulseekSearchHints(query: 'one two three four -live', quiet: true),
        [
          "No replies isn't proof that nobody has it.",
          'Fewer words can match more files.',
          'Words starting with - leave matching files out.',
        ],
      );
      expect(soulseekSearchHints(query: 'x', locked: 1), [
        '1 locked file isn’t shown.',
      ]);
      expect(soulseekSearchHints(query: 'x', locked: 3, hidden: 2), [
        '3 locked files aren’t shown.',
        'Your filters hide 2 results.',
      ]);
      for (final line in [
        ...soulseekSearchHints(query: 'a b c d -e', quiet: true, locked: 2),
      ]) {
        expect(line.toLowerCase(), isNot(contains('ban')));
        expect(line.toLowerCase(), isNot(contains('block')));
      }
    });
  });

  group('SpellingVocabularyCache', () {
    Track track(int i, String artist) => Track(
      id: i,
      path: '/fixture/$i.flac',
      title: 'Fixture Song $i',
      artist: artist,
      album: 'Fixture Album ${i ~/ 10}',
      duration: 100,
      format: 'FLAC',
    );

    test('a large library builds off the UI isolate; reads are cached '
        'until a remembered choice changes the vocabulary', () async {
      var now = DateTime(2026, 12, 17, 12);
      final memory = SoulseekQueryMemory();
      final cache = SpellingVocabularyCache(now: () => now, memory: memory);
      final library = [
        for (var i = 0; i < kSpellingInlineTracks + 500; i++)
          track(i, i == 7 ? 'Radiohead' : 'Fixture Artist ${i % 40}'),
      ];
      var reads = 0;
      Future<List<Track>> read() async {
        reads++;
        return library;
      }

      final v = await cache.of(read);
      expect(
        spellingChoices('Radiohed', v, memory: memory).single.query,
        'Radiohead',
      );
      await cache.of(read);
      expect(reads, 1, reason: 'cached for two minutes');
      memory.rememberChoice('Fixtur Tone', 'Fixture Tone');
      await cache.of(read);
      expect(reads, 2, reason: 'a remembered choice rebuilds');
      now = now.add(const Duration(minutes: 3));
      await cache.of(read);
      expect(reads, 3, reason: 'stale after two minutes');
      final failing = SpellingVocabularyCache(memory: memory);
      final empty = await failing.of(() async => throw StateError('no db'));
      expect(spellingChoices('Radiohed', empty), isEmpty);
    });
  });
}
