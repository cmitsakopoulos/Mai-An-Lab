import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        DriveFile,
        KeepRule,
        FileFacts,
        FormatProfile,
        KeepLook,
        SongCopy,
        SongLyrics,
        hasLosslessCopyElsewhere;
import 'package:sqlite3/sqlite3.dart';
import 'package:mai_an_core/download_history.dart';
import 'package:mai_an_core/song_match.dart'
    show
        ArtPicture,
        CoverCheck,
        CoveredAlbum,
        EditKind,
        FillPlan,
        LibraryArt,
        PictureChange,
        SongQuery,
        foundArtistCount;
import 'package:mai_an_core/song_match.dart' as core show EditWords, editWords;
import 'package:mai_an_core/party.dart' as party;
import 'package:mai_an_core/party.dart' show PartySong;
import 'package:mai_an_core/download_jobs.dart' as remote;
import 'package:mai_an_core/search_result.dart' show SearchResult;

import '../analysis/audio_features.dart' show AudioFeatures;
import '../core/db_worker.dart';
import '../core/py_text.dart';
import '../stations/station.dart';
import 'assistant_queries.dart';
import 'browse_queries.dart';
import '../stream/stream_path.dart';
import 'catalogue_sync.dart';
import 'companion_log.dart';
import '../sync/companion_client.dart' show FeatureRow;
import 'feature_store.dart';
import 'graph_build.dart';
import 'ios_container_paths.dart';
import 'grey_songs.dart';
import 'streamed_songs.dart';
import 'landing_queries.dart';
import 'library_schema.dart';
import 'library_sync_jobs.dart';
import 'play_ledger.dart';
import 'playlists.dart';
import 'maintenance.dart';
import 'metadata_queries.dart';
import '../metadata/metadata_audit.dart';
import 'library_compat.dart';
import 'network_queries.dart';
import 'release_queries.dart';
import 'scan_writes.dart';

export 'graph_build.dart' show AcousticBuildResult, GraphReadiness, GraphStatus;
export 'library_schema.dart' show kGeometryVersion;
export 'landing_queries.dart'
    show LibraryCounts, MostPlayedGroup, MostPlayedTrack;
export 'network_queries.dart' show NeighborRow, NetworkTrackRow;
export 'playlists.dart' show PlaylistRow;
export 'release_queries.dart'
    show ArtistReleaseRow, ReleaseItem, ReleaseSyncEntry;
export 'scan_writes.dart' show ScannedTrack, TrackMetadataPatch;

class Track {
  const Track({
    required this.id,
    required this.path,
    required this.title,
    required this.artist,
    required this.album,
    required this.duration,
    required this.format,
    this.trackNum,
    this.addedDate,
    this.albumId,
    this.artistIds = const [],
    this.names = '',
    this.bitrate,
    this.songUid,
    this.onPhone = true,
    this.place,
    this.size,
    this.sampleRate,
    this.bitDepth,
    this.canGet = false,
  });

  final int id;
  final String path;
  final String title;
  final String artist;
  final String album;
  final double duration;
  final String format;
  final int? trackNum;

  /// Unix seconds (Python `time.time()`), null for rows that predate the column.
  final double? addedDate;

  /// `albums.id`, and `artists.id` of everyone the song is by or with, for
  /// the library tabs: an album or artist matches a search when one of its
  /// tracks does. Missing on rows built from a queue file.
  final int? albumId;
  final List<int> artistIds;

  /// Their names, for the search: the song's artist may leave some out.
  final String names;

  /// kbit/s, as tinytag reports it (the scan stores it); null when unknown.
  final num? bitrate;

  /// The song's uid: what a device asks another for. Set on a song this
  /// phone lacks; null on a row read from a file here.
  final String? songUid;

  /// False for a song the library knows but this phone has no file of (4.5):
  /// the row is grey, `id` is the negative of the song's id and `path` is
  /// empty. Every other row is a file here.
  final bool onPhone;

  /// Where a song that isn't here is held, as "On Mac · Music"; null when
  /// it is here.
  final String? place;

  /// Bytes of the best copy elsewhere, when known.
  final int? size;

  /// That copy's sample rate and bit depth, when known.
  final num? sampleRate, bitDepth;

  /// A Mac that is reachable holds the song, so it can be downloaded.
  final bool canGet;

  /// What the queue and a playlist know the song by: its file here, else the
  /// song streamed ([streamPath]). Empty when it has neither.
  String get playPath =>
      path.isNotEmpty || (songUid ?? '').isEmpty ? path : streamPath(songUid!);

  /// ui/widgets.py `fmt_time`: whole seconds, truncated.
  String get durationLabel {
    final s = duration.truncate();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  /// library.py `_track_row`'s badge: the format column, else the file
  /// extension, else "AUD"; upper case, at most 5 characters.
  String get formatBadge {
    var f = format;
    if (f.isEmpty) {
      final name = path.split('/').last;
      final dot = name.lastIndexOf('.');
      f = dot > 0 ? name.substring(dot + 1) : '';
    }
    f = (f.isEmpty ? 'AUD' : f).toUpperCase();
    return f.length > 5 ? f.substring(0, 5) : f;
  }
}

/// For a test library seeded with Flet `play_counts` rows: the completed
/// listens each count stands for, which the catalogue's plays then hold. The
/// newest is ten years before the row's `last_played` (so it keeps its rank
/// among the others, and sits behind any history a test seeds); the rest a
/// millisecond apart before it. Counts the history already explains are left
/// alone.
@visibleForTesting
const seedCountsAsListens = '''
  INSERT OR IGNORE INTO playback_history (track_path, played_at, event)
  WITH RECURSIVE n(i) AS (
    SELECT 0 UNION ALL SELECT i + 1 FROM n WHERE i < 100000)
  SELECT pc.track_path,
         COALESCE(CASE WHEN typeof(pc.last_played) = 'text'
                       THEN CAST(strftime('%s', pc.last_played) AS REAL)
                       ELSE pc.last_played END, 1000000000)
           - 315360000 - n.i * 0.001,
         'completed'
  FROM play_counts pc
  JOIN n ON n.i < pc.count - (
    SELECT COUNT(*) FROM playback_history h
    WHERE h.track_path = pc.track_path AND h.event = 'completed')
''';

/// The library database (`library.db`, the schema of
/// `utils/db_manager.py`).
///
/// Read-only by default. With [open]'s `writable`, the file is opened
/// read-write and migrated exactly as the Flet app migrates it on start
/// (library_schema.dart); only the port's own copy is ever opened that way
/// (PORT_MAP §10 step 4a), never the Flet app's live database.
class LibraryRepository {
  LibraryRepository._(this._db, {required this.writable});

  final DbWorker _db;
  final bool writable;

