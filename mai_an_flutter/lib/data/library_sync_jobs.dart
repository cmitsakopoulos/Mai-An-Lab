import 'package:mai_an_core/catalogue.dart';
import 'package:mai_an_core/household_logins.dart';
import 'package:mai_an_core/shared_settings.dart';
import 'package:sqlite3/sqlite3.dart';

import 'catalogue_sync.dart';

/// This phone's side of link protocol 3 (4.5), as jobs on the database
/// isolate: they take and return JSON-shaped values only, so they cross to
/// the UI isolate and back. The engine is core's (`sync.dart`); the driver
/// that calls these is `lib/sync/library_sync.dart`.

/// Who this phone is to the other device, and what it has seen. [name] is
/// what the other device shows for it (said again if it changed).
Map<String, Object?> syncHelloJob(
  Database db,
  String name, {
  String? keepFormat,
}) {
  var e = syncEngineOf(db);
  if (name.isNotEmpty) {
    final known = db.select('SELECT name FROM devices WHERE uid = ?', [
      e.deviceUid,
    ]);
    if (known.isEmpty || known.first['name'] != name) {
      e = SyncEngine.attach(
        catalogueOf(db),
        deviceName: name,
        deviceKind: 'phone',
      );
    }
  }
  if (name.isNotEmpty) {
    // Its own record (5.0 D2.2, 5.2 C7): what the others know of this phone.
    sayWhoIAm(
      e.cat,
      uid: e.deviceUid,
      name: name,
      kind: 'phone',
      role: DeviceRole.phone,
      keepFormat: keepFormat != null ? parseDeviceKeepFormat(keepFormat) : null,
    );
  }
  return SyncHello(
    device: e.deviceUid,
    name: name,
    kind: 'phone',
    vector: e.vector(),
  ).toJson();
}

/// Updates this phone's `keep_format` preference in its own device record
/// (5.2 C7) so the choice syncs across the household.
bool setDeviceKeepFormatJob(Database db, String keepFormat) {
  final e = syncEngineOf(db);
  return setDeviceKeepFormat(
    e.cat,
    uid: e.deviceUid,
    format: parseDeviceKeepFormat(keepFormat),
  );
}

/// Every device of the household (5.0 D2.2), as JSON records.
List<Map<String, Object?>> householdDevicesJob(Database db) => [
  for (final d in householdDevices(catalogueOf(db))) d.toJson(),
];

/// Forgets [uid] on every device ([gone]), or takes it back; whether it
/// changed anything (`SyncEngine.setDeviceGone`).
bool setDeviceGoneJob(Database db, String uid, bool gone) =>
    syncEngineOf(db).setDeviceGone(uid, gone: gone);

/// Asks [computer] to let this phone in with the key [hash] is of (5.3 H2);
/// null takes it back (`Introductions.knock`).
bool knockJob(Database db, String computer, String? hash) =>
    syncEngineOf(db).knock(computer, hash);

/// How big the library is (bytes): each song once, its biggest file on any
/// device.
int librarySizeJob(Database db) =>
    db
            .select(
              'SELECT COALESCE(SUM(b), 0) AS b FROM '
              '(SELECT MAX(size) AS b FROM files GROUP BY song_id)',
            )
            .first['b']
        as int;

/// The devices forgotten and not paired since: uid, name and when (ms).
List<Map<String, Object?>> goneDevicesJob(Database db) => [
  for (final d in syncEngineOf(db).goneDevices())
    {'uid': d.uid, 'name': d.name, 'at': d.at.millisecondsSinceEpoch},
];

/// A page of what the holder of [theirs] has not seen, with what this phone
/// had seen at that moment.
Map<String, Object?> syncPullJob(
  Database db,
  Map<String, int> theirs,
  int limit,
) {
  return syncPageOf(syncEngineOf(db), theirs, limit).toJson();
}

/// A page of the other device's changes, in one transaction; [seen] (the
/// last page of an answer) says what that device had seen. Returns what this
/// phone has seen now.
Map<String, int> syncAcceptJob(
  Database db,
  List<Map<String, Object?>> rows,
  Map<String, int>? seen,
) {
  final e = syncEngineOf(db);
  final parsed = [for (final r in rows) SyncRow.fromJson(r)];
  if (parsed.isNotEmpty) e.apply(parsed);
  if (seen != null) e.mergeVector(seen);
  return e.vector();
}

