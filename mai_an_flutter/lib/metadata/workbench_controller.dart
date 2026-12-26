import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart' show Entities;
import 'package:mai_an_core/song_match.dart' show EditKind;

import '../core/py_text.dart';
import '../core/py_values.dart';
import '../data/library_repository.dart';
import '../data/metadata_queries.dart'
    show kGapBlocking, kGapNone, kGapSuggested;
import 'metadata_service.dart';

/// A snackbar's tone (`show_snackbar(color=…)`).
enum WbTone { info, success, warn, error }

/// What Settings → Metadata asks the user about artists: names that look
/// alike, countries that look wrong, genres the files have and the artist
/// lacks, and artists nothing is known of. Everything else is changed in the
/// Edit of a row in the Library (`edit_sheet.dart`).
class WorkbenchController extends ChangeNotifier {
  WorkbenchController({required this.repository, required this.service});

  final LibraryRepository? Function() repository;
  final MetadataService service;

  /// Snackbars for whichever screen shows the workbench.
  final _snacks = StreamController<(String, WbTone)>.broadcast();
  Stream<(String, WbTone)> get snacks => _snacks.stream;
  void _snack(String text, [WbTone tone = WbTone.info]) {
    if (!_snacks.isClosed) _snacks.add((text, tone));
  }

  // ── data ──
  List<Map<String, Object?>> allGaps = const [];
  List<Map<String, Object?>> reviewRows = const [];
  Map<String, List<Map<String, Object?>>> reviewByName = const {};
  bool loaded = false;

  LibraryRepository? get _repo {
    final r = repository();
    return r != null && r.writable ? r : null;
  }

  // ── loading ───────────────────────────────────────────────────────────────

  /// One full-library gap scan and the review rows. Calls while one is
  /// running share it.
  Future<void> reload() =>
      _reloading ??= _reload().whenComplete(() => _reloading = null);
  Future<void>? _reloading;

  Future<void> _reload() async {
    final repo = _repo;
    if (repo == null) {
      loaded = true;
      notifyListeners();
      return;
    }
    try {
      final everyone = await repo.metadataGapArtists(
        limit: 100000,
        everything: true,
      );
      allGaps = [
        for (final g in everyone)
          if (((g['gap_severity'] as int?) ?? 0) < kGapNone &&
              g['source'] != 'manual')
            g,
      ];
      reviewRows = await _buildReviewRows(repo);
      reviewByName = {
        for (final r in reviewRows)
          r['artist_name']! as String: (r['review']! as List)
              .cast<Map<String, Object?>>(),
      };
    } catch (e) {
      debugPrint('Metadata workbench load failed: $e');
    }
    loaded = true;
    notifyListeners();
  }

  /// `_build_review_rows`: the audit's flags and look-alike names, one row per artist, most tracks first.
  Future<List<Map<String, Object?>>> _buildReviewRows(
    LibraryRepository repo,
  ) async {
    final rows = <String, Map<String, Object?>>{};
    void add(Map<String, Object?> item, Map<String, Object?> reason) {
      final row = rows.putIfAbsent(
        item['artist_name']! as String,
        () => {...item, 'review': <Map<String, Object?>>[]},
      );
      (row['review']! as List).add(reason);
    }

    Map<String, List<Map<String, Object?>>> flags;
    List<Map<String, Object?>> dups;
    try {
      flags = await repo.auditFlags();
      dups = await repo.duplicateArtists();
    } catch (e) {
      debugPrint('Metadata audit failed: $e');
      flags = {};
      dups = [];
    }
    Future<Map<String, Object?>?> item(String name) async {
      final have = rows[name];
      if (have != null) return have;
      try {
        return await repo.artistWorkbenchItem(name);
      } catch (e) {
        debugPrint("Review: couldn't load $name: $e");
        return null;
      }
    }

    for (final MapEntry(key: name, value: fl) in flags.entries) {
      final it = await item(name);
      if (it == null) continue;
      for (final f in fl) {
        add(it, {'kind': 'audit', 'text': f['reason'], ...f});
      }
    }
    for (final dup in dups) {
      final it = await item(dup['alias']! as String);
      if (it != null) {
        add(it, {
          'kind': 'dup',
          'text': 'Same artist as ${dup['canonical']}?',
          ...dup,
        });
      }
    }
    final out = rows.values.toList();
    final idx = [for (var i = 0; i < out.length; i++) i]
      ..sort((a, b) {
        final c = _tracks(out[b]).compareTo(_tracks(out[a]));
        return c != 0 ? c : a.compareTo(b);
      });
    return [for (final i in idx) out[i]];
  }

  static int _tracks(Map<String, Object?> g) =>
      (g['track_count'] as num?)?.toInt() ?? 0;

  // ── derived ───────────────────────────────────────────────────────────────

