import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:sqlite3/sqlite3.dart';

import '../catalogue.dart';
import '../entities.dart';
import '../household.dart' show DeviceCan, DeviceRecord;
import 'artists.dart';
import 'names.dart';
import 'sources.dart' show ArtistNames, SourceUnavailable;

/// Covers and artists' pictures in the library (5.3), the same on the phone
/// and the Companion. A small copy of each is kept in `artwork` and synced,
/// so every device shows them, offline too. Albums and artists point at it.
/// Nothing here writes to a music file, and only what has no picture gets one:
/// a cover that is there is never replaced by one found online.

/// The longer side of a small copy, and the most bytes it may have.
const kThumbPx = 250;
const kThumbMaxBytes = 40000;

/// `artwork.origin`: the file's own, or found online.
const kArtFile = 'file', kArtWeb = 'web';

/// A small copy of a picture: a JPEG.
class ArtPicture {
  const ArtPicture(this.bytes, {this.width, this.height, this.url});

  final Uint8List bytes;

  /// Of the whole picture, when that is known.
  final int? width, height;

  /// Where the whole one is.
  final String? url;

  String get hash => sha256.convert(bytes).toString().substring(0, 32);

  /// Whether it can be kept: a JPEG, and small.
  bool get fits => bytes.length <= kThumbMaxBytes && jpegSize(bytes) != null;
}

/// The size of the JPEG [b], or null when it isn't one.
({int width, int height})? jpegSize(List<int> b) {
  if (b.length < 4 || b[0] != 0xFF || b[1] != 0xD8) return null;
  var i = 2;
  while (i + 9 < b.length) {
    if (b[i] != 0xFF) return null;
    final m = b[i + 1];
    if (m == 0xFF) {
      i++; // padding
      continue;
    }
    if (m >= 0xC0 && m <= 0xCF && m != 0xC4 && m != 0xC8 && m != 0xCC) {
      return (
        width: b[i + 7] << 8 | b[i + 8],
        height: b[i + 5] << 8 | b[i + 6],
      );
    }
    if (m == 0x01 || (m >= 0xD0 && m <= 0xD8)) {
      i += 2;
    } else {
      i += 2 + (b[i + 2] << 8 | b[i + 3]);
    }
  }
  return null;
}

// ── Online ──

/// Where pictures may come from: Deezer's and the Cover Art Archive's hosts.
bool isArtHost(Uri u) {
  bool under(String d) => u.host == d || u.host.endsWith('.$d');
  return u.scheme == 'https' &&
      (under('dzcdn.net') ||
          under('coverartarchive.org') ||
          under('archive.org'));
}

/// The address of [url]'s small copy: both services have them ready.
String smallArtUrl(String url) => url
    .replaceFirst(RegExp(r'/\d+x\d+-'), '/${kThumbPx}x$kThumbPx-')
    .replaceFirst(RegExp(r'/front(-\d+)?$'), '/front-250');

/// Fetches pictures the matcher found.
class ArtWeb {
  ArtWeb({required this.userAgent, this.fetch});

  final String userAgent;

  /// In place of the network (tests): the bytes, or null when there is none.
  final Future<Uint8List?> Function(Uri uri)? fetch;
  HttpClient? _http;

  /// The small copy of [url]; null when there is no such picture. Throws
  /// [SourceUnavailable] when it couldn't be asked.
  Future<ArtPicture?> small(String url) async {
    final b = await _get(smallArtUrl(url), kThumbMaxBytes);
    if (b == null) return null;
    final p = ArtPicture(b, url: url);
    return p.fits ? p : null;
  }

  /// The whole picture; null when there is none. Throws like [small].
  Future<Uint8List?> large(String url) async {
    final b = await _get(url, 3 << 20);
    return b == null || jpegSize(b) == null ? null : b;
  }

