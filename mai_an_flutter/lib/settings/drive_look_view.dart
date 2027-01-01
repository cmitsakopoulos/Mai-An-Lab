import 'package:flutter/material.dart';

import '../ui/look_feed.dart';
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'drive_rows.dart';
import 'keep_sections.dart' show diskLabel;
import 'settings_kit.dart';

/// Clean up or Check this drive (5.3): a row that starts it, and under it
/// the songs as they are gone over, then what was found and what can be done
/// about it. Nothing is deleted or changed before one of its buttons is
/// pressed.
class DriveLookTile extends StatefulWidget {
  const DriveLookTile({
    super.key,
    required this.title,
    required this.line,
    required this.look,
    required this.name,
    required this.onStart,
    required this.onStop,
    this.onClose,
    this.onDelete,
    this.onMend,
    this.onSend,
    this.onDeleteIds,
  });
  final String title, line;

  /// As `DriveLook.toJson` has it.
  final Map<String, Object?>? look;
  final String Function(Object? place) name;
  final VoidCallback onStart, onStop;
  final VoidCallback? onClose, onDelete;
  final void Function(String what, int n, {List<int>? ids})? onMend;
  final void Function(
    List<int> ids,
    String targetKey,
    String targetName,
    bool move,
  )?
  onSend;
  final void Function(List<int> ids)? onDeleteIds;

  @override
  State<DriveLookTile> createState() => _DriveLookTileState();
}

class _DriveLookTileState extends State<DriveLookTile> {
  var _rows = RevealRows();

  /// Whether the results drawer is currently expanded.
  late bool _open = widget.look != null;

  /// The thing found whose songs are shown.
  String? _named;

  /// Selected file IDs per finding kind.
  final _picked = <String, Set<int>>{};

  @override
  void didUpdateWidget(DriveLookTile old) {
    super.didUpdateWidget(old);
    if (old.look == null && widget.look != null) _open = true;
  }

  static int _int(Object? v) => v is num ? v.toInt() : 0;

  Widget _song(Map<Object?, Object?> r) {
    final marks = [for (final m in r['marks'] as List? ?? const []) m as Map];
    final ok = marks.any((m) => m['ok'] == true);
    return LookSongRow(
      key: ValueKey('${r['title']} ${r['artist']}'),
      icon: ok ? Icons.check_circle_rounded : Icons.remove_rounded,
      color: ok ? context.success : context.tones.dim,
      song: '${r['title']} – ${r['artist']}',
      under: Wrap(
        spacing: 12,
        children: [
          for (final m in marks)
            LookMark(
              widget.name(m['name']),
              icon: m['ok'] == true
                  ? Icons.check_rounded
                  : Icons.remove_rounded,
              color: m['ok'] == true ? context.success : context.tones.dim,
              says: m['ok'] == true ? 'yes' : 'no',
              strong: m['ok'] == true,
            ),
        ],
      ),
    );
  }

  Widget _text(String t, {bool strong = false}) => Text(
    t,
    style: strong
        ? SettingsStyle.title(context)
        : SettingsStyle.subtitle(context),
  );