  /// [fletSeed] is for tests: statements run against the Flet tables (as
  /// the 3.x app left them) before the library is opened, so that opening
  /// adopts them. The file must not be at schema 2 yet. A play count a seed
  /// sets stands for that many listens ([seedCountsAsListens]): in the
  /// catalogue a count is its plays.
  static Future<LibraryRepository> open(
    String path, {
    bool writable = false,
    String? iosDocuments,
    String? iosLibrary,
    @visibleForTesting List<(String, List<Object?>)>? fletSeed,
  }) async {
    final db = await DbWorker.open(
      path,
      readOnly: !writable,
      watch: writable ? 'companion_,sync_log' : null,
    );
    if (writable) {
      try {
        if (fletSeed != null) {
          await db.run((d) {
            migrateLibrary(d);
            for (final (sql, args) in fletSeed) {
              d.execute(sql, args);
            }
            d.execute(seedCountsAsListens);
          });
        }
        await db.run((d) {
          openLibraryJob(d, path);
          if (iosDocuments != null) {
            try {
              relocateIosDocuments(
                d,
                File(path).parent.path,
                iosDocuments,
                phoneLocation(d),
                library: iosLibrary,
              );
            } on FileSystemException catch (e) {
              // Locked iPhone or unavailable queue file. Leave the old marker
              // so a later open can retry, and keep the library accessible.
              debugPrint('Library: could not relocate iOS Documents: $e');
            }
          }
        });
        // The Mac's change log from before 4.5 is no longer read.
        await db.run(dropCompanionLog);
      } catch (_) {
        await db.close();
        rethrow;
      }
    }
    return LibraryRepository._(db, writable: writable);
  }

  /// `record_listens`: one ledger batch, in one transaction. Returns how
  /// many listens counted toward play_counts.
  Future<int> recordListens(List<LedgerEntry> entries) {
    if (!writable) throw StateError('library opened read-only');
    return _db.run(recordListensJob(entries));
  }

  // The library scan's reads and writes (scan_writes.dart).
  /// Friends (PLAN_FRIENDS F1) run beside the catalogue on its isolate:
  /// [job] may wait on the network between its own reads and writes.
  Future<T> friends<T>(Future<T> Function(Database db) job) {
    if (!writable) throw StateError('library opened read-only');
    return _db.runAsync(job);
  }

  Future<Map<String, double?>> pathMtimeMap() => _db.run(pathMtimeMapJob);
  Future<Map<String, String>> artistAliases() => _db.run(artistAliasesJob);

  /// Files of deleted songs the scanner passes over: path → time it had.
  Future<Map<String, double?>> ignoredFiles() => _db.run(ignoredFilesJob);
  Future<void> unignoreFiles(List<String> paths) =>
      _write(unignoreFilesJob(paths));
  Future<void> deleteTracksByPaths(List<String> paths) =>
      _write(deleteTracksByPathsJob(paths));

  /// Delete from library: the song of the file at [path], on every device.
  Future<void> deleteSongOfPath(String path) =>
      _write(deleteSongOfPathJob(path));

  /// Delete from library: a song this phone has no file of, by its uid.
  Future<void> deleteSongByUid(String uid) => _write(deleteSongByUidJob(uid));

  /// The other places the song of the phone's file at [path] is held.
  Future<List<String>> otherCopies(String path) =>
      _db.run(otherCopiesJob(path));

  Future<void> insertTracksBatch(
    List<ScannedTrack> tracks,
    Map<String, String> aliases,
  ) => _write(insertTracksBatchJob(tracks, aliases));
  Future<Map<String, Map<String, Object?>>> trackMetadataByPaths(
    List<String> paths,
  ) => _db.run(trackMetadataByPathsJob(paths));
  Future<void> updateTracksMetadata(
    List<TrackMetadataPatch> patches,
    Map<String, String> aliases,
  ) => _write(updateTracksMetadataJob(patches, aliases));
  Future<void> beginBulkImport() => _write(beginBulkImportJob);

  // The 4.0 catalogue's first read of files imported from 3.x
  // (catalogue_sync.dart).
  Future<int> catalogueUnreadImportCount() =>
      _db.run((db) => catalogueUnreadCountJob(db));
  Future<List<String>> catalogueUnreadImports(int limit) =>
      _db.run((db) => catalogueUnreadJob(db, limit));
  Future<void> catalogueReadImports(
    List<String> paths,
    List<ScannedTrack> read,
  ) => _write((db) => catalogueReadImportsJob(db, paths, read));
  // Files whose tags are behind their songs (4.0 step 2.7).
  Future<List<StaleFile>> catalogueStale(int afterId, int limit) =>
      _db.run((db) => catalogueStaleJob(db, afterId, limit));
  Future<void> catalogueProjected(List<Projected> done) =>
      _write((db) => catalogueProjectedJob(db, done));

  // What waits for the listener (4.0 step 2.8; catalogue_sync.dart).
  Future<Map<String, Object?>> catalogueInbox() => _db.run(catalogueInboxJob);
  Future<bool> catalogueReview(int id, {required bool same}) =>
      _writeR(catalogueReviewJob(id, same));
  Future<int> catalogueSettle(List<int> ids, {required bool accept}) =>
      _writeR(catalogueSettleJob(ids, accept));

  // Filling in what songs lack (5.3; metadata/song_facts.dart).
  Future<FactsElsewhere?> factsElsewhere() => _db.run(factsElsewhereJob);
  Future<Map<String, Object?>> factsWho() => _db.run(factsWhoJob);
  Future<bool> pickFacts(String? uid) => _writeR(pickFactsJob(uid));
  Future<bool> sayFacts(bool on) => _writeR(sayFactsJob(on));
  Future<List<SongQuery>> songsToFill(int limit, {DateTime? since}) =>
      _writeR(songsToFillJob(limit, since: since));

  /// This and [keepFileCover] are told to [companionChanges]
  /// by [tellChanges] only: a pass makes hundreds of them.
  Future<int> applyFill(FillPlan plan) =>
      _writeR(applyFillJob(plan), quiet: true);
  void tellChanges() => _db.tell();
  Future<int?> undoAsked(Map<String, Object?> body) =>
      _writeR(undoAskedJob(body));
  Future<bool> takeOffer(String uid, String field, Object? value) =>
      _writeR(takeOfferJob(uid, field, value));
  Future<bool> leaveOffer(String uid, String field) =>
      _writeR(leaveOfferJob(uid, field));

  /// What the Edit of a row shows; null when there is nothing to edit.
  Future<Map<String, Object?>?> readEdit(
    EditKind kind, {
    int? id,
    String? uid,
  }) => _writeR(readEditJob(kind, id: id, uid: uid), quiet: true);

  Future<core.EditWords> editWords() => _db.run(core.editWords);

  /// The user's own word on it.
  Future<bool> applyEdit(
    EditKind kind,
    String uid,
    Map<String, Object?> changes, {
    PictureChange? picture,
  }) => _writeR(applyEditJob(kind, uid, changes, picture));
  Future<Map<String, Object?>> factsStatus() => _writeR(factsStatusJob);
  Future<({int looked, int songs, bool computer})> factsAsk() =>
      _writeR(factsAskJob);