  /// `_suggestion_rows`: artists whose files carry a genre they don't have.
  List<Map<String, Object?>> suggestionRows() => [
    for (final g in allGaps)
      if (g['gap_severity'] == kGapSuggested) g,
  ];

  /// `_suggestion_of`: the genres Accept would write.
  List<String> suggestionOf(Map<String, Object?> g) => [
    for (final f in ((g['source_genres'] as List?) ?? const []).take(3))
      pyLower('$f'),
  ];

  /// Artists nothing is known of: Auto-Play can't place them.
  List<Map<String, Object?>> unknownRows() => [
    for (final g in allGaps)
      if (g['gap_severity'] == kGapBlocking) g,
  ];

  /// `_fix_of`: the audit's own answer for a flagged row.
  Map<String, Object?>? fixOf(String name) {
    for (final r in reviewByName[name] ?? const <Map<String, Object?>>[]) {
      if (r['kind'] == 'audit' && pyTruthy(r['suggest_country'])) return r;
    }
    return null;
  }

  // ── writes ────────────────────────────────────────────────────────────────

  /// `_schedule_walk_refresh`: one rebuild per burst; "Auto-Play updated."
  /// once it has landed.
  void _scheduleWalkRefresh() {
    service.refreshWalkModels().then(
      (_) => _snack('Auto-Play updated.', WbTone.success),
      onError: (Object e) => debugPrint('walk refresh failed: $e'),
    );
  }

  /// `_accept`: each row's suggestion MERGED into what the artist has.
  Future<void> accept(List<String> names) async {
    final repo = _repo;
    if (repo == null) return;
    final byName = {for (final g in allGaps) g['artist_name']: g};
    var n = 0;
    for (final name in names) {
      final g = byName[name];
      if (g == null) continue;
      try {
        final genres = suggestionOf(g);
        if (genres.isEmpty) continue;
        await repo.bulkTagArtists([name], genre: genres.join(','));
        n++;
      } catch (e) {
        debugPrint('accept failed for $name: $e');
      }
    }
    await reload();
    if (n > 0) {
      _snack('Accepted $n suggestion${n != 1 ? 's' : ''}', WbTone.success);
      _scheduleWalkRefresh();
    }
  }

  /// `_apply_fixes`: the audit's own answer for each flagged row.
  Future<void> applyFixes(List<String> names) async {
    final repo = _repo;
    if (repo == null) return;
    var n = 0;
    for (final name in names) {
      final r = fixOf(name);
      if (r == null) continue;
      try {
        if (r['rule'] == 'collab') {
          await repo.setArtistsGenres(
            [name],
            [for (final x in (r['suggest_genres'] as List?) ?? const []) '$x'],
            country: r['suggest_country'] as String?,
          );
        } else {
          await repo.bulkTagArtists([
            name,
          ], country: r['suggest_country'] as String?);
        }
        n++;
      } catch (e) {
        debugPrint('fix failed for $name: $e');
      }
    }
    await reload();
    if (n > 0) {
      _snack('Fixed $n artist${n != 1 ? 's' : ''}', WbTone.success);
      _scheduleWalkRefresh();
    }
  }

  Future<void> _answer(
    LibraryRepository repo,
    String name,
    Map<String, Object?> r,
    String cc,
  ) async {
    switch (r['kind']) {
      case 'audit':
        await repo.dismissAuditFlag(name, r['rule']! as String, cc);
      case 'dup':
        await repo.rejectAliasPair(
          r['alias']! as String,
          r['canonical']! as String,
        );
    }
  }

  /// It is right as it is: the doubt [r] about [name] doesn't come again.
  Future<void> answerReview(String name, Map<String, Object?> r) async {
    final repo = _repo;
    if (repo == null) return;
    final row = reviewRows.where((g) => g['artist_name'] == name).firstOrNull;
    final cc = ((row?['country'] as String?) ?? '').toUpperCase();
    await _answer(repo, name, r, cc);
    await reload();
  }

  /// `_merge`.
  Future<void> merge(String alias, String canonical) async {
    final repo = _repo;
    if (repo == null) return;
    try {
      await repo.applyEdit(
        EditKind.artist,
        Entities.artistUid(Entities.keyOf(alias)),
        {'name': canonical},
      );
    } catch (e) {
      _snack("Couldn't merge: ${_msg(e)}", WbTone.error);
      return;
    }
    await reload();
    _snack(
      'Merged into $canonical. Its Edit in the Library separates them again.',
      WbTone.success,
    );
    _scheduleWalkRefresh();
  }

  @override
  void dispose() {
    _snacks.close();
    super.dispose();
  }
}

String _msg(Object e) {
  final s = '$e';
  return s.startsWith('DbWorkerException: ') ? s.substring(19) : s;
}
