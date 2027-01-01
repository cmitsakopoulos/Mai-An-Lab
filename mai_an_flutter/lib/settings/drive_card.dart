import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, KeepFixed, KeepFrom;

import '../core/notify.dart';
import '../library/library_dialogs.dart' show confirmDelete;
import '../ui/reveal.dart';
import '../ui/tokens.dart';
import 'across.dart';
import 'drive_look_view.dart';
import 'drive_rows.dart';
import 'format_tile.dart';
import 'keep_sections.dart' show MusicPlace, diskLabel;
import 'settings_kit.dart';

/// A drive (5.3), of this phone or of the computer: what it is and how full,
/// and under it one question, Independent or Mirror, with only what belongs
/// to the answer. The computer's own page has the same card.
class DriveCard extends StatefulWidget {
  const DriveCard({
    super.key,
    required this.icon,
    required this.title,
    required this.facts,
    required this.ask,
    required this.usual,
    this.why,
    this.open = false,
    this.name,
    this.across,
    this.says,
  });
  final IconData icon;
  final String title;

  /// The drive as it was last said.
  final Map<String, Object?> facts;

  /// Asks the drive something; throws a [StateError] or an [ArgumentError]
  /// with what to tell a person.
  final Future<Map<String, Object?>> Function(Map<String, Object?> body) ask;

  /// The household's quality.
  final FormatProfile usual;

  /// Why it can't be changed now; null when it can.
  final String? why;
  final bool open;

  /// A place as it is called from here; null leaves names as they are.
  final String Function(String place)? name;

  /// Its quality among those of the other devices.
  final Across? across;

  /// What is said of a quality here.
  final String? Function(FormatProfile f)? says;

  @override
  State<DriveCard> createState() => _DriveCardState();
}

/// The whole library, as what is mirrored or copied.
const _all = 'all';

class _DriveCardState extends State<DriveCard> {
  Map<String, Object?> get f => widget.facts;
  bool get _can => widget.why == null;

  Map<String, Object?>? _offers, _looks;

  /// What [_offers] were asked for.
  String? _at;
  late bool _open = widget.open;

  /// Mirror was picked, and isn't started; and what it would mirror.
  bool _wants = false;
  String? _of;
  FormatProfile? _as;

  /// What Copy songs here copies from.
  String? _from;
  Timer? _poll;

  Map<String, Object?> get _rule =>
      (f['rule'] as Map?)?.cast<String, Object?>() ?? const {};
  FormatProfile get _format =>
      FormatProfile.tryParse(_rule['format']) ?? FormatProfile.original;
  bool get _mirrors => _rule['from'] != KeepFrom.chosen.name;

  /// What it mirrors now.
  String? get _now => !_mirrors ? null : _rule['of'] as String? ?? _all;

  /// A mirror made before drives had their own: songs of other drives were
  /// left out.
  bool get _partly => f['partly'] == true;
  KeepFixed? get _fixed => KeepFixed.parse(f['fixed']);

  static int _int(Object? v) => v is num ? v.toInt() : 0;
  String _name(Object? n) => widget.name?.call('$n') ?? '$n';

  @override
  void initState() {
    super.initState();
    if (_open) unawaited(_load());
  }

