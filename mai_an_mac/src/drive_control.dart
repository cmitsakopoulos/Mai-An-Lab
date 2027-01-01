import 'package:mai_an_core/catalogue.dart';

import 'drive_copies.dart';
import 'drive_looks.dart';
import 'drive_rules.dart';
import 'home.dart';
import 'layout_here.dart';
import 'quick_move.dart';

/// What a person can do with a drive of this computer (5.3), asked by its
/// own page (`/api/drives`) or a paired phone (`/api/v1/drives`): both get
/// the same answers. Throws [ArgumentError] or [StateError] with what to
/// tell them.
class DriveControl {
  DriveControl(
    this._home, {
    required this.rules,
    required this.copies,
    required this.layout,
    required this.looks,
    required this.hidden,
    required this.onChange,
  });

  final MaiAnHome _home;
  final DriveRules rules;
  final DriveCopies copies;
  final LibraryLayout Function() layout;

  /// Clean up and Check this drive.
  final DriveLooks looks;

  /// The small copies kept out of sight before drives had rules.
  final QuickMove hidden;

  /// A rule or a drive changed: the devices are told.
  final Future<void> Function() onChange;

  Catalogue get _cat => _home.catalogue;
  String get _me => _home.sync.deviceUid;

  // ── What is said of each drive ──

  /// Beside the songs and the room of [d]: its rule, in words too, and what
  /// is being copied to it.
  Map<String, Object?> facts(MusicDrive d, List<MusicDrive> all) {
    final rule = rules.ruleOf(d, all);
    final work = copies.work[d.key];
    final exc = looks.exceptionsOf(d, all);
    return {
      'rule': rule.toJson(),
      'rule_label': label(d, all, rule),
      'format_label': rule.format.shortLabel,
      'fixed': ?rules.fixedOf(d)?.name,
      // The own disk takes the songs that have no lossless file.
      'accepts': [if (!d.own) KeepFixed.lossless.name, KeepFixed.quality.name],
      if (_whole(d, all)) 'partly': true,
      if (rule.playlists.isNotEmpty)
        'lists': [
          for (final p in _lists())
            if (rule.playlists.contains(p['uid'])) p['name'],
        ],
      if (work != null) 'work': work.toJson(),
      if (exc != null) 'exceptions': exc['n'],
      if ([
            for (final j in copies.jobs())
              if (j.to == d.key) j,
          ]
          case final jobs when jobs.isNotEmpty)
        'jobs': [
          for (final j in jobs)
            {
              'id': j.id,
              'title': j.title,
              'format': j.format.shortLabel,
              'total': j.songs.length,
              'left': copies.leftOf(j, d),
            },
        ],
    };
  }

  /// "Mirror of One Touch".
  String label(MusicDrive d, List<MusicDrive> all, KeepRule rule) =>
      switch (rule.from) {
        KeepFrom.chosen => 'Independent',
        KeepFrom.all => 'Mirror of the whole library',
        KeepFrom.same =>
          'Mirror of ${_nameOf(rule.of!, all) ?? 'a drive that left'}',
      };

  /// A choice made before drives had their own: what another drive has was not
  /// copied.
  bool _whole(MusicDrive d, List<MusicDrive> all) =>
      all.length > 1 &&
      layout().mode == KeepMode.all &&
      !layout().perDrive &&
      d.key == rules.receiving(all).key;

  String? _nameOf(String of, List<MusicDrive> all) =>
      _sources(all).where((s) => s.of == of).firstOrNull?.name;

