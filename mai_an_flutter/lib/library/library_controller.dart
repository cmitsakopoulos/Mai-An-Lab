import 'package:flutter/foundation.dart';

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/catalogue.dart' show CopiesElsewhere, DriveFile;

import '../analysis/dsp_analyser.dart' show PcmDecoder;
import '../analysis/library_analysis.dart';
import '../core/db_worker.dart';
import '../core/finite_job.dart';
import '../core/progress_notify.dart';
import '../data/browse_queries.dart' show AlbumRow;
import '../data/library_repository.dart';
import '../data/play_ledger.dart';
import '../player/autoplay.dart';
import '../stream/stream_path.dart';
import '../scan/library_scanner.dart';
import '../scan/scan_report.dart';
import '../stations/alternatives.dart';
import '../stations/station.dart';
import '../sync/companion_client.dart' show FeatureRow;
import '../sync/offload_library.dart';
import '../sync/drive_here.dart' show DriveLibrary;
import 'library_songs.dart';
import 'track_query.dart';

enum LoadState { loading, ready, error }

/// Which songs the Songs tab lists (4.5): the library is the same on every
/// device, the files are not. Chips over the list, kept whatever the sort.
/// [away], the songs this phone lacks, is for finding some to download: the
/// app doesn't open with it again (and a saved 'away', from the bar of 4.5,
/// reads as All).
enum LibraryScope {
  all('All'),
  here('On this phone'),
  away('Not on this phone');

  const LibraryScope(this.label);
  final String label;

  /// The scope saved as [name], or All.
  static LibraryScope parse(String? name) =>
      name?.trim() == here.name ? here : all;
}

