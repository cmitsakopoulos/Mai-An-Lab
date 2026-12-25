import 'package:flutter/material.dart';

import '../core/py_text.dart';
import '../ui/tokens.dart';
import 'workbench_controller.dart';
import '../ui/frost.dart';

/// Editing artists by hand: the editor of one and the genre picker for many,
/// in sheets opened from Settings → Metadata (metadata_page.dart).

const kCountryColor = Color(0xFFBF5AF2);
Color _accent(BuildContext c) => Theme.of(c).colorScheme.primary;

// ── shared bits ─────────────────────────────────────────────────────────────

InputDecoration _inputDecoration(BuildContext context, String hint) =>
    InputDecoration(
      hintText: hint,
      hintStyle: TextStyle(color: context.tones.dim, fontSize: 13),
      prefixIcon: Icon(
        Icons.search_rounded,
        size: 20,
        color: context.tones.dim,
      ),
      isDense: true,
      filled: true,
      fillColor: context.tones.surface2,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: context.tones.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(10),
        borderSide: BorderSide(color: _accent(context)),
      ),
    );

/// `_filled_btn`.
class WbFilledButton extends StatelessWidget {
  const WbFilledButton(
    this.text, {
    super.key,
    required this.onTap,
    this.icon,
    this.color,
    this.disabled = false,
  });

  final String text;
  final VoidCallback onTap;
  final IconData? icon;
  final Color? color;
  final bool disabled;