  Future<Uint8List?> _get(String url, int max) async {
    var at = Uri.tryParse(url);
    if (at == null || !isArtHost(at)) return null;
    final fake = fetch;
    if (fake != null) return fake(at);
    final http = _http ??= HttpClient()
      ..connectionTimeout = const Duration(seconds: 8);
    try {
      for (var hop = 0; hop < 5; hop++) {
        final req = await http.getUrl(at!);
        req.followRedirects = false;
        req.headers.set('user-agent', userAgent);
        final r = await req.close().timeout(const Duration(seconds: 15));
        final to = r.isRedirect ? r.headers.value('location') : null;
        if (to != null) {
          unawaited(r.drain<void>().catchError((_) {}));
          at = at.resolve(to);
          if (!isArtHost(at)) return null;
          continue;
        }
        if (r.statusCode != 200) {
          unawaited(r.drain<void>().catchError((_) {}));
          if (r.statusCode == 404 || r.statusCode == 400) return null;
          throw SourceUnavailable('pictures answered ${r.statusCode}');
        }
        final out = BytesBuilder(copy: false);
        await for (final c in r.timeout(const Duration(seconds: 20))) {
          out.add(c);
          if (out.length > max) return null;
        }
        return out.takeBytes();
      }
      return null;
    } on SourceUnavailable {
      rethrow;
    } catch (e) {
      throw SourceUnavailable('pictures: $e');
    }
  }

  void close() => _http?.close(force: true);
}

// ── What this device did, never synced ──

void _ensureTables(Database db) {
  // The albums (or songs without one) whose files here were looked at and
  // have no cover, and what files they had then. The row '' says all were
  // looked at, once.
  db.execute('''
    CREATE TABLE IF NOT EXISTS art_files (
      uid  TEXT PRIMARY KEY,
      mark TEXT NOT NULL
    ) WITHOUT ROWID''');
  // The albums and artists looked up: how many of their songs were tried,
  // when, and until when they are left alone.
  db.execute('''
    CREATE TABLE IF NOT EXISTS art_lookups (
      uid   TEXT PRIMARY KEY,
      n     INTEGER NOT NULL,
      at    REAL NOT NULL,
      until REAL NOT NULL
    ) WITHOUT ROWID''');
}

double _secs(DateTime t) => t.millisecondsSinceEpoch / 1000;

final _noAlbum = Entities.keyOf(Entities.unknownAlbum);
final _noArtist = Entities.keyOf(Entities.unknownArtist);

/// Whether the album of the row (its `al_fold`) is one that has a cover. The
/// songs without an album share a row that isn't one.
bool _isAlbum(Object? fold) => fold != null && fold != _noAlbum;

String? _self(Database db) {
  if (db
      .select("SELECT 1 FROM sqlite_master WHERE name = 'sync_state'")
      .isEmpty) {
    return null;
  }
  return db
          .select("SELECT v FROM sync_state WHERE k = 'device'")
          .firstOrNull?['v']
      as String?;
}

// ── The files' own covers ──

/// An album (or a song without one) whose files here may have a cover the
/// library doesn't.
class CoverCheck {
  const CoverCheck(this.uid, this.mark, this.files);
  final String uid, mark;

  /// Its files here, by path.
  final List<String> files;
}

/// The next ones to look at, at most [limit]; not those in [skip].
List<CoverCheck> coversToCheck(
  Database db, {
  int limit = 50,
  Set<String> skip = const {},
}) {
  _ensureTables(db);
  final marks = {
    for (final r in db.select('SELECT uid, mark FROM art_files'))
      r['uid'] as String: r['mark'] as String,
  };
  final all = <String, (List<String>, int, num)>{};
  for (final r in db.select(
    'SELECT f.id, f.path, f.mtime, l.root, s.uid AS song, al.uid AS album, '
    'al.fold, aw.hash, aw.origin FROM files f '
    'JOIN locations l ON l.id = f.location_id JOIN songs s ON s.id = f.song_id LEFT JOIN albums al ON al.id = s.album_id '
    'LEFT JOIN artwork aw ON aw.hash = CASE WHEN al.fold IS NULL OR al.fold = ? '
    'THEN s.artwork ELSE al.artwork END '
    "WHERE (l.device IS NULL OR l.device = ?) "
    "AND (l.root IS NOT NULL OR f.path LIKE '/%') ORDER BY f.id DESC",
    [_noAlbum, _self(db)],
  )) {
    // Found online: the file's own comes before it. Any other stays.
    if (r['hash'] != null && r['origin'] != kArtWeb) continue;
    final uid = (_isAlbum(r['fold']) ? r['album'] : r['song']) as String;
    if (skip.contains(uid)) continue;
    final path = r['path'] as String, root = r['root'] as String?;
    final (files, newest, mtime) = all[uid] ?? (<String>[], 0, 0);
    files.add(root == null || path.startsWith('/') ? path : '$root/$path');
    final t = (r['mtime'] as num?) ?? 0, id = r['id'] as int;
    all[uid] = (files, id > newest ? id : newest, t > mtime ? t : mtime);
  }
  final out = <CoverCheck>[];
  for (final MapEntry(key: uid, value: (files, newest, mtime)) in all.entries) {
    final mark = '${files.length}:$newest:$mtime';
    if (marks[uid] == mark) continue;
    out.add(CoverCheck(uid, mark, files));
    if (out.length >= limit) break;
  }
  return out;
}