  // The covers and artists' pictures the library keeps (5.3).
  Future<List<CoverCheck>> coversToCheck(Set<String> skip) =>
      _writeR(coversToCheckJob(skip));
  Future<bool> keepFileCover(CoverCheck c, ArtPicture? p) =>
      _writeR(keepFileCoverJob(c, p), quiet: true);
  Future<void> allCoversChecked() => _writeR(allCoversCheckedJob);
  Future<LibraryArt?> libraryCover(String path) =>
      _db.run(libraryCoverJob(path));
  Future<Uint8List?> artThumb(String hash) => _db.run(artThumbJob(hash));
  Future<List<CoveredAlbum>> coveredAlbums() => _db.run(coveredAlbumsJob);
  Future<LibraryArtNow> libraryArt() => _db.run(libraryArtJob);

  Future<void> endBulkImport() => _write(endBulkImportJob);
  Future<void> pruneOrphans() => _write(pruneOrphansJob);
  Future<void> checkpoint() => _write(checkpointJob);

  // Settings → Database Management (maintenance.dart).
  Future<void> clearLibraryIndex() => _write(clearLibraryIndexJob);
  Future<void> clearDspFeatures() => _write(clearDspFeaturesJob);
  Future<void> wipeDatabase() => _write(wipeDatabaseJob);

  /// Raw statements, for tests that set up rows the app makes elsewhere.
  @visibleForTesting
  Future<void> debugExecute(List<(String, List<Object?>)> statements) =>
      _write((db) {
        for (final (sql, args) in statements) {
          db.execute(sql, args);
        }
      });

  /// Raw rows, for tests that check what the app wrote.
  @visibleForTesting
  Future<List<List<Object?>>> debugSelect(
    String sql, [
    List<Object?> args = const [],
  ]) => _db.run(
    (db) => [
      for (final r in db.select(sql, args)) [...r.values],
    ],
  );

  // Link protocol 3 (4.5): this phone's side of a sync with the Mac. Each is
  // one job on the database isolate and carries only JSON-shaped values.

  /// Songs this phone should hold and lacks (5.0 D.3): uids.
  Future<List<String>> wantedHere(
    String mode,
    List<String> keep, {
    int limit = 200,
  }) => _db.run((db) => wantedHereJob(db, mode, keep, limit));

  /// What this phone should fill (5.3 H3): `uid`, `why`, `replaces`.
  Future<List<Map<String, Object?>>> fillWanted(
    String mode,
    List<String> keep, {
    required String target,
    Map<String, String> picked = const {},
    String? keptPrefix,
    List<String>? marked,
    int limit = 200,
  }) => _db.run(
    (db) => fillWantedJob(
      db,
      mode,
      keep,
      target,
      keptPrefix,
      limit,
      picked,
      marked,
    ),
  );

  /// The songs [rule] asks for, with the [marked] ones.
  Future<List<String>> ruledSongs(
    KeepRule rule,
    List<String> marked,
    List<String> folders,
  ) {
    final j = rule.toJson();
    return _db.run((db) => ruledSongsJob(db, j, marked, folders));
  }

  /// Playlists with songs, which can be kept here.
  Future<List<({int id, String uid, String name, int songs})>>
  keepablePlaylists() => _db.run(keepablePlaylistsJob);

  /// What this phone holds, what [mode] and [keep] ask for as [target], and
  /// the room each of [formats] would take.
  Future<KeepLook> keepLook(
    String mode,
    List<String> keep, {
    required FormatProfile target,
    required List<FormatProfile> formats,
  }) async {
    final as = target.wire, wires = [for (final f in formats) f.wire];
    return KeepLook.fromJson(
      await _db.run((db) => keepLookJob(db, mode, keep, as, wires)),
    );
  }

  /// Whether this phone's file at [path] is in the library.
  Future<bool> listsPath(String path) =>
      _db.run((db) => catalogueOf(db).fileAt(phoneLocation(db), path) != null);

  /// Of the files [ids] a better kept copy replaced, the paths here that
  /// may go (5.3 H3).
  Future<List<String>> replacedPaths(List<int> ids, String keptAs) =>
      _db.run((db) => replacedPathsJob(db, ids, keptAs));

  /// The last-copy rule (5.0 D.4) for the phone's file at [path] with
  /// hash [sha]: what the other devices hold of it (as
  /// `CopiesElsewhere.toJson`), or null when it isn't listed.
  Future<Map<String, Object?>?> lastCopy(String path, String? sha) =>
      _writeR((db) => lastCopyJob(db, path, sha));

  /// Free up space (5.0 D.5): the phone's files that could go, in order.
  Future<List<String>> freeUpOrder(Set<String> keep) =>
      _db.run((db) => freeUpOrderJob(db, keep.toList()));

  /// The phone's files, for Check this drive (5.3).
  Future<List<DriveFile>> driveFiles() => _db.run(driveFilesJob);

  /// Keep [hashes] (by path) of the phone's files; returns its device id.
  Future<String> keepFileHashes(Map<String, String> hashes) =>
      _writeR((db) => keepFileHashesJob(db, hashes));

  /// One of this phone's own files, as another device names it (5.0 D2.4).
  Future<Map<String, Object?>?> ownFile({
    String? sha,
    String? loc,
    String? path,
  }) => _db.run((db) => ownFileJob(db, sha, loc, path));

  /// Every copy of the song [uid], best first (5.0 D2.5).
  Future<List<SongCopy>> songCopies(String uid) =>
      _db.run((db) => songCopiesJob(db, uid));

  Future<({String title, String? artist})?> streamSongInfo(int songId) =>
      _db.run((db) => streamSongInfoJob(db, songId));

  /// The artist and album a song kept here goes under (5.0 D2.8).
  Future<({String artist, String album})?> songFolders(String uid) =>
      _db.run((db) => songFoldersJob(db, uid));

  /// A file kept from the stream cache joins its song at once (5.0 D2.8).
  Future<int> keepJoin(
    String path,
    String uid,
    SongCopy copy,
    int size,
    String? sha,
  ) => _db.run((db) => keepJoinJob(db, path, uid, copy, size, sha));

  /// Songs with a file on this phone matching [words], for party guests
  /// (PLAN_FRIENDS F5).
  Future<List<PartySong>> partySearch(String words, int limit) => _db.run(
    (db) => party.partySearch(
      catalogueOf(db),
      words,
      limit: limit,
      location: phoneLocation(db),
    ),
  );

  /// Names of songs [uids], for party guests.
  Future<Map<String, PartySong>> partySongs(List<String> uids) =>
      _db.run((db) => party.partySongs(catalogueOf(db), uids));

  /// The songs of this phone's files at [paths] (path → uid).
  Future<Map<String, String>> songUidsAt(List<String> paths) => _db.run((db) {
    final out = <String, String>{};
    for (final p in paths) {
      if (songUidAtJob(db, p) case final u?) out[p] = u;
    }
    return out;
  });