/// State for the Tracks tab. In Flet the view mutated controls and called
/// `update()`; here the controller owns the state, and widgets rebuild from it
/// through ListenableBuilder.
///
/// Behaviour follows the Flet tracks tab (ui/views/library.py +
/// db_manager.get_all_tracks): same sort modes and default, same search
/// fallback to a "closest match" list. Search runs in memory on every
/// keystroke, so the Flet 300 ms debounce isn't needed.
class LibraryController extends ChangeNotifier
    implements AutoPlayLibrary, OffloadLibrary, AnalysisHost, DriveLibrary {
  LibraryController(
    this._open, {
    LibrarySort sort = LibrarySort.date,
    LibraryScope scope = LibraryScope.all,
    this.onScope,
    Future<String> Function()? libraryFolder,
    Future<PcmDecoder?> Function()? pcmDecoder,
  }) : _sort = sort,
       _scope = scope,
       _libraryFolder = libraryFolder,
       _pcmDecoder = pcmDecoder;

  final Future<PcmDecoder?> Function()? _pcmDecoder;

  /// The on-phone DSP compute (Settings → Database Management, the Network
  /// setup card, the "not analysed yet" notification's Analyse).
  late final DspAnalysis analysis = DspAnalysis(this, decoder: _pcmDecoder);

  /// library.py `_do_compute_dsp`: the Library's analysis, its snackbars
  /// on this screen's [messages].
  Future<void> analyseLibrary({bool userInitiated = true}) async {
    await analysis.run(
      DspEntry.library,
      userInitiated: userInitiated,
      notice: (n) {
        if (!_disposed) _messages.add(n.text);
      },
    );
    await refreshDspCoverage();
  }

  /// Live DSP feature coverage (cached on load, scan, and analysis finish)
  /// so Audio & DSP, Now Playing Auto-Play, etc. always know exact counts.
  int dspTotal = 0;
  int dspMissing = 0;
  int get dspAnalysed => (dspTotal - dspMissing).clamp(0, dspTotal);

  /// Optional callback returning `dsp.auto_analyse` from config. When true,
  /// newly indexed tracks trigger background on-phone DSP analysis automatically.
  bool Function()? autoAnalyseEnabled;

  Future<void> refreshDspCoverage() async {
    final repo = _repo;
    if (repo == null || _disposed) return;
    try {
      final (t, m) = await repo.featureCoverage();
      if (_disposed) return;
      if (t != dspTotal || m != dspMissing) {
        dspTotal = t;
        dspMissing = m;
        notifyListeners();
      }
    } catch (e) {
      debugPrint('DSP coverage refresh failed: $e');
    }
  }

  final Future<LibraryRepository> Function() _open;
  LibraryRepository? _repo;

  /// The folder a scan indexes, resolved fresh for each scan.
  final Future<String> Function()? _libraryFolder;

  /// Bumped each time the rows are reloaded from the database (after a
  /// scan), so the other views drop what they cached.
  int dataGeneration = 0;

  /// Bumped when playlists change outside the Library screen (edits made
  /// on the Mac companion), so the Playlists tab reloads its listing.
  int playlistGeneration = 0;
  void playlistsChangedElsewhere() {
    playlistGeneration++;
    notifyListeners();
  }

  /// One-off notices for the screen (scan results).
  Stream<String> get messages => _messages.stream;
  final _messages = StreamController<String>.broadcast();

  /// The scan banner (PLAN_SCAN_UI.md S1): where a scan the user sees is,
  /// then its done line for a moment. Only the banner listens to this, so
  /// a scan never rebuilds the rest of the Library.
  final scanState = ValueNotifier<ScanReport?>(null);
  Timer? _scanFold;

  /// How long the done line stays before the banner folds away.
  static const scanDoneFor = Duration(seconds: 3);

  /// A scan the user sees is running (the header's Stop, the Mac's
  /// rescan). Changes notify the controller; progress does not.
  bool get scanning => _scanning;
  bool _scanning = false;
  double? get scanProgress => scanState.value?.fraction;
  String get scanStatus => scanState.value?.line ?? '';

  /// The database is the port's own and may be written (a scan, the
  /// ledger drain); false for a LIBRARY_DB override.
  bool get canScan => _libraryFolder != null && (_repo?.writable ?? false);

  /// The database is the port's own: playlists and deletes may write it.
  bool get canWrite => _repo?.writable ?? false;

  /// The music folder scans index, or null where there is none.
  Future<String?> libraryFolderPath() async {
    final f = _libraryFolder;
    if (f == null) return null;
    try {
      return await f();
    } catch (_) {
      return null;
    }
  }

  LoadState state = LoadState.loading;
  String? error;
  Duration? loadTime;

  /// Every track, in the current sort order, with its search key alongside.
  /// Files at this phone only; the songs it lacks are in [_everything].
  List<(Track, String)> _sorted = const [];

  /// What a play, a queue or a playlist can use: the files here among
  /// [rows].
  List<Track> visible = const [];

  /// The Songs tab's rows: [visible] and the grey songs, by [scope] and the
  /// search.
  List<Track> rows = const [];

  /// Files here and songs without one, in the current sort order.
  List<(Track, String)> _everything = const [];
  List<Track> _grey = const [];

  LibraryScope _scope;
  LibraryScope get scope => _scope;

  /// Told when the scope changes, so the choice outlives the app.
  final void Function(LibraryScope)? onScope;

  /// Songs this phone lacks (grey rows), searched or not.
  List<Track> get grey => _grey;
  int get greyCount => _grey.length;

  /// Songs in the library, here or not.
  int get everything => _everything.length;

  /// How many [rows] are grey.
  int get greyRows => rows.length - visible.length;

  /// The songs by artist and album: made when first asked for after they
  /// changed, by [_resort] alone.
  LibrarySongs? _songs;
  LibrarySongs get _byWho =>
      _songs ??= LibrarySongs([for (final (t, _) in _sorted) t], _grey);

  /// The grey songs of an album or an artist, as the Library lists them.
  List<Track> greyOfAlbum(AlbumRow a) {
    final songs = _byWho.greyOfAlbum(a.id);
    return a.only == null
        ? songs
        : [
            for (final t in songs)
              if (a.has(t)) t,
          ];
  }

  List<Track> greyOfArtist(int artistId) => _byWho.greyOfArtist(artistId);

  List<Track> localOfArtist(int artistId) => _byWho.hereOfArtist(artistId);

  /// Albums of an artist that have songs but none here: they are not in the
  /// artist's own album count, which counts files at this phone.
  int greyOnlyAlbums(int artistId) => _byWho.greyOnlyAlbums(artistId);

  void setScope(LibraryScope scope) {
    if (scope == _scope) return;
    _scope = scope;
    if (scope != LibraryScope.away) onScope?.call(scope);
    _filter();
    notifyListeners();
  }

  LibrarySort _sort;
  LibrarySort get sort => _sort;
  String _rawQuery = '';

  /// True when [visible] is the fuzzy fallback, not real matches.
  bool closestMatch = false;

  /// The stations' graphs, once built.
  StationSource? graph;
  final Completer<StationSource?> _stations = Completer();

  /// Set when the station graphs couldn't be built (e.g. an older database
  /// without `play_counts.pca_coords`). The library stays usable without it.
  String? graphError;

  /// Auto-play can start from some track: at least one has coordinates.
  /// (Flet's chain-button availability check: some track is analysed.)
  @override
  bool get stationsAvailable => (graph?.length ?? 0) > 0;

  int get total => _sorted.length;

  /// Every track in the current sort order, ignoring the search.
  List<Track> get allTracks => [for (final (t, _) in _sorted) t];

  /// The search box is empty: Flet's "general view", where tapping a track
  /// that is already queued jumps to it instead of rebuilding the queue.
  bool get isGeneralView => queryWords(_rawQuery).isEmpty;

  /// The search box as typed. One box serves every library view, as in Flet.
  String get query => _rawQuery;

  /// The open database, once loaded (the other library views query it).
  @override
  LibraryRepository? get repository => _repo;

  /// Albums (or, with [byArtist], artists) with a track matching every word:
  /// the Flet album and artist searches also match through their tracks
  /// (`fts_search`). The songs this phone lacks count too, so an album
  /// that is only elsewhere is found by its songs' titles.
  Set<int> idsWithMatchingTracks(List<String> words, {bool byArtist = false}) {
    final out = <int>{};
    for (final (t, key) in _everything) {
      final ids = byArtist ? t.artistIds : [?t.albumId];
      if (!out.containsAll(ids) && words.every(key.contains)) out.addAll(ids);
    }
    return out;
  }

  Future<void> load() async {
    final sw = Stopwatch()..start();
    try {
      final repo = _repo = await _open();
      final tracks = await repo.allTracks();
      _resort(tracks, await _greyOf(repo));
      state = LoadState.ready;
      loadTime = sw.elapsed;
      notifyListeners();
    } catch (e) {
      state = LoadState.error;
      error = '$e';
      if (!_stations.isCompleted) _stations.complete(null);
      notifyListeners();
      return;
    }
    // The list is usable already; the graph arrives a moment later, and a
    // failure here only disables auto-play.
    try {
      graph = await _repo!.stations();
    } on DbWorkerException catch (e) {
      graphError = e.message;
    } catch (e) {
      graphError = '$e';
    }
    if (!_stations.isCompleted) _stations.complete(graph);
    await refreshDspCoverage();
    notifyListeners();
  }

  /// Keeps a sort picked in the Library, as one picked in Settings is.
  void Function(LibrarySort sort)? onSortPicked;

  void pickSort(LibrarySort sort) {
    if (sort == _sort) return;
    setSort(sort);
    onSortPicked?.call(sort);
  }

  void setSort(LibrarySort sort) {
    if (sort == _sort) return;
    _sort = sort;
    _resort([for (final (t, _) in _sorted) t], _grey);
    notifyListeners();
  }

  void setQuery(String q) {
    if (q == _rawQuery) return;
    _rawQuery = q;
    _filter();
    notifyListeners();
  }

  /// The songs [repo] has no file of here; an unreadable catalogue just has
  /// none to show.
  Future<List<Track>> _greyOf(LibraryRepository repo) async {
    try {
      return await repo.greyTracks();
    } catch (e) {
      debugPrint('grey songs failed: $e');
      return const [];
    }
  }

  void _resort(List<Track> tracks, List<Track> grey) {
    _songs = null;
    _grey = grey;
    // The last of them came: nothing is left to list there.
    if (grey.isEmpty && _scope == LibraryScope.away) _scope = LibraryScope.all;
    _sorted = [for (final t in sortTracks(tracks, _sort)) (t, searchKey(t))];
    _everything = grey.isEmpty
        ? _sorted
        : [
            for (final t in sortTracks([...tracks, ...grey], _sort))
              (t, searchKey(t)),
          ];
    _filter();
  }

  void _filter() {
    final words = queryWords(_rawQuery);
    closestMatch = false;
    final pool = switch (_scope) {
      LibraryScope.all => _everything,
      LibraryScope.here => _sorted,
      LibraryScope.away => [
        for (final row in _everything)
          if (!row.$1.onPhone) row,
      ],
    };
    if (words.isEmpty) {
      rows = [for (final (t, _) in pool) t];
    } else {
      rows = [
        for (final (t, key) in pool)
          if (words.every(key.contains)) t,
      ];
      if (rows.isEmpty) {
        rows = closestMatches([for (final (t, _) in pool) t], _rawQuery.trim());
        closestMatch = true;
      }
    }
    visible = _grey.isEmpty
        ? rows
        : [
            for (final t in rows)
              if (t.onPhone) t,
          ];
  }

  // ── AutoPlayLibrary ──────────────────────────────────────────────────────

  /// The station graphs once built (the latest, after a scan); null when
  /// they couldn't be.
  Future<StationSource?> stations() async {
    await _stations.future;
    return graph;
  }

  /// Inserts completed downloads directly into the catalogue (5.2 C2) and
  /// refreshes library views without walking the whole library folder.
  Future<bool> catalogueTracks(List<ScannedTrack> tracks) async {
    final repo = _repo;
    if (tracks.isEmpty || repo == null || !repo.writable) return false;
    await onDownloadedFiles?.call([for (final t in tracks) t.path]);
    await repo.insertTracksBatch(tracks, const {});
    // The transaction committed. A view refresh error must not make the
    // caller roll back a file already referenced by the catalogue.
    try {
      scanGeneration++;
      await reload();
      onIndexed?.call();
      await refreshDspCoverage();
    } catch (error) {
      debugPrint('Refreshing downloaded tracks failed: $error');
    }
    return true;
  }

  /// library.py `start_scan` (a scan the user asked for): index the library
  /// folder, then reload every view. `_on_scan_complete`'s snackbar says
  /// how it went.
  ///
  /// [quiet] is the scan nobody asked for, after downloads or Mac transfers
  /// land: no banner and no snackbar. When it indexed anything, the "not
  /// analysed yet" card follows (`_announce_unanalysed`).
  Future<void> scan({bool quiet = false, bool userInitiated = true}) async {
    final repo = _repo;
    final folder = _libraryFolder;
    if (_scanBusy || repo == null || folder == null || !repo.writable) return;
    _scanBusy = true;
    if (!quiet) {
      _scanFold?.cancel();
      _scanning = true;
      scanState.value = const ScanReport(ScanStage.starting);
      notifyListeners();
    }
    int? count;
    FiniteJob? execution;
    LibraryScanner? scanner;
    String? pauseReason;
    var failed = false;
    void stop(String reason) {
      pauseReason = reason;
      scanner?.stop();
    }

    if (!quiet &&
        userInitiated &&
        defaultTargetPlatform == TargetPlatform.iOS) {
      _cancelScan = () => stop('Library scan cancelled.');
    }
    try {
      execution = await FiniteJob.begin(
        'scan',
        'Scanning music library',
        stop,
        userInitiated: !quiet && userInitiated,
      );
      if (pauseReason == null) {
        final target = await folder();
        scanner = LibraryScanner(
          targetFolder: target,
          repo: repo,
          onInsertedNew: onScannedNewFiles == null
              ? null
              : (paths) async => await onScannedNewFiles!(paths),
          onReport: (r) {
            if (quiet || _disposed) return;
            execution?.progress(((r.fraction ?? 0) * 100).round(), 100, r.line);
            scanState.value = r;
          },
        );
        if (pauseReason == null) count = await scanner.run();
      }
      if (pauseReason != null) {
        count = null;
        _messages.add('$pauseReason Run Scan again to continue.');
      }
    } catch (e) {
      // Flet's error boundary reports it; the banner must not stick.
      debugPrint('library scan failed: $e');
      failed = true;
      _messages.add('Scan failed: ${e is DbWorkerException ? e.message : e}');
    } finally {
      _cancelScan = null;
      await execution?.end(success: count != null && pauseReason == null);
    }
    _scanBusy = false;
    _scanning = false;
    scanGeneration++;
    if (pauseReason != null || _disposed) {
      scanState.value = null;
      notifyListeners();
      return;
    }
    final outcome = scanner?.outcome ?? const ScanOutcome();
    // Nothing changed: the list on screen is already right (S4).
    if (failed || outcome.changedAnything) {
      if (!quiet) {
        scanState.value = const ScanReport(
          ScanStage.tidying,
          label: 'Updating your library…',
        );
      }
      await reload();
    } else {
      notifyListeners();
    }
    // library.py `_on_scan_complete`: a scan that indexed anything may have
    // brought new artists — the automatic metadata trigger.
    if ((count ?? 0) > 0) onIndexed?.call();
    if (outcome.changedAnything) await refreshDspCoverage();
    if ((count ?? 0) > 0) {
      if ((autoAnalyseEnabled?.call() ?? false) &&
          dspMissing > 0 &&
          !analysis.running) {
        cancelAlert('scan');
        unawaited(analyseLibrary(userInitiated: false));
      } else if (quiet) {
        await _announceUnanalysed(repo);
      }
    }
    if (quiet || _disposed) return;
    if (failed) {
      scanState.value = null;
      return;
    }
    final done = ScanReport(
      ScanStage.done,
      label: outcome.summary,
      detail:
          '${countLabel(total)} ${total == 1 ? 'song' : 'songs'} on this phone',
    );
    lastScan = done;
    scanState.value = done;
    _scanFold = Timer(scanDoneFor, () {
      if (!_disposed && identical(scanState.value, done)) {
        scanState.value = null;
      }
    });
  }

  /// The last scan's done line ("Added 36 songs", "Nothing new").
  ScanReport? lastScan;

  /// Index the exact completed iPhone transfer, including playable files without tags.
  Future<void> importDownloadedFile(String path) =>
      importDownloadedFiles([path]);

  Future<void> importDownloadedFiles(List<String> paths) async {
    final repo = _repo;
    if (repo == null || !repo.writable) throw StateError('Library unavailable');
    final rows = await Isolate.run(() {
      final batch = [
        for (final path in paths)
          (path, File(path).lastModifiedSync().microsecondsSinceEpoch / 1e6),
      ];
      return readTagsBatch(batch, imported: true);
    });
    if (rows.isEmpty) throw const FormatException('Unreadable audio');
    await onDownloadedFiles?.call(paths);
    await repo.insertTracksBatch(rows, await repo.artistAliases());
    await reload();
    onIndexed?.call();
  }

  /// A scan is running, the user's or a quiet one (library.py
  /// `_is_scanning`).
  bool _scanBusy = false;
  VoidCallback? _cancelScan;
  VoidCallback? get cancelScan => _cancelScan;

  /// A scan indexed something: what the new songs lack may be looked up.
  void Function()? onIndexed;

  /// Downloaded files about to be added to the library (awaited before the
  /// catalogue insert so iPhone sharing classifies them before any refresh).
  FutureOr<void> Function(List<String> paths)? onDownloadedFiles;

  /// Truly new files discovered in the library folder by [LibraryScanner]
  /// (iPhone sharing uses this to keep eligible post-opt-in additions shared).
  FutureOr<void> Function(List<String> paths)? onScannedNewFiles;

  /// Bumped whenever a library scan completes so Jarvis can re-greet if
  /// needed (assistant.py `_init_greeted = False`).
  int scanGeneration = 0;

  /// `track_graph.graph_status` for the assistant's init check.
  Future<GraphStatus?> graphStatus() async => _repo?.graphStatus();

  /// library.py `_announce_unanalysed`: until new tracks are analysed,
  /// auto-play and the similar-track picks can't use them, and nothing
  /// outside the Library says so. Its Analyse button starts the on-phone
  /// analysis (`library:analyse`).
  Future<void> _announceUnanalysed(LibraryRepository repo) async {
    if (analysis.running) return;
    final int n;
    try {
      n = (await repo.featureCoverage()).$2;
    } catch (e) {
      debugPrint('unanalysed-track count failed: $e');
      return;
    }
    if (n == 0) {
      cancelAlert('scan');
      return;
    }
    final many = n != 1;
    postAlert(
      'scan',
      'New music in your library',
      '$n track${many ? 's' : ''} ${many ? 'are' : 'is'} not analysed yet, '
          "so auto-play and similar-track picks can't use "
          '${many ? 'them' : 'it'}.',
      navigateTo: 'library',
      action: ('Analyse', 'library:analyse'),
      icon: 'dsp',
    );
  }

  /// Error shown when deleting a file fails with EPERM / EACCES.
  @visibleForTesting
  static String deletePermissionError({bool? ios}) => (ios ?? Platform.isIOS)
      ? "Permission denied: iOS didn't allow deleting this file. "
            'Check folder access in Settings → Storage.'
      : "Permission denied: Android requires 'Manage All Files' "
            'access to delete files.';

  /// Deletes the file at [path]: null when it's gone (or was), else what to
  /// tell the person.
  Future<String?> _deleteFile(
    String path, {
    Future<void> Function(String)? delete,
    bool? ios,
  }) async {
    try {
      if (delete != null) {
        await delete(path);
      } else {
        final f = File(path);
        if (await f.exists()) {
          await f.delete();
        } else {
          // Gone from disk already: the rows still go.
          debugPrint('delete: file not found on disk: $path');
        }
      }
      return null;
    } on FileSystemException catch (e) {
      final code = e.osError?.errorCode;
      if (code == 1 || code == 13) {
        // EPERM / EACCES: Python's PermissionError.
        return deletePermissionError(ios: ios);
      }
      return 'Could not delete: ${e.osError?.message ?? e.message}';
    }
  }

  /// Exercises [_deleteFile]'s error path in tests.
  @visibleForTesting
  Future<String?> deleteFileForTesting(
    String path, {
    Future<void> Function(String)? delete,
    bool? ios,
  }) => _deleteFile(path, delete: delete, ios: ios);

  /// The other places the song of the file at [path] is held, by name; empty
  /// when this phone has the only copy anywhere.
  Future<List<String>> otherCopies(String path) async {
    final repo = _repo;
    if (repo == null) return const [];
    try {
      return await repo.otherCopies(path);
    } catch (e) {
      debugPrint('copies of $path failed: $e');
      return const [];
    }
  }

  /// Told the song whose last file here is about to go, so that this phone
  /// stops wanting it: marked still, it would come straight back.
  Future<void> Function(String uid)? onLetGo;

  /// What [removeFromDevice] says when it worked.
  static const removedFromPhone = 'Removed from this phone.';

  /// The last-copy rule (5.0 D.4) for this phone's file at [path]: its
  /// bytes are hashed now (and the hash kept, so it syncs), then weighed
  /// against what the other devices hold of the song. Null when it can't
  /// be told (a read-only library, or a file the catalogue doesn't list).
  @override
  Future<CopiesElsewhere?> lastCopy(String path) async {
    final repo = _repo;
    if (repo == null || !repo.writable) return null;
    try {
      final j = await repo.lastCopy(path, await hashOf(path));
      return j == null ? null : CopiesElsewhere.fromJson(j);
    } catch (e) {
      debugPrint('last-copy check of $path failed: $e');
      return null;
    }
  }

  /// Keep [hashes] (by path) of this phone's files, worked out for another
  /// device; this phone's catalogue id, or null when the library is
  /// read-only.
  @override
  Future<String?> keepFileHashes(Map<String, String> hashes) async {
    final repo = _repo;
    if (repo == null || !repo.writable) return null;
    return repo.keepFileHashes(hashes);
  }

  /// The SHA-256 of the file at [path] as lower-case hex, off the UI
  /// isolate; null when it can't be read. The same as the computers'.
  static Future<String?> hashOf(String path) => Isolate.run(() async {
    try {
      return (await sha256.bind(File(path).openRead()).first).toString();
    } on FileSystemException {
      return null;
    }
  });

  /// Why a file stays on this phone under the last-copy rule ([c] not
  /// safe), in a sentence or two.
  static String whyKept(CopiesElsewhere c) {
    String names(List<String> l) => l.length > 2
        ? '${l.sublist(0, l.length - 1).join(', ')} and ${l.last}'
        : l.join(' and ');
    if (c.only) return 'This phone has the only copy of it anywhere.';
    return [
      'No other device is known to hold this exact file.',
      if (c.other.isNotEmpty)
        '${names(c.other)} ${c.other.length == 1 ? 'has' : 'have'} a file '
            'of it, but not the same one (another version, or its tags were '
            'changed there).',
      if (c.unchecked.isNotEmpty)
        '${names(c.unchecked)} ${c.unchecked.length == 1 ? 'has' : 'have'} '
            'a file of it that hasn’t been checked yet: try again while '
            '${c.unchecked.length == 1 ? 'it is' : 'they are'} connected.',
    ].join(' ');
  }

  /// The music files of this phone, for Check this drive (5.3).
  @override
  Future<List<DriveFile>?> driveFiles() async {
    final repo = _repo;
    return repo == null || !repo.writable ? null : repo.driveFiles();
  }

  @override
  Future<List<String>> freeUpOrder(Set<String> keep) async =>
      await _repo?.freeUpOrder(keep) ?? const [];

  @override
  Future<int> removeHere(
    List<String> paths, {
    void Function(String path)? release,
  }) async {
    final repo = _repo;
    if (repo == null || !repo.writable) {
      throw StateError('The library is read-only');
    }
    final gone = <String>[];
    for (final path in paths) {
      release?.call(path);
      if (await _deleteFile(path) == null) gone.add(path);
    }
    if (gone.isNotEmpty) {
      await repo.deleteTracksByPaths(gone);
      await reload();
    }
    return gone.length;
  }

  static int _bytesOf(List<String> paths) {
    var n = 0;
    for (final p in paths) {
      try {
        n += File(p).lengthSync();
      } on FileSystemException {
        // Not there: nothing to free.
      }
    }
    return n;
  }

  /// Free up space (5.0 D.5): this phone's files go, the song played
  /// longest ago first (songs in [keep] passed over), each only when
  /// another device holds the very same bytes (the last-copy rule), until
  /// [bytes] are freed. [release] is told each path before it goes, so the
  /// player lets go of it. `kept` counts the files passed over; `failed`
  /// is the first file that couldn't be deleted, and why. [only] are the
  /// files a person was shown.
  @override
  Future<({int bytes, int files, int kept, String? failed})> freeUp(
    int bytes, {
    Set<String> keep = const {},
    void Function(String path)? release,
    Set<String>? only,
  }) async {
    final repo = _repo;
    if (repo == null || !repo.writable) {
      return (bytes: 0, files: 0, kept: 0, failed: 'The library is read-only.');
    }
    var freed = 0, kept = 0;
    String? failed;
    final gone = <String>[];
    for (final path in await repo.freeUpOrder(keep)) {
      if (freed >= bytes) break;
      if (only != null && !only.contains(path)) continue;
      final c = await lastCopy(path);
      if (c == null || !c.safe) {
        kept++;
        continue;
      }
      final size = _bytesOf([path]);
      release?.call(path);
      final why = await _deleteFile(path);
      if (why != null) {
        failed ??= '${path.split('/').last}: $why';
        continue;
      }
      gone.add(path);
      freed += size;
    }
    if (gone.isNotEmpty) {
      try {
        await repo.deleteTracksByPaths(gone);
      } catch (e) {
        failed ??=
            'Files deleted but database update failed: '
            '${e is DbWorkerException ? e.message : e}';
      }
      await reload();
    }
    return (bytes: freed, files: gone.length, kept: kept, failed: failed);
  }

  /// Remove from this device (4.5), after the player has let go of [path]:
  /// the file goes and the song stays in the library, grey here. Under the
  /// last-copy rule (5.0 D.4) it goes only when another device holds the
  /// very same bytes; otherwise it stays and the text says why. With
  /// [anyway] the rule is passed over: the Mac's Duplicates tool, where
  /// the person picked which version of the song to keep. Returns the
  /// snackbar text.
  Future<String> removeFromDevice(String path, {bool anyway = false}) async {
    final repo = _repo;
    if (repo == null || !repo.writable) return 'The library is read-only.';
    if (!anyway) {
      final c = await lastCopy(path);
      if (c == null) {
        return 'Couldn’t check whether another device holds this file, so '
            'it stays.';
      }
      if (!c.safe) return 'Kept on this phone. ${whyKept(c)}';
    }
    final failed = await _deleteFile(path);
    if (failed != null) return failed;
    try {
      final uid = await repo.songUidAt(path);
      if (uid != null &&
          !allTracks.any((t) => t.path != path && t.songUid == uid)) {
        await onLetGo?.call(uid);
      }
      await repo.deleteTracksByPaths([path]);
    } catch (e) {
      return 'File deleted but database update failed: '
          '${e is DbWorkerException ? e.message : e}';
    }
    await reload();
    return removedFromPhone;
  }

  /// Delete from library (4.5), after the player has let go of [path]: the
  /// file goes, and the song with its plays and playlist entries on every
  /// linked device. Other devices' files are never touched. Returns the
  /// snackbar text.
  Future<String> deleteFromLibrary(String path) async {
    final repo = _repo;
    if (repo == null || !repo.writable) return 'The library is read-only.';
    final failed = await _deleteFile(path);
    if (failed != null) return failed;
    try {
      await repo.deleteSongOfPath(path);
    } catch (e) {
      return 'File deleted but database update failed: '
          '${e is DbWorkerException ? e.message : e}';
    }
    await reload();
    return 'Deleted from your library.';
  }

  /// Delete from library (4.5) for a song this phone has no file of (a grey
  /// row): the song goes on every linked device, with its plays and
  /// playlist entries; other devices' files stay on disk, unlisted.
  /// Returns the snackbar text.
  Future<String> deleteGreyFromLibrary(String uid) async {
    final repo = _repo;
    if (repo == null || !repo.writable) return 'The library is read-only.';
    try {
      await repo.deleteSongByUid(uid);
    } catch (e) {
      return 'Could not delete it: ${e is DbWorkerException ? e.message : e}';
    }
    await reload();
    return 'Deleted from your library.';
  }

  /// `load_library` after a change on disk: the rows again, then the
  /// station graphs.
  Future<void> reload() async {
    final repo = _repo;
    if (repo == null) return;
    try {
      _resort(await repo.allTracks(), await _greyOf(repo));
      state = LoadState.ready;
    } catch (e) {
      debugPrint('library reload failed: $e');
      return;
    }
    dataGeneration++;
    notifyListeners();
    // The station graphs follow; nothing waits for them (Flet's
    // load_library doesn't either).
    unawaited(_rebuildGraph(repo));
  }

  @override
  Future<List<String>?> tracksMissingFeatures() async =>
      _repo?.tracksMissingFeatures();

  @override
  Future<void> storeFeatureRows(List<FeatureRow> rows) {
    final repo = _repo;
    if (repo == null) throw StateError('library not open yet');
    return repo.storeFeatureRows(rows);
  }

  /// The similarity graph rebuilt after new features (an offload, a bundle
  /// import, the readiness check) or from Settings: `build_metadata_edges`
  /// (skipped for Recompute PCA, as in Flet), `build_acoustic_edges`, then
  /// the rows and the station graphs again (Python's
  /// `invalidate_coord_graph_cache` and `load_library`; the Network view
  /// follows [dataGeneration]).
  @override
  Future<AcousticBuildResult> rebuildSimilarityGraph({
    bool metadata = true,
  }) async {
    final repo = _repo;
    if (repo == null || !repo.writable) {
      throw StateError('library not open for writing');
    }
    if (metadata) await repo.buildMetadataEdges();
    final res = await repo.buildAcousticEdges();
    await reload();
    return res;
  }

  bool _ensuringGraph = false;

  /// How many analysed songs the last such build was for.
  int? _graphFor;

  /// main.py `_ensure_graph_built_async`: a few seconds after start, build
  /// the graph when tracks are analysed but none has coordinates (a build
  /// that never ran or failed would leave every station empty). Never
  /// analyses anything. True when it built. Flet also waits for a pause in
  /// scrolling; the build runs on the database isolate here, so the UI has
  /// nothing to wait out (PORT_MAP §7).
  Future<bool> ensureGraphBuilt({
    Duration delay = const Duration(seconds: 5),
  }) async {
    if (_ensuringGraph) return false;
    _ensuringGraph = true;
    try {
      await Future<void>.delayed(delay);
      final repo = _repo;
      if (_disposed || repo == null || !repo.writable) return false;
      final s = await repo.graphReadiness();
      // Songs analysed elsewhere come with a sync and have no place in the
      // graph yet (5.3). Tried once for each count: a song whose analysis
      // can't be used never gets one.
      if (s.tracks < 2 ||
          s.withCoords > 0 && (s.waiting == 0 || s.analysed == _graphFor)) {
        return false;
      }
      if (s.analysed < 2) {
        debugPrint(
          'Graph readiness: ${s.tracks} tracks but only ${s.analysed} '
          'analysed — deferring to the analyser sweep.',
        );
        return false;
      }
      debugPrint(
        'Graph readiness: ${s.analysed} analysed tracks, ${s.withCoords} with '
        'coordinates — building the similarity graph.',
      );
      _graphFor = s.analysed;
      await rebuildSimilarityGraph();
      return true;
    } catch (e) {
      debugPrint('Graph readiness build failed: $e');
      return false;
    } finally {
      _ensuringGraph = false;
    }
  }

  /// A state bundle import: the database closed (jobs already queued
  /// finish first), [swap] run while nothing holds the file, then the
  /// database opened again (migrated) and every view reloaded. Reads in
  /// between see no library, as before the first load.
  Future<T> replaceDatabase<T>(Future<T> Function() swap) async {
    final old = _repo;
    _repo = null;
    _graphGen++;
    await old?.close();
    try {
      return await swap();
    } finally {
      try {
        _repo = await _open();
      } catch (e) {
        state = LoadState.error;
        error = '$e';
        notifyListeners();
      }
      await reload();
    }
  }

  int _graphGen = 0;
  bool _disposed = false;

  Future<void> _rebuildGraph(LibraryRepository repo) async {
    final gen = ++_graphGen;
    StationSource? built;
    String? error;
    try {
      built = await repo.stations();
    } on DbWorkerException catch (e) {
      error = e.message;
    } catch (e) {
      error = '$e';
    }
    // A newer reload owns the result; a closed library has none.
    if (_disposed || gen != _graphGen) return;
    if (error == null) graph = built;
    graphError = error;
    notifyListeners();
  }

  /// Whether songs stream now; null where nothing does.
  Future<bool> Function()? canStream;

  /// What a station may not play now: the songs that would have to stream
  /// while none can.
  Future<Set<String>> _unplayable(StationSource src) async {
    if (!src.paths.any((p) => streamedSong(p) != null)) return const {};
    if (await canStream?.call() ?? false) return const {};
    return {
      for (final p in src.paths)
        if (streamedSong(p) != null) p,
    };
  }

  /// [seed] as [src] knows it: a song that came to this phone, or left it,
  /// since it was put on goes by its other name there.
  Future<String> _seedIn(StationSource src, String seed) async {
    if (src.contains(seed)) return seed;
    final other = await _repo?.otherName(seed);
    return other != null && src.contains(other) ? other : seed;
  }

  @override
  Future<StationHandle?> openStation(
    String seed, {
    required Set<String> avoid,
    required bool focused,
    required int maxPerArtist,
    required int maxPerAlbum,
    required int window,
  }) async {
    final src = await stations();
    if (src == null) return null;
    return src.open(
      await _seedIn(src, seed),
      avoid: {...avoid, ...await _unplayable(src)},
      focused: focused,
      maxPerArtist: maxPerArtist,
      maxPerAlbum: maxPerAlbum,
      window: window,
    );
  }

  @override
  Future<List<Alternative>> alternatives(
    String seed, {
    required Set<String> avoid,
  }) async {
    final src = await stations();
    if (src == null) return const [];
    return alternativesTo(
      src,
      await _seedIn(src, seed),
      avoid: {...avoid, ...await _unplayable(src)},
      open: (path, avoid) => src.open(
        path,
        avoid: avoid,
        focused: true,
        maxPerArtist: AutoPlay.artistCap,
        maxPerAlbum: AutoPlay.albumCap,
        window: AutoPlay.capWindow,
      ),
    );
  }

  @override
  Future<Map<String, Track>> tracksBrief(List<String> paths) async =>
      await _repo?.tracksBrief(paths) ?? const {};

  @override
  Future<bool> hasCurrentFeatures(String path) async =>
      await _repo?.hasCurrentFeatures(path) ?? false;

  @override
  Future<List<String>> recentPaths(int limit) async =>
      await _repo?.recentTrackPaths(limit) ?? const [];

  /// The ledger drain's write. Throws until the library is open (writable),
  /// which keeps the ledger file for the next drain.
  Future<int> recordListens(List<LedgerEntry> entries) {
    final repo = _repo;
    if (repo == null) throw StateError('library not open yet');
    return repo.recordListens(entries);
  }

  @override
  void dispose() {
    _disposed = true;
    _scanFold?.cancel();
    scanState.dispose();
    analysis.dispose();
    _messages.close();
    _repo?.close();
    super.dispose();
  }
}