/// Songs this phone should hold under [mode] (5.0 D.3) and has no file of,
/// that another device holds: uids.
List<String> wantedHereJob(
  Database db,
  String mode,
  List<String> keep,
  int limit,
) => wantedHere(
  catalogueOf(db),
  device: syncEngineOf(db).deviceUid,
  mode: KeepMode.parse(mode),
  keep: keep.toSet(),
  limit: limit,
);

/// The songs a rule asks for, beside those [marked]: of a drive, whose
/// [folders] are given, and of playlists as they are now. Not for Every song.
List<String> ruledSongsJob(
  Database db,
  Map<String, Object?> rule,
  List<String> marked,
  List<String> folders,
) => [
  ...?songsOfRule(
    catalogueOf(db),
    KeepRule.fromJson(rule),
    marked: marked,
    folders: (_) => folders.isEmpty ? null : folders,
  ),
];

/// Playlists with songs, by name: what can be kept here.
List<({int id, String uid, String name, int songs})> keepablePlaylistsJob(
  Database db,
) => [
  for (final r in db.select(
    'SELECT p.id, p.uid, p.name, COUNT(DISTINCT e.song_id) AS n '
    'FROM playlists p '
    'JOIN playlist_entries e ON e.playlist_id = p.id '
    'GROUP BY p.id ORDER BY p.name',
  ))
    (
      id: r['id'] as int,
      uid: r['uid'] as String,
      name: r['name'] as String? ?? '',
      songs: r['n'] as int,
    ),
];

/// What this phone should fill (5.3 H3), as JSON (`uid`, `why`,
/// `replaces`): the songs it should hold and has no file of, then, when
/// [keptPrefix] says where its kept copies are (the download folder), the
/// songs it holds only as kept copies clearly below [target] or the best
/// copy elsewhere.
List<Map<String, Object?>> fillWantedJob(
  Database db,
  String mode,
  List<String> keep,
  String target,
  String? keptPrefix,
  int limit, [
  Map<String, String> picked = const {},
  List<String>? marked,
]) => [
  for (final w in fillWanted(
    catalogueOf(db),
    device: syncEngineOf(db).deviceUid,
    mode: KeepMode.parse(mode),
    keep: keep.toSet(),
    target: FormatProfile.tryParse(target) ?? FormatProfile.original,
    marked: marked?.toSet(),
    picked: {
      for (final e in picked.entries) e.key: parseDeviceKeepFormat(e.value),
    },
    kept: keptPrefix == null ? null : KeptArea(phoneLocation(db), keptPrefix),
    limit: limit,
  ))
    {'uid': w.uid, 'why': w.why.name, 'replaces': w.replaces},
];

/// What this phone holds and what its choice comes to ([keepLook]), as JSON.
Map<String, Object?> keepLookJob(
  Database db,
  String mode,
  List<String> keep,
  String target,
  List<String> formats,
) => keepLook(
  catalogueOf(db),
  device: syncEngineOf(db).deviceUid,
  mode: KeepMode.parse(mode),
  keep: keep.toSet(),
  target: parseDeviceKeepFormat(target),
  formats: [for (final f in formats) parseDeviceKeepFormat(f)],
).toJson();

/// Of the files [ids] the fill replaced by a better kept copy (5.3 H3),
/// the paths of this phone's own that may go: [mayDropReplaced] with the
/// keep format [keptAs]. The caller deletes them, then their rows.
List<String> replacedPathsJob(Database db, List<int> ids, String keptAs) {
  if (ids.isEmpty) return const [];
  final f = FormatProfile.tryParse(keptAs) ?? FormatProfile.original;
  return [
    for (final r in db.select(
      'SELECT path, codec, bitrate, sample_rate, bit_depth FROM files '
      'WHERE location_id = ? AND id IN (${List.filled(ids.length, '?').join(',')})',
      [phoneLocation(db), ...ids],
    ))
      if (mayDropReplaced(r, f)) r['path'] as String,
  ];
}

