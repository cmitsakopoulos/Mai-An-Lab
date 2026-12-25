import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/library_repository.dart';

/// main.py's `refresh_walk_models`: the coalesced rebuild every write of an
/// artist's genres or country goes through before auto-play sees it.
class MetadataService {
  MetadataService({
    required this.repository,
    required this.reloadLibrary,
    this.refreshDebounce = const Duration(milliseconds: 1500),
  });

  final LibraryRepository? Function() repository;

  /// The library's rows and station graphs reloaded (album genres and the
  /// artist graph follow the artists' genres).
  final Future<void> Function() reloadLibrary;
  final Duration refreshDebounce;

  Future<Map<String, Object?>>? _refreshing;
  Timer? _refreshTimer;
  final _refreshWaiters = <Completer<Map<String, Object?>>>[];

  /// `_do_refresh_walk_models` and the station rebuild, now.
  Future<Map<String, Object?>> refreshNow() async {
    final repo = repository();
    if (repo == null) return const {};
    final prior = _refreshing;
    if (prior != null) await prior;
    final run = () async {
      final out = await repo.refreshWalkModels();
      try {
        await reloadLibrary();
      } catch (e) {
        debugPrint('library reload after metadata refresh failed: $e');
      }
      return out;
    }();
    _refreshing = run;
    try {
      return await run;
    } finally {
      if (identical(_refreshing, run)) _refreshing = null;
    }
  }

  /// `refresh_walk_models`: a coalesced rebuild after any such write.
  /// Calls inside the debounce window collapse into one; the future
  /// completes when the rebuild has landed ("Auto-Play updated" is true).
  Future<Map<String, Object?>> refreshWalkModels() {
    final c = Completer<Map<String, Object?>>();
    _refreshWaiters.add(c);
    _refreshTimer?.cancel();
    _refreshTimer = Timer(refreshDebounce, () async {
      final waiters = List.of(_refreshWaiters);
      _refreshWaiters.clear();
      Map<String, Object?> out;
      try {
        out = await refreshNow();
      } catch (e) {
        debugPrint('refresh_walk_models failed: $e');
        out = const {};
      }
      for (final w in waiters) {
        w.complete(out);
      }
    });
    return c.future;
  }

  void dispose() {
    _refreshTimer?.cancel();
  }
}
