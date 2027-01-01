import 'dart:async';
import 'dart:convert';

import 'package:maian_native/maian_native.dart';
import 'package:sqlite3/sqlite3.dart';

import '../data/library_repository.dart';
import '../library/smart_playlists.dart';
import '../stations/station.dart';
import 'companion_client.dart';

/// What the phone gives the Mac besides the library itself (which travels by
/// the library sync, `library_sync.dart`, since 4.5): a health report, and
/// the few playlist edits only this phone can make because they need its
/// station graph: a smart playlist made on the Mac, a live one refilled, a
/// walk extended. Plain playlist edits are made on the Mac directly and
/// reach the phone by sync.
abstract class CompanionLibrary {
  /// The health report (`device`, `battery`, `storage`, `library`, `app`).
  Future<Map<String, Object?>> health();

  /// Something changed in this library (once per write): a reason to sync.
  Stream<void> get changes;

  /// Do what the Mac asked, in order; one result per ask: `{id, ok,
  /// error?}`. A playlist is named by its `uid`.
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
        final byUid = await repo.read(playlistUidsJob);
        int target() {
          final u = o['uid'];
          final p = u is String ? byUid[u] : null;
          if (p == null || !playlists.containsKey(p)) {
            throw const _Refused('That playlist is no longer on the phone');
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

        switch (o['op']) {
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
            // `from`: a fresh walk from one of its songs, on any playlist
            // the user edits; without it, the walk carries on.
            final from = o['from'] is String ? o['from'] as String : null;
            final rule = from == null
                ? ruleOf(pid)
                : SmartRule.decode(playlists[pid]!.rule);
            if (rule != null && rule.live) {
              throw const _Refused('Only a walk can be extended');
            }
            final have = [
              for (final t in await repo.tracksInPlaylist(pid)) t.path,
              ...await repo.missingPlaylistPaths(pid),
            ];
            final more = await extendWalk(
              rule,
              graphs,
              have: have,
              from: from,
              count: ((o['count'] as num?)?.toInt() ?? 10).clamp(1, 100),
            );
            if (more.isEmpty) {
              throw const _Refused('The walk has nowhere further to go');
            }
            await repo.addTracksToPlaylist(pid, more);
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
    // As the artists: the table also has the albums of which nothing is here.
    'albums': one('SELECT COUNT(*) FROM albums WHERE track_count > 0'),
    'artists': one('SELECT COUNT(*) FROM artists WHERE album_count > 0'),
    'playlists': one('SELECT COUNT(*) FROM playlists'),
    'seconds': secs,
    'formats': formats,
    'analysed': analysed,
    'plays_7d': plays,
  };
}

/// Each playlist's uid and row id: the Mac names a playlist by its uid.
Map<String, int> playlistUidsJob(Database db) => {
  for (final r in db.select('SELECT uid, id FROM playlists'))
    if (r['uid'] is String) r['uid'] as String: r['id'] as int,
};
