import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:mai_an_core/song_match.dart' show firstLook, kShownFields;

import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../library/library_pictures.dart';
import '../ui/app_switch.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'song_facts.dart';

/// "Fill in missing details" on Settings → Metadata (5.3): the switch, how
/// far it is, and behind it what was filled in, with Undo; and the card on
/// Home that asks for it.

const _fieldNames = {
  'isrc': 'ISRC',
  'mb_recording': 'MusicBrainz ID',
  'year': 'year',
  'track_no': 'track number',
  'genre': 'genre',
};

String _count(int n, String one) => '$n $one${n == 1 ? '' : 's'}';

/// "12 songs, 3 covers, 1 artist picture, genre or country of 4 artists", or
/// '' for nothing. Songs that got only an ID, which nobody sees, count when
/// there is nothing else.
@visibleForTesting
String foundLine(FactsView v) {
  final seen = [
    if (v.filled > 0) _count(v.filled, 'song'),
    if (v.covers > 0) _count(v.covers, 'cover'),
    if (v.pictures > 0) _count(v.pictures, 'artist picture'),
    if (v.artists > 0) 'genre or country of ${_count(v.artists, 'artist')}',
  ].join(', ');
  return seen.isEmpty && v.ids > 0
      ? 'only IDs, for ${_count(v.ids, 'song')}'
      : seen;
}

/// Covers that wait for a device whose own files may have them.
@visibleForTesting
String coversLine(FactsView v) =>
    '${_count(v.left, 'cover')} ${v.left == 1 ? 'waits' : 'wait'} for '
    '${v.leftTo.join(' and ')}: its files may already have them. '
    'Open Mai An there once.';

/// The line under the switch's name.
@visibleForTesting
String factsLine(FactsView v) {
  final by = v.by;
  if (by != null && !v.reached) {
    return v.on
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
    'waiting' =>
      '$done$on. The services are busy or out of reach; it goes on by itself.',
    _ when v.waiting > 0 => '$done$on',
    _ => 'All songs checked$on',
  };
}

/// How far it is, and that it moves: [n] of [of].
Widget _progress(BuildContext context, int n, int of) => ClipRRect(
  borderRadius: BorderRadius.circular(3),
  child: LinearProgressIndicator(
    value: of <= 0 ? 0 : (n / of).clamp(0, 1).toDouble(),
    minHeight: 5,
    backgroundColor: context.tones.edge,
    semanticsLabel: 'Songs checked',
  ),
);

Future<void> _do(SongFacts facts, Map<String, Object?> body) async {
  try {
    await facts.act(body);
  } catch (e) {
    notify(
      'Missing details',
      e is StateError ? e.message : 'The computer can’t be reached now',
      kind: NoticeKind.problem,
    );
    await facts.refresh();
  }
}

class FactsCard extends StatefulWidget {
  const FactsCard({super.key, required this.facts});
  final SongFacts facts;

  @override
  State<FactsCard> createState() => _FactsCardState();
}

class _FactsCardState extends State<FactsCard> {
  // A computer's progress isn't told to the phone: it is asked for while the
  // page is open.
  late final Timer _poll = Timer.periodic(
    const Duration(seconds: 5),
    (_) => widget.facts.refresh().ignore(),
  );

  @override
  void initState() {
    super.initState();
    _poll;
    widget.facts.refresh().ignore();
  }

