import 'dart:async';
import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart' show Entities;
import 'package:mai_an_core/song_match.dart'
    show EditKind, countryLabel, kShownFields;

import '../core/notify.dart';
import '../library/edit_sheet.dart';
import '../library/library_controller.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../library/library_pictures.dart';
import '../ui/anchored_menu.dart';
import '../ui/app_switch.dart';
import '../ui/expandable_tile.dart' show ExpandChevron, QuietPress;
import '../ui/page_header.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'song_facts.dart';
import 'song_facts_view.dart';
import 'workbench_controller.dart';

/// Settings → Metadata, one page from top to bottom: what is being looked up
/// now, what was found (with Undo) and what needs a look because nobody was
/// sure of it. Editing by hand is a long press in the Library. Nothing is looked
/// up unless it is switched on, and nothing unsure is used unless it is tapped.
class MetadataPage extends StatefulWidget {
  const MetadataPage({
    super.key,
    required this.controller,
    required this.library,
    this.facts,
  });

  final WorkbenchController controller;
  final LibraryController library;

  /// Filling in what songs lack (5.3); null leaves only the doubts.
  final SongFacts? facts;

  @override
  State<MetadataPage> createState() => _MetadataPageState();
}

/// Rows of a group before "Show all".
const _few = 5;

class _MetadataPageState extends State<MetadataPage> {
  WorkbenchController get c => widget.controller;
  SongFacts? get facts => widget.facts;
  StreamSubscription<Object?>? _said;
  Timer? _peek;

  /// Groups shown whole, by name, and each group's rows: they unfold and
  /// fold as they come and go.
  final _whole = <String>{};

  /// The parts of "Found" that are open: they start closed.
  final _open = <String>{};
  final _rows = <String, RevealRows>{};

  /// Offers just tapped, "uid field" → the value: shown in its place for a
  /// moment before the row folds.
  final _taken = <String, Object?>{};

  /// The pictures that were there already: only a new one slides in.
  Set<Object?>? _shown;
  Object? _grown;
  int? _artistsFound;

  @override
  void initState() {
    super.initState();
    c.addListener(_changed);
    _said = c.snacks.listen(_snack);
    c.reload().ignore();
    if (facts case final f?) {
      f.addListener(_factsChanged);
      f.refresh().ignore();
      _peek = Timer.periodic(SongFacts.peekEvery, (_) => f.peek().ignore());
    }
  }

  @override
  void dispose() {
    _peek?.cancel();
    facts?.removeListener(_factsChanged);
    c.removeListener(_changed);
    _said?.cancel();
    super.dispose();
  }

