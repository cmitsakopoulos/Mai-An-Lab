import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';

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

  /// Library sharing was confirmed for another account, folder or install.
  /// Nothing is shared until it is reviewed again.
  review,

  /// The folder or library could not be read, or the engine refused it.
  error,
}

/// Library sharing consent. Bound to what it was given for: the Music folder
/// (relative to Documents), the Soulseek account and this app container.
/// Any difference stops library sharing until the user confirms again.
@immutable
class LibraryShareConsent {
  const LibraryShareConsent({
    required this.scope,
    required this.includeDownloads,
    required this.account,
    required this.container,
    required this.confirmedAt,
    required this.files,
    required this.bytes,
  });

  static const version = 1;

  /// The Music folder, relative to Documents (e.g. `Music`).
  final String scope;
  final bool includeDownloads;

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
    'account': account,
    'container': container,
    'confirmedAtMs': confirmedAt.millisecondsSinceEpoch,
    'files': files,
    'bytes': bytes,
  };

  static LibraryShareConsent? fromJson(Object? m) {
    if (m is! Map || m['version'] != version) return null;
    final scope = m['scope'],
        account = m['account'],
        container = m['container'];
    final at = m['confirmedAtMs'], files = m['files'], bytes = m['bytes'];
    final include = m['includeDownloads'];
    if (scope is! String ||
        account is! String ||
        container is! String ||
        at is! int ||
        files is! int ||
        bytes is! int ||
        include is! bool) {
      return null;
    }
    return LibraryShareConsent(
      scope: scope,
      includeDownloads: include,
      account: account,
      container: container,
      confirmedAt: DateTime.fromMillisecondsSinceEpoch(at),
      files: files,
      bytes: bytes,
    );
  }
}

/// The stored consent. Off unless the file exists; a file that cannot be
/// read keeps library sharing on hold (shares nothing) until reviewed.
class IPhoneLibraryShareStore {
  IPhoneLibraryShareStore(String dataDir)
    : _file = File('$dataDir/iphone-soulseek-library-share.json');
  final File _file;
  LibraryShareConsent? _consent;
  bool _present = false;

  /// The user turned library sharing on (and has not turned it off).
  bool get enabled => _present;
  LibraryShareConsent? get consent => _consent;

  Future<void> load() async {
    try {
      final text = await _file.readAsString();
      _present = true;
      _consent = LibraryShareConsent.fromJson(jsonDecode(text));
    } on PathNotFoundException {
      _present = false;
      _consent = null;
    } on FileSystemException {
      _present = true;
      _consent = null;
    } on FormatException {
      _present = true;
      _consent = null;
    }
  }

  Future<void> save(LibraryShareConsent consent) async {
    final tmp = File('${_file.path}.tmp');
    await tmp.writeAsString(jsonEncode(consent.toJson()), flush: true);
    await tmp.rename(_file.path);
    _present = true;
    _consent = consent;
  }

  Future<void> revoke() async {
    try {
      await _file.delete();
    } on PathNotFoundException {
      // Already off.
    }
    _present = false;
    _consent = null;
  }
}

/// Files a download put in the library, relative to Documents. Library
/// sharing leaves them out unless the user includes downloads explicitly.
class IPhoneDownloadLedger {
  IPhoneDownloadLedger(this.documents, String dataDir)
    : _file = File('$dataDir/iphone-downloaded-files.json');
  final String documents;
  final File _file;
  final _relative = <String>{};
  static const maxEntries = 50000;

  Set<String> get paths => {for (final r in _relative) '$documents/$r'};

  Future<void> load() async {
    try {
      final decoded = jsonDecode(await _file.readAsString());
      if (decoded is List) {
        _relative
          ..clear()
          ..addAll(decoded.whereType<String>().where(_safe));
      }
    } on FileSystemException {
      // None recorded yet.
    } on FormatException {
      // Unreadable: Soulseek folders are still left out by name.
    }
  }

  static bool _safe(String r) =>
      r.isNotEmpty &&
      !r.startsWith('/') &&
      !r.split('/').any((p) => p.isEmpty || p == '.' || p == '..');

  Future<void> record(Iterable<String> absolute) async {
    var changed = false;
    for (final p in absolute) {
      if (!p.startsWith('$documents/')) continue;
      final r = p.substring(documents.length + 1);
      if (_safe(r) && _relative.add(r)) changed = true;
    }
    if (!changed) return;
    // Oldest first; a library with more downloads than this keeps the
    // Soulseek folder rule for the rest.
    while (_relative.length > maxEntries) {
      _relative.remove(_relative.first);
    }
    await (_saving = _saving.then((_) async {
      final tmp = File('${_file.path}.tmp');
      await tmp.writeAsString(jsonEncode(_relative.toList()), flush: true);
      await tmp.rename(_file.path);
    }));
  }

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
    this.downloaded = const {},
    this.excludedDirs = const [],
    this.includeDownloads = false,
  });
  final String root;
  final LibraryFacts facts;
  final Set<String> downloaded;
  final List<String> excludedDirs;
  final bool includeDownloads;
}

