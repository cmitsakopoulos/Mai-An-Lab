import 'dart:convert';
import 'dart:io';

import 'home.dart';

/// The phone's playlists as the Mac last saw them, and the edits made here
/// that the phone hasn't applied yet.
///
/// The phone stays the source of truth: it sends a snapshot
/// (`POST /api/v1/library/snapshot`) when its revision differs from [rev],
/// pulls [pending] (`GET /api/v1/library/ops`), applies each edit through
/// its own playlist code, acks the results and sends a fresh snapshot.
///
///   library.json      the last snapshot (playlists + track catalogue)
///   library_ops.json  edits waiting for the phone
class LibraryLink {
  LibraryLink(MaiAnHome home, {DateTime Function()? now})
    : _file = File('${home.root.path}/library.json'),
      _opsFile = File('${home.root.path}/library_ops.json'),
      _now = now ?? DateTime.now {
    _load();
  }

  static const maxTracks = 200000;
  static const maxPlaylists = 5000;
  static const maxPathsPerOp = 5000;

  final File _file, _opsFile;
  final DateTime Function() _now;

  /// The phone's revision of what [playlists] and [catalogue] hold.
  String rev = '';

  /// When the snapshot arrived (ms), and from which phone.
  int at = 0;
  String device = '';

  /// `{id, name, color, created, paths}`, in the phone's order.
  var playlists = <Map<String, Object?>>[];

  /// path → `{p, t, a, al, d, f}` (path, title, artist, album, seconds,
  /// format).
  var catalogue = <String, Map<String, Object?>>{};

  /// Edits not yet applied on the phone: `{id, op, at, ...}`.
  final pending = <Map<String, Object?>>[];

  /// An edit was queued (the live link pokes the phone).
  void Function()? onQueued;

  /// The last few edits the phone refused (`{op, error, at}`).
  final failures = <Map<String, Object?>>[];

  int _seq = 0;

  void _load() {
    try {
      final v = jsonDecode(_file.readAsStringSync());
      if (v is Map<String, Object?>) {
        _take(v, save: false);
        at = (v['at'] as num?)?.toInt() ?? 0;
        device = '${v['device'] ?? ''}';
      }
    } catch (_) {}
    try {
      final v = jsonDecode(_opsFile.readAsStringSync());
      if (v is Map<String, Object?>) {
        for (final o in (v['pending'] as List? ?? const [])) {
          if (o is Map<String, Object?>) pending.add(o);
        }
        _seq = (v['seq'] as num?)?.toInt() ?? pending.length;
      }
    } catch (_) {}
  }

  bool get known => at > 0;

  /// Take a snapshot from the phone. Throws [FormatException] if it isn't
  /// one.
  void ingest(Map<String, Object?> body, {required String device}) {
    if (body['playlists'] is! List || body['tracks'] is! List) {
      throw const FormatException('Not a library snapshot');
    }
    at = _now().millisecondsSinceEpoch;
    this.device = device;
    _take(body, save: true);
  }

  void _take(Map<String, Object?> body, {required bool save}) {
    final cat = <String, Map<String, Object?>>{};
    for (final t in (body['tracks'] as List? ?? const []).take(maxTracks)) {
      if (t is! Map) continue;
      final p = t['p'];
      if (p is! String || p.isEmpty) continue;
      cat[p] = {
        'p': p,
        't': _str(t['t']),
        'a': _str(t['a']),
        'al': _str(t['al']),
        'd': (t['d'] as num?)?.round() ?? 0,
        'f': _str(t['f']),
      };
    }
    final pls = <Map<String, Object?>>[];
    for (final p in (body['playlists'] as List? ?? const []).take(
      maxPlaylists,
    )) {
      if (p is! Map || p['id'] is! num) continue;
      pls.add({
        'id': (p['id'] as num).toInt(),
        'name': _str(p['name']),
        'color': _color(p['color']),
        'created': (p['created'] as num?)?.toInt(),
        'paths': [
          for (final x in (p['paths'] as List? ?? const []))
            if (x is String) x,
        ],
      });
    }
    catalogue = cat;
    playlists = pls;
    rev = _str(body['rev']);
    if (save) {
      try {
        atomicWrite(
          _file,
          jsonEncode({
            'rev': rev,
            'at': at,
            'device': device,
            'playlists': playlists,
            'tracks': catalogue.values.toList(),
          }),
        );
      } catch (_) {}
    }
  }

  static String _str(Object? v) {
    final s = v == null ? '' : '$v';
    return s.length > 500 ? s.substring(0, 500) : s;
  }

  static final _hex = RegExp(r'^#[0-9a-fA-F]{6}$');
  static String? _color(Object? v) =>
      v is String && _hex.hasMatch(v) ? v.toUpperCase() : null;