  /// The Edit of the artist called [name], as in the Library.
  Future<void> _edit(Object? name) async {
    final saved = await editItem(
      context,
      widget.library,
      EditKind.artist,
      uid: Entities.artistUid(Entities.keyOf('$name')),
      say: (text) => _snack((text, WbTone.info)),
    );
    if (saved) await c.reload();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _factsChanged() {
    if (!mounted) return;
    setState(() {});
    // Artists got genres or a country: the list below says so too.
    final n = facts?.view?.artists;
    if (n == null || n == _artistsFound) return;
    if (_artistsFound != null) c.reload().ignore();
    _artistsFound = n;
  }

  void _snack((String, WbTone) s) {
    final (text, tone) = s;
    notify(
      'Metadata',
      text,
      kind: tone == WbTone.error || tone == WbTone.warn
          ? NoticeKind.problem
          : NoticeKind.confirm,
    );
  }

  bool get _still => MediaQuery.disableAnimationsOf(context);

  Future<void> _act(Map<String, Object?> body) => factsAct(facts!, body);

  // ── the page ──────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final pad = Tokens.pagePad(context), v = facts?.view;
    Widget box(Widget child, {Key? key}) => SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: pad),
      sliver: SliverToBoxAdapter(key: key, child: child),
    );
    Widget list(List<Widget> rows) => SliverPadding(
      padding: EdgeInsets.symmetric(horizontal: pad),
      sliver: SliverList(delegate: SliverChildListDelegate(rows)),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: SizedBox(height: HeaderInsets.topOf(context) + 4),
              ),
              if (facts case final f? when v != null) ...[
                box(_Now(facts: f, view: v)),
                ..._found(v, box, list),
              ],
              ..._look(v, box, list),
              box(
                Padding(
                  padding: const EdgeInsets.only(top: 28),
                  child: Text(
                    'To change something yourself, hold the song, album, '
                    'artist or playlist in your Library and tap Edit.',
                    style: TextStyle(color: context.tones.dim, fontSize: 13),
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 100)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _head(
    String title, {
    String? note,
    (String, VoidCallback)? action,
    Key? key,
  }) => Padding(
    key: key,
    padding: const EdgeInsets.only(top: 28, bottom: 6),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  title,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            if (action case (final label, final tap))
              TextButton(onPressed: tap, child: Text(label)),
          ],
        ),
        if (note != null)
          Text(
            note,
            style: TextStyle(
              color: context.tones.dim,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
      ],
    ),
  );

  Widget _part(String text, {(String, VoidCallback)? action}) => Padding(
    padding: const EdgeInsets.only(top: 10, bottom: 2),
    child: Row(
      children: [
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: context.tones.dim,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (action case (final label, final tap))
          TextButton(onPressed: tap, child: Text(label)),
      ],
    ),
  );

  /// The rows of group [name]: the first few, or all of them when asked, each
  /// with its own key. [of] is how many there are in all, of which [listed] are
  /// in the rows.
  List<Widget> _group(String name, List<Widget> rows, {int? of, int? listed}) {
    listed ??= rows.length;
    final whole = _whole.contains(name) || rows.length <= _few + 1;
    final shown = whole ? rows : rows.take(_few).toList();
    return [
      ...(_rows[name] ??= RevealRows()).of(
        shown,
        changed: () => mounted ? setState(() {}) : null,
      ),
      if (!whole)
        _more('Show all ${rows.length}', name)
      else if (_whole.contains(name) && rows.length > _few + 1)
        _more('Show fewer', name),
      if (whole && of != null && of > listed)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: Text(
            'The newest $listed of $of are listed.',
            style: TextStyle(color: context.tones.dim, fontSize: 12.5),
          ),
        ),
    ];
  }

  Widget _more(String label, String name) => Align(
    key: ValueKey('more $name'),
    alignment: Alignment.centerLeft,
    child: TextButton(
      style: TextButton.styleFrom(padding: EdgeInsets.zero),
      onPressed: () => setState(() {
        _whole.contains(name) ? _whole.remove(name) : _whole.add(name);
        _rows.remove(name); // simply there, not each unfolding
      }),
      child: Text(label),
    ),
  );

  // ── found ─────────────────────────────────────────────────────────────────

  List<Widget> _found(
    FactsView v,
    Widget Function(Widget, {Key? key}) box,
    Widget Function(List<Widget>) list,
  ) {
    final songs = [
      for (final f in v.recent)
        if ((f['fields'] as Map? ?? const {}).keys.any(kShownFields.contains))
          f,
    ];
    final artists = v.artistFacts;
    if (v.art.isEmpty && songs.isEmpty && artists.isEmpty && v.ids == 0) {
      return const [];
    }
    final pad = Tokens.pagePad(context);
    // Each on its own, so opening one leaves the others where they are.
    Widget part(
      String name,
      String title,
      List<String> newest,
      Widget Function() rows,
    ) {
      final open = _open.contains(name);
      return SliverToBoxAdapter(
        key: ValueKey('part $name'),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              child: _dropdown(name, title, newest),
            ),
            Reveal(child: open ? rows() : null),
          ],
        ),
      );
    }

    Widget padded(List<Widget> rows) => Padding(
      padding: EdgeInsets.symmetric(horizontal: pad),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: rows,
      ),
    );
    final pictures = [
      if (v.covers > 0) countOf(v.covers, 'cover'),
      if (v.pictures > 0) countOf(v.pictures, 'artist picture'),
    ].join(' and ');
    final knownArtists = max(v.artists, artists.length);
    return [
      box(
        _head(
          'Found',
          note:
              '${v.state == 'review' ? 'All of this was blank before. ' : ''}'
              'It is kept in your library, not in your music files. What you '
              'undo stays empty.',
          action: ('Undo all', () => _undoMany(v, foundLine(v), true)),
        ),
      ),
      if (v.art.isNotEmpty)
        part(
          'pictures',
          pictures,
          [for (final a in v.art) '${a['title'] ?? a['artist']}'],
          () => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _strip(v),
              padded([
                if (v.art.length > 1)
                  _undoGroup('all pictures', () {
                    _undoMany(v, pictures, 'pictures').ignore();
                  }),
              ]),
            ],
          ),
        ),
      if (artists.isNotEmpty)
        part(
          'artists',
          'Genre or country of ${countOf(knownArtists, 'artist')}',
          [for (final a in artists) '${a['artist']}'],
          () => padded([
            ..._group('artists', of: v.artists, [
              for (final a in artists)
                _Row(
                  key: ValueKey(a['uid']),
                  title: '${a['artist']}',
                  extra: _about(a),
                  end: _undo(a['uid'], 'artists'),
                ),
            ]),
            if (artists.length > 1)
              _undoGroup('all artists', () {
                _undoMany(
                  v,
                  'genre or country of ${countOf(knownArtists, 'artist')}',
                  'artists',
                ).ignore();
              }),
          ]),
        ),
      if (songs.isNotEmpty)
        part(
          'songs',
          'Details of ${countOf(max(v.filled, songs.length), 'song')}',
          [
            for (final name in {for (final f in songs) '${f['artist']}'}) name,
          ],
          () => padded([
            ..._songs(v, songs),
            if (songs.length > 1)
              _undoGroup('all songs', () {
                _undoMany(
                  v,
                  'details of ${countOf(max(v.filled, songs.length), 'song')}',
                  'songs',
                ).ignore();
              }),
          ]),
        ),
      if (v.ids > 0)
        box(
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              '${countOf(v.ids, 'more song')} only got an ID, which shows '
              'nowhere and makes the next lookup surer.',
              style: TextStyle(color: context.tones.dim, fontSize: 12.5),
            ),
          ),
        ),
    ];
  }

  static String _capital(String s) =>
      s.isEmpty ? s : '${s[0].toUpperCase()}${s.substring(1)}';

  /// The songs, newest first, those of one artist in a dropdown of their own.
  List<Widget> _songs(FactsView v, List<Map<String, Object?>> songs) {
    final by = <String, List<Map<String, Object?>>>{};
    for (final f in songs) {
      (by['${f['artist']}'] ??= []).add(f);
    }
    Widget row(Map<String, Object?> f, {Key? key, bool artist = true}) => _Row(
      key: key ?? ValueKey(f['uid']),
      title: '${f['title']}',
      sub: artist ? '${f['artist']}' : '',
      extra:
          '${_capital(fieldsLine(f['fields'] as Map))}'
          '${f['picked'] == true ? ' · picked by you' : ''}',
      end: _undo(f['uid'], 'songs'),
    );
    Widget group(String artist, List<Map<String, Object?>> of) {
      final name = 'songs of $artist';
      // What a person picked stays, unless they undo that one itself.
      final own = [
        for (final f in of)
          if (f['picked'] != true) '${f['uid']}',
      ];
      return Column(
        key: ValueKey(name),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _dropdown(name, artist, [
            for (final f in of) '${f['title']}',
          ], count: countOf(of.length, 'song')),
          Reveal(
            child: !_open.contains(name)
                ? null
                : Padding(
                    padding: const EdgeInsets.only(left: 14),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        ..._group(name, [
                          for (final f in of) row(f, artist: false),
                        ]),
                        if (own.length > 1)
                          _undoGroup('these ${own.length}', () {
                            _undoMany(
                              v,
                              'details of ${countOf(own.length, 'song')} by '
                              '$artist',
                              own,
                            ).ignore();
                          }),
                      ],
                    ),
                  ),
          ),
        ],
      );
    }

    return _group('songs', listed: songs.length, of: v.filled, [
      for (final MapEntry(key: artist, value: of) in by.entries)
        of.length == 1
            ? row(of.single, key: ValueKey('songs of $artist'))
            : group(artist, of),
    ]);
  }

  /// The heading of a part that opens and closes: what is in it, and below
  /// that the [newest] of it while it is closed.
  Widget _dropdown(
    String name,
    String title,
    List<String> newest, {
    String? count,
  }) {
    final open = _open.contains(name);
    final rest = newest.length - 2;
    final some = [
      ...newest.take(2),
      if (rest > 0) 'and $rest more',
    ].join(', ').replaceFirst(', and ', ' and ');
    return Semantics(
      button: true,
      expanded: open,
      child: QuietPress(
        child: InkWell(
          borderRadius: BorderRadius.circular(Tokens.radiusControl),
          onTap: () => setState(() {
            // Opened again, its rows are simply there.
            _rows.remove(name);
            open ? _open.remove(name) : _open.add(name);
          }),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 9),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        count == null ? some : '$count · $some',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                ExpandChevron(
                  expanded: open,
                  accent: Theme.of(context).colorScheme.primary,
                  size: 20,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _undo(Object? uid, String of) => TextButton(
    onPressed: () => _act({'undo': uid, 'of': of}),
    child: const Text('Undo'),
  );

  Widget _undoGroup(String what, VoidCallback tap) => Align(
    alignment: Alignment.centerRight,
    child: TextButton(onPressed: tap, child: Text('Undo $what')),
  );

  /// Asks first, then undoes [which]: everything (true), all of one kind, or
  /// these songs.
  Future<void> _undoMany(FactsView v, String what, Object which) async {
    final ok = await confirmDelete(
      context,
      title: which == true
          ? 'Undo everything that was filled in by itself?'
          : 'Undo all of these?',
      message:
          'What was found goes ($what) and isn’t looked up again. '
          'What you picked or typed yourself stays.',
      confirmLabel: 'Undo all',
    );
    if (!ok) return;
    await _act(
      which is List ? {'undo': which, 'of': 'songs'} : {'undoAll': which},
    );
  }

  /// "rock, pop · Greece": what was found of an artist.
  static String _about(Map<String, Object?> a) => [
    if (a['genres'] case final List<Object?> g when g.isNotEmpty) g.join(', '),
    if (a['country'] case final String cc) countryLabel(cc),
  ].join(' · ');

  /// The covers and artists' pictures, newest first; a tapped one grows below.
  Widget _strip(FactsView v) {
    final pad = Tokens.pagePad(context);
    final shown = _shown ??= {for (final a in v.art) a['uid']};
    final about = {for (final a in v.artistFacts) a['uid']: _about(a)};
    final grown = v.art.where((a) => a['uid'] == _grown).firstOrNull;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 88,
          child: ListView(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.only(left: pad - 5, right: pad - 8),
            children: [
              for (final a in v.art)
                _Arrives(
                  key: ValueKey(a['uid']),
                  fresh: !shown.contains(a['uid']),
                  onThere: () => shown.add(a['uid']),
                  child: _thumb(a, selected: a['uid'] == _grown),
                ),
            ],
          ),
        ),
        Reveal(
          child: grown == null
              ? null
              : Padding(
                  padding: EdgeInsets.fromLTRB(pad, 12, pad, 4),
                  child: Row(
                    children: [
                      LibraryPicture(
                        '${grown['hash']}',
                        key: ValueKey(grown['hash']),
                        size: 132,
                        artist: grown['title'] == null,
                        fades: true,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${grown['title'] ?? grown['artist']}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.tones.text,
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              grown['title'] == null
                                  ? about[grown['uid']] ?? 'Artist'
                                  : '${grown['artist']}',
                              maxLines: 3,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.tones.dim,
                                fontSize: 13,
                              ),
                            ),
                            const SizedBox(height: 4),
                            TextButton(
                              style: TextButton.styleFrom(
                                padding: EdgeInsets.zero,
                              ),
                              onPressed: () => _act({
                                'undo': grown['uid'],
                                'of': 'pictures',
                              }),
                              child: const Text('Undo'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _thumb(Map<String, Object?> a, {required bool selected}) {
    final artist = a['title'] == null;
    final accent = Theme.of(context).colorScheme.primary;
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: Semantics(
        button: true,
        selected: selected,
        label: artist
            ? 'Picture of ${a['artist']}'
            : 'Cover of ${a['title']}, ${a['artist']}',
        child: GestureDetector(
          onTap: () => setState(() => _grown = selected ? null : a['uid']),
          child: AnimatedContainer(
            duration: _still ? Duration.zero : Tokens.motionFast,
            width: 88,
            height: 88,
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(
                artist ? 44 : Tokens.tileRadius(82) + 3,
              ),
              border: Border.all(
                color: selected ? accent : Colors.transparent,
                width: 2,
              ),
            ),
            child: LibraryPicture(
              '${a['hash']}',
              size: 78,
              artist: artist,
              fades: true,
            ),
          ),
        ),
      ),
    );
  }

  // ── needs a look ──────────────────────────────────────────────────────────

  List<Widget> _look(
    FactsView? v,
    Widget Function(Widget, {Key? key}) box,
    Widget Function(List<Widget>) list,
  ) {
    final offers = v?.offers ?? const [];
    final doubts = c.reviewRows, files = c.suggestionRows();
    final unknown = c.unknownRows();
    if (offers.isEmpty && doubts.isEmpty && files.isEmpty && unknown.isEmpty) {
      _rows.remove('offers');
      return const [];
    }
    return [
      box(
        _head('Needs a look', note: 'Nothing here is used unless you tap it.'),
      ),
      if (offers.isNotEmpty) ...[
        box(_part(countOf(max(v!.unsure, offers.length), 'song'))),
        list(
          _group('offers', of: v.unsure, [for (final o in offers) _offer(o)]),
        ),
      ],
      if (doubts.isNotEmpty) ...[
        box(_part(countOf(doubts.length, 'artist'))),
        list(_group('doubts', [for (final g in doubts) _doubt(g)])),
      ],
      if (files.isNotEmpty) ...[
        box(
          _part(
            'Genres your files have, and the artist lacks',
            action: files.length < 2
                ? null
                : (
                    'Use all ${files.length}',
                    () => c.accept([
                      for (final g in files) '${g['artist_name']}',
                    ]).ignore(),
                  ),
          ),
        ),
        list(
          _group('files', [
            for (final g in files)
              _Row(
                key: ValueKey(g['artist_name']),
                title: '${g['artist_name']}',
                sub: c.suggestionOf(g).join(', '),
                onTap: () => _edit(g['artist_name']).ignore(),
                end: TextButton(
                  onPressed: () => c.accept(['${g['artist_name']}']).ignore(),
                  child: const Text('Use'),
                ),
              ),
          ]),
        ),
      ],
      if (unknown.isNotEmpty) ...[
        box(
          _part(
            'Artists without a genre or country: Auto-Play can’t place them',
          ),
        ),
        list(
          _group('unknown', [
            for (final g in unknown)
              _Row(
                key: ValueKey(g['artist_name']),
                title: '${g['artist_name']}',
                sub: countOf((g['track_count'] as num?)?.toInt() ?? 0, 'song'),
                onTap: () => _edit(g['artist_name']).ignore(),
                end: Icon(
                  Icons.chevron_right_rounded,
                  color: context.tones.dim,
                ),
              ),
          ]),
        ),
      ],
    ];
  }

  /// An artist somebody should look at: each doubt with its answers.
  Widget _doubt(Map<String, Object?> g) {
    final name = '${g['artist_name']}';
    return Padding(
      key: ValueKey(name),
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Row(
            title: name,
            onTap: () => _edit(name).ignore(),
            end: Icon(Icons.chevron_right_rounded, color: context.tones.dim),
          ),
          for (final r in (g['review'] as List).cast<Map<String, Object?>>())
            _answers(name, r),
        ],
      ),
    );
  }

  Widget _answers(String name, Map<String, Object?> r) {
    final same = r['kind'] == 'dup';
    final to = '${r['suggest_country'] ?? ''}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${r['text']}',
          style: TextStyle(color: context.tones.dim, fontSize: 13),
        ),
        Wrap(
          spacing: 8,
          children: [
            if (same)
              TextButton(
                style: _flat,
                onPressed: () =>
                    c.merge('${r['alias']}', '${r['canonical']}').ignore(),
                child: const Text('Yes, make them one'),
              )
            else if (to.isNotEmpty)
              TextButton(
                style: _flat,
                onPressed: () => c.applyFixes([name]).ignore(),
                child: Text('Use ${countryLabel(to)}'),
              ),
            TextButton(
              style: _flat,
              onPressed: () => c.answerReview(name, r).ignore(),
              child: Text(same ? 'No, two artists' : 'It’s right as it is'),
            ),
          ],
        ),
      ],
    );
  }

  static final _flat = TextButton.styleFrom(
    padding: const EdgeInsets.only(right: 12),
  );

  Widget _offer(Map<String, Object?> o) {
    final uid = '${o['uid']}';
    return Padding(
      key: ValueKey(uid),
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Row(
            title: '${o['title']}',
            sub: '${o['artist']}',
            extra: offerWhy(o),
            tight: true,
          ),
          for (final e in (o['fields'] as Map).entries)
            _choices(
              uid,
              '${e.key}',
              (e.value as List).cast<Map<Object?, Object?>>(),
            ),
        ],
      ),
    );
  }

  Widget _choices(String uid, String field, List<Map<Object?, Object?>> of) {
    final key = '$uid $field', name = factNames[field] ?? field;
    final taken = _taken.containsKey(key);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            constraints: const BoxConstraints(minWidth: 48),
            padding: const EdgeInsets.only(top: 17, right: 8),
            child: Text(
              _capital(name),
              style: TextStyle(color: context.tones.dim, fontSize: 13),
            ),
          ),
          Expanded(
            child: AnimatedSwitcher(
              duration: _still ? Duration.zero : Tokens.motionBase,
              switchInCurve: Tokens.curveIn,
              switchOutCurve: Tokens.curveOut,
              layoutBuilder: (now, before) => Stack(
                alignment: Alignment.centerLeft,
                children: [...before, ?now],
              ),
              transitionBuilder: (child, t) => FadeTransition(
                opacity: t,
                child: SlideTransition(
                  position: t.drive(
                    Tween(begin: const Offset(0, -0.25), end: Offset.zero),
                  ),
                  child: child,
                ),
              ),
              child: taken
                  ? _dropped(_taken[key])
                  : Wrap(
                      key: const ValueKey('choices'),
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        for (final x in of)
                          _Pick(
                            '${x['value']}',
                            from: sourcesLine([
                              for (final s in x['from'] as List? ?? const [])
                                '$s',
                            ]),
                            onTap: () => _take(uid, field, x['value']),
                          ),
                        TextButton(
                          onPressed: () => _take(uid, field, null),
                          child: Text(
                            'Leave blank',
                            style: TextStyle(color: context.tones.dim),
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _dropped(Object? value) => SizedBox(
    key: const ValueKey('taken'),
    height: 48,
    child: Row(
      children: [
        Icon(
          value == null ? Icons.remove_rounded : Icons.check_rounded,
          size: 18,
          color: value == null ? context.tones.dim : context.success,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            value == null ? 'Stays blank' : '$value',
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: value == null ? context.tones.dim : context.tones.text,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );

  /// Uses [value], or leaves the field blank for good with null: said in
  /// place first, then done, and the row folds away.
  Future<void> _take(String uid, String field, Object? value) async {
    final key = '$uid $field', facts = this.facts!;
    if (_taken.containsKey(key)) return;
    final wait = _still ? Duration.zero : Tokens.motionSong;
    setState(() => _taken[key] = value);
    await Future<void>.delayed(wait);
    // Done also when the page was closed in the meantime.
    final ok = await factsAct(facts, {
      value == null ? 'leave' : 'use': uid,
      'field': field,
      'value': ?value,
    });
    if (!mounted) return;
    // The row keeps saying it while it folds; a failure offers it again.
    if (ok) await Future<void>.delayed(Tokens.motionSong);
    if (mounted) setState(() => _taken.remove(key));
  }
}

// ── now ─────────────────────────────────────────────────────────────────────

/// The switch, how far it is, and the songs being looked up this moment.
class _Now extends StatelessWidget {
  const _Now({required this.facts, required this.view});
  final SongFacts facts;
  final FactsView view;

  @override
  Widget build(BuildContext context) {
    final v = view, review = v.state == 'review';
    TextStyle small([Color? color]) => TextStyle(
      color: color ?? context.tones.dim,
      fontSize: 12.5,
      height: 1.35,
    );
    void act(Map<String, Object?> body) => factsAct(facts, body).ignore();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 12, 12),
      decoration: BoxDecoration(
        color: context.tones.surface,
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
        border: Border.all(color: context.tones.edge),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Fill in missing details',
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 15.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Semantics(
                label: 'Fill in missing details',
                child: AppSwitch(
                  value: v.on,
                  onChanged: v.reached ? (on) => act({'on': on}) : null,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(factsLine(v), style: small()),
          Reveal(
            child:
                facts.who.devices.length > 1 &&
                    (v.on || v.by != null || facts.who.pick != null)
                ? Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: _Who(
                      who: facts.who,
                      onPick: (uid) => act({'who': uid}),
                    ),
                  )
                : null,
          ),
          Reveal(
            child: v.on || !v.reached
                ? null
                : Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      'Switched on, covers, artist pictures, years, genres '
                      'and track numbers you lack are looked up at '
                      'MusicBrainz, Deezer and iTunes, which get the song and '
                      'artist names. Only gaps are filled, only where the '
                      'services agree, and you can undo all of it.',
                      style: small(),
                    ),
                  ),
          ),
          Reveal(
            child: v.on && v.reached && v.songs > 0
                ? Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: factsProgress(context, v.songs - v.waiting, v.songs),
                  )
                : null,
          ),
          _Feed(facts: facts, view: v),
          if (v.on && v.left > 0 && v.leftTo.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(coversLine(v), style: small()),
          ],
          Reveal(
            child: review
                ? Container(
                    width: double.infinity,
                    padding: const EdgeInsets.only(top: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          foundLine(v).isEmpty
                              ? 'Nothing was found for them'
                              : 'Does it look right?',
                          style: TextStyle(
                            color: context.tones.text,
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          'It goes on with the other songs when you say so.',
                          style: small(),
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 8,
                          children: [
                            FilledButton(
                              onPressed: () => act({'go': true}),
                              child: const Text('Keep going'),
                            ),
                            TextButton(
                              onPressed: () => act({'on': false}),
                              child: const Text('Stop'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  )
                : null,
          ),
        ],
      ),
    );
  }
}

/// Which device looks songs up: whichever fits, this phone or another one.
class _Who extends StatelessWidget {
  const _Who({required this.who, required this.onPick});
  final FactsWho who;
  final ValueChanged<String?> onPick;

  @override
  Widget build(BuildContext context) {
    String name(({String uid, String name, bool phone}) d) =>
        d.uid == who.self ? 'This phone' : d.name;
    Widget icon(IconData i) => Icon(i, size: 20, color: context.tones.dim);
    final at = who.devices.where((d) => d.uid == who.pick).firstOrNull;
    return Row(
      children: [
        Text(
          'Looked up by',
          style: TextStyle(color: context.tones.text, fontSize: 14),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Align(
            alignment: Alignment.centerRight,
            // The menu gives no answer for null: '' is whichever fits.
            child: DropdownPill<String>(
              key: const ValueKey('facts-who'),
              label: at == null ? 'Automatic' : name(at),
              value: at?.uid ?? '',
              items: [
                AnchoredMenuItem(
                  value: '',
                  label: 'Automatic',
                  subtitle:
                      'The computer; this phone for new songs while '
                      'the computer is away',
                  leading: icon(Icons.sync_rounded),
                ),
                for (final d in who.devices)
                  AnchoredMenuItem(
                    value: d.uid,
                    label: name(d),
                    subtitle: d.phone
                        ? 'While Mai An is open, not on mobile data'
                        : 'By itself, also while your phone is away',
                    leading: icon(
                      d.phone
                          ? Icons.smartphone_rounded
                          : Icons.computer_rounded,
                    ),
                  ),
              ],
              onChanged: (v) => onPick(v.isEmpty ? null : v),
            ),
          ),
        ),
      ],
    );
  }
}

/// The songs being looked up, with a tick for each service that knows them,
/// over the last ones done. A song keeps its row as it is done, and older
/// ones fold away below.
class _Feed extends StatefulWidget {
  const _Feed({required this.facts, required this.view});
  final SongFacts facts;
  final FactsView view;

  @override
  State<_Feed> createState() => _FeedState();
}

class _FeedState extends State<_Feed> {
  var _rows = RevealRows();

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.facts.live,
    builder: (context, live, _) {
      final v = widget.view;
      final looking = live.looking.take(2).toList().reversed.toList();
      final ids = {for (final l in looking) l.id};
      final lines = [
        ...looking,
        ...live.last.where((l) => !ids.contains(l.id)).take(3),
      ];
      final open = v.on && v.busy && lines.isNotEmpty;
      if (!open) _rows = RevealRows();
      return Reveal(
        child: open
            ? Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: _rows.of([
                    for (final l in lines) _FeedRow(l, key: ValueKey(l.id)),
                  ], changed: () => mounted ? setState(() {}) : null),
                ),
              )
            : v.busy && v.now != null
            // A computer too old to say more.
            ? Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Just checked ${v.now}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.tones.dim, fontSize: 12.5),
                ),
              )
            : null,
      );
    },
  );
}

class _FeedRow extends StatelessWidget {
  const _FeedRow(this.line, {super.key});
  final LookLine line;

  @override
  Widget build(BuildContext context) {
    final l = line, done = l.result.isNotEmpty;
    final still = MediaQuery.disableAnimationsOf(context);
    final (icon, color) = switch (l.result) {
      '' => (Icons.search_rounded, context.tones.dim),
      'found' => (Icons.check_circle_rounded, context.success),
      _ when l.unsure.isNotEmpty => (
        Icons.help_outline_rounded,
        context.warning,
      ),
      'later' => (Icons.cloud_off_rounded, context.tones.dim),
      _ => (Icons.remove_rounded, context.tones.dim),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: AnimatedSwitcher(
              duration: still ? Duration.zero : Tokens.motionBase,
              child: Icon(icon, key: ValueKey(icon), size: 18, color: color),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${l.title} – ${l.artist}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.tones.text, fontSize: 13.5),
                ),
                const SizedBox(height: 2),
                AnimatedSwitcher(
                  duration: still ? Duration.zero : Tokens.motionBase,
                  // One goes before the other comes: two lines of text over
                  // each other can't be read.
                  switchInCurve: const Interval(0.5, 1),
                  switchOutCurve: const Interval(0.5, 1),
                  layoutBuilder: (now, before) => Stack(
                    alignment: Alignment.topLeft,
                    children: [...before, ?now],
                  ),
                  child: done
                      ? Text(
                          lookResult(l),
                          key: const ValueKey('result'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.tones.dim,
                            fontSize: 12.5,
                          ),
                        )
                      : Wrap(
                          key: const ValueKey('steps'),
                          spacing: 12,
                          children: [
                            for (final e in l.steps.entries)
                              _Step(sourceName(e.key), e.value),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// A service and whether it knows the song.
class _Step extends StatelessWidget {
  const _Step(this.name, this.step);
  final String name, step;

  @override
  Widget build(BuildContext context) {
    final (icon, color, says) = switch (step) {
      'found' => (Icons.check_rounded, context.success, 'knows it'),
      'none' => (Icons.remove_rounded, context.tones.dim, 'doesn’t know it'),
      'away' => (Icons.cloud_off_rounded, context.warning, 'didn’t answer'),
      _ => (Icons.more_horiz_rounded, context.tones.dim, 'is being asked'),
    };
    return Semantics(
      label: '$name $says',
      excludeSemantics: true,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AnimatedSwitcher(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : Tokens.motionFast,
            transitionBuilder: (child, t) => ScaleTransition(
              scale: t,
              child: FadeTransition(opacity: t, child: child),
            ),
            child: Icon(icon, key: ValueKey(icon), size: 14, color: color),
          ),
          const SizedBox(width: 3),
          Text(
            name,
            style: TextStyle(
              color: step == 'found' ? context.tones.text : context.tones.dim,
              fontSize: 12.5,
            ),
          ),
        ],
      ),
    );
  }
}

// ── bits ────────────────────────────────────────────────────────────────────

/// A line of the page: a name, what goes with it, and one thing to do.
class _Row extends StatelessWidget {
  const _Row({
    super.key,
    required this.title,
    this.sub = '',
    this.extra = '',
    this.end,
    this.onTap,
    this.tight = false,
  });

  final String title, sub, extra;
  final Widget? end;
  final VoidCallback? onTap;
  final bool tight;

  @override
  Widget build(BuildContext context) {
    Widget line(String text) => Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: context.tones.dim, fontSize: 12.5),
    );
    final body = Padding(
      padding: EdgeInsets.symmetric(vertical: tight ? 0 : 7),
      child: Row(
        children: [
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
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (sub.isNotEmpty) line(sub),
                if (extra.isNotEmpty) line(extra),
              ],
            ),
          ),
          ?end,
        ],
      ),
    );
    if (onTap == null) return body;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(Tokens.radiusControl),
      clipBehavior: Clip.antiAlias,
      child: InkWell(onTap: onTap, child: body),
    );
  }
}

/// One value to use, and who says so.
class _Pick extends StatelessWidget {
  const _Pick(this.value, {required this.from, required this.onTap});
  final String value, from;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    label: 'Use $value, from $from',
    excludeSemantics: true,
    onTap: onTap,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Material(
        color: context.tones.surface2,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(Tokens.radiusControl),
          side: BorderSide(color: context.tones.edge),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.tones.text,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                Text(
                  from,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: context.tones.dim, fontSize: 12),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

/// A new item of a row that runs sideways: the others make room and it fades
/// in. One that isn't [fresh] simply is there.
class _Arrives extends StatelessWidget {
  const _Arrives({
    super.key,
    required this.fresh,
    required this.onThere,
    required this.child,
  });
  final bool fresh;
  final VoidCallback onThere;
  final Widget child;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(begin: fresh ? 0 : 1, end: 1),
    duration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : Tokens.motionSlow,
    curve: Tokens.curveIn,
    onEnd: onThere,
    child: child,
    builder: (context, t, child) => t == 1
        ? child!
        : ClipRect(
            child: Align(
              alignment: Alignment.centerRight,
              widthFactor: t,
              child: Opacity(opacity: t, child: child),
            ),
          ),
  );
}
