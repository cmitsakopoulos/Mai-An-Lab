import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:maian_native/maian_native.dart';
import 'package:sqlite3/sqlite3.dart';

import '../data/companion_log.dart';
import '../data/library_repository.dart';
import '../library/browse_controller.dart' show PlaylistOrder;
import '../library/smart_playlists.dart';
import '../stations/station.dart';
import 'companion_client.dart';

/// What the phone shares with the Mac companion (companion v2, see
/// mai_an_mac/docs/COMPANION_V2_PLAN.md): a health report, its playlists
/// with a slim catalogue of the library, and the playlist edits made on
/// the Mac, applied here through the app's own playlist code. The phone
/// stays the source of truth: the Mac only ever sees what is sent.
abstract class CompanionLibrary {
  /// The health report (`device`, `battery`, `storage`, `library`, `app`).
  Future<Map<String, Object?>> health();

  /// A cheap fingerprint of the playlists and the catalogue: the snapshot
  /// is only sent when the Mac's copy has a different one.
  Future<String> rev();

  /// `{rev, playlists: [{id, name, color, created, paths}], tracks: [{p, t,
  /// a, al, d, f}]}`. With [withLog], also where the change log stands
  /// (`epoch`, `seq`) and every play (`plays`), read together, for a Mac
  /// that takes deltas.
  Future<Map<String, Object?>> snapshot({bool withLog = false});

  /// The change log's `{epoch, seq}` (step 6b); empty without one.
  Future<Map<String, Object?>> logState();

  /// The log's rows after [from] (`companionDeltaJob`).
  Future<Map<String, Object?>> delta(String epoch, int from);

  /// The Mac holds [epoch] up to [seq]: the log can drop those rows.
  Future<void> acked(String epoch, int seq);

  /// Something the Mac copies changed here.
  Stream<void> get changes;

  /// Apply the Mac's edits in order; one result per edit: `{id, ok,
  /// error?}`.
  Future<List<Map<String, Object?>>> apply(List<Map<String, Object?>> ops);
}

/// [CompanionLibrary] over the open library.
class RepoCompanionLibrary implements CompanionLibrary {
  RepoCompanionLibrary({
    required this.repository,
    this.onPlaylistsChanged,
    this.device = MaianNative.deviceHealth,
    this.stations,
  });

  /// The station graphs, for seed walks the Mac asks for.
  final Future<StationSource?> Function()? stations;

  /// The library from main.dart's LibraryController: `library.repository`.
  final LibraryRepository? Function() repository;

  /// LibraryController.playlistsChangedElsewhere: the Playlists tab reloads.
  final void Function()? onPlaylistsChanged;
  final Future<Map<String, Object?>?> Function() device;

  @override
  Future<Map<String, Object?>> health() async {
    final repo = repository();
    final d = await device() ?? const {};
    num? n(String k) => d[k] as num?;
    return {
      'device': {
        'model': ?d['model'],
        'manufacturer': ?d['manufacturer'],
        'android': ?d['android'],
        'sdk': ?d['sdk'],
        'mem_total': ?n('mem_total'),
        'mem_free': ?n('mem_free'),
        'power_save': ?d['power_save'],
        'thermal': ?n('thermal'),
      },
      'battery': {
        'level': ?n('battery_level'),
        'charging': ?d['charging'],
        'plugged': ?d['plugged'],
        'temp': ?n('battery_temp'),
        'health': ?d['battery_health'],
        'cycles': ?n('battery_cycles'),
      },
      'storage': {'free': ?n('storage_free'), 'total': ?n('storage_total')},
      if (repo != null) 'library': await repo.read(libraryStatsJob),
      'app': {
        'version': CompanionClient.appHeaders['X-App-Version'] ?? '',
        'engine': CompanionClient.appHeaders['X-Engine-Version'] ?? '',
      },
    };
  }

  @override
  Future<String> rev() async {
    final repo = repository();
    if (repo == null) return '';
    return repo.read(libraryRevJob);
  }

  @override
  Future<Map<String, Object?>> snapshot({bool withLog = false}) async {
    final repo = _follow();
    if (repo == null) throw StateError('The library is not open');
    return repo.read(withLog ? librarySnapshotWithLogJob : librarySnapshotJob);
  }

  @override
  Future<Map<String, Object?>> logState() async {
    final repo = _follow();
    if (repo == null || !repo.writable) return const {};
    return repo.companionLogState();
  }

  @override
  Future<Map<String, Object?>> delta(String epoch, int from) async {
    final repo = _follow();
    if (repo == null) throw StateError('The library is not open');
    return repo.companionDelta(epoch, from);
  }

  @override
  Future<void> acked(String epoch, int seq) async {
    final repo = _follow();
    if (repo == null || !repo.writable) return;
    await repo.companionAck(epoch, seq);
  }