/// Library sharing's scope: the eligible files and what was left out.
class LibraryShareScope {
  const LibraryShareScope({
    required this.root,
    required this.entries,
    required this.downloadsLeftOut,
    required this.otherLeftOut,
    required this.folders,
  });
  final String root;
  final List<ShareEntry> entries;

  /// Downloads in Music that stay private (Soulseek folders and recorded
  /// downloads) unless the user includes them.
  final int downloadsLeftOut;

  /// Library files not eligible: hidden, partial, unsupported, linked,
  /// empty or deleted songs.
  final int otherLeftOut;

  /// Eligible files by top folder in Music, largest first.
  final List<(String, int)> folders;

  int get files => entries.length;
  int get bytes => entries.fold(0, (n, e) => n + e.size);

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
/// path component, are listed. Pure apart from `lstat` calls.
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
  final folders = <String, int>{};
  var downloads = 0, other = 0;
  final seen = <String>{};
  final paths = [...input.facts.paths]..sort();
  for (final path in paths) {
    if (!path.startsWith('$root/') || !seen.add(path)) continue;
    final parts = path.substring(root.length + 1).split('/');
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
    final isDownload =
        (parts.length > 1 && isSoulseekDownloadFolder(parts.first)) ||
        input.downloaded.contains(path) ||
        input.excludedDirs.any((d) => path.startsWith('$d/'));
    if (isDownload && !input.includeDownloads) {
      downloads++;
      continue;
    }
    final lower = path.toLowerCase();
    if (input.facts.ignored.contains(path) ||
        !kShareExtensions.any(lower.endsWith)) {
      other++;
      continue;
    }
    if (entries.length >= kMaxSharedFiles) {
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
    entries.add(
      ShareEntry(
        virtualPath: v,
        path: path,
        size: stat.size,
        length: length,
        bitRate: bitRate,
      ),
    );
    final top = parts.length > 1 ? parts.first : '';
    folders[top] = (folders[top] ?? 0) + 1;
  }
  final byCount = folders.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return LibraryShareScope(
    root: root,
    entries: entries,
    downloadsLeftOut: downloads,
    otherLeftOut: other,
    folders: [for (final e in byCount) (e.key, e.value)],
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
      debugPrint('Upload history: $e');
    }
  }
}

