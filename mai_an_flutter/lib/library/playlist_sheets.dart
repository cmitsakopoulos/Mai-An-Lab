import 'dart:io';

import 'package:flutter/material.dart';

import '../core/text_fold.dart';
import '../data/library_repository.dart';
import '../ui/anchored_menu.dart';
import '../ui/frost.dart';
import '../ui/slide_choice.dart';
import '../ui/tokens.dart';
import 'smart_playlists.dart';
import 'track_row.dart';

/// The playlist feature's menus and sheets: the "+" menu, a playlist's own
/// menu, the song picker (Add songs, a playlist's first song), the builder of
/// playlists that make themselves and the M3U file picker.

// ── the "+" menu ───────────────────────────────────────────────────────────

enum CreateChoice { plain, fromSong, smart, saveQueue, importM3u }

/// Grows out of [anchor], the button that asks for it.
Future<CreateChoice?> showCreatePlaylistMenu(
  BuildContext anchor, {
  required bool canSaveQueue,
}) => showAnchoredMenu<CreateChoice>(
  anchor,
  width: 230,
  items: [
    _row(CreateChoice.plain, Icons.add_rounded, 'New playlist'),
    _row(CreateChoice.fromSong, Icons.auto_awesome_rounded, 'From a song…'),
    _row(CreateChoice.smart, Icons.autorenew_rounded, 'One that fills itself…'),
    _row(
      CreateChoice.saveQueue,
      Icons.queue_music_rounded,
      'Save the queue',
      on: canSaveQueue,
    ),
    _row(
      CreateChoice.importM3u,
      Icons.file_open_outlined,
      'Import M3U…',
      line: true,
    ),
  ],
);

AnchoredMenuItem<T> _row<T>(
  T value,
  IconData icon,
  String label, {
  bool on = true,
  bool line = false,
  Color? color,
}) => AnchoredMenuItem(
  value: value,
  label: label,
  leading: Icon(icon, size: 20),
  enabled: on,
  dividerBefore: line,
  color: color,
);

// ── a playlist's menu ──────────────────────────────────────────────────────

enum PlaylistDo {
  addSongs,
  select,
  sort,
  size,
  rebuild,
  stopFilling,
  edit,
  duplicate,
  keepOn,
  copyTo,
  share,
  export,
  delete,
}