  final _changes = StreamController<void>.broadcast();
  LibraryRepository? _followed;
  StreamSubscription<void>? _sub;

  @override
  Stream<void> get changes {
    _follow();
    return _changes.stream;
  }

  /// The library reopens (a restore swaps the file): listen to the one
  /// open now.
  LibraryRepository? _follow() {
    final repo = repository();
    if (!identical(repo, _followed)) {
      _followed = repo;
      unawaited(_sub?.cancel());
      _sub = repo?.companionChanges.listen((_) => _changes.add(null));
    }
    return repo;
  }

  @override
  Future<List<Map<String, Object?>>> apply(
    List<Map<String, Object?>> ops,
  ) async {
    final repo = repository();
    final out = <Map<String, Object?>>[];
    var changed = false;
    for (final o in ops) {
      final id = o['id'];
      if (repo == null || !repo.writable) {
        out.add({'id': id, 'ok': false, 'error': 'The library is not open'});
        continue;
      }
      try {
        final playlists = {
          for (final p in await repo.allPlaylists('name')) p.id: p,
        };
        int target() {
          final p = (o['playlist'] as num?)?.toInt();
          if (p == null || !playlists.containsKey(p)) {
            throw const _Refused('That playlist is no longer on the phone');
          }
          return p;
        }

        /// A playlist whose songs may be edited by hand: not a live smart
        /// one (the phone refuses those edits too).
        int editable() {
          final p = target();
          if (SmartRule.decode(playlists[p]!.rule)?.live ?? false) {
            throw const _Refused(
              'It is a smart playlist that updates itself. Make it a plain '
              'playlist first',
            );
          }
          return p;
        }

        SmartRule ruleOf(int p) {
          final r = SmartRule.decode(playlists[p]!.rule);
          if (r == null) throw const _Refused('It is not a smart playlist');
          return r;
        }

        Future<StationSource?> graphs() async =>
            stations == null ? null : await stations!();

        Future<List<String>> known(Object? paths) async {
          final want = [
            for (final p in (paths as List? ?? const []))
              if (p is String) p,
          ];
          if (want.isEmpty) return want;
          final have = await repo.read(existingPathsJob(want));
          return [
            for (final p in want)
              if (have.contains(p)) p,
          ];
        }

        switch (o['op']) {
          case 'create':
            final name = '${o['name'] ?? ''}'.trim();
            if (name.isEmpty) throw const _Refused('The name is empty');
            final clash = playlists.values.any(
              (p) => (p.name ?? '').toLowerCase() == name.toLowerCase(),
            );
            if (clash) {
              throw _Refused('There is already a playlist called $name');
            }
            final pid = await repo.createPlaylist(name);
            if (o['color'] case final String c when c.isNotEmpty) {
              await repo.updatePlaylist(pid, color: c);
            }
            final paths = await known(o['paths']);
            if (paths.isNotEmpty) await repo.addTracksToPlaylist(pid, paths);
          case 'rename':
            final pid = target();
            final name = '${o['name'] ?? ''}'.trim();
            if (name.isEmpty) throw const _Refused('The name is empty');
            await repo.updatePlaylist(pid, name: name);
          case 'color':
            await repo.updatePlaylist(target(), color: '${o['color'] ?? ''}');
          case 'delete':
            final pid = target();
            // Renamed on the phone since: the Mac meant another playlist.
            if (playlists[pid]!.name != o['name']) {
              throw _Refused(
                'It was renamed on the phone to '
                '"${playlists[pid]!.displayName}"',
              );
            }
            await repo.deletePlaylist(pid);
          case 'add':
            final pid = editable();
            final paths = await known(o['paths']);
            if (paths.isEmpty) {
              throw const _Refused('Those tracks are no longer on the phone');
            }
            await repo.addTracksToPlaylist(pid, paths);
          case 'remove':
            await repo.removeTrackFromPlaylist(editable(), '${o['path']}');
          case 'order':
            await repo.reorderPlaylist(editable(), [
              for (final p in (o['paths'] as List? ?? const []))
                if (p is String) p,
            ]);
          case 'smart':
            // {name, color?, rule: {kind, size, seed?, focused?, genre?}}
            final name = '${o['name'] ?? ''}'.trim();
            if (name.isEmpty) throw const _Refused('The name is empty');
            if (playlists.values.any(
              (p) => (p.name ?? '').toLowerCase() == name.toLowerCase(),
            )) {
              throw _Refused('There is already a playlist called $name');
            }
            var rule = SmartRule.decode(jsonEncode(o['rule']));
            if (rule == null) throw const _Refused('That rule is unknown here');
            if (rule.kind == SmartKind.walk && rule.seedLabel == null) {
              final t = (await repo.tracksBrief([rule.seed ?? '']))[rule.seed];
              if (t != null) {
                rule = SmartRule(
                  kind: rule.kind,
                  size: rule.size,
                  seed: rule.seed,
                  seedLabel: '${t.title} · ${t.artist}',
                  focused: rule.focused,
                );
              }
            }
            final paths = await _resolve(rule, repo, graphs);
            if (paths.isEmpty) {
              throw const _Refused('Nothing matches yet');
            }
            final pid = await repo.createPlaylist(name);
            await repo.setPlaylistRule(pid, rule.encode());
            if (o['color'] case final String c when c.isNotEmpty) {
              await repo.updatePlaylist(pid, color: c);
            }
            await repo.addTracksToPlaylist(pid, paths);
          case 'refresh':
            // A live rule refilled, or a walk rebuilt; with size, resized.
            final pid = target();
            var rule = ruleOf(pid);
            if (o['size'] case final num n) {
              rule = rule.copyWith(size: n.toInt().clamp(1, 500));
              await repo.setPlaylistRule(pid, rule.encode());
            }
            await repo.replacePlaylistTracks(
              pid,
              await _resolve(rule, repo, graphs),
            );
          case 'extend':
            final pid = target();
            final rule = ruleOf(pid);
            if (rule.live) throw const _Refused('Only a walk can be extended');
            final have = [
              for (final t in await repo.tracksInPlaylist(pid)) t.path,
              ...await repo.missingPlaylistPaths(pid),
            ];
            final more = await extendWalk(
              rule,
              graphs,
              have: have,
              count: ((o['count'] as num?)?.toInt() ?? 10).clamp(1, 100),
            );
            if (more.isEmpty) {
              throw const _Refused('The walk has nowhere further to go');
            }
            await repo.addTracksToPlaylist(pid, more);
          case 'plain':
            await repo.setPlaylistRule(target(), null);
          case 'sort':
            final pid = editable();
            final by = PlaylistOrder.values.asNameMap()['${o['by']}'];
            if (by == null) throw const _Refused('Sort by what?');
            final tracks = [...await repo.tracksInPlaylist(pid)];
            if (by != PlaylistOrder.reverse) tracks.sort(by.compare);
            final order = [for (final t in tracks) t.path];
            await repo.reorderPlaylist(
              pid,
              by == PlaylistOrder.reverse ? order.reversed.toList() : order,
            );
          case 'duplicate':
            final pid = target();
            final name = await repo.freePlaylistName(
              '${o['name'] ?? '${playlists[pid]!.displayName} copy'}',
            );
            await repo.duplicatePlaylist(pid, name);
          case 'remove_missing':
            await repo.removeMissingFromPlaylist(target());
          default:
            throw _Refused('This app doesn\'t know "${o['op']}" edits');
        }
        changed = true;
        out.add({'id': id, 'ok': true});
      } on _Refused catch (e) {
        out.add({'id': id, 'ok': false, 'error': e.message});
      } catch (e) {
        out.add({'id': id, 'ok': false, 'error': '$e'});
      }
    }
    if (changed) onPlaylistsChanged?.call();
    return out;
  }
}