  /// The song of this phone's file at [path] (its uid), or null.
  Future<String?> songUidAt(String path) =>
      _db.run((db) => songUidAtJob(db, path));

  /// Song [uid]'s lyrics as kept (5.1), or null.
  Future<SongLyrics?> lyricsOf(String uid) =>
      _db.run((db) => lyricsOfSongJob(db, uid));

  /// What a lookup of song [uid]'s lyrics needs to know.
  Future<({String title, String artist, String album, double? seconds})?>
  lyricsQuery(String uid) => _db.run((db) => lyricsQueryJob(db, uid));

  /// Keeps [l] as song [uid]'s lyrics, synced to every device.
  Future<bool> storeLyrics(String uid, SongLyrics l) =>
      _db.run((db) => storeLyricsJob(db, uid, l));

  /// Who this phone is to the other device, and what it has seen.
  Future<Map<String, Object?>> syncHello(String name, {String? keepFormat}) =>
      _db.run((db) => syncHelloJob(db, name, keepFormat: keepFormat));

  /// Updates this phone's synced `keep_format` device preference (5.2 C7).
  Future<bool> setDeviceKeepFormat(String keepFormat) =>
      _writeR((db) => setDeviceKeepFormatJob(db, keepFormat));

  /// The household's logins (5.2 F11), opened with [key] where it can.
  Future<Map<String, Object?>> householdLoginCells(String? key) =>
      _db.run((db) => householdLoginCellsJob(db, key));

  /// Sets the household's login for [source]; null removes it everywhere.
  Future<String?> householdLoginWrite(
    String source,
    Map<String, Object?>? login,
    String key,
  ) => _writeR((db) => householdLoginWriteJob(db, source, login, key));

  /// Seals what [from] opens under [to] (the household's older key).
  Future<int> householdLoginReseal(String from, String to) =>
      _writeR((db) => householdLoginResealJob(db, from, to));

  /// The settings shared by the whole household (5.3), by key.
  Future<Map<String, SharedValue>> sharedSettings() =>
      _db.run(sharedSettingsJob);
  Future<String?> shareSetting(String key, String value) =>
      _writeR((db) => shareSettingJob(db, key, value));

  /// Who uses what in the household, and this phone's part in it (5.3).
  Future<Map<String, Object?>> settingsAcross() => _db.run(settingsAcrossJob);
  Future<bool> keepOwnSetting(String key, String? value) =>
      _writeR((db) => keepOwnSettingJob(db, key, value));
  Future<bool> tellSetting(String key, String? value) =>
      _writeR((db) => tellSettingJob(db, key, value));
  Future<bool> pickDeviceIcon(String uid, String? icon) =>
      _writeR((db) => pickDeviceIconJob(db, uid, icon));

  /// Every device of the household, as the catalogue knows them (5.0 D2.2).
  Future<List<Map<String, Object?>>> householdDevices() =>
      _db.run(householdDevicesJob);

  /// Forgets the device [uid] everywhere ([gone]), or takes it back.
  Future<bool> setDeviceGone(String uid, {required bool gone}) =>
      _writeR((db) => setDeviceGoneJob(db, uid, gone));

  /// Asks [computer] to let this phone in with the key [hash] is of.
  Future<bool> knock(String computer, String? hash) =>
      _writeR((db) => knockJob(db, computer, hash));

  /// How big the library is, as every device sees it (bytes).
  Future<int> librarySize() => _db.run(librarySizeJob);

  /// The devices forgotten and not paired since.
  Future<List<Map<String, Object?>>> goneDevices() => _db.run(goneDevicesJob);

  /// A page of changes the holder of [theirs] has not seen.
  Future<Map<String, Object?>> syncPull(Map<String, int> theirs, int limit) =>
      _db.run((db) => syncPullJob(db, theirs, limit));

  /// A page of the other device's changes, applied in one transaction.
  Future<Map<String, int>> syncAccept(
    List<Map<String, Object?>> rows,
    Map<String, int>? seen,
  ) => _writeR((db) => syncAcceptJob(db, rows, seen));

  /// The library changed (once per write): something the Mac syncs may
  /// have, so a sync round is due.
  Stream<void> get companionChanges => _db.changed;

  Future<void> _write(void Function(Database) job) {
    if (!writable) throw StateError('library opened read-only');
    return _db.run(job);
  }

  Future<T> _writeR<T>(DbJob<T> job, {bool quiet = false}) {
    if (!writable) throw StateError('library opened read-only');
    return _db.run(job, quiet: quiet);
  }

  Future<List<Track>> allTracks() => _db.run(_selectAllTracks);

  /// Song [uid] as a Library row: this phone's file of it, else a grey row,
  /// else null (a friend's song card names it; PLAN_FRIENDS F2).
  Future<Track?> trackOfSong(String uid) => _db.run((db) {
    final r = db.select(
      '''
      SELECT t.id, t.path, t.title, t.duration, t.format, t.track_num,
             t.added_date, t.album_id, $credited, t.bitrate,
             $shownArtist AS artist, al.title AS album
      FROM files f JOIN songs s ON s.id = f.song_id
      JOIN tracks t ON t.path = f.path
      JOIN albums al ON t.album_id = al.id
      JOIN artists ar ON al.artist_id = ar.id
      WHERE s.uid = ? AND f.location_id = ? LIMIT 1
    ''',
      [uid, phoneLocation(db)],
    );
    return r.isEmpty ? greyTrackJob(db, uid) : trackFromRow(r.first);
  });

  /// The songs this phone has no file of and another device holds (4.5),
  /// as grey rows (`Track.onPhone` false). See grey_songs.dart.
  Future<List<Track>> greyTracks() => _db.run(greyTracksJob);

  /// A playlist's songs this phone has no file of, in its order.
  /// The songs of [genre] this phone has no file of.
  Future<List<Track>> greyInGenre(String genre) =>
      _db.run(greyInGenreJob(genre));

  /// The stations' coordinate and artist graphs. The rows come from the DB
  /// isolate; the graph is built on a one-off isolate so a library read
  /// isn't held up behind it.
  Future<StationSource> stations() async {
    final data = await _db.run(_selectStationData);
    return Isolate.run(() => StationSource.build(data));
  }

  /// `get_tracks_brief`: title/artist/album/duration per path, for queue rows
  /// built from station output.
  Future<Map<String, Track>> tracksBrief(List<String> paths) =>
      _db.run(_tracksBriefJob(paths));

  /// The track count, and how many lack current features
  /// (`get_tracks_missing_features`).
  Future<(int total, int missing)> featureCoverage() =>
      _db.run(_featureCoverageJob);

  /// Whether [path] is one of the library's tracks.
  Future<bool> hasTrack(String path) => _db.run(
    (db) => db.select('SELECT 1 FROM tracks WHERE path = ? LIMIT 1', [
      path,
    ]).isNotEmpty,
  );

  /// `has_current_features`: the track has DSP features a station can seed
  /// from.
  Future<bool> hasCurrentFeatures(String path) =>
      _db.run(_hasFeaturesJob(path));