/// Keeps what looking at [c]'s files came to: their cover, or none.
/// True when the library has a cover it hadn't.
bool keepFileCover(Catalogue cat, CoverCheck c, ArtPicture? p) {
  final db = cat.db;
  _ensureTables(db);
  return _tx(db, () {
    if (p == null || !p.fits) {
      db.execute('INSERT OR REPLACE INTO art_files (uid, mark) VALUES (?, ?)', [
        c.uid,
        c.mark,
      ]);
      return false;
    }
    final now = _artOf(db, c.uid);
    if (now == null || (now.hash != null && now.origin != kArtWeb)) {
      return false;
    }
    _put(db, p, kArtFile);
    _point(db, c.uid, p.hash);
    if (now.hash case final h?) _drop(db, h);
    return true;
  });
}

/// Every file here was looked at: this device's record says so from now on,
/// so whoever looks covers up online needn't wait for it.
void allCoversChecked(Database db) {
  _ensureTables(db);
  db.execute("INSERT OR IGNORE INTO art_files (uid, mark) VALUES ('', '')");
}

/// Whether [allCoversChecked] was said here.
bool coversChecked(Database db) =>
    db
        .select("SELECT 1 FROM sqlite_master WHERE name = 'art_files'")
        .isNotEmpty &&
    db.select("SELECT 1 FROM art_files WHERE uid = ''").isNotEmpty;

/// Looks at the files' own covers, one album after the other.
class CoverKeeper {
  CoverKeeper({
    required this.next,
    required this.cover,
    required this.keep,
    required this.finished,
    required this.allowed,
    this.onKept,
  });

  /// [coversToCheck], [keepFileCover] and [allCoversChecked], where the
  /// database is.
  final Future<List<CoverCheck>> Function(Set<String> skip) next;
  final Future<bool> Function(CoverCheck c, ArtPicture? p) keep;
  final Future<void> Function() finished;

  /// The small copy of the cover the file at this path shows, or null.
  final Future<ArtPicture?> Function(String path) cover;
  final Future<bool> Function() allowed;

  /// So many covers were kept in this run.
  final void Function(int n)? onKept;

  /// Files of one album looked at before it counts as having no cover.
  static const tries = 3;

  /// One pass. Returns how many covers it kept.
  Future<int> run() async {
    var kept = 0;
    final away = <String>{};
    try {
      while (await allowed()) {
        final batch = await next(away);
        if (batch.isEmpty) {
          await finished();
          break;
        }
        for (final c in batch) {
          if (!await allowed()) return kept;
          final here = [
            for (final f in c.files)
              if (await File(f).exists()) f,
          ];
          if (here.isEmpty) {
            away.add(c.uid); // a drive that isn't connected
            continue;
          }
          ArtPicture? p;
          for (final f in here.take(tries)) {
            p = await cover(f);
            if (p != null && p.fits) break;
            p = null;
          }
          if (await keep(c, p)) kept++;
        }
      }
      return kept;
    } finally {
      if (kept > 0) onKept?.call(kept);
    }
  }
}

// ── What to look up online ──

/// What a song's lookup should also bring: a cover for its album, a picture
/// of its artist, and the artist's genres and country, by uid. Of a song by
/// several, that is the lead's where the library has them on their own, else
/// that of the joint name.
class ArtWants {
  const ArtWants({
    this.cover,
    this.picture,
    this.facts,
    this.pictureAs,
    this.factsAs,
    this.open = const {},
  });
  final String? cover, picture, facts;
  final ArtistNames? pictureAs, factsAs;