  @override
  void dispose() {
    _poll.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.facts,
    builder: (context, _) {
      final v = widget.facts.view;
      if (v == null) return const SizedBox.shrink();
      final found = foundLine(v), review = v.state == 'review';
      final more = found.isNotEmpty
          ? '$found found'
          : review
          ? 'Nothing found yet'
          : '';
      return Material(
        color: context.tones.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
          side: BorderSide(color: context.tones.edge),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: more.isEmpty ? null : () => showFacts(context, widget.facts),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Fill in missing details',
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        factsLine(v),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 11.5,
                        ),
                      ),
                      if (v.on && v.reached && v.songs > 0) ...[
                        const SizedBox(height: 7),
                        _progress(context, v.songs - v.waiting, v.songs),
                        if (v.busy && v.now != null) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Just checked ${v.now}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: context.tones.dim,
                              fontSize: 11.5,
                            ),
                          ),
                        ],
                      ],
                      if (v.on && v.left > 0 && v.leftTo.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Text(
                          coversLine(v),
                          style: TextStyle(
                            color: context.tones.dim,
                            fontSize: 12,
                          ),
                        ),
                      ],
                      if (review)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: FilledButton(
                            onPressed: () => _do(widget.facts, {'go': true}),
                            child: const Text('Keep going'),
                          ),
                        ),
                      if (more.isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Flexible(
                              child: Text(
                                more,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ),
                            Icon(
                              Icons.chevron_right_rounded,
                              size: 17,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Semantics(
                  label: 'Fill in missing details',
                  child: AppSwitch(
                    value: v.on,
                    onChanged: v.reached
                        ? (on) => _do(widget.facts, {'on': on})
                        : null,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// What was filled in, newest first.
Future<void> showFacts(BuildContext context, SongFacts facts) =>
    showFrostedSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      builder: (_) => _FactsSheet(facts),
    );

class _FactsSheet extends StatelessWidget {
  const _FactsSheet(this.facts);
  final SongFacts facts;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      maxHeight: MediaQuery.sizeOf(context).height * 0.8,
    ),
    child: ListenableBuilder(
      listenable: facts,
      builder: (context, _) {
        final v = facts.view ?? const FactsView(on: false);
        final any =
            v.recent.isNotEmpty || v.art.isNotEmpty || v.artistFacts.isNotEmpty;
        final about = {for (final a in v.artistFacts) a['uid']: _about(a)};
        final pictured = {for (final a in v.art) a['uid']};
        final artists = [
          for (final a in v.artistFacts)
            if (!pictured.contains(a['uid'])) a,
        ];
        final seen = <Map<String, Object?>>[],
            idOnly = <Map<String, Object?>>[];
        for (final f in v.recent) {
          final keys = (f['fields'] as Map? ?? const {}).keys;
          (keys.any(kShownFields.contains) ? seen : idOnly).add(f);
        }
        final rows = <Widget>[
          if (v.state == 'review') _look(context),
          if (any) ...[
            _head(
              context,
              'Found${v.by == null ? '' : ' by ${v.by}'}',
              action: ('Undo all', () => _undoAll(context, v)),
            ),
            _note(
              context,
              'Only what was missing was filled in, and only where sources '
              'agree; a cover or picture needs one exact match. '
              'All of it is kept in the library, not in your music files. What '
              'you undo stays empty.',
            ),
          ],
          if (v.art.isNotEmpty) ...[
            _part(context, 'Covers and artist pictures'),
            for (final a in v.art) _picture(context, a, about[a['uid']]),
            if (v.covers + v.pictures > v.art.length)
              _note(context, 'The newest ${v.art.length} are listed.'),
          ],
          if (artists.isNotEmpty) ...[
            _part(context, 'Artists'),
            for (final a in artists)
              _row(context, '${a['artist']}', _about(a), [_undo(a['uid'])]),
          ],
          if (seen.isNotEmpty) ...[
            _part(context, 'Songs'),
            for (final f in seen) _filled(context, f),
            if (v.filled > seen.length)
              _note(context, 'The newest ${seen.length} are listed.'),
          ],
          if (idOnly.isNotEmpty)
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              title: Text(
                'Only an ID, for ${_count(max(v.ids, idOnly.length), 'song')}',
                style: TextStyle(color: context.tones.dim, fontSize: 13),
              ),
              children: [for (final f in idOnly) _filled(context, f)],
            ),
          if (!any)
            Padding(
              padding: const EdgeInsets.all(28),
              child: Text(
                'Nothing filled in. What is found shows here.',
                textAlign: TextAlign.center,
                style: TextStyle(color: context.tones.dim),
              ),
            ),
        ];
        return ListView.builder(
          shrinkWrap: true,
          padding: const EdgeInsets.fromLTRB(18, 4, 18, 24),
          itemCount: rows.length,
          itemBuilder: (_, i) => rows[i],
        );
      },
    ),
  );

  Future<void> _undoAll(BuildContext context, FactsView v) async {
    final ok = await confirmDelete(
      context,
      title: 'Undo everything filled in?',
      message:
          'What was found goes (${foundLine(v)}) and isn’t looked up again. '
          'Anything you typed yourself stays.',
      confirmLabel: 'Undo all',
    );
    if (ok) await _do(facts, {'undoAll': true});
  }

  Widget _head(
    BuildContext context,
    String text, {
    (String, VoidCallback)? action,
  }) => Padding(
    padding: const EdgeInsets.only(top: 12, bottom: 2),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: context.tones.text,
              fontSize: 17,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        if (action case (final label, final tap))
          TextButton(onPressed: tap, child: Text(label)),
      ],
    ),
  );

  Widget _part(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(top: 8, bottom: 2),
    child: Text(
      text,
      style: TextStyle(
        color: context.tones.dim,
        fontSize: 13,
        fontWeight: FontWeight.w600,
      ),
    ),
  );

  Widget _note(BuildContext context, String text) => Padding(
    padding: const EdgeInsets.only(bottom: 6),
    child: Text(
      text,
      style: TextStyle(color: context.tones.dim, fontSize: 11.5),
    ),
  );

  Widget _row(
    BuildContext context,
    String title,
    String sub,
    List<Widget> end, {
    List<Widget> start = const [],
  }) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 5),
    child: Row(
      children: [
        ...start,
        if (start.isNotEmpty) const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.tones.text,
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                sub,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.tones.dim, fontSize: 12),
              ),
            ],
          ),
        ),
        ...end,
      ],
    ),
  );

  static String _name(Map<Object?, Object?> s) => [
    for (final k in ['artist', 'title'])
      if ('${s[k] ?? ''}'.isNotEmpty) '${s[k]}',
  ].join(' – ');

  Widget _filled(BuildContext context, Map<String, Object?> f) => _row(
    context,
    _name(f),
    [
      for (final e in (f['fields'] as Map? ?? const {}).entries)
        '${_fieldNames[e.key] ?? e.key}'
            '${e.key == 'mb_recording' ? '' : ' ${e.value}'}',
    ].join(' · '),
    [_undo(f['uid'])],
  );

  Widget _undo(Object? uid) => TextButton(
    onPressed: () => _do(facts, {'undo': uid}),
    child: const Text('Undo'),
  );

  /// "rock, pop, GR": what was found of an artist.
  static String _about(Map<String, Object?> a) =>
      [...?a['genres'] as List?, ?a['country']].join(', ');

  Widget _picture(
    BuildContext context,
    Map<String, Object?> a, [
    String? about,
  ]) {
    final title = a['title'] as String?;
    return _row(
      context,
      title ?? '${a['artist']}',
      title == null ? about ?? 'Artist' : '${a['artist']}',
      [_undo(a['uid'])],
      start: [LibraryPicture('${a['hash']}', size: 44, artist: title == null)],
    );
  }

  /// Goes on with the rest, or stops, once the first results were seen.
  Widget _look(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      _head(context, 'Does this look right?'),
      _note(context, 'It goes on with the other songs when you say so.'),
      Row(
        children: [
          FilledButton(
            onPressed: () {
              Navigator.pop(context);
              _do(facts, {'go': true});
            },
            child: const Text('Keep going'),
          ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () {
              Navigator.pop(context);
              _do(facts, {'on': false});
            },
            child: const Text('Stop'),
          ),
        ],
      ),
    ],
  );
}