  /// The places a drive can follow or be copied from: the other drives of
  /// this computer, then the other devices, each with how many songs.
  List<({String of, String name, int songs, String? drive})> _sources(
    List<MusicDrive> all,
  ) => [
    for (final d in all)
      if (d.ids.isNotEmpty)
        (
          of: KeepRule.place(d.uids.first),
          name: d.name ?? "This computer's own disk",
          songs: songsAt(
            _cat,
            KeepRule.place(d.uids.first),
            folders: d.uids,
          ).length,
          drive: d.key,
        ),
    for (final r in _cat.db.select(
      'SELECT COALESCE(l.device, l.uid) AS d, MAX(COALESCE(v.name, l.name)) '
      'AS name, COUNT(DISTINCT f.song_id) AS n FROM locations l '
      'JOIN files f ON f.location_id = l.id '
      'LEFT JOIN devices v ON v.uid = l.device '
      'WHERE COALESCE(l.device, l.uid) != ? '
      "AND (l.kind = 'phone' OR l.root IS NULL) "
      'GROUP BY COALESCE(l.device, l.uid) ORDER BY name',
      [_me],
    ))
      (
        of: KeepRule.device(r['d'] as String),
        name: r['name'] as String,
        songs: r['n'] as int,
        drive: null,
      ),
  ];

  List<Map<String, Object?>> _lists() => [
    for (final r in _cat.db.select(
      'SELECT p.id, p.uid, p.name, COUNT(DISTINCT e.song_id) AS n '
      'FROM playlists p '
      'JOIN playlist_entries e ON e.playlist_id = p.id '
      'GROUP BY p.id ORDER BY p.name',
    ))
      {'id': r['id'], 'uid': r['uid'], 'name': r['name'], 'songs': r['n']},
  ];

  /// Whether the drive [key] mirrors [d], itself or through others: [d] would
  /// mirror itself.
  bool _follows(String? key, MusicDrive d, List<MusicDrive> all) {
    final seen = <String>{};
    for (var at = key; at != null && seen.add(at);) {
      final drive = all.where((x) => x.key == at).firstOrNull;
      if (drive == null) return false;
      final of = rules.ruleOf(drive, all).of;
      at = of == null
          ? null
          : all
                .where((x) => x.uids.any((u) => KeepRule.place(u) == of))
                .firstOrNull
                ?.key;
      if (at == d.key) return true;
    }
    return false;
  }

  // ── What can be asked ──

  /// The demo's answers, in place of this computer's.
  Map<String, Object?> Function(Map<String, Object?> b)? made;

  static Set<int>? _ids(Object? raw) => raw is List
      ? {
          for (final x in raw)
            if (x is num) x.toInt(),
        }
      : null;

  Future<Map<String, Object?>> ask(Map<String, Object?> b) async {
    if (made case final m?) return m(b);
    final all = rules.list();
    // For a playlist's own menu, which goes by its id.
    if (b['do'] == 'lists') return {'playlists': _lists()};
    if (b['do'] == 'cancel') {
      if (b['id'] case final int id) copies.cancel(id);
      return {'ok': true};
    }
    final d = all.where((d) => d.key == b['key']).firstOrNull;
    if (d == null) throw ArgumentError("That drive isn't in the library");
    return switch (b['do']) {
      'options' => _options(d, all),
      'rule' => await _rule(d, all, b),
      'fixed' => await _fix(d, b['accepts']),
      'receive' => await _receive(d, all),
      'once' => await _once(d, all, b),
      'look' => _look(d, b['what']),
      'looked' => looks.stateOf(d),
      'stop' => _stopLook(d),
      'clean' => await looks.clean(d, only: _ids(b['ids'])),
      'mend' => await looks.mend(d, b['what'], only: _ids(b['ids'])),
      'delete' => await looks.deleteFiles(d, _ids(b['ids']) ?? const {}),
      'send' => await looks.sendToSource(
        d,
        _ids(b['ids']) ?? const {},
        targetKey: b['to'] as String?,
        move: b['move'] == true,
      ),
      'exceptions' => looks.exceptionsOf(d, all) ?? const {'n': 0},
      'move' => _move(d, all, check: b['check'] == true),
      _ => throw ArgumentError('Not something a drive can do'),
    };
  }

