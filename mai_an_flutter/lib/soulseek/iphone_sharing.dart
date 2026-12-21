import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';

import '../scan/library_scanner.dart' show diskFiles;
import 'soulseek_models.dart';
import 'soulseek_session.dart';
import 'soulseek_shares.dart';

/// Picks a folder inside Mai An's Files folder; null when cancelled.
typedef ShareFolderPicker = Future<String?> Function(BuildContext context);

/// The Sharing controller of a session, for screens that only hold the
/// session (the Soulseek sheet).
final iphoneSharingOf = Expando<IPhoneSharing>('IPhoneSharing');

/// What the Direct route on this iPhone offers peers. One source at a time:
/// nothing, one folder the user picked in Files, or (after a separate,
/// informed opt-in) the eligible music in the library's Music folder.
enum IPhoneShareSource { off, folder, library }

/// What the Sharing screen says first.
enum IPhoneShareState {
  /// Soulseek is off, or runs through the Mac (which keeps its own shares).
  notDirect,

  /// Nothing is chosen.
  disabled,

  /// The chosen files are being read.
  indexing,

  /// Chosen and ready; peers see it only while a session here is online.
  offline,

  /// Online: peers can browse and download what is listed.
  available,

  /// Library sharing was confirmed for another account, folder, install or
  /// provenance state. Nothing is shared until it is reviewed again.
  review,

  /// The folder or library could not be read, or the engine refused it.
  error,
}

/// Thrown when the account, library folder, provenance state or file set
/// changed between previewing library sharing and confirming it.
class LibraryPreviewChangedException implements Exception {
  const LibraryPreviewChangedException(this.message);
  final String message;

  @override
  String toString() => message;
}