/// The last-copy rule (5.0 D.4) for this phone's file at [path], whose
/// bytes hash to [sha] (null when it couldn't be read): the hash is kept
/// (it syncs), then what the other devices hold of the song is weighed
/// against it. Null when the file isn't in the catalogue.
Map<String, Object?>? lastCopyJob(Database db, String path, String? sha) {
  final cat = catalogueOf(db);
  final f = cat.fileAt(phoneLocation(db), path);
  if (f == null) return null;
  if (sha != null) cat.setFileHash(f.fileId, sha);
  return copiesElsewhere(
    cat,
    f.songId,
    sha,
    device: syncEngineOf(db).deviceUid,
  ).toJson();
}

/// One of this phone's own files, as another device names it (5.0 D2.4):
/// by hash [sha], or by location id [loc] and [path]. `{path, sha, size}`,
/// or null when the phone holds no such file.
Map<String, Object?>? ownFileJob(
  Database db,
  String? sha,
  String? loc,
  String? path,
) {
  final c = ownFile(
    catalogueOf(db),
    here: syncEngineOf(db).deviceUid,
    sha: sha,
    loc: loc,
    path: path,
  );
  if (c == null || c.locationKind != 'phone') return null;
  return {'path': c.path, 'sha': c.sha, 'size': c.size};
}

/// Every copy of the song [uid] on every device, best first, as this phone
/// sees them (5.0 D2.5: what streaming chooses from). Empty when the
/// catalogue has no such song.
List<SongCopy> songCopiesJob(Database db, String uid) {
  final r = db.select('SELECT id FROM songs WHERE uid = ?', [uid]);
  if (r.isEmpty) return const [];
  return copiesOf(
    catalogueOf(db),
    r.first['id'] as int,
    here: syncEngineOf(db).deviceUid,
  );
}

/// The song of this phone's file at [path] (its uid), or null.
String? songUidAtJob(Database db, String path) {
  final r = db.select(
    'SELECT s.uid FROM files f JOIN songs s ON s.id = f.song_id '
    'WHERE f.location_id = ? AND f.path = ? LIMIT 1',
    [phoneLocation(db), path],
  );
  return r.isEmpty ? null : r.first['uid'] as String?;
}

({String title, String? artist})? streamSongInfoJob(Database db, int songId) {
  final song = catalogueOf(db).song(songId);
  return song == null
      ? null
      : (title: '${song['title'] ?? ''}', artist: song['artist'] as String?);
}

/// The artist and album a song kept here goes under (5.0 D2.8), or null.
({String artist, String album})? songFoldersJob(Database db, String uid) {
  final cat = catalogueOf(db);
  final id = cat.songIdByUid(uid);
  final s = id == null ? null : cat.song(id);
  if (s == null) return null;
  String pick(Object? a, Object? b) =>
      '${(a is String && a.trim().isNotEmpty ? a : b) ?? ''}'.trim();
  return (
    artist: pick(s['album_artist'], s['artist']),
    album: pick(s['album'], null),
  );
}

/// A file kept from the stream cache at [path] joins its song [uid] at
/// once (5.0 D2.8), with the hash the cache checked.
int keepJoinJob(
  Database db,
  String path,
  String uid,
  SongCopy copy,
  int size,
  String? sha,
) => joinKept(
  catalogueOf(db),
  copy,
  songUid: uid,
  locationId: phoneLocation(db),
  rel: path,
  size: size,
  sha: sha,
);

/// Hashes of this phone's files, by path, worked out for another device
/// (5.0 D.4): each is kept on its file. Returns this phone's catalogue id.
String keepFileHashesJob(Database db, Map<String, String> hashes) {
  final cat = catalogueOf(db);
  final loc = phoneLocation(db);
  for (final MapEntry(key: path, value: sha) in hashes.entries) {
    final f = cat.fileAt(loc, path);
    if (f != null) cat.setFileHash(f.fileId, sha);
  }
  return syncEngineOf(db).deviceUid;
}

List<DriveFile> driveFilesJob(Database db) =>
    driveFiles(catalogueOf(db), {phoneLocation(db)});

/// Free up space (5.0 D.5): this phone's files of songs another device also
/// holds, the song played longest ago first, songs in [keep] passed over:
/// paths. Each must still pass the last-copy rule when it goes.
List<String> freeUpOrderJob(Database db, List<String> keep) => [
  for (final f in freeUpOrder(
    catalogueOf(db),
    device: syncEngineOf(db).deviceUid,
    keep: keep.toSet(),
    limit: 100000,
  ))
    f.path,
];