String _digest(String s) => sha256.convert(utf8.encode(s)).toString();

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

  /// Why library sharing is on hold, or null.
  String? get reviewReason => _review;

  /// The last failure to read or publish, or null.
  String? get error => _error;

  /// The last library scope (eligible files and what was left out).
  LibraryShareScope? get libraryScope => _scope;

  IPhoneShareSource get source => libraryStore.enabled
      ? IPhoneShareSource.library
      : folder.path.isEmpty
      ? IPhoneShareSource.off
      : IPhoneShareSource.folder;

  /// The root the engine is given; '' shares nothing.
  String get root => switch (source) {
    IPhoneShareSource.off => '',
    IPhoneShareSource.folder => folder.path,
    IPhoneShareSource.library => _review == null ? music() : '',
  };

  bool get _direct => _session?.iphoneMode == IPhoneSoulseekMode.direct;
  bool get _online => _direct && _session!.isConnected;

  IPhoneShareState get state {
    if (!_direct) return IPhoneShareState.notDirect;
    if (source == IPhoneShareSource.off) return IPhoneShareState.disabled;
    if (_review != null) return IPhoneShareState.review;
    if (shares.scanning || _publishing) return IPhoneShareState.indexing;
    if (_error != null) return IPhoneShareState.error;
    return _online ? IPhoneShareState.available : IPhoneShareState.offline;
  }

  /// Eligible files and bytes for the selected scope (last scan).
  int get fileCount => shares.fileCount;
  int get totalBytes =>
      (shares.entries ?? const <ShareEntry>[]).fold(0, (n, e) => n + e.size);
  bool get scanned => shares.entries != null;

  /// What the engine offers peers now; null while not online here.
  int? get liveFiles => _online ? (_live?['files'] as int?) : null;
  int? get liveBytes => _online ? (_live?['bytes'] as int?) : null;

  Future<void> load() async {
    await libraryStore.load();
    await ledger.load();
    await history.load();
    await _checkConsent();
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

  /// Library changed (a scan, an import, a deletion): follow it while
  /// sharing the library, so new music is offered and removed music is not.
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

  /// Fails closed: any difference from what was confirmed holds sharing.
  Future<bool> _checkConsent() async {
    if (!libraryStore.enabled) {
      _review = null;
      return true;
    }
    final c = libraryStore.consent;
    final String? why;
    if (c == null) {
      why = 'Library sharing settings could not be read.';
    } else if (c.scope != _relativeMusic() || !_musicInsideDocuments()) {
      why = 'The library folder changed.';
    } else if (c.account != await _accountId()) {
      why = 'The Soulseek account changed.';
    } else if (c.container != await _containerId()) {
      why = 'Mai An was restored or reinstalled.';
    } else {
      why = null;
    }
    if (why != _review) {
      _review = why;
      notifyListeners();
    }
    return why == null;
  }

  bool _musicInsideDocuments() {
    final relative = _relativeMusic();
    if (relative == null || relative == '.') return false;
    try {
      final canonical = documents.resolveSymbolicLinksSync();
      return Directory(music()).resolveSymbolicLinksSync() ==
          '$canonical/$relative';
    } on FileSystemException {
      return false;
    }
  }

  Future<LibraryShareScope> _evaluate({required bool includeDownloads}) async {
    if (!_musicInsideDocuments()) {
      throw const FileSystemException(
        'Library sharing needs the library in Mai An’s Files folder.',
      );
    }
    final input = LibraryScopeInput(
      root: music(),
      facts: await libraryFacts(),
      downloaded: ledger.paths,
      excludedDirs: excludedDirs?.call() ?? const [],
      includeDownloads: includeDownloads,
    );
    return Isolate.run(() => evaluateLibraryScope(input));
  }

  Future<List<ShareEntry>> _scan(String selected) async {
    switch (source) {
      case IPhoneShareSource.off:
        return const [];
      case IPhoneShareSource.folder:
        try {
          final list = await folder.scan(selected);
          _error = folder.accessible
              ? null
              : 'The shared folder is missing or was moved. Choose it again.';
          return list;
        } on FileSystemException catch (e) {
          _error = e.message;
          return const [];
        }
      case IPhoneShareSource.library:
        if (!await _checkConsent() || selected != music()) return const [];
        try {
          final scope = await _evaluate(
            includeDownloads: libraryStore.consent!.includeDownloads,
          );
          // Revalidate after the (slow) read: nothing changed meanwhile.
          if (!await _checkConsent() || source != IPhoneShareSource.library) {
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
  Future<LibraryShareScope> previewLibrary({bool includeDownloads = false}) =>
      _evaluate(includeDownloads: includeDownloads);

  /// The user confirmed [preview]. Replaces any folder choice.
  Future<void> enableLibrary(
    LibraryShareScope preview, {
    required bool includeDownloads,
  }) async {
    final scope = _relativeMusic();
    if (scope == null || !_musicInsideDocuments()) {
      throw const FileSystemException(
        'Library sharing needs the library in Mai An’s Files folder.',
      );
    }
    await libraryStore.save(
      LibraryShareConsent(
        scope: scope,
        includeDownloads: includeDownloads,
        account: await _accountId(),
        container: await _containerId(),
        confirmedAt: _now(),
        files: preview.files,
        bytes: preview.bytes,
      ),
    );
    await folder.clear();
    _review = null;
    await _apply(revokeFirst: true);
  }

  /// Share one folder in Mai An's Files folder. Replaces library sharing.
  Future<void> chooseFolder(String path) async {
    await folder.select(path);
    await libraryStore.revoke();
    _review = null;
    await _apply(revokeFirst: true);
  }

  /// Share nothing. Active and queued uploads stop at once.
  Future<void> stopSharing() async {
    await libraryStore.revoke();
    await folder.clear();
    _review = null;
    _scope = null;
    await _apply(revokeFirst: true);
  }

  /// Read the source again and, while online, update what peers see.
  Future<void> rescan() async {
    await _checkConsent();
    await _apply(revokeFirst: false);
  }

  Map<String, Object?> get _nothing =>
      shareParts(documents.path, const []).single;

  Future<void> _apply({required bool revokeFirst}) async {
    _error = null;
    _publishing = true;
    notifyListeners();
    try {
      final s = _session;
      final online = _online;
      if (online && revokeFirst) {
        // Withdraw first: nothing outside the new scope stays visible while
        // the new list is read.
        await s!.publishDirectShares([_nothing]);
      }
      final r = root;
      final list = await shares.rescan();
      if (online && _online && identical(s, _session) && r == root) {
        await s!.publishDirectShares(
          r.isEmpty ? [_nothing] : shareParts(r, list),
        );
        await _refreshLive();
      }
    } on Object catch (e) {
      _error = 'Could not update what peers see. Sharing is stopped.';
      debugPrint('Sharing update: $e');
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
    if (s == null || !_online) return;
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