  /// `get_recent_tracks`: distinct paths most recently played, newest first.
  Future<List<String>> recentTrackPaths(int limit) =>
      _db.run(_recentJob(limit));

  /// server.py `stored_features`: a track's features in wire form, or null.
  Future<Map<String, Object?>?> storedFeatures(String path) =>
      _db.run((db) => storedFeaturesJob(db, path));

  /// server.py `persist_features`: features that came with a Mac transfer.
  Future<void> persistFeatures(String path, Map<String, Object?> dsp) =>
      _write(persistFeaturesJob(path, dsp));

  // The Albums, Artists and Genres tabs (browse_queries.dart). Sort modes
  // are db_manager's sort_map keys.
  Future<List<AlbumRow>> allAlbums(String sortMode) =>
      _db.run(allAlbumsJob(sortMode));
  Future<List<ArtistRow>> allArtists(String sortMode) =>
      _db.run(allArtistsJob(sortMode));
  Future<List<GenreRow>> allGenres(String sortMode) =>
      _db.run(allGenresJob(sortMode));
  Future<List<ArtistRow>> artistsByGenre(String genre) =>
      _db.run(artistsByGenreJob(genre));
  Future<List<AlbumRow>> albumsByArtist(String? artist, {String? genre}) =>
      _db.run(albumsByArtistJob(artist, genre));
  Future<List<Track>> tracksByAlbum(String? album, String? artist) =>
      _db.run(tracksByAlbumJob(album, artist));
  Future<List<Track>> tracksByGenre(String genre) =>
      _db.run(tracksByGenreJob(genre));

  // The Search tab's landing cards (landing_queries.dart).
  Future<List<MostPlayedTrack>> mostPlayed(int limit) =>
      _db.run(mostPlayedJob(limit));
  Future<List<MostPlayedGroup>> mostPlayedArtists(int limit) =>
      _db.run(mostPlayedArtistsJob(limit));
  Future<List<MostPlayedGroup>> mostPlayedGenres(int limit) =>
      _db.run(mostPlayedGenresJob(limit));
  Future<LibraryCounts> libraryCounts() => _db.run(libraryCountsJob);

  // New From Your Artists & Search ownership (release_queries.dart).
  Future<Map<String, ArtistReleaseRow>> artistReleaseCache() =>
      _db.run(artistReleaseCacheJob);
  Future<void> saveArtistReleases(
    String artistName,
    String source,
    String? sourceId,
    List<ReleaseItem> releases, {
    double? fetchedAt,
  }) => _write(
    saveArtistReleasesJob(
      artistName,
      source,
      sourceId,
      releases,
      fetchedAt: fetchedAt,
    ),
  );
  Future<List<String>> releaseLookupArtists() =>
      _db.run(releaseLookupArtistsJob);
  Future<(List<String>, List<String>)> artistOwnedTitles(String artistName) =>
      _db.run(artistOwnedTitlesJob(artistName));
  Future<Map<String, Set<String>>> allOwnedArtistTitles() =>
      _db.run(allOwnedArtistTitlesJob);
  Future<int> logReleaseSyncStart({
    String triggerType = 'daily_auto',
    DateTime? now,
  }) {
    if (!writable) throw StateError('library opened read-only');
    return _db.run(logReleaseSyncStartJob(triggerType: triggerType, now: now));
  }

  Future<void> replaceConverted(
    String uid,
    String old,
    ScannedTrack track, {
    required bool losslessToLossy,
    required bool allowLast,
  }) async {
    final replaced = await _writeR((db) {
      final cat = catalogueOf(db);
      final song = cat.songIdByUid(uid);
      if (song == null ||
          (losslessToLossy &&
              !allowLast &&
              !hasLosslessCopyElsewhere(
                cat,
                song,
                here: syncEngineOf(db).deviceUid,
              ))) {
        return false;
      }
      cat.replaceAudioCopy(
        locationId: phoneLocation(db),
        oldPath: old,
        newPath: track.path,
        songUid: uid,
        facts:
            track.facts ??
            FileFacts(
              codec: track.format,
              bitrate: track.bitrate.round(),
              duration: track.duration,
            ),
      );
      return true;
    });
    if (!replaced) {
      throw StateError(
        'Check the remaining lossless copies before converting.',
      );
    }
  }

  Future<List<remote.DownloadJob>> addressedDownloads() =>
      _db.run((db) => remote.DownloadJobs(catalogueOf(db)).list());

  Future<Map<String, String>> downloadDefaults() =>
      _db.run((db) => remote.DownloadJobs(catalogueOf(db)).defaults);

  Future<void> setDownloadDefault(String source, String target) => _writeR(
    (db) => remote.DownloadJobs(catalogueOf(db)).setDefault(source, target),
  );

  Future<void> requestHandover(String uid, {required bool pause}) => _writeR(
    (db) => remote.DownloadJobs(catalogueOf(db)).handover(uid, pause: pause),
  );

  Future<bool> stopAddressed(String uid) =>
      _writeR((db) => remote.DownloadJobs(catalogueOf(db)).requestCancel(uid));

  Future<String> delegateDownload(
    String target,
    String source,
    List<SearchResult> items,
    String tier,
  ) => _writeR(
    (db) => remote.DownloadJobs(catalogueOf(db))
        .enqueue(targetDevice: target, source: source, items: items, tier: tier)
        .uid,
  );

  Future<List<DownloadRecord>> downloadHistory() =>
      _db.run((db) => DownloadHistory(catalogueOf(db)).list());

  Future<void> recordDownloadHistory(DownloadRecord record) =>
      _writeR((db) => DownloadHistory(catalogueOf(db)).record(record));

  Future<void> removeDownloadHistory(String id) =>
      _writeR((db) => DownloadHistory(catalogueOf(db)).remove(id));

  Future<void> clearDownloadHistory() =>
      _writeR((db) => DownloadHistory(catalogueOf(db)).clear());

  Future<void> logReleaseSyncFinish(
    int logId, {
    int artistsChecked = 0,
    int newFound = 0,
    String status = 'completed',
    DateTime? now,
  }) => _write(
    logReleaseSyncFinishJob(
      logId,
      artistsChecked: artistsChecked,
      newFound: newFound,
      status: status,
      now: now,
    ),
  );
  Future<ReleaseSyncEntry?> latestReleaseSync() =>
      _db.run(latestReleaseSyncJob);
  Future<bool> shouldRunDailyReleaseSync({DateTime? now}) =>
      _db.run(shouldRunDailyReleaseSyncJob(now: now));

  /// One database pass per Soulseek search, regardless of how many peers
  /// share the same file. A title by a different artist is a different song.
  Future<Set<(String, String)>> ownedSearchTracks() => _db.run(
    (db) => {
      for (final row in db.select(
        'SELECT t.title, $shownArtist AS artist FROM tracks t '
        'JOIN albums al ON t.album_id = al.id '
        'JOIN artists ar ON al.artist_id = ar.id '
        'UNION SELECT t.title, a.name FROM tracks t '
        "JOIN track_artists x ON x.track_id = t.id AND x.role = 'main' "
        'JOIN artists a ON a.id = x.artist_id',
      ))
        (
          '${row['title']}'.trim().toLowerCase(),
          '${row['artist']}'.trim().toLowerCase(),
        ),
    },
  );