/// Home's card (5.3), where no computer asks instead: whether to look up what
/// songs lack, once; then how the first songs are coming along; and after
/// them, whether what they brought is fine. Nothing otherwise.
class FactsHomeCard extends StatefulWidget {
  const FactsHomeCard({super.key, required this.facts});
  final SongFacts facts;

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
                'iTunes. Pictures come from Deezer and the Cover Art Archive. '
                'It works only while the app is open and off mobile data, so '
                'a big library takes days. After the first 20 songs it stops '
                'and shows you what it found.',
          ],
          <Widget>[
            _button('Turn on', () => _do(facts, {'on': true})),
            _quiet('Not now', () => _do(facts, {'on': false})),
          ],
        ),
        FactsAsk.first => (
          'Looking up your first ${v?.firstOf ?? firstLook} songs',
          [
            switch (v?.state) {
              'wifi' => 'Goes on when you are on Wi-Fi.',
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
            _button('Keep going', () => _do(facts, {'go': true})),
            if (v != null && foundLine(v).isNotEmpty)
              _quiet('See them', () => showFacts(context, facts)),
            _quiet('Stop', () => _do(facts, {'on': false})),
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
                  fontSize: i == 0 ? 13 : 11.5,
                  height: 1.35,
                ),
              ),
            ],
            if (facts.ask == FactsAsk.first && v != null)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: _progress(context, v.looked, v.firstOf),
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