/// [resolveSmartRule], with a walk's problems as refusals the Mac shows.
Future<List<String>> _resolve(
  SmartRule rule,
  LibraryRepository repo,
  Future<StationSource?> Function() graphs,
) async {
  try {
    return await resolveSmartRule(rule, repo, graphs);
  } on SmartRuleException catch (e) {
    throw _Refused(e.message);
  }
}

class _Refused implements Exception {
  const _Refused(this.message);
  final String message;
}

// ── the queries (pure, so tests run them on a plain database) ─────────────

/// The library numbers for the Health page.
Map<String, Object?> libraryStatsJob(Database db) {
  int one(String sql) => (db.select(sql).first.values.first as int?) ?? 0;
  final secs =
      (db.select('SELECT TOTAL(duration) AS s FROM tracks').first['s'] as num)
          .round();
  final formats = <String, int>{
    for (final r in db.select(
      "SELECT LOWER(COALESCE(NULLIF(format, ''), '?')) AS f, COUNT(*) AS n "
      'FROM tracks GROUP BY 1 ORDER BY 2 DESC LIMIT 12',
    ))
      r['f'] as String: r['n'] as int,
  };
  final weekAgo =
      DateTime.now().subtract(const Duration(days: 7)).millisecondsSinceEpoch /
      1000;
  int plays = 0;
  try {
    plays =
        db.select(
              'SELECT COUNT(*) AS n FROM playback_history '
              // Listens only: 'played' is the assistant picking a track.
              "WHERE played_at >= ? AND event = 'completed'",
              [weekAgo],
            ).first['n']
            as int;
  } catch (_) {}
  int analysed = 0;
  try {
    analysed = one(
      'SELECT COUNT(*) FROM tracks t JOIN play_counts pc '
      'ON pc.track_path = t.path WHERE pc.features_version > 0',
    );
  } catch (_) {}
  return {
    'tracks': one('SELECT COUNT(*) FROM tracks'),
    'albums': one('SELECT COUNT(*) FROM albums'),
    'artists': one('SELECT COUNT(*) FROM artists'),
    'playlists': one('SELECT COUNT(*) FROM playlists'),
    'seconds': secs,
    'formats': formats,
    'analysed': analysed,
    'plays_7d': plays,
  };
}