  Widget _running(Map<String, Object?> look) {
    final done = _int(look['done']), total = _int(look['total']);
    final seen = <Key>{};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LookProgress(done, total),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: _text(
                total == 0
                    ? 'Getting the songs…'
                    : '${countWord(done)} of ${songsWord(total)}',
              ),
            ),
            TextButton(onPressed: widget.onStop, child: const Text('Stop')),
          ],
        ),
        ..._rows.of([
          for (final r in (look['rows'] as List? ?? const []).reversed)
            if (_song(r as Map) case final row when seen.add(row.key!)) row,
        ], changed: () => mounted ? setState(() {}) : null),
      ],
    );
  }

  Widget _songs(List<Object?> songs, int n) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final s in songs.take(20))
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Text(
            '${(s! as Map)['title']} – ${(s as Map)['artist']}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SettingsStyle.subtitle(context),
          ),
        ),
      if (n > 20) _text('and ${countWord(n - 20)} more'),
    ],
  );

  Widget _cleaned(Map<String, Object?> r) {
    final n = _int(r['files']), unsure = _int(r['unsure']);
    final where = [
      for (final k in (r['where'] as Map? ?? const {}).keys) widget.name(k),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _text(
          n == 0
              ? 'Nothing to clean up'
              : '${filesWord(n)}, ${diskLabel(_int(r['bytes']))}, '
                    'also on ${where.join(', ')}',
          strong: true,
        ),
        if (unsure > 0)
          _text(
            '${filesWord(unsure)} more may be elsewhere too, but that copy '
            'hasn’t been checked yet.',
          ),
        if (n > 0) ...[
          const SizedBox(height: 6),
          _songs(r['songs'] as List? ?? const [], n),
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Flexible(
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: context.danger,
                    foregroundColor: Colors.white,
                  ),
                  onPressed: widget.onDelete,
                  child: Text('Delete ${filesWord(n)}'),
                ),
              ),
              TextButton(onPressed: widget.onClose, child: const Text('Close')),
            ],
          ),
        ],
      ],
    );
  }

  Widget _found(String what, Map<Object?, Object?> e) {
    final n = _int(e['n']), nowhere = _int(e['nowhere']);
    final srcName = widget.name(e['source_name'] ?? 'the mirrored drive');
    final songs = [
      for (final s in e['songs'] as List? ?? const [])
        if (s is Map) s,
    ];
    final ids = [
      for (final s in songs)
        if (s['id'] is num) (s['id']! as num).toInt(),
    ];
    final hasIds = ids.isNotEmpty && ids.length == songs.length;
    final sel = _picked.putIfAbsent(what, () => ids.toSet());
    sel.retainWhere(ids.contains);
    final selectedSongs = [
      for (final s in songs)
        if (!hasIds || sel.contains((s['id']! as num).toInt())) s,
    ];
    final can = switch (what) {
      'exceptions' =>
        e['source_here'] == true && _int(e['movable']) > 0
            ? 'Move to $srcName'
            : null,
      'damaged' => n - nowhere > 0 ? 'Repair' : null,
      'missing' => n - nowhere > 0 ? 'Get again' : 'Take off the list',
      'doubles' => 'Delete',
      _ => null,
    };
    final line = switch (what) {
      'exceptions' => [
        if (_int(e['movable']) > 0)
          '${songsWord(_int(e['movable']))} can move to $srcName',
        if (_int(e['lossy_only']) > 0)
          '${songsWord(_int(e['lossy_only']))} lossy ($srcName takes lossless only)',
        if (e['source_here'] != true) '$srcName isn’t connected',
      ].join(' · '),
      'damaged' || 'missing' when nowhere > 0 =>
        '${nowhere == n ? 'No' : '${countWord(nowhere)} with no'} good copy '
            'on another device',
      'doubles' =>
        'The better file stays. Frees ${diskLabel(_int(e['bytes']))}',
      'lossy' => 'No device has a lossless file of them',
      _ => null,
    };
    final open = _named == what;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          borderRadius: BorderRadius.circular(Tokens.s12),
          onTap: () => setState(() => _named = open ? null : what),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _text(switch (what) {
                        'exceptions' => '${songsWord(n)} not on $srcName',
                        'damaged' => '${filesWord(n)} damaged',
                        'missing' => '${filesWord(n)} missing',
                        'doubles' => '${filesWord(n)} double',
                        _ => '${songsWord(n)} without a lossless file',
                      }, strong: true),
                      if (line != null && line.isNotEmpty) _text(line),
                    ],
                  ),
                ),
                if (can != null)
                  TextButton(
                    onPressed: () {
                      if (what == 'exceptions') {
                        final movable = [
                          for (final s in selectedSongs)
                            if (s['can_move'] == true && s['id'] is num)
                              (s['id']! as num).toInt(),
                        ];
                        if (movable.isNotEmpty) {
                          widget.onSend?.call(
                            movable,
                            '${e['source_key'] ?? ''}',
                            srcName,
                            true,
                          );
                        }
                      } else {
                        widget.onMend?.call(
                          what,
                          hasIds ? sel.length : n,
                          ids: hasIds ? sel.toList() : null,
                        );
                      }
                    },
                    child: Text(can),
                  ),
              ],
            ),
          ),
        ),
        Reveal(
          child: !open
              ? null
              : hasIds
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    for (final s in songs.take(25))
                      CheckboxListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: sel.contains((s['id']! as num).toInt()),
                        title: Text(
                          '${s['title']} – ${s['artist']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SettingsStyle.subtitle(context),
                        ),
                        onChanged: (v) => setState(() {
                          final id = (s['id']! as num).toInt();
                          if (v == true) {
                            sel.add(id);
                          } else {
                            sel.remove(id);
                          }
                        }),
                      ),
                    if (n > 25) _text('and ${countWord(n - 25)} more'),
                    if (widget.onDeleteIds != null && sel.isNotEmpty)
                      Align(
                        alignment: Alignment.centerRight,
                        child: TextButton(
                          onPressed: () =>
                              widget.onDeleteIds?.call(sel.toList()),
                          child: Text('Delete ${filesWord(sel.length)}'),
                        ),
                      ),
                  ],
                )
              : _songs(e['songs'] as List? ?? const [], n),
        ),
      ],
    );
  }

  static const _kinds = [
    'exceptions',
    'damaged',
    'missing',
    'doubles',
    'lossy',
  ];

  Widget _checked(Map<String, Object?> r, int? at) {
    final found = [
      for (final k in _kinds)
        if (r[k] is Map) k,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: _text(
                '${found.isEmpty ? 'Nothing wrong' : 'Found'} in '
                '${filesWord(_int(r['seen']))}${at == null ? '' : ', ${_when(at)}'}',
              ),
            ),
            TextButton(
              onPressed: widget.onStart,
              child: const Text('Check again'),
            ),
            IconButton(
              tooltip: 'Hide',
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _open = false),
              icon: const Icon(Icons.close_rounded, size: 18),
            ),
          ],
        ),
        for (final k in found) _found(k, r[k]! as Map),
      ],
    );
  }

  static String _when(int at) {
    final d = DateTime.fromMillisecondsSinceEpoch(at), now = DateTime.now();
    final days = DateTime(
      now.year,
      now.month,
      now.day,
    ).difference(DateTime(d.year, d.month, d.day)).inHours;
    return days < 12
        ? 'today'
        : days < 36
        ? 'yesterday'
        : '${(days / 24).round()} days ago';
  }

  @override
  Widget build(BuildContext context) {
    final w = widget, look = w.look;
    final runs = look?['running'] == true;
    if (runs) _open = true;
    if (!runs) _rows = RevealRows();
    final result = (look?['result'] as Map?)?.cast<String, Object?>();
    final hasBody =
        look != null && (runs || look['failed'] != null || result != null);
    final body = !hasBody || !_open
        ? null
        : runs
        ? _running(look)
        : look['failed'] != null
        ? _text('${look['failed']}')
        : look['what'] == 'clean'
        ? _cleaned(result!)
        : _checked(result!, look['at'] as int?);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsTile.nav(
          title: w.title,
          subtitle: w.line,
          onTap: runs
              ? () {}
              : hasBody
              ? () => setState(() => _open = !_open)
              : () {
                  setState(() => _open = true);
                  w.onStart();
                },
        ),
        Reveal(
          child: body == null
              ? null
              : Padding(
                  padding: const EdgeInsets.fromLTRB(
                    SettingsStyle.hPad,
                    0,
                    SettingsStyle.hPad,
                    Tokens.s12,
                  ),
                  child: body,
                ),
        ),
      ],
    );
  }
}