  /// Everything the song could bring something for, whether or not it is
  /// that one's turn: an answer to one of these is still of use.
  final Set<String> open;
}

/// Once: joint names were looked up as if they were one artist, and led to
/// nothing.
void _retryJoint(Database db) {
  const key = 'joint_artists_retried';
  if (db.select('SELECT 1 FROM catalogue_meta WHERE key = ?', [
    key,
  ]).isNotEmpty) {
    return;
  }
  _tx(db, () {
    for (final r in db.select(
      'SELECT l.uid, a.name FROM art_lookups l JOIN artists a '
      "ON l.uid IN (a.uid, 'f:' || a.uid)",
    )) {
      if (namesBefore('${r['name']}').isEmpty) continue;
      db.execute('DELETE FROM art_lookups WHERE uid = ?', [r['uid']]);
    }
    db.execute('INSERT INTO catalogue_meta (key, value) VALUES (?, ?)', [
      key,
      '1',
    ]);
  });
}

/// The covers and pictures emptied on purpose, here or on another device.
Set<String> _emptiedArt(Database db) => {
  if (_self(db) != null)
    for (final r in db.select(
      "SELECT key FROM sync_log WHERE value = 'null' AND "
      "((entity = 'album' AND field = 'artwork') OR "
      "(entity = 'artist' AND field = 'picture'))",
    ))
      r['key'] as String,
};

/// Gives artists with a joint name ("Ann & Bo") the picture, genres and
/// country the library has of their lead, where they have none: nobody is
/// asked. Taken back like anything found. Returns how many artists got some.
int lendToJoint(Catalogue cat) {
  final db = cat.db;
  return _tx(db, () {
    final book = ArtistBook(db), emptied = _emptiedArt(db);
    final got = lendFacts(db, book);
    for (final a in book.used) {
      final uid = a['uid'] as String;
      if (a['picture'] != null || emptied.contains(uid)) continue;
      final from = book.lead('${a['name']}', has: (l) => l['picture'] != null);
      if (from == null) continue;
      _point(db, uid, from['picture'] as String);
      got.add(uid);
    }
    return got.length;
  });
}

/// How long an album or artist without a picture is left alone after so many
/// of its songs were tried.
const _rest = Duration(days: 60), _busy = Duration(hours: 6);
const _songTries = 3;

/// How long a cover is left to the device that has the files.
const _filesFirst = Duration(days: 2);

