import 'dart:io';

import 'package:flutter/material.dart';

import '../core/text_fold.dart';
import '../data/library_repository.dart';
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/tokens.dart';
import 'smart_playlists.dart';
import 'track_row.dart';

/// The playlist feature's sheets: the "+" menu, the song picker (Add songs,
/// a walk's seed), the smart playlist builder and the M3U file picker.

// ── the "+" menu ───────────────────────────────────────────────────────────

enum CreateChoice { plain, smart, saveQueue, importM3u }

Future<CreateChoice?> showCreatePlaylistSheet(
  BuildContext context, {
  required bool canSaveQueue,
}) {
  final accent = CategoryPalette.of(context).playlist;
  Widget tile(
    BuildContext sheet,
    IconData icon,
    String title,
    String sub,
    CreateChoice c, {
    bool enabled = true,
  }) => ListTile(
    leading: Icon(icon, color: enabled ? accent : context.tones.dim),
    title: Text(title),
    subtitle: Text(
      sub,
      style: TextStyle(color: context.tones.dim, fontSize: 12),
    ),
    enabled: enabled,
    onTap: () => Navigator.pop(sheet, c),
  );
  return showFrostedSheet<CreateChoice>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            tile(
              sheet,
              Icons.add_rounded,
              'New playlist',
              'Start empty and add songs',
              CreateChoice.plain,
            ),
            tile(
              sheet,
              Icons.auto_awesome_rounded,
              'Smart playlist',
              'Seed walk, most played, recently added…',
              CreateChoice.smart,
            ),
            tile(
              sheet,
              Icons.queue_music_rounded,
              'Save queue as playlist',
              canSaveQueue
                  ? 'The playing song and everything after it'
                  : 'Nothing is queued',
              CreateChoice.saveQueue,
              enabled: canSaveQueue,
            ),
            tile(
              sheet,
              Icons.file_open_outlined,
              'Import M3U',
              'From your Downloads folder',
              CreateChoice.importM3u,
            ),
          ],
        ),
      ),
    ),
  );
}

// ── the song picker ────────────────────────────────────────────────────────

/// Pick songs from [tracks]. [multi]: tick several and confirm (Add songs);
/// otherwise a tap picks one (a walk's seed). [already] are shown as in the
/// playlist and can't be ticked. Null when dismissed.
Future<List<Track>?> showTrackPicker(
  BuildContext context, {
  required List<Track> tracks,
  required String title,
  bool multi = true,
  Set<String> already = const {},
  String confirmVerb = 'Add',
}) => showFrostedSheet<List<Track>>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _TrackPicker(
    tracks: tracks,
    title: title,
    multi: multi,
    already: already,
    confirmVerb: confirmVerb,
  ),
);

class _TrackPicker extends StatefulWidget {
  const _TrackPicker({
    required this.tracks,
    required this.title,
    required this.multi,
    required this.already,
    required this.confirmVerb,
  });
  final List<Track> tracks;
  final String title;
  final bool multi;
  final Set<String> already;
  final String confirmVerb;

  @override
  State<_TrackPicker> createState() => _TrackPickerState();
}