  /// What the controls of [d] offer, asked when it is opened.
  Map<String, Object?> _options(MusicDrive d, List<MusicDrive> all) {
    final rule = rules.ruleOf(d, all);
    return {
      'sources': [
        for (final s in _sources(all))
          if (s.drive != d.key)
            {
              'of': s.of,
              'name': s.name,
              'songs': s.songs,
              'drive': ?s.drive,
              if (_follows(s.drive, d, all)) 'follows': true,
            },
      ],
      'look': looks.stateOf(d),
      'playlists': [
        for (final p in _lists())
          {...p, if (rule.playlists.contains(p['uid'])) 'on': true},
      ],
      'library': _cat.db.select('SELECT COUNT(*) AS n FROM songs').single['n'],
      'formats': [for (final f in FormatProfile.deviceFormats) f.wire],
    };
  }

  Future<Map<String, Object?>> _rule(
    MusicDrive d,
    List<MusicDrive> all,
    Map<String, Object?> b,
  ) async {
    var rule = rules.ruleOf(d, all);
    final whole = _whole(d, all);
    if (b['from'] case final Object from) {
      final next = KeepRule.fromJson({'from': from, 'of': b['of']});
      if (next.from.name != from ||
          (next.of != null && _nameOf(next.of!, all) == null)) {
        throw ArgumentError('Pick what this drive holds');
      }
      rule = rule.copyWith(from: next.from, of: next.of);
    }
    if (b['playlists'] case final List<Object?> lists) {
      final known = {for (final p in _lists()) p['uid']};
      rule = rule.copyWith(
        playlists: {
          for (final p in lists)
            if (known.contains(p)) '$p',
        },
      );
    }
    if (b['format'] case final Object f) {
      final format = LibraryLayout.quality(f);
      if (format == null) throw ArgumentError(LibraryLayout.pickQuality);
      if (format != rule.format && rules.fixedOf(d) != null) {
        throw StateError('Turn off Immutable first');
      }
      rule = rule.copyWith(format: format);
    }
    rules.setRule(d, all, rule);
    // With one drive there is nothing to copy between, and a drive added
    // later must not fill this one unasked. Another quality alone isn't a
    // new choice of songs either.
    if (rule.from == KeepFrom.all &&
        d.key == rules.receiving(all).key &&
        (all.length == 1 || (whole && b['from'] == null))) {
      layout().perDrive = false;
    }
    copies.soon();
    await onChange();
    return facts(d, rules.list());
  }

  /// Immutable, on or off: `lossless`, `quality`, null for off, or `auto` for
  /// what suits the files there.
  Future<Map<String, Object?>> _fix(MusicDrive d, Object? accepts) async {
    final to = accepts == 'auto' ? _suits(d) : KeepFixed.parse(accepts);
    if (to == null && accepts != null) {
      throw ArgumentError('Pick what it takes');
    }
    rules.setFixed(d, to);
    copies.soon();
    await onChange();
    return facts(d, rules.list());
  }

  KeepFixed _suits(MusicDrive d) {
    if (d.own || d.ids.isEmpty) return KeepFixed.quality;
    var lossless = 0, all = 0;
    for (final f in _cat.db.select(
      'SELECT codec, path, bitrate, bit_depth FROM files '
      'WHERE location_id IN (${d.ids.join(',')})',
    )) {
      all++;
      if (isLosslessFile(f)) lossless++;
    }
    return lossless * 2 > all ? KeepFixed.lossless : KeepFixed.quality;
  }

  Map<String, Object?> _look(MusicDrive d, Object? what) {
    if (what != 'clean' && what != 'check') {
      throw ArgumentError('Pick what to look for');
    }
    looks.start(d, what! as String);
    return looks.stateOf(d);
  }

  Map<String, Object?> _stopLook(MusicDrive d) {
    looks.stop(d);
    return looks.stateOf(d);
  }

  Future<Map<String, Object?>> _receive(
    MusicDrive d,
    List<MusicDrive> all,
  ) async {
    if (!d.here) throw StateError("${d.name} isn't connected");
    rules.receiveOn(d, all);
    copies.soon();
    await onChange();
    return {'ok': true};
  }