/// The songs whose album lacks a cover, or whose artist lacks a picture or
/// genres and a country, and which may be looked up now. With [song], for that one, whether or not it
/// was looked up already.
Map<int, ArtWants> artWants(Database db, {DateTime? now, int? song}) {
  _ensureTables(db);
  if (song == null) _retryJoint(db);
  final t = _secs(now ?? DateTime.now());
  final looked = song != null
      ? const <String, Row>{}
      : {
          for (final r in db.select('SELECT * FROM art_lookups'))
            r['uid'] as String: r,
        };
  final emptied = _emptiedArt(db);
  final maybeInFiles = song != null ? const <String>{} : _maybeInFiles(db, t);
  final emptiedFacts = emptiedArtistFacts(db);
  bool may(String? uid) {
    if (uid == null || emptied.contains(uid)) return false;
    final l = looked[uid];
    if (l == null) {
      if (!maybeInFiles.contains(uid)) return true;
      db.execute(
        'INSERT INTO art_lookups (uid, n, at, until) VALUES (?, 0, ?, ?)',
        [uid, t, t + _filesFirst.inSeconds],
      );
      maybeInFiles.remove(uid);
      looked[uid] = db.select('SELECT * FROM art_lookups WHERE uid = ?', [
        uid,
      ]).first;
      return false;
    }
    if (t < (l['at'] as num) || t >= (l['until'] as num)) {
      return (l['n'] as int) < _songTries ||
          t - (l['at'] as num) >= _rest.inSeconds;
    }
    return false;
  }

  ArtistBook? book;
  final out = <int, ArtWants>{};
  for (final r in db.select(
    'SELECT s.id, s.artist, al.uid AS album, al.fold AS al_fold, al.artwork, '
    'ar.uid AS ar_uid, ar.fold AS ar_fold, ar.name AS ar_name, ar.picture, '
    'ar.genres, ar.country '
    'FROM songs s LEFT JOIN albums al ON al.id = s.album_id '
    "LEFT JOIN song_artists sa ON sa.song_id = s.id AND sa.role = 'main' "
    'AND sa.position = 0 LEFT JOIN artists ar ON ar.id = sa.artist_id '
    '${song == null ? '' : 'WHERE s.id = ?'}',
    [?song],
  )) {
    final cover = _isAlbum(r['al_fold']) && r['artwork'] == null
        ? r['album'] as String?
        : null;
    // Who a picture or facts could be of, the likeliest first.
    final whom = <(String uid, ArtistNames as, Object? picture, bool blank)>[];
    var known = false;
    if (r['ar_fold'] != null && r['ar_fold'] != _noArtist) {
      final name = '${r['ar_name']}', credit = '${r['artist'] ?? ''}'.trim();
      bool blank(Row a, Object? uid) => const [
        'genres',
        'country',
      ].any((f) => artistBlank(a[f]) && !emptiedFacts.contains('$uid|$f'));
      final joint = namesBefore(name).isNotEmpty;
      final lead = joint ? (book ??= ArtistBook(db)).lead(name) : null;
      if (lead != null) {
        known = !artistBlank(lead['genres']) || !artistBlank(lead['country']);
        whom.add((
          lead['uid'] as String,
          ArtistNames([
            for (final n in {'${lead['name']}', ...namesBefore(name)})
              if (book!.isCalled(lead, n)) n,
          ]),
          lead['picture'],
          blank(lead, lead['uid']),
        ));
      }
      final first = joint ? leadArtist(name) : null;
      whom.add((
        r['ar_uid'] as String,
        ArtistNames([
          for (final n in {name, if (credit.isNotEmpty) credit})
            // "Ann feat. Bo" is no name of its own.
            if (first == null || Catalogue.fold(n) != Catalogue.fold(first)) n,
          // Where the library has the lead, theirs is lent, not looked up
          // again under this name.
        ], lead: lead == null ? first : null),
        r['picture'],
        blank(r, r['ar_uid']),
      ));
    }
    // A joint name waits for nothing more once its lead has it ([lendToJoint]).
    final pictures = whom.any((w) => w.$1 != r['ar_uid'] && w.$3 != null)
        ? const <(String, ArtistNames, Object?, bool)>[]
        : [...whom.where((w) => w.$3 == null)];
    final facts = whom.any((w) => w.$1 != r['ar_uid'] && !w.$4)
        ? const <(String, ArtistNames, Object?, bool)>[]
        : [
            for (final (i, w) in whom.indexed)
              // The lead is known, only not all of it: nobody knows more.
              if (w.$4 && (i == 0 || !known)) w,
          ];
    final picture = pictures.where((w) => may(w.$1)).firstOrNull;
    final about = facts.where((w) => may(artistFactsKey(w.$1))).firstOrNull;
    final w = ArtWants(
      cover: may(cover) ? cover : null,
      picture: picture?.$1,
      pictureAs: picture?.$2,
      facts: about?.$1,
      factsAs: about?.$2,
      open: {
        ?cover,
        for (final w in pictures)
          if (!emptied.contains(w.$1)) w.$1,
        for (final w in facts) artistFactsKey(w.$1),
      },
    );
    if (w.cover != null || w.picture != null || w.facts != null) {
      out[r['id'] as int] = w;
    }
  }
  return out;
}

/// Which song of [uid] to try next, counted from the first.
Map<String, int> artTries(Database db, {DateTime? now}) {
  _ensureTables(db);
  final t = _secs(now ?? DateTime.now());
  return {
    for (final r in db.select('SELECT uid, n, at FROM art_lookups'))
      r['uid'] as String: t - (r['at'] as num) >= _rest.inSeconds
          ? 0
          : r['n'] as int,
  };
}

