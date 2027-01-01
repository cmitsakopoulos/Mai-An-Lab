import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart';

import '../data/library_repository.dart';
import 'companion_client.dart';

/// This phone's half of the library sync with the Mac (link protocol 3, 4.5).
///
/// The phone asks, over whatever link is up (LAN, USB cable or the remote
/// tunnel): core's [syncWith] pulls what the Mac has that this phone has not
/// seen and pushes what the Mac lacks, a page at a time, each page one
/// transaction. What it needs from here is the phone's database
/// ([_PhoneStore], over the library isolate) and the Mac's endpoint
/// ([CompanionClient.syncCall]).
class LibrarySyncer {
  LibrarySyncer({
    required this.repository,
    required this.deviceName,
    this.keepFormat,
    this.onChanged,
    this.onDownloads,
    this.page = kSyncDefaultLimit,
  });

  /// The library that is open now (a restore swaps it).
  final LibraryRepository? Function() repository;

  /// What this phone is called on the Mac.
  final Future<String> Function() deviceName;

  /// Optional per-device storage format to advertise in the phone's record
  /// (5.2 C7).
  final FormatProfile Function()? keepFormat;

  /// Something arrived from the Mac: the screens read the library again.
  final Future<void> Function()? onChanged;

  /// Only the household's downloads moved on, several times a second while
  /// one runs: the library needn't be read again. Unset, [onChanged] it is.
  final Future<void> Function()? onDownloads;

  final int page;

  bool _running = false;
  bool _again = false;

  /// What the round that is on does, null while none is: what the Hub draws
  /// on this phone's link and says. A round is mostly over in a blink, so
  /// this plays it slowly enough to be seen, and ends a moment after it.
  final step = ValueNotifier<SyncStep?>(null);
  final _show = SyncShow();
  Timer? _next;

  void _does(SyncStep? now) {
    now == null ? _show.end() : _show.add(now, hold: true);
    _play();
  }

  void _play() {
    _next?.cancel();
    _next = null;
    step.value = _show.now;
    if (_show.wait case final w?) _next = Timer(w, _play);
  }

  /// The round that is on (all that [run] was asked for while it was), for
  /// whoever wants to know how it goes: what [run] gives.
  Future<SyncReport?>? get current => _current;
  Future<SyncReport?>? _current;

  /// This phone's id in the catalogue, said when pairing (5.0 C.1) so a
  /// computer replaces its key when it pairs again. Null without a library.
  Future<String?> deviceUid() async {
    final repo = repository();
    if (repo == null) return null;
    try {
      return (await repo.syncHello(''))['device'] as String?;
    } catch (_) {
      return null;
    }
  }

  /// The last round that finished, and how the one running now stands.
  SyncReport? last;
  Object? lastError;

  /// When the last round finished without an error.
  DateTime? lastAt;

  /// Whether a round is on.
  bool get running => _running;

  /// One round with the Mac behind [c]. A request that comes while one is on
  /// makes it go once more when it ends (what changed meanwhile). Null when
  /// there is nothing to sync with (no library open, or a Mac that does not
  /// sync) or the round failed (see [lastError]).
  Future<SyncReport?> run(
    CompanionClient c, {
    bool Function()? stop,
    FormatProfile? keepFormat,
  }) {
    if (_running) {
      _again = true;
      return Future.value();
    }
    late final Future<SyncReport?> f;
    f = _rounds(c, stop, keepFormat).whenComplete(() {
      if (identical(_current, f)) _current = null;
    });
    return _current = f;
  }

  /// A round with [c], whichever computer is in use, once the one that is on
  /// has ended.
  Future<SyncReport?> alone(CompanionClient c) async {
    while (_current != null) {
      await _current;
    }
    return run(c);
  }

  Future<SyncReport?> _rounds(
    CompanionClient c,
    bool Function()? stop,
    FormatProfile? keepFormat,
  ) async {
    _running = true;
    _does(const SyncStep.comparing());
    SyncReport? report;
    try {
      do {
        _again = false;
        final repo = repository();
        if (repo == null || !repo.writable) break;
        final name = await deviceName();
        final fmt = keepFormat ?? this.keepFormat?.call();
        final here = _PhoneStore(repo, name, keepFormat: fmt?.wire);
        final one = await syncWith(
          here,
          RemoteStore(
            (op, body) => c.syncCall(op, body),
            device: await deviceUid(),
          ),
          page: page,
          stop: stop,
          onStep: _does,
        );
        last = report = report?.then(one) ?? one;
        lastError = null;
        lastAt = DateTime.now();
        if (one.changedHere) {
          try {
            await (here.onlyDownloads ? onDownloads ?? onChanged : onChanged)
                ?.call();
          } catch (e) {
            debugPrint('library sync: refreshing the screens failed: $e');
          }
        }
      } while (_again && report.complete);
    } catch (e) {
      lastError = e;
      debugPrint('library sync failed: $e');
      report = null;
    } finally {
      _running = false;
      _does(null);
    }
    return report;
  }
}

/// The phone's database as one side of a sync.
class _PhoneStore implements SyncStore {
  _PhoneStore(this.repo, this.name, {this.keepFormat});

  final LibraryRepository repo;
  final String name;
  final String? keepFormat;

  /// Nothing but the progress of download jobs has arrived.
  bool onlyDownloads = true;

  static Map<String, int> _vec(Object? v) => {
    if (v is Map)
      for (final e in v.entries) '${e.key}': (e.value as num).toInt(),
  };

  @override
  Future<SyncHello> hello({Map<String, int>? seen}) async =>
      SyncHello.fromJson(await repo.syncHello(name, keepFormat: keepFormat));

  @override
  Future<SyncPage> pull(Map<String, int> theirs, int limit) async =>
      SyncPage.fromJson(await repo.syncPull(theirs, limit));

  @override
  Future<Map<String, int>> accept(
    List<SyncRow> rows, {
    Map<String, int>? seen,
  }) async {
    if (rows.any((r) => r.entity != 'download_job')) onlyDownloads = false;
    return _vec(
      await repo.syncAccept([for (final r in rows) r.toJson()], seen),
    );
  }
}