  Future<bool> hasTrackByMeta(String title, String artist) =>
      _db.run(hasTrackByMetaJob(title, artist));
  Future<int> albumOwnedCount(String title, String artist) =>
      _db.run(albumOwnedCountJob(title, artist));
  Future<int> artistOwnedCount(String name) =>
      _db.run(artistOwnedCountJob(name));

  // Playlists (playlists.dart). Writes throw on a read-only library.
  Future<List<PlaylistRow>> allPlaylists(String sortMode) =>
      _db.run(allPlaylistsJob(sortMode));
  Future<List<Track>> tracksInPlaylist(int playlistId) =>
      _db.run(tracksInPlaylistJob(playlistId));

  /// [tracksInPlaylist] with the songs other devices hold, in its order.
  Future<List<Track>> songsInPlaylist(int playlistId) =>
      _db.run(songsInPlaylistJob(playlistId));
  Future<int> createPlaylist(String name) {
    if (!writable) throw StateError('library opened read-only');
    return _db.run(createPlaylistJob(name));
  }

  Future<void> addTracksToPlaylist(int playlistId, List<String> paths) =>
      _write(addTracksToPlaylistJob(playlistId, paths));
  Future<void> removeTrackFromPlaylist(int playlistId, String path) =>
      _write(removeTrackFromPlaylistJob(playlistId, path));
  Future<void> movePlaylistTrack(int playlistId, int from, int to) =>
      _write(movePlaylistTrackJob(playlistId, from, to));
  Future<void> updatePlaylist(int playlistId, {String? name, String? color}) =>
      _write(updatePlaylistJob(playlistId, name: name, color: color));
  Future<void> deletePlaylist(int playlistId) =>
      _write(deletePlaylistJob(playlistId));
  Future<void> reorderPlaylist(int playlistId, List<String> paths) =>
      _write(reorderPlaylistJob(playlistId, paths));
  Future<PlaylistRow?> playlist(int playlistId) =>
      _db.run(playlistJob(playlistId));
  Future<List<String>> missingPlaylistPaths(int playlistId) =>
      _db.run(missingPlaylistPathsJob(playlistId));
  Future<void> removeMissingFromPlaylist(int playlistId) =>
      _write(removeMissingFromPlaylistJob(playlistId));
  Future<void> removeTracksFromPlaylist(int playlistId, List<String> paths) =>
      _write(removeTracksFromPlaylistJob(playlistId, paths));
  Future<bool> replacePlaylistTracks(int playlistId, List<String> paths) =>
      _writeR(replacePlaylistTracksJob(playlistId, paths));
  Future<int> duplicatePlaylist(int playlistId, String name) =>
      _writeR(duplicatePlaylistJob(playlistId, name));
  Future<String> freePlaylistName(String base) =>
      _db.run(freePlaylistNameJob(base));
  Future<void> setPlaylistRule(int playlistId, String? rule) =>
      _write(setPlaylistRuleJob(playlistId, rule));
  Future<Map<int, List<Track>>> playlistCoverTracks() =>
      _db.run(playlistCoverTracksJob());
  Future<List<String>> mostPlayedPaths(int limit) =>
      _db.run(mostPlayedPathsJob(limit));
  Future<List<String>> recentlyAddedPaths(int limit) =>
      _db.run(recentlyAddedPathsJob(limit));
  Future<List<String>> neverPlayedPaths(int limit) =>
      _db.run(neverPlayedPathsJob(limit));
  Future<List<String>> recentlyPlayedPaths(int limit) =>
      _db.run(recentlyPlayedPathsJob(limit));

  /// A read-only query of the Companion's own (companion_library.dart).
  Future<T> read<T>(DbJob<T> job) => _db.run(job);

  // The Acoustic Network view (network_queries.dart).
  Future<bool> hasPcaCoords() => _db.run(hasPcaCoordsJob);
  Future<List<NeighborRow>> networkNeighbors(
    String path,
    int k, {
    String? edgeKind,
  }) => _db.run(neighborsJob(path, k, edgeKind: edgeKind));
  Future<List<NetworkTrackRow>> allPcaCoords() => _db.run(allPcaCoordsJob);

  // The assistant's queries and writes (assistant_queries.dart).
  Future<int> totalTracks() => _db.run(totalTracksJob);
  Future<List<Map<String, Object?>>> searchTracksSimple(
    String query, {
    int limit = 5,
  }) => _db.run(searchTracksSimpleJob(query, limit));
  Future<List<Map<String, Object?>>> allTracksRaw({String searchQuery = ''}) =>
      _db.run(allTracksRawJob(searchQuery));
  Future<Map<String, Object?>?> trackFull(String path) =>
      _db.run(trackFullJob(path));
  Future<List<Map<String, Object?>>> mostPlayedFull(int limit) =>
      _db.run(mostPlayedFullJob(limit));
  Future<Set<String>> recentPlayedPaths({int windowSeconds = 7 * 86400}) =>
      _db.run(recentPlayedPathsJob(windowSeconds));
  Future<void> recordPlayback(String path, String event, {String? seedPath}) =>
      _write(recordPlaybackJob(path, event, seedPath: seedPath));
  Future<List<Map<String, Object?>>> allArtistsRaw({String searchQuery = ''}) =>
      _db.run(allArtistsRawJob(searchQuery));
  Future<List<String>> searchArtistNames(String query) =>
      _db.run(searchArtistNamesJob(query));
  Future<List<Map<String, Object?>>> allAlbumsRaw({String searchQuery = ''}) =>
      _db.run(allAlbumsRawJob(searchQuery));
  Future<List<Map<String, Object?>>> albumsByArtistRaw(String artistName) =>
      _db.run(albumsByArtistRawJob(artistName));
  Future<List<Map<String, Object?>>> tracksByAlbumRaw(
    String albumTitle,
    String artistName,
  ) => _db.run(tracksByAlbumRawJob(albumTitle, artistName));
  Future<List<Map<String, Object?>>> allPlaylistsRaw({
    String searchQuery = '',
  }) => _db.run(allPlaylistsRawJob(searchQuery));
  Future<List<Map<String, Object?>>> tracksInPlaylistRaw(int playlistId) =>
      _db.run(tracksInPlaylistRawJob(playlistId));
  Future<List<Map<String, Object?>>> recentTracksRaw(int limit) =>
      _db.run(recentTracksRawJob(limit));
  Future<String?> firstTrackPathByArtist(String name) =>
      _db.run(firstTrackPathByArtistJob(name));
  Future<Map<String, Object?>?> artistEnrichment(String name) =>
      _db.run(artistEnrichmentJob(name));
  Future<List<String>> artistSourceGenres(String artistName) =>
      _db.run(artistSourceGenresJob(artistName));
  Future<List<Map<String, Object?>>> metadataGapArtists({
    int limit = 2000,
    bool everything = false,
  }) => _db.run(metadataGapArtistsJob(limit, everything: everything));
  Future<Map<String, Object?>> metadataCoverage({
    List<Map<String, Object?>>? gaps,
  }) => _db.run(metadataCoverageJob(gaps));