bool _safeRelative(String r) =>
    r.isNotEmpty &&
    !r.startsWith('/') &&
    !r
        .split('/')
        .any((p) => p.isEmpty || p == '.' || p == '..' || p.contains(r'\'));

final _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

/// Content identity of one individually reviewed unknown-origin file:
/// exact byte length plus SHA-256 content digest.
@immutable
class ApprovedUnknownFile {
  const ApprovedUnknownFile({required this.size, required this.sha256});

  final int size;
  final String sha256;

  Map<String, Object?> toJson() => {'size': size, 'sha256': sha256};

  static ApprovedUnknownFile? fromJson(Object? m) {
    if (m is! Map) return null;
    final size = m['size'];
    final digest = m['sha256'];
    if (size is! int ||
        size <= 0 ||
        digest is! String ||
        !_sha256Hex.hasMatch(digest)) {
      return null;
    }
    return ApprovedUnknownFile(size: size, sha256: digest);
  }

  @override
  bool operator ==(Object other) =>
      other is ApprovedUnknownFile &&
      other.size == size &&
      other.sha256 == sha256;

  @override
  int get hashCode => Object.hash(size, sha256);
}

class _DigestSink implements Sink<Digest> {
  Digest? value;
  @override
  void add(Digest data) => value = data;
  @override
  void close() {}
}

// Runs in the scope isolate. Bound both the buffer and the total read,
// including if another writer appends while the track is being reviewed.
String? _hashRegularFile(String path, FileStat before) {
  try {
    final file = File(path);
    final reader = file.openSync();
    try {
      final sink = _DigestSink();
      final hash = sha256.startChunkedConversion(sink);
      final buffer = Uint8List(64 * 1024);
      var total = 0;
      while (total < before.size) {
        final n = reader.readIntoSync(buffer);
        total += n;
        if (n == 0 || total > before.size) return null;
        hash.add(Uint8List.sublistView(buffer, 0, n));
      }
      hash.close();
      final after = file.statSync();
      if (after.type != FileSystemEntityType.file ||
          after.size != before.size ||
          after.changed != before.changed ||
          after.modified != before.modified ||
          FileSystemEntity.isLinkSync(path)) {
        return null;
      }
      return sink.value?.toString();
    } finally {
      reader.closeSync();
    }
  } on FileSystemException {
    return null;
  }
}

/// Library sharing consent. Bound to what it was given for: the Music folder
/// (relative to Documents), the Soulseek account, this app container and the
/// exact reviewed unknown-origin files (when the user chose to include them).
/// Any difference stops library sharing until the user confirms again.
@immutable
class LibraryShareConsent {
  const LibraryShareConsent({
    required this.scope,
    required this.includeDownloads,
    this.includeUnknownOrigin = false,
    this.approvedUnknown = const {},
    required this.account,
    required this.container,
    required this.confirmedAt,
    required this.files,
    required this.bytes,
  });

  static const version = 3;

  /// The Music folder, relative to Documents (e.g. `Music`).
  final String scope;
  final bool includeDownloads;
  final bool includeUnknownOrigin;

  /// Exact reviewed unknown-origin files the user chose to include: path
  /// relative to the Music folder -> exact byte length and SHA-256 digest.
  /// Always empty when [includeUnknownOrigin] is false.
  final Map<String, ApprovedUnknownFile> approvedUnknown;

  /// SHA-256 of the account identity; '' when no account was saved.
  final String account;

  /// SHA-256 of the app's Documents directory when confirmed.
  final String container;
  final DateTime confirmedAt;

  /// What the preview showed when the user confirmed.
  final int files;
  final int bytes;

  Map<String, Object?> toJson() => {
    'version': version,
    'scope': scope,
    'includeDownloads': includeDownloads,
    'includeUnknownOrigin': includeUnknownOrigin,
    'approvedUnknown': {
      for (final e in approvedUnknown.entries) e.key: e.value.toJson(),
    },
    'account': account,
    'container': container,
    'confirmedAtMs': confirmedAt.millisecondsSinceEpoch,
    'files': files,
    'bytes': bytes,
  };

  static LibraryShareConsent? fromJson(Object? m) {
    if (m is! Map) return null;
    // A v2 choice without unknown-origin consent has no path-only grants.
    // Keep its dynamic rules, but never upgrade a path-only grant in place.
    if (m['version'] != version &&
        !(m['version'] == 2 && m['includeUnknownOrigin'] == false)) {
      return null;
    }
    final scope = m['scope'],
        account = m['account'],
        container = m['container'];
    final at = m['confirmedAtMs'], files = m['files'], bytes = m['bytes'];
    final include = m['includeDownloads'];
    final includeUnknown = m['includeUnknownOrigin'];
    final rawApproved = m['approvedUnknown'];
    if (scope is! String ||
        account is! String ||
        container is! String ||
        at is! int ||
        files is! int ||
        bytes is! int ||
        include is! bool ||
        includeUnknown is! bool ||
        rawApproved is! Map) {
      return null;
    }
    final approved = <String, ApprovedUnknownFile>{};
    for (final entry in rawApproved.entries) {
      final k = entry.key;
      final v = ApprovedUnknownFile.fromJson(entry.value);
      if (k is! String || !_safeRelative(k) || v == null) {
        return null;
      }
      approved[k] = v;
    }
    if (!includeUnknown && approved.isNotEmpty) return null;
    return LibraryShareConsent(
      scope: scope,
      includeDownloads: include,
      includeUnknownOrigin: includeUnknown,
      approvedUnknown: Map.unmodifiable(approved),
      account: account,
      container: container,
      confirmedAt: DateTime.fromMillisecondsSinceEpoch(at),
      files: files,
      bytes: bytes,
    );
  }
}

/// The stored consent. Off unless the file exists; a file that cannot be
/// read or uses an older schema keeps library sharing on hold (shares
/// nothing) until reviewed.
class IPhoneLibraryShareStore {
  IPhoneLibraryShareStore(String dataDir)
    : _file = File('$dataDir/iphone-soulseek-library-share.json');
  final File _file;
  LibraryShareConsent? _consent;
  bool _present = false;
  bool _legacyVersion = false;
  String? _savedDigest;

  /// The user turned library sharing on (and has not turned it off).
  bool get enabled => _present;
  LibraryShareConsent? get consent => _consent;
  bool get legacyVersion => _legacyVersion;
  String? get choice => !_present
      ? null
      : _consent == null
      ? ''
      : _digest(jsonEncode(_consent!.toJson()));

  Future<bool> get unfinished async =>
      await FileSystemEntity.type('${_file.path}.tmp', followLinks: false) !=
      FileSystemEntityType.notFound;

  Future<bool> get unchanged async {
    try {
      if (await unfinished) return false;
      if (!_present) {
        return await FileSystemEntity.type(_file.path, followLinks: false) ==
            FileSystemEntityType.notFound;
      }
      return !await FileSystemEntity.isLink(_file.path) &&
          _digest(await _file.readAsString()) == _savedDigest;
    } on FileSystemException {
      return false;
    } on FormatException {
      return false;
    }
  }

  Future<void> load() async {
    try {
      if (await FileSystemEntity.isLink(_file.path)) {
        throw const FormatException();
      }
      final text = await _file.readAsString();
      _savedDigest = _digest(text);
      _present = true;
      final decoded = jsonDecode(text);
      _consent = LibraryShareConsent.fromJson(decoded);
      _legacyVersion =
          _consent == null &&
          decoded is Map &&
          (decoded['version'] == 1 || decoded['version'] == 2);
    } on PathNotFoundException {
      _present = false;
      _legacyVersion = false;
      _consent = null;
    } on Object {
      _present = true;
      _legacyVersion = false;
      _consent = null;
    }
  }

  Future<void> save(LibraryShareConsent consent) async {
    final tmp = File('${_file.path}.tmp');
    if (await FileSystemEntity.isLink(tmp.path)) {
      throw const FileSystemException('Cannot save library sharing.');
    }
    final text = jsonEncode(consent.toJson());
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(_file.path);
    _savedDigest = _digest(text);
    _present = true;
    _legacyVersion = false;
    _consent = consent;
  }

  Future<void> revoke() async {
    try {
      await _file.delete();
    } on PathNotFoundException {
      // Already off.
    }
    _present = false;
    _legacyVersion = false;
    _consent = null;
    try {
      await File('${_file.path}.tmp').delete();
    } on PathNotFoundException {
      // No interrupted save.
    }
  }
}

/// Local provenance for files in Documents: known downloads, positively
/// verified post-opt-in manual additions, and files already on disk at opt-in.
///
/// Safety is never inferred from the absence of a download record: any file
/// not positively verified as manual (including pre-upgrade files, evicted
/// downloads, or anything when provenance is missing/partially written/corrupt)
/// is treated as unknown origin and kept private unless explicitly reviewed.
class IPhoneDownloadLedger {
  IPhoneDownloadLedger(
    this.documents,
    String dataDir, {
    this.maxEntries = defaultMaxEntries,
  }) : _file = File('$dataDir/iphone-downloaded-files.json') {
    String canonical = documents;
    try {
      canonical = Directory(documents).resolveSymbolicLinksSync();
    } on FileSystemException {
      // Use documents as given when not yet created.
    }
    _canonicalDocuments = canonical;
  }

  static const defaultMaxEntries = 50000;
  static const version = 2;

  final String documents;
  late final String _canonicalDocuments;
  final File _file;
  final int maxEntries;

  final _downloads = <String>{};
  final _manual = <String>{};
  final _preExisting = <String>{};
  bool _present = false;
  bool _unreadable = false;
  bool _downloadsEvicted = false;

  /// Absolute paths known to be downloads.
  Set<String> get paths => {for (final r in _downloads) '$documents/$r'};

  /// Absolute paths positively verified as non-download additions after
  /// opt-in. Always empty when provenance is unreadable.
  Set<String> get manualPaths =>
      _unreadable ? const {} : {for (final r in _manual) '$documents/$r'};

  /// Whether a provenance file existed on disk (or was persisted).
  bool get present => _present;

  /// Whether provenance could not be read (corrupt, partially written,
  /// invalid schema, IO failure, or interrupted write).
  bool get unreadable => _unreadable;

  /// Whether the download set ever reached [maxEntries] and evicted an entry.
  bool get downloadsEvicted => _downloadsEvicted;

  /// True only when provenance is readable and has no evicted download entries.
  bool get healthy => !_unreadable && !_downloadsEvicted;

  File get _tmpFile => File('${_file.path}.tmp');

  Future<void> load() async {
    _downloads.clear();
    _manual.clear();
    _preExisting.clear();
    _downloadsEvicted = false;
    try {
      final text = await _file.readAsString();
      _present = true;
      final decoded = jsonDecode(text);
      if (decoded is List) {
        // Legacy v1 list of relative download paths.
        final list = <String>[];
        for (final item in decoded) {
          if (item is! String || !_safeRelative(item)) {
            _markUnreadable();
            return;
          }
          list.add(item);
        }
        _downloads.addAll(list);
        _unreadable = false;
        return;
      }
      if (decoded is! Map || decoded['version'] != version) {
        _markUnreadable();
        return;
      }
      final rawDownloads = decoded['downloads'];
      final rawManual = decoded['manual'];
      final rawPreExisting = decoded['preExisting'];
      final evicted = decoded['downloadsEvicted'];
      if (rawDownloads is! List ||
          rawManual is! List ||
          rawPreExisting is! List ||
          evicted is! bool) {
        _markUnreadable();
        return;
      }
      List<String>? parseList(List<Object?> raw) {
        final out = <String>[];
        for (final item in raw) {
          if (item is! String || !_safeRelative(item)) return null;
          out.add(item);
        }
        return out;
      }

      final dl = parseList(rawDownloads);
      final manual = parseList(rawManual);
      final pre = parseList(rawPreExisting);
      if (dl == null || manual == null || pre == null) {
        _markUnreadable();
        return;
      }
      _downloads.addAll(dl);
      _preExisting.addAll(pre);
      _manual
        ..addAll(manual)
        ..removeAll(_downloads)
        ..removeAll(_preExisting);
      _downloadsEvicted = evicted;
      _unreadable = false;
    } on PathNotFoundException {
      _present = false;
      // An orphaned temp file with no committed provenance file indicates an
      // interrupted/partial write.
      _unreadable = await _tmpFile.exists();
    } on FileSystemException {
      _present = true;
      _markUnreadable();
    } on FormatException {
      _present = true;
      _markUnreadable();
    }
  }

  void _markUnreadable() {
    _downloads.clear();
    _manual.clear();
    _preExisting.clear();
    _downloadsEvicted = false;
    _unreadable = true;
  }

  String? _toRelative(String path) {
    String? rel;
    if (path.startsWith('$documents/')) {
      rel = path.substring(documents.length + 1);
    } else if (_canonicalDocuments != documents &&
        path.startsWith('$_canonicalDocuments/')) {
      rel = path.substring(_canonicalDocuments.length + 1);
    }
    return rel != null && _safeRelative(rel) ? rel : null;
  }

  /// Record [absolute] paths as known downloads. Updates in-memory state
  /// synchronously before any await so concurrent scans/publishes see the
  /// classification immediately, then persists atomically.
  Future<void> record(Iterable<String> absolute) async {
    var changed = false;
    for (final p in absolute) {
      final r = _toRelative(p);
      if (r == null) continue;
      if (_manual.remove(r)) changed = true;
      if (_downloads.remove(r)) {
        _downloads.add(r);
        changed = true;
      } else if (_downloads.add(r)) {
        changed = true;
      }
    }
    while (_downloads.length > maxEntries) {
      _downloads.remove(_downloads.first);
      _downloadsEvicted = true;
      changed = true;
    }
    if (!changed) return;
    // If the file on disk was unreadable/corrupt, keep the in-memory download
    // entries active and do not silently overwrite the unreadable state on
    // disk until the user reviews.
    if (_unreadable) return;
    await _persist();
  }

  /// Record [absolute] paths positively observed as new non-download additions
  /// after informed opt-in. Refuses to classify anything when provenance is
  /// unreadable or download history has evictions.
  Future<void> recordManual(Iterable<String> absolute) async {
    if (_unreadable || _downloadsEvicted) return;
    var changed = false;
    for (final p in absolute) {
      final r = _toRelative(p);
      if (r == null) continue;
      if (_downloads.contains(r) || _preExisting.contains(r)) continue;
      if (_manual.add(r)) changed = true;
    }
    if (!changed) return;
    await _persist();
  }

  /// Called when the user confirms a reviewed Library sharing preview.
  /// Snapshots existing on-disk paths so unindexed pre-upgrade files cannot
  /// later be auto-promoted to manual additions, and writes a clean v2 file.
  Future<void> initializeForConsent({
    Iterable<String> existingOnDisk = const [],
  }) async {
    _unreadable = false;
    for (final p in existingOnDisk) {
      final r = _toRelative(p);
      if (r == null) continue;
      if (!_downloads.contains(r) && !_manual.contains(r)) {
        _preExisting.add(r);
      }
    }
    await _persist();
  }

  Future<void> _persist() => _saving = _saving.then((_) async {
    final tmp = _tmpFile;
    final payload = {
      'version': version,
      'downloads': _downloads.toList(),
      'manual': _manual.toList(),
      'preExisting': _preExisting.toList(),
      'downloadsEvicted': _downloadsEvicted,
    };
    await tmp.writeAsString(jsonEncode(payload), flush: true);
    await tmp.rename(_file.path);
    _present = true;
  });

  /// Completes when every queued provenance write has finished.
  Future<void> get saved => _saving;
  Future<void> _saving = Future.value();
}

/// The library's own facts, read from its catalogue.
class LibraryFacts {
  const LibraryFacts({
    required this.paths,
    this.ignored = const {},
    this.details = const {},
  });

  /// Every local file the library indexes.
  final List<String> paths;

  /// Songs the user deleted from the library (their files are passed over).
  final Set<String> ignored;

  /// Seconds and kbps by path, when the catalogue knows them.
  final Map<String, (int?, int?)> details;
}

/// Inputs for [evaluateLibraryScope]; plain data so it runs on an isolate.
class LibraryScopeInput {
  const LibraryScopeInput({
    required this.root,
    required this.facts,
    this.relativeScope = '',
    this.account = '',
    this.container = '',
    this.downloaded = const {},
    this.verifiedManual = const {},
    this.approvedUnknown,
    this.excludedDirs = const [],
    this.includeDownloads = false,
    this.includeUnknownOrigin = false,
    this.provenanceUnreadable = false,
    this.provenanceIncomplete = false,
  });

  final String root;
  final LibraryFacts facts;
  final String relativeScope;
  final String account;
  final String container;
  final Set<String> downloaded;
  final Set<String> verifiedManual;

  /// When non-null and [includeUnknownOrigin] is true, only unknown-origin
  /// files whose `(relativePath -> {size, sha256})` matches this map are
  /// included. When null (preview mode), all current unknown-origin files are
  /// hashed on the background isolate and included in [LibraryShareScope.entries]
  /// when [includeUnknownOrigin] is true.
  final Map<String, ApprovedUnknownFile>? approvedUnknown;

  final List<String> excludedDirs;
  final bool includeDownloads;
  final bool includeUnknownOrigin;
  final bool provenanceUnreadable;
  final bool provenanceIncomplete;
}

/// Library sharing's scope: the eligible files, unknown-origin files and what
/// was left out.
class LibraryShareScope {
  const LibraryShareScope({
    required this.root,
    this.relativeScope = '',
    this.account = '',
    this.container = '',
    this.includeDownloads = false,
    this.includeUnknownOrigin = false,
    required this.entries,
    this.unknownOrigin = const [],
    required this.downloadsLeftOut,
    this.unknownOriginLeftOut = 0,
    required this.otherLeftOut,
    required this.folders,
    this.provenanceUnreadable = false,
    this.provenanceIncomplete = false,
    this.fingerprint = '',
    this.unknownFingerprint = '',
  });

  final String root;
  final String relativeScope;
  final String account;
  final String container;
  final bool includeDownloads;
  final bool includeUnknownOrigin;

  /// Exact eligible files that will be offered to peers.
  final List<ShareEntry> entries;

  /// All valid regular audio files in Music whose origin is unknown (neither
  /// a known download nor positively verified as a post-opt-in manual file).
  final List<ShareEntry> unknownOrigin;

  /// Known downloads in Music that stay private unless included.
  final int downloadsLeftOut;

  /// Unknown-origin files currently kept private (not in [entries]).
  final int unknownOriginLeftOut;

  /// Library files not eligible: hidden, partial, unsupported, linked,
  /// empty or deleted songs.
  final int otherLeftOut;

  /// Eligible files by top folder in Music, largest first.
  final List<(String, int)> folders;

  /// True when provenance on disk could not be read or was partially written.
  final bool provenanceUnreadable;

  /// True when older download records were evicted from the ledger.
  final bool provenanceIncomplete;

  /// Deterministic digest of the evaluated scope, account, container, options
  /// and exact files for preview-to-confirmation verification.
  final String fingerprint;

  /// Independent of the checkboxes, so changing a sharing option cannot
  /// implicitly replace tracks that were already previewed.
  final String unknownFingerprint;

  int get files => entries.length;
  int get bytes => entries.fold(0, (n, e) => n + e.size);
  int get unknownOriginBytes => unknownOrigin.fold(0, (n, e) => n + e.size);

  /// Relative-path -> content identity snapshot of the reviewed unknown-origin
  /// files.
  Map<String, ApprovedUnknownFile> approvedUnknownMap() {
    if (root.isEmpty) return const {};
    final prefix = '$root/';
    return {
      for (final e in entries)
        if (e.path.startsWith(prefix) && e.sha256 != null)
          e.path.substring(prefix.length): ApprovedUnknownFile(
            size: e.size,
            sha256: e.sha256!,
          ),
    };
  }

  static const empty = LibraryShareScope(
    root: '',
    entries: [],
    downloadsLeftOut: 0,
    otherLeftOut: 0,
    folders: [],
  );
}

/// Soulseek download folders in Music: Direct's `Soulseek/` and the Mac's
/// `Soulseek-…` folders. Names, not provenance: they hold downloads only.
bool isSoulseekDownloadFolder(String name) =>
    name == 'Soulseek' || name.startsWith('Soulseek-');

/// The eligible library files under [LibraryScopeInput.root]. Only regular
/// audio files the library indexes, with no hidden, linked or traversing
/// path component, are listed. Known downloads stay out unless
/// [LibraryScopeInput.includeDownloads] is set. Files without positive
/// non-download provenance are treated as unknown origin and stay private
/// unless deliberately included. Run on an isolate: reviewing or checking
/// unknown-origin files reads their contents.
LibraryShareScope evaluateLibraryScope(LibraryScopeInput input) {
  final root = input.root.endsWith('/')
      ? input.root.substring(0, input.root.length - 1)
      : input.root;
  if (root.isEmpty) return LibraryShareScope.empty;
  final linkFree = <String, bool>{root: true};
  bool noLinks(String dir) {
    final known = linkFree[dir];
    if (known != null) return known;
    final parent = dir.substring(0, dir.lastIndexOf('/'));
    final ok =
        noLinks(parent) &&
        FileSystemEntity.typeSync(dir, followLinks: false) ==
            FileSystemEntityType.directory;
    return linkFree[dir] = ok;
  }

  final entries = <ShareEntry>[];
  final unknownOrigin = <ShareEntry>[];
  final folders = <String, int>{};
  var downloads = 0, unknownLeftOut = 0, other = 0;
  final seen = <String>{};
  final paths = [...input.facts.paths]..sort();
  for (final path in paths) {
    if (!path.startsWith('$root/') || !seen.add(path)) continue;
    final rel = path.substring(root.length + 1);
    final parts = rel.split('/');
    if (parts.any(
      (p) =>
          p.isEmpty ||
          p == '.' ||
          p == '..' ||
          p.startsWith('.') ||
          p.contains(r'\'),
    )) {
      other++;
      continue;
    }
    final lower = path.toLowerCase();
    if (input.facts.ignored.contains(path) ||
        !kShareExtensions.any(lower.endsWith)) {
      other++;
      continue;
    }
    final dir = path.substring(0, path.lastIndexOf('/'));
    final FileStat stat;
    try {
      if (!noLinks(dir) ||
          FileSystemEntity.typeSync(path, followLinks: false) !=
              FileSystemEntityType.file) {
        other++;
        continue;
      }
      stat = File(path).statSync();
    } on FileSystemException {
      other++;
      continue;
    }
    final v = virtualPathFor(root, path);
    if (stat.size <= 0 || v == null) {
      other++;
      continue;
    }
    final (length, bitRate) = input.facts.details[path] ?? (null, null);
    final entry = ShareEntry(
      virtualPath: v,
      path: path,
      size: stat.size,
      length: length,
      bitRate: bitRate,
    );

    final isDownload =
        (parts.length > 1 && isSoulseekDownloadFolder(parts.first)) ||
        input.downloaded.contains(path) ||
        input.excludedDirs.any((d) => path.startsWith('$d/'));
    if (isDownload) {
      if (!input.includeDownloads) {
        downloads++;
        continue;
      }
      if (entries.length >= kMaxSharedFiles) {
        other++;
        continue;
      }
      entries.add(entry);
      final top = parts.length > 1 ? parts.first : '';
      folders[top] = (folders[top] ?? 0) + 1;
      continue;
    }

    final isVerifiedManual =
        !input.provenanceUnreadable && input.verifiedManual.contains(path);
    if (isVerifiedManual) {
      if (entries.length >= kMaxSharedFiles) {
        other++;
        continue;
      }
      entries.add(entry);
      final top = parts.length > 1 ? parts.first : '';
      folders[top] = (folders[top] ?? 0) + 1;
      continue;
    }

    // A preview can be inspected even before the option is ticked. On
    // subsequent scans only read files that could match a reviewed grant.
    final preview = input.approvedUnknown == null;
    final expected = input.approvedUnknown?[rel];
    if (!preview &&
        (!input.includeUnknownOrigin || expected?.size != stat.size)) {
      unknownOrigin.add(entry);
      unknownLeftOut++;
      continue;
    }
    final digest = _hashRegularFile(path, stat);
    if (digest == null || (!preview && expected?.sha256 != digest)) {
      if (preview) {
        other++;
      } else {
        unknownOrigin.add(entry);
        unknownLeftOut++;
      }
      continue;
    }
    final pinned = ShareEntry(
      virtualPath: v,
      path: path,
      size: stat.size,
      length: length,
      bitRate: bitRate,
      sha256: digest,
    );
    unknownOrigin.add(pinned);
    if (!input.includeUnknownOrigin) {
      unknownLeftOut++;
      continue;
    }
    if (entries.length >= kMaxSharedFiles) {
      other++;
      continue;
    }
    entries.add(pinned);
    final top = parts.length > 1 ? parts.first : '';
    folders[top] = (folders[top] ?? 0) + 1;
  }

  final byCount = folders.entries.toList()
    ..sort((a, b) {
      final c = b.value.compareTo(a.value);
      return c != 0 ? c : a.key.compareTo(b.key);
    });

  final fpBuf = StringBuffer()
    ..writeln(input.relativeScope)
    ..writeln(input.account)
    ..writeln(input.container)
    ..writeln('${input.includeDownloads}|${input.includeUnknownOrigin}')
    ..writeln('${input.provenanceUnreadable}|${input.provenanceIncomplete}')
    ..writeln('$downloads|$unknownLeftOut|$other')
    ..writeln('E');
  for (final e in entries) {
    fpBuf.writeln('${e.path}|${e.size}|${e.sha256 ?? ''}');
  }
  final unknown = StringBuffer();
  for (final e in unknownOrigin) {
    unknown.writeln('${e.path}|${e.size}|${e.sha256 ?? ''}');
  }

  final unknownFingerprint = _digest(unknown.toString());
  fpBuf.writeln(unknownFingerprint);
  return LibraryShareScope(
    root: root,
    unknownFingerprint: unknownFingerprint,
    relativeScope: input.relativeScope,
    account: input.account,
    container: input.container,
    includeDownloads: input.includeDownloads,
    includeUnknownOrigin: input.includeUnknownOrigin,
    entries: entries,
    unknownOrigin: unknownOrigin,
    downloadsLeftOut: downloads,
    unknownOriginLeftOut: unknownLeftOut,
    otherLeftOut: other,
    folders: [for (final e in byCount) (e.key, e.value)],
    provenanceUnreadable: input.provenanceUnreadable,
    provenanceIncomplete: input.provenanceIncomplete,
    fingerprint: _digest(fpBuf.toString()),
  );
}

/// One finished upload in the local history: no peer, path or diagnostics.
@immutable
class UploadRecord {
  const UploadRecord({
    required this.name,
    required this.size,
    required this.sent,
    required this.status,
    required this.at,
  });

  /// The file's name only.
  final String name;
  final int size;
  final int sent;

  /// completed, cancelled, stopped (no longer shared), failed, interrupted.
  final String status;
  final DateTime at;

  static const statuses = {
    'completed',
    'cancelled',
    'stopped',
    'failed',
    'interrupted',
  };

  Map<String, Object?> toJson() => {
    'name': name,
    'size': size,
    'sent': sent,
    'status': status,
    'atMs': at.millisecondsSinceEpoch,
  };

  static UploadRecord? fromJson(Object? m) {
    if (m is! Map) return null;
    final name = m['name'], size = m['size'], sent = m['sent'];
    final status = m['status'], at = m['atMs'];
    if (name is! String ||
        name.isEmpty ||
        name.length > 255 ||
        size is! int ||
        sent is! int ||
        status is! String ||
        !statuses.contains(status) ||
        at is! int) {
      return null;
    }
    return UploadRecord(
      name: name,
      size: size,
      sent: sent,
      status: status,
      at: DateTime.fromMillisecondsSinceEpoch(at),
    );
  }
}

/// Finished uploads, newest first, kept on this iPhone and capped.
class IPhoneUploadHistory extends ChangeNotifier {
  IPhoneUploadHistory(String? dataDir, {DateTime Function()? now})
    : _file = dataDir == null
          ? null
          : File('$dataDir/iphone-soulseek-upload-history.json'),
      _now = now ?? DateTime.now;
  final File? _file;
  final DateTime Function() _now;
  static const maxEntries = 50;

  final _records = <UploadRecord>[];
  List<UploadRecord> get records => List.unmodifiable(_records);

  // Uploads this session has reported and not yet finished, by engine id.
  final _open = <int, SoulseekUpload>{};
  final _done = <int>{};

  Future<void> load() async {
    final file = _file;
    if (file == null) return;
    try {
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is List) {
        _records
          ..clear()
          ..addAll(
            decoded.map(UploadRecord.fromJson).nonNulls.take(maxEntries),
          );
      }
    } on FileSystemException {
      // None yet.
    } on FormatException {
      // Unreadable history starts again.
    }
    notifyListeners();
  }

  /// The session's upload events, as they arrive.
  void onUpload(SoulseekUpload u) {
    if (_done.contains(u.id)) return;
    if (!u.state.isFinished) {
      _open[u.id] = u;
      return;
    }
    _open.remove(u.id);
    _done.add(u.id);
    _add(u, switch (u.state) {
      UploadState.completed => 'completed',
      UploadState.cancelled when u.reason == 'revoked' => 'stopped',
      UploadState.cancelled => 'cancelled',
      _ => 'failed',
    });
  }

  /// The session ended: anything still moving or waiting was interrupted.
  void sessionEnded() {
    for (final u in _open.values) {
      _add(u, 'interrupted', save: false);
    }
    final any = _open.isNotEmpty;
    _open.clear();
    _done.clear();
    if (any) unawaited(_save());
  }

  void _add(SoulseekUpload u, String status, {bool save = true}) {
    final name = u.basename;
    _records.insert(
      0,
      UploadRecord(
        name: name.length > 255 ? name.substring(0, 255) : name,
        size: u.size,
        sent: u.bytes.clamp(0, u.size < 0 ? 0 : u.size),
        status: status,
        at: _now(),
      ),
    );
    if (_records.length > maxEntries) {
      _records.removeRange(maxEntries, _records.length);
    }
    notifyListeners();
    if (save) unawaited(_save());
  }

  Future<void> clear() async {
    _records.clear();
    notifyListeners();
    await _save();
  }

  // One write at a time: each takes the latest records.
  Future<void> _saving = Future.value();
  Future<void> _save() => _saving = _saving.then((_) => _write());

  /// Completes when every queued write has finished.
  Future<void> get saved => _saving;

  Future<void> _write() async {
    final file = _file;
    if (file == null) return;
    try {
      final tmp = File('${file.path}.${identityHashCode(this)}.tmp');
      await tmp.writeAsString(
        jsonEncode([for (final r in _records) r.toJson()]),
        flush: true,
      );
      await tmp.rename(file.path);
    } on FileSystemException catch (e) {
      debugPrint('Upload history: ${e.message}');
    }
  }
}

String _digest(String s) => sha256.convert(utf8.encode(s)).toString();

// Keep the isolate closure separate from the controller and its live session.
Future<List<String>> _musicPaths(String path) =>
    Isolate.run(() => diskFiles(path).keys.toList());

/// The iPhone's Sharing state: source, scan, consent, live engine view and
/// upload history. Settings and the Soulseek sheet read this one object.
class IPhoneSharing extends ChangeNotifier {
  IPhoneSharing({
    required this.documents,
    required this.folder,
    required this.libraryStore,
    required this.ledger,
    required this.history,
    required this.music,
    required this.libraryFacts,
    required this.accountIdentity,
    this.excludedDirs,
    Future<String> Function()? container,
    DateTime Function()? now,
  }) : _container = container,
       _now = now ?? DateTime.now {
    shares = ShareLibrary(
      folder: () => root,
      iphoneFolder: folder,
      scan: _scan,
    );
    shares.addListener(notifyListeners);
  }

  final Directory documents;
  final IPhoneShareFolder folder;
  final IPhoneLibraryShareStore libraryStore;
  final IPhoneDownloadLedger ledger;
  final IPhoneUploadHistory history;

  /// The library's Music folder (Direct downloads' root).
  final String Function() music;
  final Future<LibraryFacts> Function() libraryFacts;

  /// The Direct account identity (`public/<name>`), or null with none saved.
  final Future<String?> Function() accountIdentity;

  /// Other download folders inside Music, left out with downloads.
  final List<String> Function()? excludedDirs;
  final Future<String> Function()? _container;
  final DateTime Function() _now;

  late final ShareLibrary shares;
  SoulseekSession? _session;
  SoulseekSession? get session => _session;

  String? _review;
  String? _error;
  LibraryShareScope? _scope;
  Map<String, Object?>? _live;
  bool _publishing = false;
  SoulseekPhase? _lastPhase;
  Timer? _libraryDebounce;
  bool _blocked = true;
  bool _changing = false;
  int _generation = 0;
  Future<void>? _writes;

  static const _interrupted =
      'We couldn’t verify your sharing choice. Choose a folder or keep sharing off.';

  /// Why library sharing is on hold, or null.
  String? get reviewReason => _review;

  /// The last failure to read or publish, or null.
  String? get error => _blocked ? _interrupted : _error;

  /// The last library scope (eligible files and what was left out).
  LibraryShareScope? get libraryScope => _scope;

  IPhoneShareSource get source => _changing
      ? IPhoneShareSource.off
      : libraryStore.enabled
      ? IPhoneShareSource.library
      : _blocked || folder.path.isEmpty
      ? IPhoneShareSource.off
      : IPhoneShareSource.folder;

  /// The root the engine is given; '' shares nothing.
  String get root => _blocked || _changing
      ? ''
      : switch (source) {
          IPhoneShareSource.off => '',
          IPhoneShareSource.folder => folder.path,
          IPhoneShareSource.library => _review == null ? music() : '',
        };

  bool get _direct => _session?.iphoneMode == IPhoneSoulseekMode.direct;
  bool get _online => _direct && _session!.isConnected;

  IPhoneShareState get state {
    if (!_direct) return IPhoneShareState.notDirect;
    if (_changing) return IPhoneShareState.indexing;
    if (_blocked && _review == null) return IPhoneShareState.error;
    if (source == IPhoneShareSource.off) return IPhoneShareState.disabled;
    if (_review != null) return IPhoneShareState.review;
    if (shares.scanning || _publishing) return IPhoneShareState.indexing;
    if (_error != null) return IPhoneShareState.error;
    return _online ? IPhoneShareState.available : IPhoneShareState.offline;
  }

  /// Eligible files and bytes for the selected scope (last scan).
  int get fileCount => root.isEmpty ? 0 : shares.fileCount;
  int get totalBytes => root.isEmpty
      ? 0
      : (shares.entries ?? const <ShareEntry>[]).fold(0, (n, e) => n + e.size);
  bool get scanned => shares.entries != null;

  /// What the engine offers peers now; null while not online here.
  int? get liveFiles => _online ? (_live?['files'] as int?) : null;
  int? get liveBytes => _online ? (_live?['bytes'] as int?) : null;

  Future<void> load() async {
    // Restoration may commit the exact 41 choice. Serialize it with explicit
    // changes and keep the engine closed until validation finishes.
    final generation = _generation;
    final previous = _writes;
    final done = Completer<void>();
    _writes = done.future;
    _blocked = true;
    try {
      if (previous != null) await previous;
      await folder.loadForReview();
      await libraryStore.load();
      await ledger.load();
      await history.load();
      if (generation != _generation) return;
      final current =
          await libraryStore.unchanged &&
          await folder.agreesWith(
            libraryStore.choice,
            inheritIf: () => generation == _generation,
          ) &&
          await libraryStore.unchanged;
      if (generation != _generation) return;
      _blocked = !current;
      await _checkConsent();
    } finally {
      done.complete();
    }
  }

  /// The folder picker Settings uses, for the same choice elsewhere.
  ShareFolderPicker? pickFolder;

  void attach(SoulseekSession session) {
    _session = session;
    iphoneSharingOf[session] = this;
    _lastPhase = session.phase;
    session.onUpload = history.onUpload;
    session.listenable.addListener(_onSession);
  }

  void _onSession() {
    final s = _session!;
    final phase = s.phase;
    if (phase != _lastPhase) {
      final was = _lastPhase;
      _lastPhase = phase;
      if (phase == SoulseekPhase.offline) {
        _live = null;
        history.sessionEnded();
      } else if (phase == SoulseekPhase.online && was != SoulseekPhase.online) {
        unawaited(_refreshLive());
      }
    }
    notifyListeners();
  }

  /// Record downloaded paths before they enter the library or appear in Music.
  Future<void> recordDownloads(Iterable<String> paths) async {
    final list = paths.toList(growable: false);
    if (list.isEmpty) return;
    await ledger.record(list);
    // If a currently shared file was overwritten by a download while downloads
    // are excluded, schedule an immediate rescan to revoke it.
    if (source == IPhoneShareSource.library &&
        libraryStore.consent?.includeDownloads == false &&
        _scope != null &&
        _scope!.entries.any((e) => list.contains(e.path))) {
      libraryChanged();
    }
  }

  /// Record newly scanned non-download files added to Music after informed
  /// opt-in, so eligible new music continues to share automatically.
  Future<void> recordLibraryAdditions(Iterable<String> paths) async {
    if (source != IPhoneShareSource.library ||
        _review != null ||
        !ledger.healthy) {
      return;
    }
    final root = music();
    final excluded = excludedDirs?.call() ?? const [];
    final eligible = <String>[];
    for (final p in paths) {
      if (!p.startsWith('$root/')) continue;
      final rel = p.substring(root.length + 1);
      final parts = rel.split('/');
      if (parts.length > 1 && isSoulseekDownloadFolder(parts.first)) continue;
      if (excluded.any((d) => p.startsWith('$d/'))) continue;
      eligible.add(p);
    }
    if (eligible.isEmpty) return;
    await ledger.recordManual(eligible);
  }

  /// Library changed (a scan, an import, a deletion): follow it while
  /// sharing the library, so eligible new music is offered and removed music
  /// is not.
  void libraryChanged() {
    if (source != IPhoneShareSource.library || _review != null) return;
    _libraryDebounce?.cancel();
    _libraryDebounce = Timer(const Duration(seconds: 3), () {
      unawaited(rescan());
    });
  }

  Future<String> _containerId() async => _digest(
    await (_container?.call() ??
        Future.value(documents.resolveSymbolicLinksSync())),
  );

  Future<String> _accountId() async {
    final id = await accountIdentity();
    return id == null || id.isEmpty ? '' : _digest(id);
  }

  String? _relativeMusic() {
    final m = music();
    final d = documents.path;
    if (m == d) return '.';
    return m.startsWith('$d/') ? m.substring(d.length + 1) : null;
  }

  /// Fails closed: any difference from what was confirmed, or missing/corrupt
  /// provenance, holds sharing.
  Future<bool> _checkConsent() async {
    if (_changing) return false;
    if (!libraryStore.enabled) {
      _review = null;
      return !_blocked;
    }
    final c = libraryStore.consent;
    final String? why;
    if (c == null) {
      why = libraryStore.legacyVersion
          ? 'Library sharing rules were updated.'
          : 'Library sharing settings could not be read.';
    } else if (_blocked) {
      why = _interrupted;
    } else if (c.scope != _relativeMusic() || !_musicAccessible()) {
      why = 'The library folder changed or is unavailable.';
    } else if (c.account != await _accountId()) {
      why = 'The Soulseek account changed.';
    } else if (c.container != await _containerId()) {
      why = 'Mai An was restored or reinstalled.';
    } else if (ledger.unreadable) {
      why = 'Download history could not be read.';
    } else if (!ledger.present) {
      why = 'Download history is missing.';
    } else {
      why = null;
    }
    if (why != _review) {
      _review = why;
      notifyListeners();
    }
    return why == null;
  }

  bool _musicAccessible() {
    final relative = _relativeMusic();
    if (relative == null || relative == '.') return false;
    try {
      final canonical = documents.resolveSymbolicLinksSync();
      final dir = Directory(music());
      if (dir.resolveSymbolicLinksSync() != '$canonical/$relative') {
        return false;
      }
      dir.listSync(followLinks: false);
      return true;
    } on FileSystemException {
      return false;
    }
  }

  Future<LibraryShareScope> _evaluate({
    required bool includeDownloads,
    required bool includeUnknownOrigin,
    Map<String, ApprovedUnknownFile>? approvedUnknown,
  }) async {
    final rel = _relativeMusic();
    if (rel == null || !_musicAccessible()) {
      throw const FileSystemException(
        'Library sharing needs access to your library in Mai An’s Files folder.',
      );
    }
    final account = await _accountId();
    final container = await _containerId();
    final input = LibraryScopeInput(
      root: music(),
      relativeScope: rel,
      account: account,
      container: container,
      facts: await libraryFacts(),
      downloaded: ledger.paths,
      verifiedManual: ledger.manualPaths,
      approvedUnknown: approvedUnknown,
      excludedDirs: excludedDirs?.call() ?? const [],
      includeDownloads: includeDownloads,
      includeUnknownOrigin: includeUnknownOrigin,
      provenanceUnreadable: ledger.unreadable,
      provenanceIncomplete: ledger.downloadsEvicted,
    );
    return Isolate.run(() => evaluateLibraryScope(input));
  }

  Future<bool> _choiceIsCurrent(int generation) async {
    if (_blocked || _changing || generation != _generation) return false;
    final current =
        await folder.agreesWith(libraryStore.choice) &&
        await libraryStore.unchanged;
    if (generation != _generation || _changing || _blocked) return false;
    if (!current) {
      _blocked = true;
      await _withdraw();
      await _checkConsent();
    }
    return current;
  }

  Future<List<ShareEntry>> _scan(String selected) async {
    final generation = _generation;
    if (!await _choiceIsCurrent(generation)) return const [];
    switch (source) {
      case IPhoneShareSource.off:
        return const [];
      case IPhoneShareSource.folder:
        try {
          final list = await folder.scan(selected);
          if (!await _choiceIsCurrent(generation)) return const [];
          _error = folder.accessible
              ? null
              : 'The shared folder is missing or was moved. Choose it again.';
          return _error == null ? list : const [];
        } on FileSystemException catch (e) {
          _error = e.message;
          return const [];
        }
      case IPhoneShareSource.library:
        if (!await _checkConsent() || selected != music()) return const [];
        final c = libraryStore.consent!;
        try {
          final scope = await _evaluate(
            includeDownloads: c.includeDownloads,
            includeUnknownOrigin: c.includeUnknownOrigin,
            approvedUnknown: c.approvedUnknown,
          );
          // Revalidate after the (slow) read: nothing changed meanwhile.
          if (!await _choiceIsCurrent(generation) ||
              !await _checkConsent() ||
              source != IPhoneShareSource.library ||
              libraryStore.consent != c) {
            return const [];
          }
          _scope = scope;
          _error = null;
          return scope.entries;
        } on FileSystemException catch (e) {
          _error = e.message;
          return const [];
        }
    }
  }

  /// What library sharing would offer now, for the opt-in preview.
  Future<LibraryShareScope> previewLibrary({
    bool includeDownloads = false,
    bool includeUnknownOrigin = false,
  }) => _evaluate(
    includeDownloads: includeDownloads,
    includeUnknownOrigin: includeUnknownOrigin,
    approvedUnknown: null,
  );

  /// The user confirmed [preview]. Verifies that the account, folder,
  /// container, provenance state and exact file set still match [preview]
  /// before saving consent or publishing. Replaces any folder choice.
  Future<void> enableLibrary(
    LibraryShareScope preview, {
    required bool includeDownloads,
    bool includeUnknownOrigin = false,
  }) async {
    final generation = _generation;
    final rel = _relativeMusic();
    if (rel == null || !_musicAccessible()) {
      throw const FileSystemException(
        'Library sharing needs access to your library in Mai An’s Files folder.',
      );
    }
    final account = await _accountId();
    if (preview.account != account) {
      throw const LibraryPreviewChangedException(
        'The Soulseek account changed while the preview was open. '
        'Review the updated list.',
      );
    }
    final container = await _containerId();
    if (preview.relativeScope != rel || preview.container != container) {
      throw const LibraryPreviewChangedException(
        'The library folder changed while the preview was open. '
        'Review the updated list.',
      );
    }
    if (preview.includeDownloads != includeDownloads ||
        preview.includeUnknownOrigin != includeUnknownOrigin) {
      throw const LibraryPreviewChangedException(
        'Sharing options changed. Review the updated list.',
      );
    }
    final fresh = await previewLibrary(
      includeDownloads: includeDownloads,
      includeUnknownOrigin: includeUnknownOrigin,
    );
    if (fresh.fingerprint != preview.fingerprint) {
      throw const LibraryPreviewChangedException(
        'Your library changed while the preview was open. '
        'Review the updated list.',
      );
    }
    // Snapshot all audio files currently on disk in Music so pre-existing
    // unindexed files cannot later be auto-promoted to manual additions.
    final onDisk = await _musicPaths(music());
    if (generation != _generation || _changing) {
      throw const LibraryPreviewChangedException('Sharing settings changed.');
    }
    await _change(() async {
      await ledger.initializeForConsent(
        existingOnDisk: [
          ...onDisk,
          for (final e in fresh.entries) e.path,
          for (final e in fresh.unknownOrigin) e.path,
        ],
      );
      if (account != await _accountId() ||
          container != await _containerId() ||
          rel != _relativeMusic() ||
          !_musicAccessible()) {
        throw const LibraryPreviewChangedException('Sharing settings changed.');
      }
      await libraryStore.save(
        LibraryShareConsent(
          scope: rel,
          includeDownloads: includeDownloads,
          includeUnknownOrigin: includeUnknownOrigin,
          approvedUnknown: includeUnknownOrigin
              ? fresh.approvedUnknownMap()
              : const {},
          account: account,
          container: container,
          confirmedAt: _now(),
          files: fresh.files,
          bytes: fresh.bytes,
        ),
      );
    });
  }

  /// Share one folder in Mai An's Files folder. Replaces library sharing.
  Future<void> chooseFolder(String path) =>
      _change(() => folder.stageFolder(path));

  /// Only create or use the dedicated folder after explicit confirmation.
  Future<void> chooseDedicatedFolder() => _change(() async {
    final dir = Directory('${documents.path}/Soulseek Share');
    await dir.create();
    await folder.stageFolder(dir.path);
  });

  /// Share nothing. Active and queued uploads stop at once.
  Future<void> stopSharing() => _change(() async {});

  // Invalidate reads immediately and serialize writes. A Stop arriving during
  // approval also prevents the older scan from publishing after withdrawal.
  Future<void> _change(Future<void> Function() save) async {
    final generation = ++_generation;
    final previous = _writes;
    final done = Completer<void>();
    _writes = done.future;
    _libraryDebounce?.cancel();
    _changing = _blocked = true;
    _review = null;
    _scope = null;
    notifyListeners();
    try {
      if (previous != null) await previous;
      final withdrawal = _withdraw();
      try {
        await folder.beginChange();
        await folder.stageOff();
        await libraryStore.revoke();
      } finally {
        await withdrawal;
      }
      if (generation != _generation) return;
      await save();
      if (generation != _generation) return;
      await folder.commitChange(
        libraryStore.choice,
        stillCurrent: () => generation == _generation,
      );
      if (generation == _generation) _blocked = false;
    } on Object {
      // Independent attempts. An unwritable container can prevent persistence
      // entirely, so never report success or resume a previous live share.
      try {
        await folder.emergencyOff();
      } on FileSystemException {
        // Downgrade is unsafe without a verified empty marker.
      }
      try {
        await libraryStore.revoke();
      } on FileSystemException {
        // An incomplete choice cannot authorize the old consent.
      }
      await shares.rescan();
      rethrow;
    } finally {
      done.complete();
      if (generation == _generation) {
        _changing = false;
        notifyListeners();
      }
    }
    if (generation == _generation) await rescan();
  }

  /// Read the source again and, while online, update what peers see.
  Future<void> rescan() async {
    if (_changing) return;
    await _checkConsent();
    await _apply();
  }

  Map<String, Object?> get _nothing =>
      shareParts(documents.path, const []).single;

  Future<void> _apply() async {
    final generation = _generation;
    _error = null;
    _publishing = true;
    notifyListeners();
    try {
      final s = _session;
      final online = _online;
      final r = root;
      final list = await shares.rescan();
      if (online && _online && identical(s, _session)) {
        // Revalidate account, scope, provenance and access right before
        // publishing so a change during scanning never publishes stale files.
        var canPublish = r == root && r.isNotEmpty && _error == null;
        if (canPublish && source == IPhoneShareSource.library) {
          canPublish = await _checkConsent() && r == root && _review == null;
        } else if (canPublish && source == IPhoneShareSource.folder) {
          if (!folder.accessible) {
            _error =
                'The shared folder is missing or was moved. Choose it again.';
            canPublish = false;
          }
        }
        if (canPublish && !await _choiceIsCurrent(generation)) return;
        if (_changing || generation != _generation) return;
        await s!.publishDirectShares(
          canPublish ? shareParts(r, list) : [_nothing],
        );
        await _refreshLive();
      }
    } on Object catch (e) {
      _error = 'Could not update what peers see. Sharing is stopped.';
      debugPrint('Sharing update: ${e.runtimeType}');
      await _withdraw();
    } finally {
      _publishing = false;
      notifyListeners();
    }
  }

  // The engine kept an old list or refused the new one: share nothing, and
  // end the session if even that is refused.
  Future<void> _withdraw() async {
    final s = _session;
    if (s == null || !_direct) return;
    // A connecting session may already hold a setup list. It cannot accept
    // a replacement until connected, so cancel that login on withdrawal.
    if (s.phase == SoulseekPhase.connecting) {
      await s.goOffline(OfflineReason.user);
      return;
    }
    if (!_online) return;
    try {
      await s.publishDirectShares([_nothing]);
      await _refreshLive();
    } on Object {
      await s.goOffline(OfflineReason.user);
    }
  }

  Future<void> _refreshLive() async {
    final s = _session;
    if (s == null) return;
    _live = await s.directShareStatus();
    notifyListeners();
  }

  /// Stop sending one file to a peer.
  Future<void> cancelUpload(SoulseekUpload u) async {
    await _session?.cancelUpload(u);
  }

  @override
  void dispose() {
    _libraryDebounce?.cancel();
    _session?.listenable.removeListener(_onSession);
    shares.removeListener(notifyListeners);
    super.dispose();
  }
}