  @override
  Widget build(BuildContext context) {
    final bg = color ?? _accent(context);
    return Material(
      color: disabled ? bg.withValues(alpha: 0.4) : bg,
      borderRadius: BorderRadius.circular(Tokens.radiusPill),
      child: InkWell(
        borderRadius: BorderRadius.circular(Tokens.radiusPill),
        onTap: disabled ? null : onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 16, color: context.tones.bg),
                const SizedBox(width: 7),
              ],
              Flexible(
                child: Text(
                  text,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.tones.bg,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// `_ghost_btn`.
class WbGhostButton extends StatelessWidget {
  const WbGhostButton(
    this.text, {
    super.key,
    required this.onTap,
    this.icon,
    this.color,
  });

  final String text;
  final VoidCallback onTap;
  final IconData? icon;
  final Color? color;

  @override
  Widget build(BuildContext context) => Material(
    color: Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: context.tones.border),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(10),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[
              Icon(icon, size: 15, color: color ?? context.tones.dim),
              const SizedBox(width: 7),
            ],
            Flexible(
              child: Text(
                text,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color ?? context.tones.dim,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

/// A chip: filled when [on] (with ✕), outlined otherwise.
class WbChip extends StatelessWidget {
  const WbChip(
    this.label, {
    super.key,
    required this.on,
    required this.color,
    required this.onTap,
    this.prefix = '',
  });

  final String label, prefix;
  final bool on;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: on ? color : Colors.transparent,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(Tokens.radiusPill),
      side: BorderSide(color: on ? color : context.tones.tintEdge(color)),
    ),
    child: InkWell(
      borderRadius: BorderRadius.circular(Tokens.radiusPill),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        child: Text(
          '$prefix$label${on ? '  ✕' : ''}',
          style: TextStyle(
            color: on ? context.tones.bg : color,
            fontSize: 12,
            fontWeight: on ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    ),
  );
}

Widget _section(String label, IconData icon, Color accent, Widget content) =>
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(icon, size: 13, color: accent),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                color: accent,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        content,
      ],
    );

Widget _sheetHandle(BuildContext context) => Center(
  child: Container(
    width: 36,
    height: 5,
    margin: const EdgeInsets.only(top: 10, bottom: 6),
    decoration: BoxDecoration(
      color: context.tones.surfaceElevated,
      borderRadius: BorderRadius.circular(3),
    ),
  ),
);

// ── genre picker ────────────────────────────────────────────────────────────

/// `_open_genre_picker`: genres for one or many artists from the library's
/// whole vocabulary (or new ones), REPLACING or ADDED, plus an optional
/// country.
Future<void> showGenrePicker(
  BuildContext context,
  WorkbenchController c,
  List<String> names,
) {
  return showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(Tokens.radiusSheet),
      ),
    ),
    builder: (_) => _GenrePicker(c: c, names: names),
  );
}

class _GenrePicker extends StatefulWidget {
  const _GenrePicker({required this.c, required this.names});
  final WorkbenchController c;
  final List<String> names;

  @override
  State<_GenrePicker> createState() => _GenrePickerState();
}

class _GenrePickerState extends State<_GenrePicker> {
  WorkbenchController get c => widget.c;
  late final List<String> prefill;
  late final List<String> chosen;
  late final Map<String, int> counts;
  String mode = 'replace';
  String country = '';
  final field = TextEditingController();

  @override
  void initState() {
    super.initState();
    final rows = {for (final g in c.everyone) g['artist_name']: g};
    final sets = [
      for (final n in widget.names)
        {for (final x in genreNames(rows[n]?['genres'])) pyLower(x)},
    ];
    final common = sets.isEmpty
        ? <String>{}
        : sets.reduce((a, b) => a.intersection(b));
    prefill = common.toList()..sort(pyStrCompare);
    chosen = List.of(prefill);
    counts = {
      for (final v in c.vocab)
        pyLower('${v['name']}'): (v['artists'] as int?) ?? 0,
    };
  }

  @override
  void dispose() {
    field.dispose();
    super.dispose();
  }

  List<String> get shown => mode == 'replace'
      ? chosen
      : [
          for (final t in chosen)
            if (!prefill.contains(t)) t,
        ];

  void toggle(String t0) {
    final t = pyLower(pyStrip(t0));
    if (t.isEmpty) return;
    setState(() => chosen.contains(t) ? chosen.remove(t) : chosen.add(t));
  }

  void submit(String value) {
    final needle = pyLower(pyStrip(value));
    final hits = needle.isEmpty ? const <String>[] : _hits(needle);
    final parts = hits.isNotEmpty ? [hits.first] : needle.split(',');
    setState(() {
      for (final p0 in parts) {
        final p = pyLower(pyStrip(p0));
        if (p.isNotEmpty && !chosen.contains(p)) chosen.add(p);
      }
      field.clear();
    });
  }

  /// Whole-word and prefix matches first: 'rap' wants 'rap' and 'greek rap'
  /// before 'trap'.
  List<String> _hits(String needle) {
    final hits = [
      for (final v in c.vocab)
        if (pyLower('${v['name']}').contains(needle)) pyLower('${v['name']}'),
    ];
    int b(bool x) => x ? 1 : 0;
    final idx = [for (var i = 0; i < hits.length; i++) i]
      ..sort((x, y) {
        final a = hits[x], z = hits[y];
        final ka = [
          b(a != needle),
          b(!a.startsWith(needle)),
          b(!a.split(' ').any((w) => w.startsWith(needle))),
          -(counts[a] ?? 0),
        ];
        final kz = [
          b(z != needle),
          b(!z.startsWith(needle)),
          b(!z.split(' ').any((w) => w.startsWith(needle))),
          -(counts[z] ?? 0),
        ];
        for (var k = 0; k < 4; k++) {
          final cmp = ka[k].compareTo(kz[k]);
          if (cmp != 0) return cmp;
        }
        return x.compareTo(y);
      });
    return [for (final i in idx) hits[i]];
  }

  Widget _genreRow(String t, {bool create = false}) {
    final accent = _accent(context);
    final on = shown.contains(t);
    final n = counts[t] ?? 0;
    return InkWell(
      onTap: () {
        if (create) field.clear();
        toggle(t);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: context.tones.borderSubtle)),
        ),
        child: Row(
          children: [
            Icon(
              create
                  ? Icons.add_rounded
                  : on
                  ? Icons.check_circle_rounded
                  : Icons.circle_outlined,
              size: 18,
              color: create
                  ? context.success
                  : on
                  ? accent
                  : context.tones.dim,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                create ? 'Create “$t”' : t,
                style: TextStyle(
                  color: create ? context.success : context.tones.text,
                  fontSize: 13.5,
                  fontWeight: on ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ),
            if (n > 0 && !create)
              Text(
                '$n',
                style: TextStyle(
                  color: context.tones.textTertiary,
                  fontSize: 12,
                  fontFeatures: [FontFeature.tabularFigures()],
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String label) => Padding(
    padding: const EdgeInsets.only(left: 4, top: 12, bottom: 4),
    child: Text(
      label,
      style: TextStyle(
        color: context.tones.textTertiary,
        fontSize: 12,
        fontWeight: FontWeight.w800,
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final accent = _accent(context);
    final needle = pyLower(pyStrip(field.text));
    final items = <Widget>[];
    if (needle.isNotEmpty) {
      items.addAll([for (final t in _hits(needle)) _genreRow(t)]);
      if (!counts.containsKey(needle)) {
        items.add(_genreRow(needle, create: true));
      }
    } else {
      final recent = c.recentGenres();
      if (recent.isNotEmpty) {
        items.add(_sectionLabel('Used lately'));
        items.addAll([for (final t in recent) _genreRow(t)]);
      }
      items.add(_sectionLabel('All genres in your library'));
      items.addAll([
        for (final v in c.vocab) _genreRow(pyLower('${v['name']}')),
      ]);
    }
    final hint = shown.isEmpty ? '' : c.genreHint(shown);
    final k = widget.names.length;
    final who = k == 1 ? widget.names.first : '$k artists';
    final label = mode == 'replace' ? 'Replace genres for $who' : 'Add to $who';
    final ok = mode == 'replace' || shown.isNotEmpty || country.isNotEmpty;
    final title = k == 1 ? widget.names.first : 'Genres for $k artists';
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.88,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sheetHandle(context),
            Padding(
              padding: const EdgeInsets.only(left: 16, right: 8),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    color: context.tones.dim,
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: TextField(
                controller: field,
                autofocus: true,
                style: TextStyle(color: context.tones.text, fontSize: 14),
                decoration: _inputDecoration(
                  context,
                  'Search or create a genre…',
                ),
                onChanged: (_) => setState(() {}),
                onSubmitted: submit,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: const [
                      ButtonSegment(
                        value: 'replace',
                        label: Text(
                          'Replace their genres',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                      ButtonSegment(
                        value: 'add',
                        label: Text(
                          'Add to them',
                          style: TextStyle(fontSize: 12),
                        ),
                      ),
                    ],
                    selected: {mode},
                    onSelectionChanged: (s) => setState(() => mode = s.first),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: shown.isEmpty
                        ? [
                            Text(
                              mode == 'add'
                                  ? 'Nothing picked yet.'
                                  : 'No genres. Pick below or type one.',
                              style: TextStyle(
                                color: context.tones.textTertiary,
                                fontSize: 12,
                              ),
                            ),
                          ]
                        : [
                            for (final t in shown)
                              WbChip(
                                t,
                                on: true,
                                color: accent,
                                onTap: () => toggle(t),
                              ),
                          ],
                  ),
                  if (hint.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      hint,
                      style: TextStyle(color: context.warning, fontSize: 12),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: items,
              ),
            ),
            Divider(color: context.tones.borderSubtle, height: 1),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Country (stays as it is if you tap none)',
                    style: TextStyle(
                      color: context.tones.textTertiary,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final cc in c.countries.take(8))
                        WbChip(
                          '${cc['code']}',
                          on: country == cc['code'],
                          color: context.decor(kCountryColor),
                          onTap: () => setState(
                            () => country = country == cc['code']
                                ? ''
                                : '${cc['code']}',
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerRight,
                    child: WbFilledButton(
                      label,
                      icon: Icons.check_rounded,
                      disabled: !ok,
                      onTap: () {
                        final tags = List.of(shown);
                        final cc = country.isEmpty ? null : country;
                        final replace = mode == 'replace';
                        Navigator.of(context).pop();
                        c
                            .saveGenres(
                              widget.names,
                              tags,
                              replace: replace,
                              country: cc,
                            )
                            .ignore();
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ── artist editor ───────────────────────────────────────────────────────────

/// `_open_editor`: one artist's genres, country, review answers and
/// aliases, in a sheet.
Future<void> showArtistEditor(
  BuildContext context,
  WorkbenchController c,
  Map<String, Object?> item,
) {
  return showFrostedSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(
        top: Radius.circular(Tokens.radiusSheet),
      ),
    ),
    builder: (_) => _ArtistEditor(c: c, item: item),
  );
}

class _ArtistEditor extends StatefulWidget {
  const _ArtistEditor({required this.c, required this.item});
  final WorkbenchController c;
  final Map<String, Object?> item;

  @override
  State<_ArtistEditor> createState() => _ArtistEditorState();
}

class _ArtistEditorState extends State<_ArtistEditor> {
  WorkbenchController get c => widget.c;
  late final String name = widget.item['artist_name']! as String;
  late final Set<String> genres = {
    for (final g in genreNames(widget.item['genres'])) pyLower(g),
  };
  late final List<String> files = [
    for (final f in (widget.item['source_genres'] as List?) ?? const []) '$f',
  ];
  late String country = ((widget.item['country'] as String?) ?? '')
      .toUpperCase();
  late final List<Map<String, Object?>> review = [
    ...(widget.item['review'] as List?)?.cast<Map<String, Object?>>() ??
        c.reviewByName[name] ??
        const [],
  ];
  final custom = TextEditingController();

  final dupKeep = <String, String>{};
  final evidence = <String, List<String>>{};
  List<String> aliases = const [];

  @override
  void initState() {
    super.initState();
    for (final r in review) {
      if (r['kind'] == 'dup') {
        dupKeep[r['alias']! as String] = r['canonical']! as String;
      }
    }
    _load();
  }

  Future<void> _load() async {
    for (final r in review) {
      if (r['kind'] == 'dup') {
        for (final a in [r['alias']! as String, r['canonical']! as String]) {
          evidence[a] = await c.albumTitles(a);
        }
      }
    }
    try {
      aliases = await c.aliasesOf(name);
    } catch (_) {}
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    custom.dispose();
    super.dispose();
  }

  void _addCustom(String v0) {
    final v = pyLower(pyStrip(v0));
    setState(() {
      for (final part in v.split(',')) {
        final p = pyStrip(part);
        if (p.isNotEmpty) genres.add(p);
      }
      custom.clear();
    });
  }

  Future<void> _answer(Map<String, Object?> r) async {
    final cc = ((widget.item['country'] as String?) ?? '').toUpperCase();
    await c.answerReview(name, r, cc);
    if (mounted) setState(() => review.remove(r));
  }

  void _closeThen(Future<void> Function() action) {
    Navigator.of(context).pop();
    action().ignore();
  }

  void _save() {
    final pending = pyLower(pyStrip(custom.text));
    for (final part in pending.split(',')) {
      final p = pyStrip(part);
      if (p.isNotEmpty) genres.add(p);
    }
    final list = genres.toList()..sort(pyStrCompare);
    final cc = country;
    _closeThen(() => c.saveArtist(name, list, cc));
  }

  // ── sections ──

  Widget _genres(BuildContext context) {
    final accent = _accent(context);
    final needle = pyLower(pyStrip(custom.text));
    final fileSet = {for (final f in files) pyLower(f)};
    final pool = needle.isNotEmpty
        ? [
            for (final v in c.vocab)
              if (pyLower('${v['name']}').contains(needle)) v,
          ]
        : c.vocab.take(12).toList();
    final sorted = genres.toList()..sort(pyStrCompare);
    final hint = c.genreHint(sorted);
    return _section(
      'Genres',
      Icons.label_rounded,
      accent,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final t in sorted)
                WbChip(
                  t,
                  on: true,
                  color: accent,
                  onTap: () => setState(() => genres.remove(t)),
                ),
              for (final t in files)
                if (!genres.contains(pyLower(t)))
                  WbChip(
                    t,
                    on: false,
                    prefix: '+ ',
                    color: context.success,
                    onTap: () => setState(() => genres.add(pyLower(t))),
                  ),
              for (final v in pool)
                if (!genres.contains(pyLower('${v['name']}')) &&
                    !fileSet.contains(pyLower('${v['name']}')))
                  WbChip(
                    '${v['name']}',
                    on: false,
                    prefix: '+ ',
                    color: context.tones.dim,
                    onTap: () =>
                        setState(() => genres.add(pyLower('${v['name']}'))),
                  ),
            ],
          ),
          if (hint.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(hint, style: TextStyle(color: context.warning, fontSize: 12)),
          ],
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: SizedBox(
              width: 220,
              child: TextField(
                controller: custom,
                style: TextStyle(color: context.tones.text, fontSize: 12),
                decoration: _inputDecoration(context, 'Find or add a genre…'),
                onChanged: (_) => setState(() {}),
                onSubmitted: _addCustom,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _country() {
    final codes = [for (final cc in c.countries.take(8)) '${cc['code']}'];
    if (country.isNotEmpty && !codes.contains(country)) {
      codes.insert(0, country);
    }
    return _section(
      'Country',
      Icons.public_rounded,
      context.decor(kCountryColor),
      Wrap(
        spacing: 6,
        runSpacing: 6,
        children: [
          for (final code in codes)
            WbChip(
              code,
              on: country == code,
              color: context.decor(kCountryColor),
              onTap: () =>
                  setState(() => country = country == code ? '' : code),
            ),
          PopupMenuButton<String>(
            tooltip: 'Another country',
            color: context.tones.surface2,
            onSelected: (code) => setState(() => country = code),
            itemBuilder: (_) => [
              for (final e
                  in kCountryNames.entries.toList()
                    ..sort((a, b) => a.value.compareTo(b.value)))
                if (!codes.contains(e.key))
                  PopupMenuItem(value: e.key, child: Text(e.value)),
            ],
            child: IgnorePointer(
              child: WbChip(
                'Other…',
                on: false,
                color: context.tones.dim,
                onTap: () {},
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _evidenceLine(String artist, Object? n) {
    final albums = evidence[artist];
    final count = (n as num?)?.toInt() ?? 0;
    return Text(
      '$artist: ${albums == null || albums.isEmpty ? '…' : albums.join(', ')}'
      ' · $count track${count != 1 ? 's' : ''}',
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: context.tones.dim, fontSize: 12),
    );
  }

  Widget _review(BuildContext context) {
    final accent = _accent(context);
    final parts = <Widget>[];
    for (final r in List.of(review)) {
      parts.add(
        Text(
          '${r['text']}',
          style: TextStyle(color: context.tones.text, fontSize: 12.5),
        ),
      );
      switch (r['kind']) {
        case 'audit' when r['rule'] == 'collab':
          final sg = [
            for (final x in (r['suggest_genres'] as List?) ?? const []) '$x',
          ];
          final cc = '${r['suggest_country'] ?? ''}';
          parts.add(
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                WbGhostButton(
                  sg.isNotEmpty
                      ? 'Use $cc + ${sg.take(2).join(', ')}'
                      : 'Use $cc, clear its genres',
                  icon: Icons.public_rounded,
                  color: context.decor(kCountryColor),
                  onTap: () => setState(() {
                    genres
                      ..clear()
                      ..addAll(sg);
                    country = cc;
                  }),
                ),
                WbGhostButton("It's right", onTap: () => _answer(r)),
              ],
            ),
          );
        case 'audit':
          final cc = '${r['suggest_country'] ?? ''}';
          parts.add(
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (cc.isNotEmpty)
                  WbGhostButton(
                    'Use $cc',
                    icon: Icons.public_rounded,
                    color: context.decor(kCountryColor),
                    onTap: () => setState(() => country = cc),
                  ),
                WbGhostButton('Country is right', onTap: () => _answer(r)),
              ],
            ),
          );
        case 'dup':
          final alias = r['alias']! as String;
          final canonical = r['canonical']! as String;
          final keep = dupKeep[alias] ?? canonical;
          final other = keep == canonical ? alias : canonical;
          parts.addAll([
            _evidenceLine(alias, r['alias_tracks']),
            _evidenceLine(canonical, r['canonical_tracks']),
            Text(
              'Keep the name',
              style: TextStyle(
                color: context.tones.textTertiary,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final opt in [canonical, alias])
                  WbChip(
                    opt,
                    on: keep == opt,
                    color: accent,
                    onTap: () => setState(() => dupKeep[alias] = opt),
                  ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                WbFilledButton(
                  'Merge',
                  icon: Icons.call_merge_rounded,
                  onTap: () => _closeThen(() => c.merge(other, keep)),
                ),
                WbGhostButton('Not the same', onTap: () => _answer(r)),
              ],
            ),
          ]);
      }
    }
    return _section(
      'Does this look right?',
      Icons.flag_rounded,
      context.warning,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final (i, w) in parts.indexed) ...[
            if (i > 0) const SizedBox(height: 8),
            w,
          ],
        ],
      ),
    );
  }

  Widget _aliases(BuildContext context) => _section(
    'Also known as',
    Icons.call_merge_rounded,
    _accent(context),
    Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final a in aliases)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    a,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: context.tones.text, fontSize: 12.5),
                  ),
                ),
                WbGhostButton(
                  'Separate',
                  icon: Icons.call_split_rounded,
                  onTap: () => _closeThen(() => c.separate(a, name)),
                ),
              ],
            ),
          ),
        Text(
          'Merged in this library only; your files keep their tags.',
          style: TextStyle(color: context.tones.textTertiary, fontSize: 12),
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final body = <Widget>[
      if (review.isNotEmpty) _review(context),
      _genres(context),
      _country(),
      if (aliases.isNotEmpty) _aliases(context),
    ];
    return SizedBox(
      height: MediaQuery.sizeOf(context).height * 0.9,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _sheetHandle(context),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.close_rounded, size: 20),
                    color: context.tones.dim,
                    tooltip: 'Close',
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.tones.text,
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  WbFilledButton('Save', onTap: _save),
                ],
              ),
            ),
            Divider(color: context.tones.borderSubtle, height: 1),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  for (final (i, w) in body.indexed) ...[
                    if (i > 0) const SizedBox(height: 14),
                    w,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
