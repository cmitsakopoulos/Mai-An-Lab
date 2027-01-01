import 'package:flutter/material.dart';
import 'package:mai_an_core/song_match.dart' show firstLook, kShownFields;

import '../core/notify.dart';
import '../library/library_pictures.dart';
import '../ui/tokens.dart';
import 'song_facts.dart';

/// Filling in missing details (5.3) in words, for Settings → Metadata
/// (metadata_page.dart), and the card on Home that asks for it.

const factNames = {'year': 'year', 'track_no': 'track', 'genre': 'genre'};

String countOf(int n, String one) => '$n $one${n == 1 ? '' : 's'}';

/// "12 songs, 3 covers, 1 artist picture, genre or country of 4 artists", or
/// '' for nothing. Songs that got only an ID, which nobody sees, count when
/// there is nothing else.
String foundLine(FactsView v) {
  final seen = [
    if (v.filled > 0) countOf(v.filled, 'song'),
    if (v.covers > 0) countOf(v.covers, 'cover'),
    if (v.pictures > 0) countOf(v.pictures, 'artist picture'),
    if (v.artists > 0) 'genre or country of ${countOf(v.artists, 'artist')}',
  ].join(', ');
  return seen.isEmpty && v.ids > 0
      ? 'only IDs, for ${countOf(v.ids, 'song')}'
      : seen;
}

/// Covers that wait for a device whose own files may have them.
String coversLine(FactsView v) =>
    '${countOf(v.left, 'cover')} ${v.left == 1 ? 'waits' : 'wait'} for '
    '${v.leftTo.join(' and ')}: its files may already have them. '
    'Open Mai An there once.';

/// The line under the switch's name.
String factsLine(FactsView v) {
  final by = v.by;
  if (by != null && !v.reached) {
    return v.standsIn
        ? '$by does this for all your devices. It can’t be reached now, so '
              'this phone looks up new songs.'
        : v.on
        ? '$by does this for all your devices.'
        : 'Switched off on $by.';
  }
  if (!v.on) return 'Off. Nothing is looked up, and nothing changes.';
  final done = '${v.songs - v.waiting} of ${v.songs} songs checked';
  final on = by == null ? '' : ' on $by';
  return switch (v.state) {
    'review' =>
      'Waiting for you to look at what the first ${v.looked} songs brought.',
    'covers' => 'First reading the covers in your files$on',
    'wifi' when v.waiting > 0 => '$done. Goes on when you are on Wi-Fi.',
    'saver' when v.waiting > 0 => '$done. Goes on when battery saver is off.',
    'mains' => '$done. Goes on when ${by ?? 'it'} is plugged in.',
    'waiting' =>
      '$done$on. The services are busy or out of reach; it goes on by itself.',
    _ when v.waiting > 0 => '$done$on',
    _ => 'All songs checked$on',
  };
}

/// How far it is: [n] of [of]. The bar glides to where it gets.
Widget factsProgress(BuildContext context, int n, int of) => ClipRRect(
  borderRadius: BorderRadius.circular(3),
  child: TweenAnimationBuilder<double>(
    tween: Tween(end: of <= 0 ? 0 : (n / of).clamp(0, 1).toDouble()),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Tokens.motionSlow,
    curve: Tokens.curveIn,
    builder: (context, at, _) => LinearProgressIndicator(
      value: at,
      minHeight: 5,
      backgroundColor: context.tones.edge,
      semanticsLabel: 'Songs checked',
    ),
  ),
);

/// Has [facts] do what [body] says; what goes wrong is said. True when it
/// worked.
Future<bool> factsAct(SongFacts facts, Map<String, Object?> body) async {
  try {
    await facts.act(body);
    return true;
  } catch (e) {
    notify(
      'Missing details',
      e is StateError ? e.message : 'The computer can’t be reached now',
      kind: NoticeKind.problem,
    );
    await facts.refresh();
    return false;
  }
}

const _sourceNames = {
  'deezer': 'Deezer',
  'musicbrainz': 'MusicBrainz',
  'itunes': 'iTunes',
};
String sourceName(String s) => _sourceNames[s] ?? s;

/// "Deezer", "Deezer and iTunes", "Deezer, MusicBrainz and iTunes".
String sourcesLine(Iterable<String> sources) {
  final all = [for (final s in sources) sourceName(s)];
  if (all.length < 2) return all.join();
  return '${all.take(all.length - 1).join(', ')} and ${all.last}';
}

/// "year 1991 · genre Rock".
String fieldsLine(Map<Object?, Object?> fields) => [
  for (final e in fields.entries)
    if (kShownFields.contains(e.key)) '${factNames[e.key]} ${e.value}',
].join(' · ');

/// What came of looking a song up.
String lookResult(LookLine l) {
  final unsure = l.unsure.map((f) => factNames[f] ?? f).join(' and ');
  final got = [
    fieldsLine(l.got),
    if (l.got['cover'] == true) 'cover',
    if (l.got['picture'] == true) 'artist picture',
    if (l.got['artist'] == true) 'the artist’s genres or country',
    if (l.got['names'] == true) 'who it is by',
  ].where((s) => s.isNotEmpty).join(' · ');
  return switch (l.result) {
    'found' =>
      '${got.isEmpty ? 'Something was filled in' : 'Found $got'}'
          '${unsure.isEmpty ? '' : '. Not sure of the $unsure'}',
    'unknown' => 'No service knows this song',
    'later' => 'A service didn’t answer. Tried again later',
    _ when unsure.isNotEmpty => 'Not sure of the $unsure',
    _ => 'Nothing new found',
  };
}