class _TrackPickerState extends State<_TrackPicker> {
  late final List<(Track, String)> _all = [
    for (final t in widget.tracks)
      (t, fold('${t.title} ${t.artist} ${t.album}')),
  ];
  late List<Track> _shown = widget.tracks;
  // Ticked, in the order ticked (that's the order they're added in).
  final _picked = <String, Track>{};
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  void _filter(String q) {
    final words = fold(q).split(' ').where((w) => w.isNotEmpty).toList();
    setState(() {
      _shown = words.isEmpty
          ? widget.tracks
          : [
              for (final (t, key) in _all)
                if (words.every(key.contains)) t,
            ];
    });
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    final n = _picked.length;
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.9,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    widget.title,
                    style: TextStyle(
                      color: context.tones.text,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  color: context.tones.dim,
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: TextField(
              controller: _query,
              autofocus: !widget.multi,
              onChanged: _filter,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: 'Search your library',
                prefixIcon: const Icon(Icons.search_rounded, size: 20),
                isDense: true,
                filled: true,
                fillColor: context.tones.surface2,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(Tokens.radiusControl),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(
            child: _shown.isEmpty
                ? Center(
                    child: Text(
                      'No songs match.',
                      style: TextStyle(color: context.tones.dim),
                    ),
                  )
                : ListView.builder(
                    itemExtent: TrackRow.heightOf(context),
                    itemCount: _shown.length,
                    itemBuilder: (context, i) {
                      final t = _shown[i];
                      final there = widget.already.contains(t.path);
                      if (!widget.multi) {
                        return TrackRow(
                          track: t,
                          onTap: () => Navigator.pop(context, [t]),
                        );
                      }
                      return Opacity(
                        opacity: there ? 0.45 : 1,
                        child: TrackRow(
                          track: t,
                          selected: there || _picked.containsKey(t.path),
                          onTap: there
                              ? null
                              : () => setState(() {
                                  if (_picked.remove(t.path) == null) {
                                    _picked[t.path] = t;
                                  }
                                }),
                        ),
                      );
                    },
                  ),
          ),
          if (widget.multi)
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                child: SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      backgroundColor: accent,
                      foregroundColor: Tokens.onAccent(accent),
                    ),
                    icon: const Icon(Icons.add_rounded),
                    label: Text(
                      n == 0
                          ? 'Tick songs to ${widget.confirmVerb.toLowerCase()}'
                          : '${widget.confirmVerb} $n ${n == 1 ? 'song' : 'songs'}',
                    ),
                    onPressed: n == 0
                        ? null
                        : () => Navigator.pop(context, _picked.values.toList()),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

// ── the smart playlist builder ─────────────────────────────────────────────

/// Build a smart playlist, a step at a time: what fills it, where it starts
/// (a walk's song or a genre; the others skip this), then the details with
/// a look at the first songs. [seed] (a song's menu) starts on the details
/// of a walk from it; [suggested] (the playing song) is offered as a seed.
/// Resolves with the name and the rule.
Future<(String, SmartRule)?> showSmartPlaylistSheet(
  BuildContext context, {
  required Future<List<String>> Function() genres,
  required Future<Track?> Function(BuildContext) pickSeed,
  Future<List<Track>> Function(SmartRule)? preview,
  SmartKind kind = SmartKind.walk,
  Track? seed,
  Track? suggested,
}) => showFrostedSheet<(String, SmartRule)>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) => _SmartBuilder(
    genres: genres,
    pickSeed: pickSeed,
    preview: preview,
    kind: kind,
    seed: seed,
    suggested: suggested,
  ),
);

/// "Title · Artist", as a walk's rule shows its seed.
String seedLabel(Track t) => t.artist.isEmpty || t.artist == 'Unknown'
    ? t.title
    : '${t.title} · ${t.artist}';

IconData smartIcon(SmartKind k) => switch (k) {
  SmartKind.walk => Icons.auto_awesome_rounded,
  SmartKind.mostPlayed => Icons.repeat_rounded,
  SmartKind.recentlyAdded => Icons.new_releases_outlined,
  SmartKind.recentlyPlayed => Icons.history_rounded,
  SmartKind.neverPlayed => Icons.hearing_disabled_outlined,
  SmartKind.genre => Icons.category_outlined,
};

class _SmartBuilder extends StatefulWidget {
  const _SmartBuilder({
    required this.genres,
    required this.pickSeed,
    required this.kind,
    this.preview,
    this.seed,
    this.suggested,
  });
  final Future<List<String>> Function() genres;
  final Future<Track?> Function(BuildContext) pickSeed;
  final Future<List<Track>> Function(SmartRule)? preview;
  final SmartKind kind;
  final Track? seed;
  final Track? suggested;

  @override
  State<_SmartBuilder> createState() => _SmartBuilderState();
}

class _SmartBuilderState extends State<_SmartBuilder> {
  late SmartKind _kind = widget.kind;
  late Track? _seed = widget.seed;
  late int _step = widget.seed != null ? 3 : 1;
  bool _focused = false;
  int _size = 25;
  String? _genre;
  late final Future<List<String>> _genres = widget.genres();
  final _name = TextEditingController();
  bool _named = false; // typed by hand: stop suggesting
  Future<List<Track>>? _preview;
  String _previewKey = '';