  // Artist metadata (phase 7: metadata_queries.dart, metadata_audit.dart).

  Future<int> setArtistsGenres(
    List<String> names,
    List<String> genres, {
    String? country,
  }) => _writeR(setArtistsGenresJob(names, genres, country: country));
  Future<int> bulkTagArtists(
    List<String> names, {
    String? genre,
    String? country,
  }) => _writeR(bulkTagArtistsJob(names, genre: genre, country: country));

  /// How many artists have genres or a country found online.
  Future<int> foundArtists() => _db.run(foundArtistCount);
  Future<Map<String, Object?>?> artistWorkbenchItem(String name) =>
      _db.run(artistWorkbenchItemJob(name));
  Future<void> rejectAliasPair(String a, String b) =>
      _write(rejectAliasPairJob(a, b));
  Future<void> dismissAuditFlag(String artist, String rule, String value) =>
      _write(dismissAuditFlagJob(artist, rule, value));
  Future<Map<String, List<Map<String, Object?>>>> auditFlags() =>
      _db.run(auditFlagsJob);
  Future<List<Map<String, Object?>>> duplicateArtists() =>
      _db.run(duplicateArtistsJob);

  /// `metadata_enrich._do_refresh_walk_models`: the album genres
  /// normalised against the enrichment, then the NPMI genre model rebuilt.
  /// The caller rebuilds the stations' artist graph. Never throws.
  Future<Map<String, Object?>> refreshWalkModels() async {
    final out = <String, Object?>{};
    if (!writable) return out;
    try {
      out['genre_fix'] = await _db.run(fixAndNormalizeTrackGenresJob);
    } catch (e) {
      debugPrint('track genre normalization failed: $e');
    }
    try {
      out['model_pairs'] = await _db.run(buildGenreAffinityJob);
    } catch (e) {
      debugPrint('walk model refresh failed: $e');
    }
    debugPrint('refresh_walk_models: $out');
    return out;
  }

  /// `track_graph.build_metadata_edges`: rewrites the artist tier of
  /// `track_neighbors`. Returns the edge count.
  Future<int> buildMetadataEdges([int k = kMetadataEdgesPerTrack]) {
    if (!writable) throw StateError('library opened read-only');
    return _db.run(buildMetadataEdgesJob(k));
  }

  // The similarity graph (graph_build.dart).

  /// `track_graph.build_acoustic_edges`: the coordinates of every analysed
  /// track recomputed, then the genre model. The caller reloads the
  /// stations (Python's `invalidate_coord_graph_cache`).
  Future<AcousticBuildResult> buildAcousticEdges() {
    if (!writable) throw StateError('library opened read-only');
    return _db.run(buildAcousticEdgesJob(featuresVersion: kFeaturesVersion));
  }

  /// The other name of the song at [path] ([otherNameOf]).
  Future<String?> otherName(String path) =>
      _db.run((db) => otherNameOf(db, path));

  /// The startup readiness check's counts.
  Future<GraphReadiness> graphReadiness() =>
      _db.run(graphReadinessJob(kFeaturesVersion));

  /// `track_graph.graph_status`: the assistant's init check.
  Future<GraphStatus> graphStatus() => _db.run(graphStatusJob);

  /// `get_tracks_missing_features`: the DSP offload's work list.
  Future<List<String>> tracksMissingFeatures() =>
      _db.run(tracksMissingFeaturesJob(kFeaturesVersion));

  /// `update_tracks_features_batch`: one batch of offloaded features.
  Future<void> storeFeatureRows(List<FeatureRow> rows) =>
      _write(storeFeatureRowsJob(rows));

  /// `update_track_features`: one track analysed on the phone.
  Future<void> updateTrackFeatures(String path, AudioFeatures f) =>
      _write(updateTrackFeaturesJob(path, f));

