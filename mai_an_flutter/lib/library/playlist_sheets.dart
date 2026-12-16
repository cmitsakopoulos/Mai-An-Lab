import 'dart:io';

import 'package:flutter/material.dart';

import '../core/text_fold.dart';
import '../data/library_repository.dart';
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
    leading: Icon(icon, color: enabled ? accent : Tokens.dim),
    title: Text(title),
    subtitle: Text(
      sub,
      style: const TextStyle(color: Tokens.dim, fontSize: 12),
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
                    style: const TextStyle(
                      color: Tokens.text,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  color: Tokens.dim,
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
                fillColor: Tokens.surface2,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(Tokens.radiusControl),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ),
          Expanded(
            child: _shown.isEmpty
                ? const Center(
                    child: Text(
                      'No songs match.',
                      style: TextStyle(color: Tokens.dim),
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

/// Build a smart playlist. [seed] starts a walk from it (the playing song,
/// say); [pickSeed] chooses another. Resolves with the name and the rule.
Future<(String, SmartRule)?> showSmartPlaylistSheet(
  BuildContext context, {
  required Future<List<String>> Function() genres,
  required Future<Track?> Function(BuildContext) pickSeed,
  SmartKind kind = SmartKind.walk,
  Track? seed,
}) => showFrostedSheet<(String, SmartRule)>(
  context: context,
  isScrollControlled: true,
  useSafeArea: true,
  builder: (_) =>
      _SmartBuilder(genres: genres, pickSeed: pickSeed, kind: kind, seed: seed),
);

/// "Title · Artist", as a walk's rule shows its seed.
String seedLabel(Track t) => t.artist.isEmpty || t.artist == 'Unknown'
    ? t.title
    : '${t.title} · ${t.artist}';

class _SmartBuilder extends StatefulWidget {
  const _SmartBuilder({
    required this.genres,
    required this.pickSeed,
    required this.kind,
    this.seed,
  });
  final Future<List<String>> Function() genres;
  final Future<Track?> Function(BuildContext) pickSeed;
  final SmartKind kind;
  final Track? seed;

  @override
  State<_SmartBuilder> createState() => _SmartBuilderState();
}

class _SmartBuilderState extends State<_SmartBuilder> {
  late SmartKind _kind = widget.kind;
  late Track? _seed = widget.seed;
  bool _focused = false;
  int _size = 25;
  String? _genre;
  late final Future<List<String>> _genres = widget.genres();
  final _name = TextEditingController();
  bool _named = false; // typed by hand: stop suggesting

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

  bool get _ready => switch (_kind) {
    SmartKind.walk => _seed != null,
    SmartKind.genre => _genre != null,
    _ => true,
  };

  void _suggest() {
    if (!_named) _name.text = _rule.suggestedName;
  }

  @override
  Widget build(BuildContext context) {
    final accent = CategoryPalette.of(context).playlist;
    final primary = Theme.of(context).colorScheme.primary;
    TextStyle label = const TextStyle(
      color: Tokens.dim,
      fontSize: 12,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.3,
    );
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.auto_awesome_rounded, color: accent, size: 20),
                const SizedBox(width: 8),
                const Expanded(
                  child: Text(
                    'Smart playlist',
                    style: TextStyle(
                      color: Tokens.text,
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close_rounded),
                  color: Tokens.dim,
                  tooltip: 'Close',
                  onPressed: () => Navigator.pop(context),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text('FILL IT WITH', style: label),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final k in SmartKind.values)
                  ChoiceChip(
                    label: Text(k.label),
                    selected: _kind == k,
                    onSelected: (_) => setState(() {
                      _kind = k;
                      _suggest();
                    }),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              _kind.blurb +
                  (_rule.live
                      ? '. Updates itself every time you open it.'
                      : '. Made once; edit it freely afterwards.'),
              style: const TextStyle(color: Tokens.dim, fontSize: 12),
            ),
            const SizedBox(height: 18),
            if (_kind == SmartKind.walk) ...[
              Text('SEED SONG', style: label),
              const SizedBox(height: 6),
              Container(
                decoration: BoxDecoration(
                  border: Border.all(color: Tokens.edge),
                  borderRadius: BorderRadius.circular(Tokens.radiusCard),
                ),
                child: _seed == null
                    ? ListTile(
                        leading: Icon(Icons.search_rounded, color: primary),
                        title: const Text('Choose a song to start from'),
                        onTap: _chooseSeed,
                      )
                    : SizedBox(
                        height: TrackRow.heightOf(context),
                        child: TrackRow(
                          track: _seed!,
                          onTap: _chooseSeed,
                          trailing: TextButton(
                            onPressed: _chooseSeed,
                            child: const Text('Change'),
                          ),
                        ),
                      ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Stay in its genre'),
                subtitle: const Text(
                  'Off: the walk may drift into neighbouring sounds',
                  style: TextStyle(color: Tokens.dim, fontSize: 12),
                ),
                value: _focused,
                onChanged: (v) => setState(() => _focused = v),
              ),
              const SizedBox(height: 8),
            ],
            if (_kind == SmartKind.genre) ...[
              Text('GENRE', style: label),
              const SizedBox(height: 6),
              FutureBuilder<List<String>>(
                future: _genres,
                builder: (context, snap) {
                  final list = snap.data;
                  if (list == null) {
                    return const LinearProgressIndicator();
                  }
                  if (list.isEmpty) {
                    return const Text(
                      'No genres yet. Enrich artist tags in Settings.',
                      style: TextStyle(color: Tokens.dim),
                    );
                  }
                  return DropdownMenu<String>(
                    initialSelection: _genre,
                    expandedInsets: EdgeInsets.zero,
                    hintText: 'Choose a genre',
                    enableFilter: true,
                    requestFocusOnTap: true,
                    menuHeight: 320,
                    dropdownMenuEntries: [
                      for (final g in list)
                        DropdownMenuEntry(value: g, label: g),
                    ],
                    onSelected: (g) => setState(() {
                      _genre = g;
                      _suggest();
                    }),
                  );
                },
              ),
              const SizedBox(height: 18),
            ],
            Text('SONGS', style: label),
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
            const SizedBox(height: 18),
            Text('NAME', style: label),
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
          ],
        ),
      ),
    );
  }

  Future<void> _chooseSeed() async {
    final t = await widget.pickSeed(context);
    if (t == null || !mounted) return;
    setState(() {
      _seed = t;
      _suggest();
    });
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
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Text(
                  'Import M3U',
                  style: TextStyle(
                    color: Tokens.text,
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
                          style: const TextStyle(
                            color: Tokens.dim,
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