/// The other devices that are about and whose files' covers nobody read yet:
/// their names, by uid.
Map<String, String> _behind(Database db, double t) {
  final self = _self(db);
  return {
    for (final r in db.select('SELECT * FROM devices'))
      if (DeviceRecord.fromRow(r) case final d
          when d.uid != self &&
              !d.can.contains(DeviceCan.covers) &&
              d.seen != null &&
              t - _secs(d.seen!) < const Duration(days: 7).inSeconds)
        d.uid: d.name,
  };
}

/// Covers left to other devices for now, because their files may have them:
/// how many, and which devices would have to open the app.
({int covers, List<String> devices}) coversLeft(Database db, {DateTime? now}) {
  _ensureTables(db);
  final t = _secs(now ?? DateTime.now());
  final names = _behind(db, t);
  if (names.isEmpty) return (covers: 0, devices: const []);
  final albums = <String>{}, by = <String>{};
  for (final r in db.select(
    'SELECT DISTINCT al.uid, l.device FROM art_lookups a '
    'JOIN albums al ON al.uid = a.uid JOIN songs s ON s.album_id = al.id '
    'JOIN files f ON f.song_id = s.id JOIN locations l ON l.id = f.location_id '
    'WHERE al.artwork IS NULL AND a.n = 0 AND a.until > ?',
    [t],
  )) {
    if (names[r['device']] case final name?) {
      albums.add(r['uid'] as String);
      by.add(name);
    }
  }
  return (covers: albums.length, devices: by.toList()..sort());
}

/// Albums whose files may have a cover nobody looked at yet: files here that
/// weren't, or files of another device that is about and doesn't say it is
/// done.
Set<String> _maybeInFiles(Database db, double t) {
  final self = _self(db);
  final behind = _behind(db, t).keys.toSet();
  return {
    for (final r in db.select(
      'SELECT DISTINCT al.uid, l.device, l.root IS NOT NULL OR '
      "f.path LIKE '/%' AS reach, a.uid AS done FROM files f "
      'JOIN locations l ON l.id = f.location_id '
      'JOIN songs s ON s.id = f.song_id JOIN albums al ON al.id = s.album_id '
      'LEFT JOIN art_files a ON a.uid = al.uid WHERE al.artwork IS NULL',
    ))
      if (r['device'] == null || r['device'] == self
          ? r['reach'] == 1 && r['done'] == null
          : behind.contains(r['device']))
        r['uid'] as String,
  };
}

/// What looking for one picture came to.
class ArtAnswer {
  const ArtAnswer(this.uid, this.picture, {this.later = false});

  /// Of the album or artist.
  final String uid;

  /// Null when this song led to none.
  final ArtPicture? picture;

  /// It couldn't be asked: tried again in a few hours.
  final bool later;
}

/// This song led to nothing for [uid]: after [_songTries] of them it is left
/// alone for a while. [all] when no other song would help.
void _tried(
  Database db,
  String uid,
  double t, {
  bool later = false,
  bool all = false,
}) {
  final was = db.select('SELECT * FROM art_lookups WHERE uid = ?', [
    uid,
  ]).firstOrNull;
  final again = was != null && t - (was['at'] as num) < _rest.inSeconds;
  db.execute(
    'INSERT OR REPLACE INTO art_lookups (uid, n, at, until) '
    'VALUES (?, ?, ?, ?)',
    [
      uid,
      all ? _songTries : (again ? was['n'] as int : 0) + (later ? 0 : 1),
      t,
      later ? t + _busy.inSeconds : 0,
    ],
  );
}

/// Fills in the artist [wants] still stands for. Whether anything came of it.
bool applyArtist(Database db, ArtWants wants, ArtistAnswer a, {DateTime? now}) {
  if (!wants.open.contains(artistFactsKey(a.uid))) return false;
  final facts = a.facts;
  final filled = facts != null && fillArtist(db, a.uid, facts, own: a.own);
  // Even where not all is known: nobody else would know more.
  _tried(
    db,
    artistFactsKey(a.uid),
    _secs(now ?? DateTime.now()),
    later: a.later,
    all: a.known && !a.later,
  );
  return filled;
}