/// One menu for a playlist, wherever it is asked for: its songs, then what
/// fills it, then the playlist as a whole, then Delete. [onPage]: with what
/// needs its songs in view. What it can't do at all is left out.
Future<PlaylistDo?> showPlaylistMenu(
  BuildContext anchor, {
  required SmartRule? rule,
  required int songs,
  required bool canWrite,
  required bool canShare,
  bool canKeep = false,
  bool onPage = false,
}) {
  final byHand = canWrite && rule?.live != true;
  final groups = [
    [
      if (byHand) ...[
        _row(PlaylistDo.addSongs, Icons.add_rounded, 'Add songs…'),
        if (onPage && songs > 1) ...[
          _row(PlaylistDo.select, Icons.checklist_rounded, 'Select songs'),
          _row(PlaylistDo.sort, Icons.sort_rounded, 'Sort…'),
        ],
      ],
    ],
    [
      if (onPage && canWrite)
        if (rule?.live == true) ...[
          _row(
            PlaylistDo.size,
            Icons.tune_rounded,
            'Length: ${rule!.size} songs…',
          ),
          _row(
            PlaylistDo.stopFilling,
            Icons.lock_open_rounded,
            'Edit it by hand…',
          ),
        ] else if (rule != null)
          _row(PlaylistDo.rebuild, Icons.refresh_rounded, 'Rebuild…'),
    ],
    [
      if (canWrite) ...[
        _row(PlaylistDo.edit, Icons.edit_outlined, 'Name and cover…'),
        _row(PlaylistDo.duplicate, Icons.copy_rounded, 'Duplicate'),
      ],
      if (canShare && canWrite)
        _row(PlaylistDo.share, Icons.group_rounded, 'Share with friends…'),
      _row(
        PlaylistDo.export,
        Icons.ios_share_rounded,
        'Export as M3U',
        on: songs > 0,
      ),
    ],
    [
      if (canKeep && songs > 0) ...[
        _row(PlaylistDo.keepOn, Icons.download_for_offline_rounded, 'Keep on…'),
        _row(PlaylistDo.copyTo, Icons.drive_file_move_outline, 'Copy once to…'),
      ],
    ],
    [
      if (canWrite)
        _row(
          PlaylistDo.delete,
          Icons.delete_outline_rounded,
          'Delete…',
          color: anchor.status(const Color(0xFFFF4444)),
        ),
    ],
  ].where((g) => g.isNotEmpty);
  return showAnchoredMenu<PlaylistDo>(
    anchor,
    width: 230,
    items: [
      for (final (i, g) in groups.indexed)
        for (final (j, x) in g.indexed)
          if (i > 0 && j == 0)
            AnchoredMenuItem(
              value: x.value,
              label: x.label,
              leading: x.leading,
              enabled: x.enabled,
              color: x.color,
              dividerBefore: true,
            )
          else
            x,
    ],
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

/// Build a playlist that makes itself, a step at a time: what fills it (or,
/// from a song, which one), then its size and name with a look at the first
/// songs. [kind] null asks what fills it; a walk asks for its song, unless
/// there is a [seed]. [suggested] (the playing song) is offered as one.
/// Resolves with the name and the rule.
Future<(String, SmartRule)?> showSmartPlaylistSheet(
  BuildContext context, {
  required Future<List<String>> Function() genres,
  required Future<Track?> Function(BuildContext) pickSeed,
  Future<List<Track>> Function(SmartRule)? preview,
  SmartKind? kind,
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
  final SmartKind? kind;
  final Track? seed;
  final Track? suggested;

  @override
  State<_SmartBuilder> createState() => _SmartBuilderState();
}

class _SmartBuilderState extends State<_SmartBuilder> {
  late SmartKind _kind = widget.kind ?? SmartKind.mostPlayed;
  late Track? _seed = widget.seed;
  late int _step = widget.seed != null ? 3 : _first;

  /// What fills it is asked only when it isn't known.
  int get _first => widget.kind == null ? 1 : 2;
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
    final title = switch (_step) {
      1 => 'Fills itself with…',
      2 when _kind == SmartKind.genre => 'Which genre?',
      2 => 'Which song does it start from?',
      _ => _rule.what,
    };
    final back = _step == 3 && _needsSource ? 2 : 1;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                if (_step > _first)
                  IconButton(
                    icon: const Icon(Icons.arrow_back_rounded),
                    tooltip: 'Back',
                    color: context.tones.dim,
                    onPressed: () => _go(back),
                  ),
                Expanded(
                  child: Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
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
      if (k != SmartKind.walk)
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(smartIcon(k), color: accent),
          title: Text(k.label),
          onTap: () => setState(() {
            _kind = k;
            _suggest();
            _step = _needsSource ? 2 : 3;
          }),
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
        'The rest follow by their sound, each from the one before.',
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
    final preview = _previewNow();
    return [
      if (preview != null)
        FutureBuilder<List<Track>>(
          future: preview,
          builder: (context, snap) {
            final list = snap.data;
            if (list == null) {
              return const LinearProgressIndicator(minHeight: 2);
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final t in list)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Text(
                      seedLabel(t),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: context.tones.dim, fontSize: 13),
                    ),
                  ),
                if (list.isNotEmpty)
                  Text('…', style: TextStyle(color: context.tones.dim)),
              ],
            );
          },
        ),
      const SizedBox(height: 18),
      Text('SONGS', style: _label),
      const SizedBox(height: 8),
      SlideChoice<int>(
        options: [for (final n in SmartRule.sizes) SlideOption(n, '$n')],
        value: _size,
        onChanged: (n) => setState(() {
          _size = n;
          _suggest();
        }),
      ),
      if (_kind == SmartKind.walk)
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Stay in its genre'),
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