  @override
  void didUpdateWidget(DriveCard old) {
    super.didUpdateWidget(old);
    if (_open) unawaited(_load());
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  String get _sig =>
      '$_can ${f['songs']} ${f['bytes']} ${f['here']} ${f['rule']}';

  Future<void> _load() async {
    final at = _sig;
    if (!_can || _at == at) return;
    _at = at;
    try {
      final r = await widget.ask({'do': 'options'});
      if (mounted && _at == at) {
        setState(() => _offers = r);
        _seen((r['look'] as Map?)?.cast());
      }
    } catch (_) {
      // Asked again with its next word.
      if (_at == at) _at = null;
    }
  }

  /// Asks it, and says what it said no to. Null then.
  Future<Map<String, Object?>?> _ask(Map<String, Object?> body) async {
    try {
      return await widget.ask(body);
    } catch (e) {
      notify(widget.title, switch (e) {
        StateError(:final message) => message,
        ArgumentError(:final message?) => '$message',
        _ => 'No answer. Try again.',
      }, kind: NoticeKind.problem);
      return null;
    }
  }

  List<Map<String, Object?>> _list(String key) => [
    if (_offers?[key] case final List<Object?> l)
      for (final e in l) (e as Map).cast<String, Object?>(),
  ];

  List<FormatProfile> get _formats => [
    if (_offers?['formats'] case final List<Object?> l)
      for (final w in l) ?FormatProfile.tryParse(w)
    else
      ...FormatProfile.deviceFormats,
  ];

  // ── Independent or Mirror ──

  Future<void> _mode(bool mirror) async {
    if (mirror == (_mirrors || _wants)) return;
    setState(() {
      _wants = mirror;
      _of = _as = null;
    });
    if (!mirror && _mirrors) {
      await _ask({'do': 'rule', 'from': KeepFrom.chosen.name});
      if (mounted) setState(() {});
    }
  }

  String _modeLine(bool mirror) => mirror
      ? 'Holds every song of what it mirrors, new ones too. Deletes nothing.'
            '${switch (f['comes']) {
              final String by => ' They come on $by, never over mobile data.',
              _ => '',
            }}'
      : f['phone'] == true
      ? 'Holds the songs you download. The rest streams.'
      : 'Holds the songs you put here.';

  List<Widget> _mirror() {
    final sources = [
      for (final s in _list('sources'))
        if (s['follows'] != true || s['of'] == _now) s,
    ];
    final of = _of ?? _now ?? '${sources.firstOrNull?['of'] ?? _all}';
    final as = _as ?? _format;
    final changed = _now == null || of != _now || _partly;
    final work = (f['work'] as Map?)?.cast<String, Object?>() ?? const {};
    final left = _int(work['left']);
    return [
      SettingsPickerTile<String>(
        title: 'Mirror of',
        value: of,
        options: [
          SettingsOption(
            _all,
            'The whole library',
            subtitle: _offers == null
                ? null
                : songsWord(_int(_offers!['library'])),
          ),
          for (final s in sources)
            SettingsOption(
              '${s['of']}',
              _name(s['name']),
              subtitle: _int(s['songs']) == 0
                  ? null
                  : songsWord(_int(s['songs'])),
            ),
          if (_offers == null && of != _all)
            SettingsOption(
              of,
              _name('${f['rule_label']}'.replaceFirst('Mirror of ', '')),
            ),
        ],
        onChanged: (v) => setState(() => _of = v),
      ),
      _quality(as, pending: changed),
      if (changed)
        CopyPlan(
          key: ValueKey('mirror $of ${as.wire} $_partly'),
          size: () => _size(of, as),
          more: _partly,
          label: 'Start',
          onGo: () async {
            final r = await _ask({
              'do': 'rule',
              'from': of == _all ? KeepFrom.all.name : KeepFrom.same.name,
              if (of != _all) 'of': of,
              if (_fixed == null) 'format': as.wire,
            });
            if (r != null && mounted) {
              setState(() {
                _wants = false;
                _of = _as = null;
              });
            }
          },
        )
      else
        SettingsTile(
          title: f['looking'] == true
              ? 'Counting its songs…'
              : left == 0
              ? 'Up to date'
              : '${songsWord(left)} left to copy',
          subtitle: left == 0 ? null : work['waits'] as String?,
        ),
    ];
  }

  // ── Quality ──

  Widget _quality(FormatProfile value, {bool pending = false}) {
    if (_fixed case final k?) {
      return SettingsTile(
        title: 'Quality',
        trailing: Text(
          k == KeepFixed.lossless
              ? 'Lossless only'
              : 'Stays ${_format.shortLabel}',
          style: TextStyle(color: context.tones.dim, fontSize: 14),
        ),
      );
    }
    return SettingsFormatTile(
      key: const ValueKey('drive-quality'),
      title: 'Quality',
      subtitle: pending || _mirrors ? null : 'For the songs that come here',
      value: value,
      offers: _formats,
      usual: widget.usual,
      across: pending ? null : widget.across,
      says: widget.says,
      onChanged: (q) =>
          pending ? setState(() => _as = q) : unawaited(_pickFormat(q)),
    );
  }

  Future<void> _pickFormat(FormatProfile? q) async {
    if (q == null || q == _format) return;
    final copied =
        _int(f['songs']) > 0 &&
        (_mirrors || (_rule['playlists'] as List?)?.isNotEmpty == true);
    final ok =
        !copied ||
        await sure(
          context,
          'Make the copies here again as ${q.shortLabel}?',
          'The copies Mai An made here are made again, one song at a time. '
              'Your own files stay as they are.',
          'Make them again',
        );
    if (ok) await _ask({'do': 'rule', 'format': q.wire});
    // Back to what it is, when it wasn't changed.
    if (mounted) setState(() {});
  }

  // ── Independent ──

  Future<CopySize?> _size(String what, FormatProfile format) async {
    final r = await widget.ask({
      'do': 'once',
      'check': true,
      'what': what,
      'format': format.wire,
    });
    return (
      songs: _int(r['songs']),
      have: _int(r['have']),
      passed: _int(r['passed']),
      bytes: _int(r['bytes']),
      free: r['free'] == null ? null : _int(r['free']),
    );
  }

  Widget _copy() {
    final from = [
      for (final s in _list('sources'))
        if (_int(s['songs']) > 0)
          SettingsOption(
            '${s['of']}',
            _name(s['name']),
            subtitle: songsWord(_int(s['songs'])),
          ),
      SettingsOption(
        _all,
        'The whole library',
        subtitle: songsWord(_int(_offers?['library'])),
      ),
    ];
    final what = from.any((x) => x.value == _from) ? _from! : from.first.value;
    return FoldTile(
      title: 'Copy songs here',
      children: [
        SettingsPickerTile<String>(
          title: 'From',
          value: what,
          options: from,
          onChanged: (v) => setState(() => _from = v),
        ),
        CopyPlan(
          key: ValueKey('copy $what ${_format.wire} ${f['songs']}'),
          size: () => _size(what, _format),
          as: _format.shortLabel,
          label: 'Copy',
          onGo: () async {
            final r = await _ask({
              'do': 'once',
              'what': what,
              'format': _format.wire,
            });
            if (r != null) {
              notifyText(
                widget.title,
                'Copying ${songsWord(_int(r['songs']))}',
              );
            }
          },
        ),
      ],
    );
  }

  // ── Clean up and Check ──

  void _seen(Map<String, Object?>? looks) {
    if (!mounted || looks == null) return;
    setState(() => _looks = looks);
    _poll?.cancel();
    final runs = looks.values.any((l) => l is Map && l['running'] == true);
    _poll = !runs
        ? null
        : Timer(const Duration(milliseconds: 600), () async {
            try {
              _seen(await widget.ask({'do': 'looked'}));
            } catch (_) {
              // The drive or the connection is gone; it goes on without.
              if (mounted) setState(() => _looks = null);
            }
          });
  }

  Future<void> _look(String what) async =>
      _seen(await _ask({'do': 'look', 'what': what}));

  Map<String, Object?>? _lookOf(String what) =>
      (_looks?[what] as Map?)?.cast<String, Object?>();

  Widget _clean() {
    final look = _lookOf('clean');
    return DriveLookTile(
      title: 'Clean up',
      line: 'Finds songs that are also elsewhere',
      look: look,
      name: _name,
      onStart: () => unawaited(_look('clean')),
      onStop: () async => _seen(await _ask({'do': 'stop'})),
      onClose: () => setState(() => _looks = {...?_looks}..remove('clean')),
      onDelete: () async {
        final found = (look!['result']! as Map).cast<String, Object?>();
        final n = _int(found['files']);
        if (!await confirmDelete(
          context,
          title: 'Delete ${filesWord(n)} from ${widget.title}?',
          message:
              'Each is checked once more first. The songs stay in your '
              'library.',
          confirmLabel: 'Delete ${filesWord(n)}',
        )) {
          return;
        }
        final r = await _ask({'do': 'clean'});
        if (r == null || !mounted) return;
        setState(() => _looks = {...?_looks}..remove('clean'));
        final failed = r['failed'] as List? ?? const [];
        notifyText(
          widget.title,
          'Freed ${diskLabel(_int(r['bytes']))}'
          '${failed.isNotEmpty
              ? '. ${failed.first}'
              : _int(r['kept']) > 0
              ? '. ${filesWord(_int(r['kept']))} kept'
              : ''}',
        );
      },
    );
  }

  Widget _check() {
    final look = _lookOf('check');
    final exc = (_looks?['exceptions'] as Map?)?.cast<String, Object?>();
    final merged =
        look ??
        (exc == null
            ? null
            : <String, Object?>{
                'what': 'check',
                'running': false,
                'result': {'seen': _int(f['songs']), 'exceptions': exc},
              });
    return DriveLookTile(
      title: 'Check this drive',
      line: 'Damaged, missing, doubles, lossy, and mirror exceptions',
      look: merged,
      name: _name,
      onStart: () => unawaited(_look('check')),
      onStop: () async => _seen(await _ask({'do': 'stop'})),
      onSend: (ids, targetKey, targetName, move) async {
        if (move &&
            !await confirmDelete(
              context,
              title: 'Move ${songsWord(ids.length)} to $targetName?',
              message:
                  'Each file is copied to $targetName and verified first, then '
                  'removed from ${widget.title}.',
              confirmLabel: 'Move to $targetName',
            )) {
          return;
        }
        final r = await _ask({
          'do': 'send',
          'ids': ids,
          'to': targetKey,
          'move': move,
        });
        if (r == null) return;
        final done = move ? _int(r['moved']) : _int(r['copied']);
        notifyText(
          widget.title,
          '${move ? 'Moved' : 'Copied'} ${songsWord(done)} to '
          '${r['target'] ?? targetName}',
        );
        try {
          _seen(await widget.ask({'do': 'looked'}));
        } catch (_) {}
      },
      onDeleteIds: (ids) async {
        if (!await confirmDelete(
          context,
          title: 'Delete ${filesWord(ids.length)} from ${widget.title}?',
          message: 'These files are removed from ${widget.title}.',
          confirmLabel: 'Delete ${filesWord(ids.length)}',
        )) {
          return;
        }
        final r = await _ask({'do': 'delete', 'ids': ids});
        if (r == null) return;
        notifyText(widget.title, 'Deleted ${filesWord(_int(r['done']))}');
        try {
          _seen(await widget.ask({'do': 'looked'}));
        } catch (_) {}
      },
      onMend: (what, n, {List<int>? ids}) async {
        if (what == 'doubles' &&
            !await confirmDelete(
              context,
              title: 'Delete ${filesWord(n)} from ${widget.title}?',
              message: 'The better file of each song stays.',
              confirmLabel: 'Delete ${filesWord(n)}',
            )) {
          return;
        }
        final r = await _ask({'do': 'mend', 'what': what, 'ids': ?ids});
        if (r == null) return;
        final coming = _int(r['coming']), gone = _int(r['done']);
        notifyText(
          widget.title,
          coming > 0
              ? 'Getting ${songsWord(coming)} again'
              : what == 'doubles'
              ? 'Deleted ${filesWord(gone)}'
              : 'Done',
        );
        try {
          _seen(await widget.ask({'do': 'looked'}));
        } catch (_) {}
      },
    );
  }

  // ── Immutable ──

  Widget _immutable() {
    final fixed = _fixed;
    final accepts = [
      if (f['accepts'] case final List<Object?> l)
        for (final a in l) ?KeepFixed.parse(a),
    ];
    Future<void> set(String? to) async {
      await _ask({'do': 'fixed', 'accepts': to});
      if (mounted) setState(() {});
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsTile.toggle(
          title: 'Immutable',
          subtitle: 'The quality of this drive never changes',
          info:
              'No file here is converted, and no song comes in another '
              'quality, whatever you choose elsewhere. You can still add '
              'songs, delete them and edit their details.',
          value: fixed != null,
          onChanged: (on) => unawaited(set(on ? 'auto' : null)),
        ),
        Reveal(
          child: fixed == null || accepts.length < 2
              ? null
              : SettingsUnder(
                  indent: SettingsStyle.hPad,
                  children: [
                    SettingsSegmentedTile<KeepFixed>(
                      title: 'Accepts',
                      inline: false,
                      subtitle: fixed == KeepFixed.lossless
                          ? 'A song with no lossless file goes to another drive'
                          : null,
                      value: fixed,
                      options: [
                        const SettingsOption(KeepFixed.lossless, 'Lossless'),
                        SettingsOption(
                          KeepFixed.quality,
                          _format == FormatProfile.original
                              ? 'Any original'
                              : _format.shortLabel,
                        ),
                      ],
                      onChanged: (k) => unawaited(set(k.name)),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  // ── The rows ──

  Widget _say(String text) => Padding(
    padding: const EdgeInsets.symmetric(
      horizontal: SettingsStyle.hPad,
      vertical: 11,
    ),
    child: Text(text, style: SettingsStyle.subtitle(context)),
  );

  List<Widget> _controls(MusicPlace d) {
    final mirror = _mirrors || _wants;
    final work = (f['work'] as Map?)?.cast<String, Object?>() ?? const {};
    final failed = _int(work['failed']), left = _int(work['left']);
    final tools = f['phone'] != true || f['tools'] == true;
    return [
      SettingsCustomTile(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SettingsSegmented<bool>(
              key: const ValueKey('drive-mode'),
              value: mirror,
              options: const [
                SettingsOption(false, 'Independent'),
                SettingsOption(true, 'Mirror'),
              ],
              onChanged: (v) => unawaited(_mode(v)),
            ),
            const SizedBox(height: Tokens.s8),
            Text(_modeLine(mirror), style: SettingsStyle.subtitle(context)),
          ],
        ),
      ),
      _Modes(
        mirror: mirror,
        mirrorRows: _mirror,
        ownRows: () => [
          _quality(_format),
          if (left > 0)
            _say(
              '${songsWord(left)} still to come'
              '${work['waits'] == null ? '' : ': ${work['waits']}'}',
            ),
          if (d.here && _offers != null) _copy(),
          if (d.here && tools) _clean(),
        ],
      ),
      for (final j in f['jobs'] as List? ?? const [])
        if (j case final Map<Object?, Object?> job)
          SettingsTile(
            title: _name(job['title']),
            subtitle:
                '${countWord(_int(job['total']) - _int(job['left']))} of '
                '${songsWord(_int(job['total']))} copied · ${job['format']}',
            trailing: TextButton(
              onPressed: () =>
                  unawaited(_ask({'do': 'cancel', 'id': job['id']})),
              child: const Text('Stop'),
            ),
          ),
      if (failed > 0)
        _say(
          '${songsWord(failed)} couldn’t be copied, and will be tried again.',
        ),
      _immutable(),
      if (d.here && tools) _check(),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final d = MusicPlace.of(f), work = f['work'] as Map?;
    final left =
        _int(work?['left']) +
        [
          for (final j in f['jobs'] as List? ?? const [])
            _int((j as Map)['left']),
        ].fold<int>(0, (a, b) => a + b);
    final lists =
        f['lists'] as List? ??
        [
          for (final l in _list('playlists'))
            if (l['on'] == true) l['name'],
        ];
    final details = [
      if (d.total != null)
        '${diskLabel(d.bytes)} of music. ${diskLabel(d.free!)} free '
            'of ${diskLabel(d.total!)}.',
      ?d.types,
      ...d.folders,
      if (lists.isNotEmpty) 'Playlists kept here: ${lists.join(', ')}',
    ];
    return DriveTile(
      icon: widget.icon,
      title: widget.title,
      away: !d.here,
      open: widget.open,
      right: d.total == null
          ? (d.bytes > 0 ? diskLabel(d.bytes) : null)
          : roomWord(d.total! - d.free!, d.total!),
      line: f['looking'] == true
          ? 'Looking at its songs…'
          : [
              ?kindsWord(d.kinds),
              d.songs == 0
                  ? f['phone'] == true
                        ? 'No songs yet: they all stream'
                        : 'No music yet'
                  : songsWord(d.songs),
              if (left > 0 && d.here) '${countWord(left)} to come',
              if (_int(f['exceptions']) > 0 && left == 0)
                '${countWord(_int(f['exceptions']))} '
                    '${_int(f['exceptions']) == 1 ? 'exception' : 'exceptions'}',
            ].join(' · '),
      onOpen: () {
        _open = true;
        unawaited(_load());
      },
      children: [
        if (!d.here) _say('Plug it in to play its files.'),
        if (_can)
          ..._controls(d)
        else if (widget.why case final w? when w != '')
          _say(w),
        if (details.isNotEmpty)
          ValueTile(
            title: 'Details',
            child: Text(
              details.join('\n'),
              style: SettingsStyle.subtitle(context),
            ),
          ),
      ],
    );
  }
}

/// The rows of one mode: the other's fold away as these open.
class _Modes extends StatelessWidget {
  const _Modes({
    required this.mirror,
    required this.mirrorRows,
    required this.ownRows,
  });
  final bool mirror;
  final List<Widget> Function() mirrorRows, ownRows;

  @override
  Widget build(BuildContext context) {
    Widget? rows(bool on, List<Widget> Function() of) => !on
        ? null
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (i, row) in of().indexed) ...[
                if (i > 0)
                  Divider(
                    height: 0.5,
                    thickness: 0.5,
                    indent: SettingsStyle.hPad,
                    color: context.tones.borderSubtle,
                  ),
                row,
              ],
            ],
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Reveal(key: const ValueKey('own'), child: rows(!mirror, ownRows)),
        Reveal(key: const ValueKey('mirror'), child: rows(mirror, mirrorRows)),
      ],
    );
  }
}