/// Puts what was found where there is nothing. [wants] is what the song still
/// stands for ([artWants]). Returns how many pictures it put.
int applyArt(
  Database db,
  ArtWants wants,
  List<ArtAnswer> answers, {
  DateTime? now,
}) {
  _ensureTables(db);
  final t = _secs(now ?? DateTime.now());
  var filled = 0;
  for (final a in answers) {
    if (!wants.open.contains(a.uid)) continue;
    final p = a.picture;
    if (p == null || !p.fits) {
      _tried(db, a.uid, t, later: a.later);
      continue;
    }
    final has = _artOf(db, a.uid);
    if (has == null || has.hash != null) continue;
    _put(db, p, kArtWeb);
    _point(db, a.uid, p.hash);
    filled++;
  }
  return filled;
}

// ── Rows ──

T _tx<T>(Database db, T Function() body) {
  db.execute('SAVEPOINT art');
  try {
    final r = body();
    db.execute('RELEASE art');
    return r;
  } catch (_) {
    db.execute('ROLLBACK TO art');
    db.execute('RELEASE art');
    rethrow;
  }
}

/// Where [uid]'s picture is said: an artist, an album, or a song.
(String table, String column) _where(String uid) => uid.startsWith('a:')
    ? ('artists', 'picture')
    : uid.startsWith('b:')
    ? ('albums', 'artwork')
    : ('songs', 'artwork');

/// What [uid] shows now; null when it isn't there any more.
({String? hash, String? origin})? _artOf(Database db, String uid) {
  final (table, col) = _where(uid);
  final r = db.select(
    'SELECT x.$col AS hash, aw.origin FROM $table x '
    'LEFT JOIN artwork aw ON aw.hash = x.$col WHERE x.uid = ?',
    [uid],
  ).firstOrNull;
  return r == null
      ? null
      : (hash: r['hash'] as String?, origin: r['origin'] as String?);
}

void _point(Database db, String uid, String? hash) {
  final (table, col) = _where(uid);
  db.execute('UPDATE $table SET $col = ? WHERE uid = ?', [hash, uid]);
}

void _put(Database db, ArtPicture p, String origin) => db.execute(
  'INSERT INTO artwork (hash, type, size, width, height, thumb, origin, url) '
  "VALUES (?, 'image/jpeg', ?, ?, ?, ?, ?, ?) ON CONFLICT (hash) DO UPDATE SET "
  'type = excluded.type, size = excluded.size, width = excluded.width, '
  'height = excluded.height, thumb = excluded.thumb, '
  'origin = excluded.origin, url = excluded.url WHERE artwork.thumb IS NULL',
  [p.hash, p.bytes.length, p.width, p.height, p.bytes, origin, p.url],
);

/// Lets go of the picture [hash], everywhere, once nothing shows it.
void _drop(Database db, String hash) => db.execute(
  'UPDATE artwork SET thumb = NULL WHERE hash = ? AND thumb IS NOT NULL '
  'AND NOT EXISTS (SELECT 1 FROM albums x WHERE x.artwork = artwork.hash) '
  'AND NOT EXISTS (SELECT 1 FROM songs x WHERE x.artwork = artwork.hash) '
  'AND NOT EXISTS (SELECT 1 FROM artists x WHERE x.picture = artwork.hash)',
  [hash],
);

/// The covers of the files of these songs (ids) were edited: what the
/// library kept of them is read again by the next pass.
void fileCoversChanged(Catalogue cat, Iterable<int> songs) {
  final db = cat.db;
  _ensureTables(db);
  _tx(db, () {
    for (final id in songs) {
      final r = db.select(
        'SELECT s.uid AS song, al.uid AS album, al.fold FROM songs s '
        'LEFT JOIN albums al ON al.id = s.album_id WHERE s.id = ?',
        [id],
      ).firstOrNull;
      if (r == null) continue;
      final uid = (_isAlbum(r['fold']) ? r['album'] : r['song']) as String;
      db.execute('DELETE FROM art_files WHERE uid = ?', [uid]);
      final has = _artOf(db, uid);
      if (has?.hash case final h? when has!.origin == kArtFile) {
        _point(db, uid, null);
        _drop(db, h);
      }
    }
  });
}

// ── Showing and taking back ──

/// A picture the library has.
typedef LibraryArt = ({String hash, String? origin, String? url});

LibraryArt? _art(Row? r) => r == null
    ? null
    : (
        hash: r['hash'] as String,
        origin: r['origin'] as String?,
        url: r['url'] as String?,
      );