  @override
  void initState() {
    super.initState();
    _suggest();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  SmartRule get _rule => SmartRule(
    kind: _kind,
    size: _size,
    seed: _kind == SmartKind.walk ? _seed?.path : null,
    seedLabel: _kind == SmartKind.walk && _seed != null
        ? seedLabel(_seed!)
        : null,
    focused: _kind == SmartKind.walk && _focused,
    genre: _kind == SmartKind.genre ? _genre : null,
  );

  bool get _needsSource => _kind == SmartKind.walk || _kind == SmartKind.genre;

  bool get _ready => switch (_kind) {
    SmartKind.walk => _seed != null,
    SmartKind.genre => _genre != null,
    _ => true,
  };

  int get _total => _needsSource ? 3 : 2;

  void _suggest() {
    if (!_named) _name.text = _rule.suggestedName;
  }

  void _go(int step) => setState(() => _step = step);

  /// The first songs of the rule as it stands, fetched again when it changes.
  Future<List<Track>>? _previewNow() {
    final f = widget.preview;
    if (f == null || !_ready) return null;
    final r = _rule;
    final key = r.copyWith(size: 5).encode();
    if (key != _previewKey) {
      _previewKey = key;
      _preview = f(r.copyWith(size: 5)).catchError((Object _) => <Track>[]);
    }
    return _preview;
  }

  TextStyle get _label => TextStyle(
    color: context.tones.dim,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 0.3,
  );

  @override
  Widget build(BuildContext context) {
    final accent = CategoryPalette.of(context).playlist;
    final at = _step == 1 ? 1 : (_step == 2 ? 2 : _total);
    final question = switch (_step) {
      1 => 'What fills it?',
      2 =>
        _kind == SmartKind.genre
            ? 'Which genre?'
            : 'Which song does it start from?',
      _ => 'The details',
    };
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (_step > 1)
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    tooltip: 'Back',
                    color: context.tones.dim,
                    onPressed: () => _go(_step == 3 && _needsSource ? 2 : 1),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: Icon(
                      Icons.auto_awesome_rounded,
                      color: accent,
                      size: 20,
                    ),
                  ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Smart playlist',
                        style: TextStyle(
                          color: context.tones.text,
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        'Step $at of $_total · $question',
                        style: TextStyle(
                          color: context.tones.dim,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  color: context.tones.dim,
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const SizedBox(height: 14),
            ...switch (_step) {
              1 => _kindStep(accent),
              2 => _kind == SmartKind.genre ? _genreStep() : _seedStep(),
              _ => _detailsStep(),
            },
          ],
        ),
      ),
    );
  }