/// Why what was offered for the song [o] (core `factOffers`) needs a person.
String offerWhy(Map<String, Object?> o) {
  final fields = (o['fields'] as Map? ?? const {}).values.cast<List<Object?>>();
  final sources = {
    for (final offers in fields)
      for (final x in offers)
        for (final s in (x! as Map)['from'] as List? ?? const []) '$s',
  };
  return switch (o['verdict']) {
    'unsure' => 'It may be another version of the song',
    'oneWitness' when sources.length == 1 =>
      'Only ${sourceName(sources.first)} knows it',
    'oneWitness' => 'Only shops know it',
    _ when fields.any((f) => f.length > 1) => 'The services disagree',
    _ => 'Only ${sourcesLine(sources)} says so',
  };
}

/// Home's card (5.3), where no computer asks instead: whether to look up what
/// songs lack, once; then how the first songs are coming along; and after
/// them, whether what they brought is fine. Nothing otherwise.
class FactsHomeCard extends StatefulWidget {
  const FactsHomeCard({super.key, required this.facts, this.onOpen});
  final SongFacts facts;

  /// Opens Settings → Metadata, where all that was found is.
  final VoidCallback? onOpen;

  @override
  State<FactsHomeCard> createState() => _FactsHomeCardState();
}

class _FactsHomeCardState extends State<FactsHomeCard> {
  @override
  void initState() {
    super.initState();
    widget.facts.refreshAsk().ignore();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.facts,
    builder: (context, _) {
      final facts = widget.facts, v = facts.view;
      final (title, lines, buttons) = switch (facts.ask) {
        null => ('', const <String>[], const <Widget>[]),
        FactsAsk.turnOn => (
          'Fill in missing details?',
          const [
            'Covers, artist pictures and countries, years, genres and track '
                'numbers that you lack can be looked up. Only gaps are filled: '
                'nothing you have changes, your music files stay as they are, '
                'and all of it can be undone.',
            'Song and artist names are sent to MusicBrainz, Deezer and '
                'iTunes. Pictures come from Deezer and the Cover Art Archive, for '
                'search results too. '
                'It works only while the app is open and off mobile data, so '
                'a big library takes days. After the first 20 songs it stops '
                'and shows you what it found.',
          ],
          <Widget>[
            _button('Turn on', () => factsAct(facts, {'on': true})),
            _quiet('Not now', () => factsAct(facts, {'on': false})),
          ],
        ),
        FactsAsk.first => (
          'Looking up your first ${v?.firstOf ?? firstLook} songs',
          [
            switch (v?.state) {
              'wifi' => 'Goes on when you are on Wi-Fi.',
              'saver' => 'Goes on when battery saver is off.',
              'waiting' =>
                'The services are busy or out of reach; it goes on by itself.',
              'working' when v!.now != null => 'Just checked ${v.now}',
              'working' => 'Looking songs up',
              _ => 'Starts in a moment, while the app is open',
            },
            if (v != null)
              '${v.looked} of ${v.firstOf} looked up'
                  '${foundLine(v).isEmpty ? '' : ' · Found: ${foundLine(v)}'}',
          ],
          const <Widget>[],
        ),
        FactsAsk.look => (
          v == null || foundLine(v).isEmpty
              ? 'Nothing found yet'
              : 'Does this look right?',
          [
            v == null || foundLine(v).isEmpty
                ? 'The first songs brought nothing that was missing. It goes '
                      'on with the rest when you say so.'
                : 'Filled in so far: ${foundLine(v)}. It goes on with '
                      'the rest when you say so.',
          ],
          <Widget>[
            _button('Keep going', () => factsAct(facts, {'go': true})),
            if (v != null && foundLine(v).isNotEmpty)
              if (widget.onOpen case final open?) _quiet('See them', open),
            _quiet('Stop', () => factsAct(facts, {'on': false})),
          ],
        ),
      };
      if (lines.isEmpty) return const SizedBox.shrink();
      return Container(
        margin: const EdgeInsets.only(bottom: 16),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 8),
        decoration: BoxDecoration(
          color: context.tones.surface,
          border: Border.all(color: context.tones.edge),
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                color: context.tones.text,
                fontSize: 15,
                fontWeight: FontWeight.w700,
              ),
            ),
            for (final (i, l) in lines.indexed) ...[
              const SizedBox(height: 6),
              Text(
                l,
                style: TextStyle(
                  color: i == 0 ? context.tones.text : context.tones.dim,
                  fontSize: i == 0 ? 13.5 : 12.5,
                  height: 1.35,
                ),
              ),
            ],
            if (facts.ask == FactsAsk.first && v != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: factsProgress(context, v.looked, v.firstOf),
              ),
            if (facts.ask != FactsAsk.turnOn && v != null && v.art.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final a in v.art.take(6))
                      LibraryPicture(
                        '${a['hash']}',
                        size: 44,
                        artist: a['title'] == null,
                      ),
                  ],
                ),
              ),
            SizedBox(height: buttons.isEmpty ? 8 : 6),
            Wrap(spacing: 4, children: buttons),
          ],
        ),
      );
    },
  );

  Widget _button(String text, VoidCallback tap) =>
      FilledButton(onPressed: tap, child: Text(text));
  Widget _quiet(String text, VoidCallback tap) =>
      TextButton(onPressed: tap, child: Text(text));
}