/// The cover of the song with this uid, or null.
LibraryArt? coverOfSong(Database db, String uid) => _art(
  db.select(
    'SELECT aw.hash, aw.origin, aw.url FROM songs s '
    'LEFT JOIN albums al ON al.id = s.album_id AND al.fold != ? '
    'JOIN artwork aw ON aw.hash = COALESCE(s.artwork, al.artwork) '
    'WHERE s.uid = ? AND aw.thumb IS NOT NULL',
    [_noAlbum, uid],
  ).firstOrNull,
);

/// The picture of the artist called [name] (or by an alias), or null.
LibraryArt? pictureOfArtist(Database db, String name) {
  final key = Entities.keyOf(name);
  return _art(
    db.select(
      'SELECT aw.hash, aw.origin, aw.url FROM artists ar '
      'JOIN artwork aw ON aw.hash = ar.picture WHERE aw.thumb IS NOT NULL '
      'AND ar.id = COALESCE((SELECT artist_id FROM artist_aliases '
      'WHERE alias_key = ?), (SELECT id FROM artists WHERE fold = ?))',
      [key, key],
    ).firstOrNull,
  );
}

/// The small copy with this [hash].
Uint8List? artThumb(Database db, String hash) =>
    db.select('SELECT thumb FROM artwork WHERE hash = ?', [
          hash,
        ]).firstOrNull?['thumb']
        as Uint8List?;

const _found =
    'SELECT al.uid, al.title AS title, ar.name AS artist, aw.hash, l.clock '
    'FROM albums al JOIN artists ar ON ar.id = al.artist_id '
    'JOIN artwork aw ON aw.hash = al.artwork '
    "LEFT JOIN sync_log l ON l.entity = 'album' AND l.key = al.uid "
    "AND l.field = 'artwork' WHERE aw.origin = '$kArtWeb' "
    'UNION ALL SELECT ar.uid, NULL, ar.name, aw.hash, l.clock '
    'FROM artists ar JOIN artwork aw ON aw.hash = ar.picture '
    "LEFT JOIN sync_log l ON l.entity = 'artist' AND l.key = ar.uid "
    "AND l.field = 'picture' WHERE aw.origin IS NOT NULL";

/// The covers and pictures found online that the library shows, newest
/// first: `{uid, title, artist, hash}`, an artist's without a title.
List<Map<String, Object?>> foundArt(Database db, {int limit = 100}) =>
    _self(db) == null
    ? const []
    : [
        for (final r in db.select('$_found ORDER BY 5 DESC LIMIT ?', [limit]))
          {
            'uid': r['uid'],
            'title': ?r['title'],
            'artist': r['artist'],
            'hash': r['hash'],
          },
      ];

/// How many of each [foundArt] has.
({int covers, int pictures}) artCounts(Database db) {
  if (_self(db) == null) return (covers: 0, pictures: 0);
  final r = db
      .select('SELECT COUNT(title) AS covers, COUNT(*) AS n FROM ($_found)')
      .first;
  final covers = r['covers'] as int;
  return (covers: covers, pictures: (r['n'] as int) - covers);
}

/// Takes back pictures found online: of the album or artist [uid] (and what
/// was lent of it to joint names), or all. They aren't looked up again; a
/// file's own cover comes back by itself. Returns how many.
int undoArt(Catalogue cat, {String? uid}) {
  final db = cat.db;
  if (_self(db) == null) return 0;
  _ensureTables(db);
  return _tx(db, () {
    var n = 0;
    final gone = db.select(
      'SELECT uid, hash FROM ($_found) ${uid == null ? '' : 'WHERE uid = ?'}',
      [?uid],
    );
    if (uid != null && uid.startsWith('a:') && gone.isNotEmpty) {
      final book = ArtistBook(db);
      for (final a in book.used) {
        if (a['picture'] == gone.first['hash'] &&
            book.lead(
                  '${a['name']}',
                  has: (l) => l['picture'] != null,
                )?['uid'] ==
                uid) {
          _point(db, a['uid'] as String, null);
        }
      }
    }
    for (final r in gone) {
      _point(db, r['uid'] as String, null);
      _drop(db, r['hash'] as String);
      n++;
    }
    return n;
  });
}