  // ── edits ──────────────────────────────────────────────────────────────

  /// Queue an edit made on the page. Throws [FormatException] when it
  /// doesn't make sense against what we know.
  Map<String, Object?> enqueue(Map<String, Object?> body) {
    final kind = '${body['op'] ?? ''}';
    final op = <String, Object?>{'op': kind};
    int playlistId() {
      final id = body['playlist'];
      if (id is! num) throw const FormatException('Which playlist?');
      final i = id.toInt();
      if (!playlists.any((p) => p['id'] == i)) {
        throw const FormatException('That playlist is no longer on the phone');
      }
      if (pending.any((o) => o['op'] == 'delete' && o['playlist'] == i)) {
        throw const FormatException('That playlist is being deleted');
      }
      return i;
    }

    String name(String key) {
      final n = '${body[key] ?? ''}'.trim();
      if (n.isEmpty) throw const FormatException('The name is empty');
      if (n.length > 200) throw const FormatException('The name is too long');
      return n;
    }

    List<String> paths() {
      final ps = [
        for (final p in (body['paths'] as List? ?? const []))
          if (p is String && catalogue.containsKey(p)) p,
      ];
      if (ps.length > maxPathsPerOp) {
        throw const FormatException('Too many tracks in one edit');
      }
      return ps;
    }

    switch (kind) {
      case 'create':
        final n = name('name');
        final taken = _view().any(
          (p) => '${p['name']}'.toLowerCase() == n.toLowerCase(),
        );
        if (taken) {
          throw FormatException('There is already a playlist called $n');
        }
        op['name'] = n;
        if (_color(body['color']) case final c?) op['color'] = c;
        op['paths'] = paths();
      case 'rename':
        op['playlist'] = playlistId();
        final n = name('name');
        final taken = _view().any(
          (p) =>
              p['id'] != op['playlist'] &&
              '${p['name']}'.toLowerCase() == n.toLowerCase(),
        );
        if (taken) {
          throw FormatException('There is already a playlist called $n');
        }
        op['name'] = n;
      case 'color':
        op['playlist'] = playlistId();
        final c = _color(body['color']);
        if (c == null) throw const FormatException('Not a colour');
        op['color'] = c;
      case 'delete':
        final id = playlistId();
        op['playlist'] = id;
        // The phone checks the name still matches, so a playlist renamed
        // there since is never deleted by mistake.
        op['name'] = playlists.firstWhere((p) => p['id'] == id)['name'];
      case 'add':
        op['playlist'] = playlistId();
        op['paths'] = paths();
        if ((op['paths'] as List).isEmpty) {
          throw const FormatException('No tracks to add');
        }
      case 'remove':
        op['playlist'] = playlistId();
        final p = body['path'];
        if (p is! String || p.isEmpty) {
          throw const FormatException('Which track?');
        }
        op['path'] = p;
      case 'order':
        op['playlist'] = playlistId();
        op['paths'] = [
          for (final p in (body['paths'] as List? ?? const []))
            if (p is String) p,
        ];
      default:
        throw FormatException('Unknown edit: $kind');
    }
    // A newer reorder of the same playlist replaces the older one.
    if (kind == 'order') {
      pending.removeWhere(
        (o) => o['op'] == 'order' && o['playlist'] == op['playlist'],
      );
    }
    op['id'] = 'e${++_seq}';
    op['at'] = _now().millisecondsSinceEpoch;
    pending.add(op);
    _saveOps();
    onQueued?.call();
    return op;
  }

  /// Take back an edit the phone hasn't applied yet.
  bool cancel(String id) {
    final n = pending.length;
    pending.removeWhere((o) => o['id'] == id);
    if (pending.length == n) return false;
    _saveOps();
    return true;
  }

  /// The phone applied (or refused) these edits.
  void ack(List results) {
    final done = <String, Map>{
      for (final r in results)
        if (r is Map && r['id'] is String) r['id'] as String: r,
    };
    final now = _now().millisecondsSinceEpoch;
    pending.removeWhere((o) {
      final r = done[o['id']];
      if (r == null) return false;
      if (r['ok'] != true) {
        failures.add({
          'op': o,
          'error': _str(r['error'] ?? 'The phone refused it'),
          'at': now,
        });
      }
      return true;
    });
    if (failures.length > 10) failures.removeRange(0, failures.length - 10);
    // The phone resends its snapshot after applying, so the new playlists
    // show with their real ids; until then the optimistic view stands.
    _saveOps();
  }

  void dismissFailures() => failures.clear();

  void _saveOps() {
    try {
      atomicWrite(_opsFile, jsonEncode({'seq': _seq, 'pending': pending}));
    } catch (_) {}
  }