  Future<void> close() => _db.close();
}

// ── Jobs (run on the DB isolate) ────────────────────────────────────────────

/// Same rows as `db_manager.get_all_tracks` (INNER joins: a track whose album
/// or artist row is missing doesn't show in the Flet app either). Sorting
/// happens in memory; see track_query.dart.
List<Track> _selectAllTracks(Database db) => [
  for (final r in db.select('''
    SELECT t.id, t.path, t.title, t.duration, t.format, t.track_num,
           t.added_date, t.album_id, $credited, t.bitrate,
           $shownArtist AS artist,
           al.title AS album
    FROM tracks t
    JOIN albums  al ON t.album_id = al.id
    JOIN artists ar ON al.artist_id = ar.id
    ORDER BY t.id
  '''))
    trackFromRow(r),
];

/// The ids in [credited], read.
List<int> artistIdsOf(Object? s) => [
  if (s is String)
    for (final id in s.split(',')) ?int.tryParse(id),
  if (s is int) s,
];

/// A track row with the columns of [_selectAllTracks]. The fallbacks are
/// library.py `_track_row`'s and main.py `_play_track_core`'s:
/// `title or basename(path)`, `artist or "Unknown"`, `album or "Unknown"`.
Track trackFromRow(Row r) => Track(
  id: r['id'] as int,
  path: r['path'] as String,
  title: _or(r['title'] as String?, _basename(r['path'] as String)),
  artist: _or(r['artist'] as String?, 'Unknown'),
  album: _or(r['album'] as String?, 'Unknown'),
  duration: (r['duration'] as num?)?.toDouble() ?? 0,
  format: (r['format'] as String?) ?? '',
  trackNum: r['track_num'] as int?,
  addedDate: (r['added_date'] as num?)?.toDouble(),
  albumId: r['album_id'] as int?,
  artistIds: artistIdsOf(r['artist_ids']),
  names: r['names'] as String? ?? '',
  bitrate: r['bitrate'] as num?,
);

/// The database's coordinates were built by an older geometry pipeline. The
/// Flet app NULLs them on its next open and rebuilds; until then nothing may
/// walk them.
class StaleGeometryException implements Exception {
  StaleGeometryException(this.found);
  final int found;
  @override
  String toString() =>
      'Acoustic coordinates are from geometry v$found (current: '
      'v$kGeometryVersion). Open the library in the Flet app and re-run '
      'analysis to rebuild them.';
}

/// `db_manager.get_tracks_pca_coords` (same SQL, so the same row order as
/// the Flet app's), `get_artist_meta_for_paths` and `get_genre_affinity`,
/// including `_migrate_pca`'s rule that coordinates from an older
/// GEOMETRY_VERSION are invalid.
StationData _selectStationData(Database db) {
  final version = db.select('PRAGMA user_version').first.values.first as int;
  if (version < kGeometryVersion) throw StaleGeometryException(version);
  final rows = db.select('''
            SELECT pc.track_path AS path, pc.pca_coords, pc.cluster_id, pc.bpm, pc.energy,
                   t.title, t.duration,
                   $shownArtist AS artist,
                   al.title AS album,
                   al.genre AS genre
            FROM play_counts pc
            INNER JOIN tracks  t  ON t.path  = pc.track_path
            LEFT JOIN albums  al ON al.id   = t.album_id
            LEFT JOIN artists ar ON ar.id   = al.artist_id
            WHERE pc.pca_coords IS NOT NULL
            ORDER BY t.id
        ''');
  final stationRows = [
    for (final r in [...rows, ...streamedCoords(db)])
      StationRow(
        path: r['path'] as String,
        coords: r['pca_coords'] as Uint8List,
        bpm: (r['bpm'] as num?)?.toDouble() ?? 0,
        energy: (r['energy'] as num?)?.toDouble() ?? 0,
        title: r['title'] as String?,
        artist: r['artist'] as String?,
        album: r['album'] as String?,
      ),
  ];

  // Python logs and carries on without enrichment or the genre model (an
  // older database without the tables, a malformed row).
  final enrichment = <String, ArtistMeta>{};
  try {
    final here = db.select('''
      SELECT t.path AS path, ar.name AS artist,
             e.country AS country, e.genres AS genres, e.source AS source
      FROM tracks t
      JOIN albums al ON al.id = t.album_id
      JOIN artists ar ON ar.id = $leadArtist
      LEFT JOIN artist_enrichment e ON e.artist_name = ar.name
      ORDER BY t.id
    ''');
    for (final r in [...here, ...streamedArtistMeta(db)]) {
      final toks = <String>{};
      final raw = r['genres'] as String?;
      if (raw != null && raw.isNotEmpty) {
        try {
          for (final g in jsonDecode(raw) as List) {
            final tk = alnumOnly(pyLower((g as Map)['name'] as String? ?? ''));
            if (tk.isNotEmpty) toks.add(tk);
          }
        } catch (_) {}
      }
      enrichment[r['path'] as String] = ArtistMeta(
        artist: r['artist'] as String?,
        country: r['country'] as String?,
        genres: toks.toList(),
        manual: r['source'] == 'manual',
      );
    }
  } on SqliteException {
    enrichment.clear();
  }
  final npmi = <String, double>{};
  try {
    final m = db.select('SELECT model FROM genre_affinity WHERE id = 1');
    final raw = m.isEmpty ? null : m.first.values.first as String?;
    if (raw != null && raw.isNotEmpty) {
      (jsonDecode(raw) as Map).forEach((k, v) {
        npmi[k as String] = (v as num).toDouble();
      });
    }
  } catch (_) {
    npmi.clear();
  }
  return StationData(rows: stationRows, enrichment: enrichment, npmi: npmi);
}

DbJob<Map<String, Track>> _tracksBriefJob(List<String> paths) =>
    (db) => _selectTracksBrief(db, paths);

Map<String, Track> _selectTracksBrief(Database db, List<String> paths) {
  final out = <String, Track>{};
  for (var i = 0; i < paths.length; i += 500) {
    final chunk = paths.sublist(
      i,
      i + 500 > paths.length ? paths.length : i + 500,
    );
    final rows = db.select('''
      SELECT t.id, t.path, t.title, t.duration, t.format, t.track_num,
             t.added_date, $shownArtist AS artist, al.title AS album
      FROM tracks t
      LEFT JOIN albums  al ON al.id = t.album_id
      LEFT JOIN artists ar ON ar.id = al.artist_id
      WHERE t.path IN (${List.filled(chunk.length, '?').join(',')})
    ''', chunk);
    final away = [
      for (final p in chunk)
        if (streamedSong(p) != null) ?streamedTrack(db, p),
    ];
    for (final r in [...rows, ...away]) {
      final path = r['path'] as String;
      final uid = streamedSong(path);
      // autoplay._tracks: `title or basename`, `artist or "Unknown Artist"`,
      // `album or "Unknown Album"`.
      out[path] = Track(
        id: r['id'] as int,
        path: uid == null ? path : '',
        songUid: uid,
        onPhone: uid == null,
        title: _or(r['title'] as String?, uid == null ? _basename(path) : ''),
        artist: _or(r['artist'] as String?, 'Unknown Artist'),
        album: _or(r['album'] as String?, 'Unknown Album'),
        duration: (r['duration'] as num?)?.toDouble() ?? 0,
        format: (r['format'] as String?) ?? '',
        trackNum: r['track_num'] as int?,
        addedDate: uid == null ? (r['added_date'] as num?)?.toDouble() : null,
      );
    }
  }
  return out;
}

/// `dsp.FEATURES_VERSION`.
const kFeaturesVersion = 5;

(int, int) _featureCoverageJob(Database db) {
  final total = db.select('SELECT COUNT(*) AS n FROM tracks').first['n'] as int;
  final missing =
      db.select(
            'SELECT COUNT(*) AS n FROM tracks t '
            'LEFT JOIN play_counts pc ON pc.track_path = t.path '
            'WHERE pc.timbre IS NULL '
            '   OR COALESCE(pc.features_version, 0) < ?',
            [kFeaturesVersion],
          ).first['n']
          as int;
  return (total, missing);
}

DbJob<bool> _hasFeaturesJob(String path) =>
    (db) =>
        db.select(
          'SELECT 1 FROM play_counts WHERE track_path = ? AND timbre IS NOT NULL '
          'AND COALESCE(features_version, 0) >= ?',
          [path, kFeaturesVersion],
        ).isNotEmpty ||
        switch (streamedTrack(db, path)) {
          final r? =>
            r['timbre'] != null &&
                (r['features_version'] as int) >= kFeaturesVersion,
          null => false,
        };

DbJob<List<String>> _recentJob(int limit) => (db) {
  try {
    final rows =
        [
          ...db.select(
            '''
        SELECT t.path, MAX(ph.played_at) AS last_played
        FROM playback_history ph
        JOIN tracks t   ON t.path = ph.track_path
        JOIN albums al  ON al.id  = t.album_id
        JOIN artists ar ON ar.id  = al.artist_id
        WHERE ph.event IN ('played', 'completed')
        GROUP BY t.path
        ORDER BY last_played DESC
        LIMIT ?
      ''',
            [limit],
          ),
          ...streamedRecent(db, limit),
        ]..sort(
          (a, b) =>
              (b['last_played'] as num).compareTo(a['last_played'] as num),
        );
    return [for (final r in rows.take(limit)) r['path'] as String];
  } on SqliteException {
    return const [];
  }
};

String _or(String? v, String fallback) =>
    (v == null || v.isEmpty) ? fallback : v;

String _basename(String path) => path.split(RegExp(r'[/\\]')).last;