  /// The small copies kept out of sight become music files of the own disk.
  Map<String, Object?> _move(
    MusicDrive d,
    List<MusicDrive> all, {
    required bool check,
  }) {
    if (!d.own) throw ArgumentError('They are on this computer\'s own disk');
    if (!check && rules.fixedOf(d) != null) {
      throw StateError('Turn off Immutable first');
    }
    final l = hidden.look();
    if (!check) hidden.start();
    return {
      'songs': l.songs,
      'bytes': l.bytes,
      if (l.beside > 0) 'beside': l.beside,
      if (hidden.source(all) case final from?) ...{
        'of': from.name,
        // New songs are saved there from then on.
        if (hidden.landsHere(all)) 'into': from.name,
      },
    };
  }

  // ── Copy once ──

  /// The songs [what] names: `all`, a source (`loc:`, `dev:`), a playlist
  /// (`list:`), or a list of song uids.
  ({String title, List<String> songs}) _songsFor(
    Object? what,
    Object? title,
    List<MusicDrive> all,
  ) {
    List<String> ordered(Set<String>? of) => [
      for (final r in _cat.db.select(
        'SELECT DISTINCT s.uid, s.created, s.id FROM songs s '
        'JOIN files f ON f.song_id = s.id ORDER BY s.created, s.id',
      ))
        if (of == null || of.contains(r['uid'])) r['uid'] as String,
    ];
    if (what is List) {
      return (
        title: '${title ?? 'Songs'}',
        songs: ordered({...what.map((u) => '$u')}),
      );
    }
    if (what == 'all')
      return (title: 'The whole library', songs: ordered(null));
    final s = '$what';
    if (s.startsWith('list:')) {
      final uid = s.substring(5);
      final p = _lists().where((p) => p['uid'] == uid).firstOrNull;
      if (p != null) {
        return (
          title: '${p['name']}',
          songs: {
            ...playlistSongs(_cat, [uid]),
          }.toList(),
        );
      }
    } else if (_nameOf(s, all) case final name?) {
      return (
        title: 'From $name',
        songs: ordered(songsAt(_cat, s, folders: rules.foldersOf(s, all))),
      );
    }
    throw ArgumentError('Pick what to copy');
  }

  /// Whether any device has a file of song [uid] that Immutable [d] takes.
  bool _takes(MusicDrive d, String uid) {
    final id = _cat.songIdByUid(uid);
    return id != null &&
        copiesOf(_cat, id, here: _me).any((c) => copies.takes(d, c));
  }

  Future<Map<String, Object?>> _once(
    MusicDrive d,
    List<MusicDrive> all,
    Map<String, Object?> b,
  ) async {
    final fixed = rules.fixedOf(d);
    final format = fixed != null
        ? rules.ruleOf(d, all).format
        : LibraryLayout.quality(b['format']);
    if (format == null) throw ArgumentError(LibraryLayout.pickQuality);
    final pick = _songsFor(b['what'], b['title'], all);
    final there = d.ids.isEmpty
        ? const <String>{}
        : songsAt(_cat, KeepRule.place(d.uids.first), folders: d.uids);
    final todo = [
      for (final u in pick.songs)
        if (!there.contains(u) && (fixed == null || _takes(d, u))) u,
    ];
    final have = pick.songs.where(there.contains).length;
    if (b['check'] == true) {
      var bytes = 0;
      for (final u in todo) {
        final id = _cat.songIdByUid(u);
        if (id == null) continue;
        final best = _cat
            .files(id)
            .fold<Map<String, Object?>?>(
              null,
              (a, f) => a == null || fileTier(f) > fileTier(a) ? f : a,
            );
        if (best != null) bytes += keptBytes(best, format);
      }
      final room = await copies.room.free(d.own ? _home.root.path : d.at);
      return {
        'songs': todo.length,
        'have': have,
        if (pick.songs.length - todo.length - have case final n when n > 0)
          'passed': n,
        'bytes': bytes,
        'free': ?room,
        if (room != null && bytes > room) 'full': true,
      };
    }
    if (!d.here) throw StateError("${d.name} isn't connected");
    if (todo.isEmpty) {
      throw StateError(
        have < pick.songs.length
            ? 'There is no lossless file of those songs'
            : 'Those songs are all there already',
      );
    }
    copies.once(d, title: pick.title, songs: todo, format: format);
    return {'songs': todo.length};
  }
}