  // ── what the page sees ──────────────────────────────────────────────────

  /// The playlists with the pending edits applied, each marked with what's
  /// waiting.
  List<Map<String, Object?>> _view() {
    final out = [
      for (final p in playlists)
        {...p, 'paths': List<String>.of(p['paths'] as List<String>)},
    ];
    Map<String, Object?>? find(Object? id) {
      for (final p in out) {
        if (p['id'] == id) return p;
      }
      return null;
    }

    void mark(Map<String, Object?> p, String id) =>
        p['waiting'] = [...(p['waiting'] as List? ?? const []), id];

    for (final o in pending) {
      final id = o['id'] as String;
      switch (o['op']) {
        case 'create':
          out.add({
            'id': id,
            'name': o['name'],
            'color': o['color'],
            'created': (o['at'] as int) ~/ 1000,
            'paths': [
              for (final x in o['paths'] as List? ?? const []) x as String,
            ],
            'new': true,
            'waiting': [id],
          });
        case 'rename':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['name'] = o['name'];
          mark(p, id);
        case 'color':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['color'] = o['color'];
          mark(p, id);
        case 'delete':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['deleting'] = true;
          mark(p, id);
        case 'add':
          final p = find(o['playlist']);
          if (p == null) continue;
          final have = (p['paths'] as List<String>).toSet();
          for (final x in o['paths'] as List) {
            if (have.add(x as String)) (p['paths'] as List<String>).add(x);
          }
          mark(p, id);
        case 'remove':
          final p = find(o['playlist']);
          if (p == null) continue;
          (p['paths'] as List<String>).remove(o['path']);
          mark(p, id);
        case 'order':
          final p = find(o['playlist']);
          if (p == null) continue;
          p['paths'] = _reorder(p['paths'] as List<String>, [
            for (final x in o['paths'] as List) x as String,
          ]);
          mark(p, id);
      }
    }
    return out;
  }

  /// [want] first (only those still in [have]), then the rest of [have] in
  /// their order. The phone does the same.
  static List<String> _reorder(List<String> have, List<String> want) {
    final h = have.toSet();
    final seen = <String>{};
    return [
      for (final p in want)
        if (h.contains(p) && seen.add(p)) p,
      for (final p in have)
        if (!seen.contains(p)) p,
    ];
  }

  int _seconds(List paths) {
    var s = 0;
    for (final p in paths) {
      s += (catalogue[p]?['d'] as int?) ?? 0;
    }
    return s;
  }

  /// For the event stream: the playlists without their tracks.
  Map<String, Object?> toJson() => {
    'known': known,
    'at': at,
    'device': device,
    'rev': rev,
    'tracks': catalogue.length,
    'pending': pending.length,
    'failures': failures,
    'playlists': [
      for (final p in _view())
        {
          'id': p['id'],
          'name': p['name'],
          'color': p['color'],
          'created': p['created'],
          'count': (p['paths'] as List).length,
          'seconds': _seconds(p['paths'] as List),
          'new': p['new'] == true,
          'deleting': p['deleting'] == true,
          'waiting': (p['waiting'] as List?)?.length ?? 0,
        },
    ],
  };

  /// One playlist with its tracks, as the page shows it.
  Map<String, Object?>? playlist(Object? id) {
    for (final p in _view()) {
      if ('${p['id']}' != '$id') continue;
      final waitingPaths = <String>{
        for (final o in pending)
          if (o['op'] == 'add' && o['playlist'] == p['id'])
            for (final x in o['paths'] as List) x as String,
        if (p['new'] == true) ...(p['paths'] as List<String>),
      };
      return {
        ...p,
        'paths': null,
        'tracks': [
          for (final path in p['paths'] as List<String>)
            {
              ...?catalogue[path],
              'p': path,
              if (!catalogue.containsKey(path)) 'missing': true,
              if (waitingPaths.contains(path)) 'waiting': true,
            },
        ],
        'seconds': _seconds(p['paths'] as List),
      };
    }
    return null;
  }

  /// Tracks in the phone's library matching every word of [query] (title,
  /// artist, album, file name).
  List<Map<String, Object?>> search(String query, {int limit = 60}) {
    final words = query
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return const [];
    final out = <Map<String, Object?>>[];
    for (final t in catalogue.values) {
      final hay = '${t['t']} ${t['a']} ${t['al']} ${t['p']}'.toLowerCase();
      if (words.every(hay.contains)) {
        out.add(t);
        if (out.length >= limit) break;
      }
    }
    return out;
  }

  /// What the phone pulls.
  List<Map<String, Object?>> get wire => [
    for (final o in pending)
      {
        for (final e in o.entries)
          if (e.key != 'at') e.key: e.value,
      },
  ];
}