  List<Widget> _kindStep(Color accent) => [
    for (final k in SmartKind.values)
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: _kind == k && _step > 1
              ? accent.withValues(alpha: 0.12)
              : context.tones.surface2,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(Tokens.radiusCard),
            side: BorderSide(color: context.tones.edge),
          ),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            leading: Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: accent.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(smartIcon(k), color: accent, size: 20),
            ),
            title: Text(
              k.label,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            subtitle: Text(
              k == SmartKind.walk
                  ? '${k.blurb}. Made once; yours to edit.'
                  : '${k.blurb}. Updates itself.',
              style: TextStyle(color: context.tones.dim, fontSize: 12),
            ),
            trailing: Icon(
              Icons.chevron_right_rounded,
              color: context.tones.dim,
            ),
            onTap: () => setState(() {
              _kind = k;
              _suggest();
              _step = _needsSource ? 2 : 3;
            }),
          ),
        ),
      ),
  ];

  List<Widget> _seedStep() {
    final primary = Theme.of(context).colorScheme.primary;
    final now = widget.suggested;
    Widget song(Track t, String? tag) => Container(
      margin: const EdgeInsets.only(bottom: 8),
      decoration: BoxDecoration(
        border: Border.all(
          color: _seed?.path == t.path ? primary : context.tones.edge,
        ),
        borderRadius: BorderRadius.circular(Tokens.radiusCard),
      ),
      child: SizedBox(
        height: TrackRow.heightOf(context),
        child: TrackRow(
          track: t,
          onTap: () => _pickedSeed(t),
          trailing: tag == null
              ? null
              : Text(tag, style: TextStyle(color: primary, fontSize: 12)),
        ),
      ),
    );
    return [
      Text(
        'The walk starts here and flows on, song by song, to what sounds '
        'closest.',
        style: TextStyle(color: context.tones.dim, fontSize: 12),
      ),
      const SizedBox(height: 12),
      if (_seed != null && _seed!.path != now?.path) song(_seed!, 'Chosen'),
      if (now != null) song(now, 'Playing now'),
      Container(
        decoration: BoxDecoration(
          border: Border.all(color: context.tones.edge),
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
        ),
        child: ListTile(
          leading: Icon(Icons.search_rounded, color: primary),
          title: Text(
            now == null && _seed == null
                ? 'Choose a song to start from'
                : 'Another song…',
          ),
          onTap: () async {
            final t = await widget.pickSeed(context);
            if (t != null && mounted) _pickedSeed(t);
          },
        ),
      ),
    ];
  }

  void _pickedSeed(Track t) => setState(() {
    _seed = t;
    _suggest();
    _step = 3;
  });

  List<Widget> _genreStep() => [
    Text(
      'The newest songs of the genre you pick.',
      style: TextStyle(color: context.tones.dim, fontSize: 12),
    ),
    const SizedBox(height: 12),
    FutureBuilder<List<String>>(
      future: _genres,
      builder: (context, snap) {
        final list = snap.data;
        if (list == null) return const LinearProgressIndicator();
        if (list.isEmpty) {
          return Text(
            'No genres yet. Enrich artist tags in Settings.',
            style: TextStyle(color: context.tones.dim),
          );
        }
        final chosen = _genre;
        // The menu grows out of the row, so it needs the row's context.
        return Builder(
          builder: (row) => Material(
            color: context.tones.surface2,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(Tokens.radiusCard),
              side: BorderSide(color: context.tones.edge),
            ),
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              leading: Icon(
                CategoryIcons.genre,
                color: CategoryPalette.of(context).genre,
              ),
              title: Text(
                chosen ?? 'Choose a genre',
                style: TextStyle(
                  color: chosen == null
                      ? context.tones.dim
                      : context.tones.text,
                ),
              ),
              trailing: Icon(
                Icons.expand_more_rounded,
                color: context.tones.dim,
              ),
              onTap: () async {
                final g = await showAnchoredMenu<String>(
                  row,
                  selected: chosen,
                  width: row.size!.width,
                  filterHint: 'Find a genre',
                  items: [
                    for (final g in list) AnchoredMenuItem(value: g, label: g),
                  ],
                );
                if (g == null || !mounted) return;
                setState(() {
                  _genre = g;
                  _suggest();
                  _step = 3;
                });
              },
            ),
          ),
        );
      },
    ),
  ];

  List<Widget> _detailsStep() {
    final primary = Theme.of(context).colorScheme.primary;
    final r = _rule;
    final summary = switch (_kind) {
      SmartKind.walk =>
        '$_size songs flowing on from ${r.seedLabel ?? 'a song'}'
            '${_focused ? ', staying in its genre' : ''}. Made once: edit '
            'it freely, and add more from its page.',
      SmartKind.genre => 'The newest $_size songs of $_genre. Updates itself.',
      _ => '${_kind.label}: $_size songs. Updates itself.',
    };
    final preview = _previewNow();
    return [
      Container(
        width: double.infinity,
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: context.tones.surface2,
          border: Border.all(color: context.tones.edge),
          borderRadius: BorderRadius.circular(Tokens.radiusCard),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              summary,
              style: TextStyle(color: context.tones.text, fontSize: 13),
            ),
            if (preview != null)
              FutureBuilder<List<Track>>(
                future: preview,
                builder: (context, snap) {
                  final list = snap.data;
                  if (list == null) {
                    return const Padding(
                      padding: EdgeInsets.only(top: 10),
                      child: LinearProgressIndicator(minHeight: 2),
                    );
                  }
                  if (list.isEmpty) return const SizedBox.shrink();
                  return Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('STARTS WITH', style: _label),
                        const SizedBox(height: 4),
                        for (final (i, t) in list.indexed)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: 2),
                            child: Text(
                              '${i + 1}. ${seedLabel(t)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.tones.dim,
                                fontSize: 12,
                              ),
                            ),
                          ),
                      ],
                    ),
                  );
                },
              ),
          ],
        ),
      ),
      const SizedBox(height: 18),
      Text('SONGS', style: _label),
      const SizedBox(height: 8),
      SegmentedButton<int>(
        segments: [
          for (final n in SmartRule.sizes)
            ButtonSegment(value: n, label: Text('$n')),
        ],
        selected: {_size},
        showSelectedIcon: false,
        onSelectionChanged: (s) => setState(() {
          _size = s.first;
          _suggest();
        }),
      ),
      if (_kind == SmartKind.walk)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Stay in its genre'),
          subtitle: Text(
            'Off: the walk may drift into neighbouring sounds',
            style: TextStyle(color: context.tones.dim, fontSize: 12),
          ),
          value: _focused,
          onChanged: (v) => setState(() => _focused = v),
        )
      else
        const SizedBox(height: 18),
      Text('NAME', style: _label),
      const SizedBox(height: 6),
      TextField(
        controller: _name,
        onChanged: (_) => setState(() => _named = true),
        decoration: InputDecoration(
          isDense: true,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(Tokens.radiusControl),
          ),
        ),
      ),
      const SizedBox(height: 20),
      SizedBox(
        width: double.infinity,
        height: 48,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: primary,
            foregroundColor: Tokens.onAccent(primary),
          ),
          icon: const Icon(Icons.auto_awesome_rounded),
          label: const Text('Create'),
          onPressed: !_ready || _name.text.trim().isEmpty
              ? null
              : () => Navigator.pop(context, (_name.text.trim(), _rule)),
        ),
      ),
    ];
  }
}

// ── the M3U file picker ────────────────────────────────────────────────────

Future<File?> showM3uPicker(BuildContext context, List<File> files) =>
    showFrostedSheet<File>(
      context: context,
      showDragHandle: true,
      builder: (sheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Import M3U',
                  style: TextStyle(
                    color: sheet.tones.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.5,
                ),
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final f in files)
                      ListTile(
                        leading: const Icon(Icons.description_outlined),
                        title: Text(f.uri.pathSegments.last),
                        subtitle: Text(
                          f.parent.path,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: sheet.tones.dim,
                            fontSize: 11,
                          ),
                        ),
                        onTap: () => Navigator.pop(sheet, f),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