/// The fingerprint: counts, sums and the playlist names, hashed.
String libraryRevJob(Database db) {
  final parts = <Object?>[
    ...db
        .select(
          'SELECT COUNT(*), COALESCE(MAX(id), 0), TOTAL(LENGTH(title)), '
          'TOTAL(album_id) FROM tracks',
        )
        .first
        .values,
    ...db
        .select(
          "SELECT COUNT(*), COALESCE(GROUP_CONCAT(id || ':' || name || ':' || "
          "COALESCE(color, ''), '|'), '') FROM playlists",
        )
        .first
        .values,
    ...db
        .select(
          'SELECT COUNT(*), COALESCE(MAX(id), 0), '
          'TOTAL(id * (order_index + 1)) FROM playlist_tracks',
        )
        .first
        .values,
    if (_hasRules(db))
      ...db
          .select(
            "SELECT COALESCE(GROUP_CONCAT(playlist_id || ':' || rule, '|'), '') "
            'FROM playlist_rules',
          )
          .first
          .values,
  ];
  return sha1.convert(utf8.encode(parts.join('\u0001'))).toString();
}

/// The playlists (only tracks still in the library, as the phone shows
/// them) and the catalogue the Mac searches to add tracks.
Map<String, Object?> librarySnapshotJob(Database db) {
  final paths = <int, List<String>>{};
  for (final r in db.select(
    'SELECT pt.playlist_id AS id, pt.track_path AS p FROM playlist_tracks pt '
    'JOIN tracks t ON t.path = pt.track_path '
    'ORDER BY pt.playlist_id, pt.order_index ASC',
  )) {
    (paths[r['id'] as int] ??= []).add(r['p'] as String);
  }
  final rules = <int, String>{
    if (_hasRules(db))
      for (final r in db.select('SELECT playlist_id, rule FROM playlist_rules'))
        r['playlist_id'] as int: r['rule'] as String,
  };
  final missing = <int, int>{
    for (final r in db.select(
      'SELECT playlist_id AS id, COUNT(*) AS n FROM playlist_tracks '
      'WHERE track_path NOT IN (SELECT path FROM tracks) GROUP BY playlist_id',
    ))
      r['id'] as int: r['n'] as int,
  };
  return {
    'rev': libraryRevJob(db),
    'playlists': [
      for (final r in db.select(
        'SELECT id, name, color, created FROM playlists ORDER BY name COLLATE NOCASE',
      ))
        {
          'id': r['id'],
          'name': r['name'],
          'color': r['color'],
          'created': r['created'],
          'smart': ?rules[r['id']],
          'missing': ?missing[r['id']],
          'paths': paths[r['id']] ?? const <String>[],
        },
    ],
    'tracks': [
      for (final r in db.select(
        '${companionTrackSelect(db)} '
        'ORDER BY ar.name COLLATE NOCASE, al.title COLLATE NOCASE, '
        't.track_num, t.title',
      ))
        companionTrackRow(r),
    ],
  };
}

/// [librarySnapshotJob] plus the change log's `epoch` and `seq` and every
/// play, in one read so they agree.
Map<String, Object?> librarySnapshotWithLogJob(Database db) => {
  ...librarySnapshotJob(db),
  ...companionLogStateJob(db),
  'plays': companionAllPlays(db),
  'songs': companionAllSongs(db),
};

bool _hasRules(Database db) => db
    .select(
      "SELECT 1 FROM sqlite_master WHERE type = 'table' "
      "AND name = 'playlist_rules'",
    )
    .isNotEmpty;

/// Which of [paths] are tracks in the library.
Set<String> Function(Database) existingPathsJob(List<String> paths) => (db) {
  final out = <String>{};
  for (var i = 0; i < paths.length; i += 500) {
    final chunk = paths.sublist(i, (i + 500).clamp(0, paths.length));
    final marks = List.filled(chunk.length, '?').join(',');
    for (final r in db.select(
      'SELECT path FROM tracks WHERE path IN ($marks)',
      chunk,
    )) {
      out.add(r['path'] as String);
    }
  }
  return out;
};