// ── Lyrics (5.1): kept in the catalogue, synced, never in the files ──

/// Song [uid]'s lyrics as kept, or null (never looked up).
SongLyrics? lyricsOfSongJob(Database db, String uid) {
  final id = songIdForRef(db, 'song:$uid');
  return id == null ? null : storedLyrics(db, id);
}

/// What an LRCLIB lookup of song [uid] needs to know, or null.
({String title, String artist, String album, double? seconds})? lyricsQueryJob(
  Database db,
  String uid,
) {
  final id = songIdForRef(db, 'song:$uid');
  return id == null ? null : lyricsQueryOf(db, id);
}

/// Keeps [l] as song [uid]'s lyrics: logged, so it reaches every device.
bool storeLyricsJob(Database db, String uid, SongLyrics l) {
  final id = songIdForRef(db, 'song:$uid');
  if (id == null) return false;
  syncEngineOf(db); // the triggers, before the write they log
  storeLyrics(db, id, l);
  return true;
}

/// The household's logins as this phone sees them (5.2 F11): per source the
/// cell's clock, whether it was removed, and the login when [key] (encoded)
/// opens it. Clears the logins of services removed in 5.3 first.
Map<String, Object?> householdLoginCellsJob(Database db, String? key) {
  final logins = HouseholdLogins(syncEngineOf(db).cat);
  // 5.3: Qobuz and Deezer logins are cleared for the whole household.
  logins.dropRemoved();
  final k = HouseholdKey.decode(key);
  return {
    for (final s in HouseholdLogins.sources)
      if (logins.cell(s) case final c?)
        s: {
          'clock': c.clock,
          'origin': c.origin,
          'removed': c.removed,
          'login': ?logins.read(s, k),
        },
  };
}

/// Sets the household's login for [source] (null removes it), sealed under
/// [key]. Returns the cell's clock after.
String? householdLoginWriteJob(
  Database db,
  String source,
  Map<String, Object?>? login,
  String key,
) {
  final logins = HouseholdLogins(syncEngineOf(db).cat);
  final k = HouseholdKey.decode(key);
  if (k == null) throw StateError('No household key');
  logins.write(source, login, k);
  return logins.cell(source)?.clock;
}

/// Seals again under [to] what [from] could open (both encoded keys).
int householdLoginResealJob(Database db, String from, String to) {
  final a = HouseholdKey.decode(from), b = HouseholdKey.decode(to);
  if (a == null || b == null) return 0;
  return HouseholdLogins(syncEngineOf(db).cat).reseal(a, b);
}

/// The settings shared by the whole household (5.3), by key: the choice
/// (null when this version doesn't know it) and its clock.
Map<String, SharedValue> sharedSettingsJob(Database db) {
  final shared = SharedSettings(syncEngineOf(db).cat);
  return {
    for (final s in SharedSetting.values)
      if (shared.clockOf(s) case final clock?)
        s.key: (value: shared.read(s), clock: clock),
  };
}

typedef SharedValue = ({String? value, String clock});

/// Who uses what, as [SettingsAcross] JSON.
Map<String, Object?> settingsAcrossJob(Database db) =>
    settingsAcross(syncEngineOf(db).cat).toJson();

/// Keeps a setting on this phone alone; a null [value] goes back to the
/// household's.
bool keepOwnSettingJob(Database db, String key, String? value) {
  final s = SharedSetting.of(key);
  return s != null && DeviceChoices(syncEngineOf(db).cat).keepOwn(s, value);
}

/// Tells the other devices what this phone uses ([DeviceChoices.tell]).
bool tellSettingJob(Database db, String key, String? value) =>
    DeviceChoices(syncEngineOf(db).cat).tell(key, value);

/// The icon of the device [uid], on every device.
bool pickDeviceIconJob(Database db, String uid, String? icon) =>
    DeviceIcons(syncEngineOf(db).cat).pick(uid, icon);

/// Chooses [value] for the whole household. Returns the choice's clock.
String? shareSettingJob(Database db, String key, String value) {
  final s = SharedSetting.of(key);
  if (s == null) return null;
  final shared = SharedSettings(syncEngineOf(db).cat)..write(s, value);
  return shared.clockOf(s);
}
