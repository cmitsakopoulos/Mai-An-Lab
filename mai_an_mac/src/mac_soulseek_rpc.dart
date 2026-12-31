import 'dart:async';
import 'dart:io';

import 'package:mai_an_core/soulseek.dart';

import 'mac_soulseek.dart';
import 'rpc.dart';
import 'share_folder.dart';

/// The Companion answering the Search page's `soulseek.*` calls itself
/// (5.2 F9, D20): the same methods, arguments and answers as the phone's
/// RemoteSearchService, over this Mac's own session. The page sends them
/// here with `device: 'this'`; searches it started are found here by id
/// (`search.rows`, cancel) whichever device the page names.
///
/// Downloads become jobs addressed to this Mac, run by the Soulseek job
/// runner, so they are tagged and filed like any other (C2).
class MacSoulseekRpc {
  MacSoulseekRpc({
    required this.soulseek,
    required this.blocked,
    this.vpnUp,
    required this.login,
    this.noLogin = _noLogin,
    required this.addressSelf,
    required this.defaultTier,
    required this.emit,
    this.requeue,
    this.ownedTracks,
    this.changed,
    this.searchTimeout = const Duration(seconds: 40),
    this.maxResponses = 250,
    this.folderTimeout = const Duration(seconds: 20),
  });

  final MacSoulseek soulseek;

  /// Why Soulseek can't be used here (role, VPN check, engine), or null.
  final String? Function() blocked;

  /// Whether this computer's VPN covers it now, looked at when asked: the
  /// page picks the device to search on by it.
  final Future<bool> Function()? vpnUp;

  /// The household's Soulseek login as this Mac can open it, or null.
  final Map<String, Object?>? Function() login;

  /// Why [login] is null, as the person should read it.
  final String Function() noLogin;

  static String _noLogin() =>
      'No Soulseek login yet: add one in Settings → Soulseek.';

  /// Queues a Soulseek job addressed to this Mac; returns its id.
  final String Function(List<SearchResult> items, String tier) addressSelf;
  final String Function() defaultTier;

  /// Sends one streamed `event {sub, data}` to the page.
  final void Function(String sub, Object? data) emit;

  /// Queues again what a job paused by a kick or a take-over did not get
  /// (D24); returns the new job's id, or null when there is no such job.
  final String? Function(String jobId)? requeue;

  /// (title, artist) of the library's songs, in small letters, to mark the
  /// results already owned.
  final Future<Set<(String, String)>> Function()? ownedTracks;

  /// [state] changed on its own.
  final void Function()? changed;
  final Duration searchTimeout;
  final int maxResponses;
  final Duration folderTimeout;

  static const methods = {
    'soulseek.state',
    'soulseek.vpn',
    'soulseek.connect',
    'soulseek.disconnect',
    'soulseek.search',
    'soulseek.folder',
    'soulseek.download',
    'soulseek.transfer_action',
    'soulseek.stay_online',
    'soulseek.wishlist',
    'soulseek.wishlist_add',
    'soulseek.wishlist_remove',
    'soulseek.wishlist_hits',
    'soulseek.share_rescan',
    'soulseek.resume_job',
  };

  final ranked = RankedSearches();
  final _running = <String, Completer<void>>{};
  bool _shareScanning = false;
  bool _shareAsked = false;

  SoulseekSession get _s => soulseek.session;

  /// Whether a search with [id] was run here (its rows live here).
  bool owns(String id) => ranked.has(id) || _running.containsKey(id);

  /// Stops a search running here; false when [id] isn't one of ours.
  bool cancel(String id) {
    final c = _running[id];
    if (c == null) return false;
    if (!c.isCompleted) c.complete();
    return true;
  }

  Future<RpcResult> call(
    String method,
    Map<String, Object?> params, {
    String? id,
  }) async {
    try {
      return RpcResult.ok(await _dispatch(method, params, id));
    } on _Fail catch (e) {
      return RpcResult.err(e.code, e.message);
    } on SoulseekBlockedException catch (e) {
      return RpcResult.err(
        'denied',
        e.message,
        details: {'block': e.block.name},
      );
    }
  }

  Future<Object?> _dispatch(
    String method,
    Map<String, Object?> p,
    String? id,
  ) async {
    switch (method) {
      case 'soulseek.state':
        return state();
      case 'soulseek.vpn':
        return {'vpnUp': await (vpnUp?.call() ?? Future.value(false))};
      case 'search.rows':
        return _rows(p);
    }
    final why = blocked();
    if (why != null) throw _Fail('unavailable', why);
    soulseek.touch();
    switch (method) {
      case 'soulseek.connect':
        await _online(takeOver: p['takeOver'] == true);
        return state();
      case 'soulseek.resume_job':
        // Through the check like any login (D24 → D22), then queued again.
        await _online(takeOver: p['takeOver'] == true);
        final uid = requeue?.call('${p['jobId'] ?? ''}');
        if (uid == null) {
          throw const _Fail('not_found', 'That download is no longer paused');
        }
        return {'jobId': uid};
      case 'soulseek.disconnect':
        await _s.goOffline(OfflineReason.user);
        return state();
      case 'soulseek.search':
        return _search(
          p,
          id ?? 'slsk-${DateTime.now().microsecondsSinceEpoch}',
        );
      case 'soulseek.folder':
        return _folder(p);
      case 'soulseek.download':
        return _download(p);
      case 'soulseek.transfer_action':
        return _transferAction(p);
      case 'soulseek.stay_online':
        final on = p['on'] == true;
        if (on && !_s.isConnected) {
          throw const _Fail('unavailable', 'Go online on Soulseek first');
        }
        _s.setStayOnline(on);
        return state();
      case 'soulseek.wishlist':
        return _wishlist();
      case 'soulseek.wishlist_add':
        final why = await _s.chat.addWishlist('${p['term'] ?? ''}');
        if (why != null) throw _Fail('bad_args', why);
        return _wishlist();
      case 'soulseek.wishlist_remove':
        await _s.chat.removeWishlist('${p['term'] ?? ''}');
        return _wishlist();
      case 'soulseek.wishlist_hits':
        final term = '${p['term'] ?? ''}';
        final hits = _s.chat.hitsFor(term);
        _s.chat.sawHits(term);
        return {
          'term': term,
          'responses': [for (final r in hits) responseJson(r)],
        };
      case 'soulseek.share_rescan':
        await rescanShare();
        return {'files': _shareCount ?? 0, 'soulseek': state()};
    }
    throw _Fail('not_found', 'Unknown method $method');
  }

  /// The login first, then the shared session's own gates.
  Future<void> _online({bool takeOver = false}) async {
    if (_s.isConnected) return;
    final l = login();
    if (l == null) {
      throw _Fail('unavailable', noLogin());
    }
    // Soulseek takes nobody who shares nothing: said before a login is spent.
    await rescanShare();
    if (_shareCount == 0) {
      throw _Fail(
        'unavailable',
        _shareMissing
            ? 'Your shared Soulseek folder isn’t there now: '
                  '${soulseek.shareFolder}. Connect its drive, or choose '
                  'another folder in Settings → Soulseek.'
            : 'Soulseek asks everyone to share some music. Choose a folder in '
                  'Settings → Soulseek, then go online.',
      );
    }
    await soulseek.useLogin(l);
    await _s.goOnline(resume: true, takeOver: takeOver);
  }

  Future<void> rescanShare() async {
    _shareScanning = true;
    try {
      await soulseek.shareFiles();
    } finally {
      _shareScanning = false;
    }
  }

  SharedMusic? get _share => soulseek.shared.last(soulseek.shareFolder);
  int? get _shareCount => _share?.files.length;
  bool get _shareMissing =>
      soulseek.sharedFolder?.call() != null &&
      !Directory(soulseek.shareFolder).existsSync();

  /// The page always says what is shared: a folder never read is read once.
  void _knowShare() {
    if (_shareAsked || _share != null || soulseek.sharedFolder == null) return;
    _shareAsked = true;
    unawaited(rescanShare().then((_) => changed?.call(), onError: (_) {}));
  }

  Map<String, Object?> state() {
    final why = blocked();
    final s = _s;
    if (why == null) _knowShare();
    return {
      'available': why == null,
      'unavailable': why,
      'here': true,
      'can': methods.toList(),
      'enabled': login() != null,
      'phase': s.phase.name,
      'connected': s.isConnected,
      'note': s.note,
      'endedUnseen': s.endedUnseen,
      'vpnUp': s.lastNetwork.isVpnUp,
      'stayOnline': s.stayOnline,
      'stayOnlineUntilMs': s.stayOnlineUntil?.millisecondsSinceEpoch,
      'onlineSinceMs': s.onlineSince?.millisecondsSinceEpoch,
      'activeCount': s.activeCount,
      'waitingCount': s.waitingCount,
      'pausedCount': s.pausedCount,
      'uploadingCount': s.uploadingCount,
      'transfers': [for (final t in s.transfers) transferJson(t)],
      'uploads': [for (final u in s.uploads) uploadJson(u)],
      'shareFolder': soulseek.shareFolder,
      'shareFiles': _shareCount,
      'shareMissing': _shareMissing,
      'shareScanning': _shareScanning,
      'shareScannedAtMs': _share?.readAt.millisecondsSinceEpoch,
      'wishlistCount': s.chat.store.wishlist.length,
      'wishlistNewHits': s.chat.newHitCount,
    };
  }

  Map<String, Object?> _rows(Map<String, Object?> p) {
    final id = '${p['searchId'] ?? ''}';
    final rows = ranked.rows(
      id,
      refineFromWire(p['refine'], source: '${p['source'] ?? 'soulseek'}'),
      view: '${p['view'] ?? 'all'}',
      tier: _tier(p['tier']),
      most: mostFromWire(p['most']),
    );
    if (rows == null) {
      throw const _Fail(
        'not_found',
        'That search is no longer on this computer. Search again.',
      );
    }
    return rows;
  }

  String _tier(Object? raw) {
    final t = '${raw ?? defaultTier()}'.trim().toLowerCase();
    return const {'mp3', 'cd', 'hires'}.contains(t) ? t : '';
  }

  /// Streams ranked rows (`kind: rows`, at most twice a second) until the
  /// engine is done, the cap or the timeout is reached, or the page stops it.
  Future<Map<String, Object?>> _search(
    Map<String, Object?> p,
    String id,
  ) async {
    final query = '${p['query'] ?? ''}'.trim();
    if (query.isEmpty) throw const _Fail('bad_args', 'Missing search query');
    final stop = _running[id] = Completer<void>();
    try {
      await _online();
      final stream = await _s.search(query);
      final answers = ranked.putSoulseek(id);
      final owned = ownedTracks
          ?.call()
          .then(answers.markOwned)
          .catchError((Object _) {});
      final refine = refineFromWire(p['refine'], source: 'soulseek');
      final view = '${p['view'] ?? 'files'}';
      final tier = _tier(p['tier']);
      final most = mostFromWire(p['most']);
      var responses = 0, files = 0;
      Timer? rowsTimer;
      void emitRows() {
        rowsTimer = null;
        if (stop.isCompleted) return;
        emit(id, {
          'kind': 'rows',
          ...?ranked.rows(id, refine, view: view, tier: tier, most: most),
        });
      }

      final done = Completer<void>();
      final sub = stream.listen(
        (r) {
          responses++;
          files += r.files.length;
          answers.add(r);
          rowsTimer ??= Timer(const Duration(milliseconds: 500), emitRows);
          if (responses >= maxResponses && !done.isCompleted) done.complete();
        },
        onError: (Object e) {
          if (!stop.isCompleted) emit(id, {'kind': 'error', 'message': '$e'});
          if (!done.isCompleted) done.complete();
        },
        onDone: () {
          if (!done.isCompleted) done.complete();
        },
        cancelOnError: true,
      );
      await Future.any([
        done.future,
        stop.future,
        Future.delayed(searchTimeout),
      ]);
      await sub.cancel();
      rowsTimer?.cancel();
      await owned;
      if (stop.isCompleted) throw const _Fail('cancelled', 'Search cancelled');
      emitRows();
      soulseek.touch();
      return {
        'query': query,
        'responses': responses,
        'files': files,
        'soulseek': state(),
        'searchId': id,
      };
    } finally {
      _running.remove(id);
    }
  }

  /// Every song in one folder of a person's share: a search only finds the
  /// ones whose names match its words. Never logs in by itself.
  Future<Map<String, Object?>> _folder(Map<String, Object?> p) async {
    final username = '${p['username'] ?? ''}'.trim();
    final folder = '${p['folder'] ?? ''}';
    if (username.isEmpty || folder.isEmpty) {
      throw const _Fail('bad_args', 'Missing username or folder');
    }
    if (!_s.isConnected) {
      throw const _Fail('offline', 'Soulseek is offline.');
    }
    final set = SoulseekResultSet();
    try {
      await _s.chat
          .folder(username, folder)
          .timeout(folderTimeout)
          .forEach(set.add);
    } on TimeoutException {
      throw _Fail('timeout', '$username didn’t answer.');
    } on SoulseekEngineException catch (e) {
      throw _Fail('failed', e.message);
    }
    if (ownedTracks case final owned?) {
      try {
        set.markOwned(await owned());
      } catch (_) {
        // The songs all the same, without their marks.
      }
    }
    soulseek.touch();
    final files = set.tracks
      ..sort((a, b) => '${a['filename']}'.compareTo('${b['filename']}'));
    return {
      'username': username,
      'folder': folder,
      'files': [for (final f in files) RankedSearches.wireRow(f)],
    };
  }

  /// The files of one peer as a job for this Mac (C2 files and tags them).
  Map<String, Object?> _download(Map<String, Object?> p) {
    final username = '${p['username'] ?? ''}'.trim();
    if (username.isEmpty) throw const _Fail('bad_args', 'Missing username');
    final raw = p['files'];
    if (raw is! List || raw.isEmpty) {
      throw const _Fail('bad_args', 'Missing files list');
    }
    if (raw.length > 100) {
      throw const _Fail('bad_args', 'At most 100 files can be queued at once.');
    }
    if (login() == null) {
      throw _Fail('unavailable', noLogin());
    }
    final tier = _tier(p['qualityTier']);
    final searchId = p['searchId'] is String ? p['searchId'] as String : null;
    final others = searchId == null
        ? const <String, List<SoulseekPeerFile>>{}
        : ranked.peerFiles(searchId, tier: tier);
    final items = <SearchResult>[];
    for (final f in raw) {
      if (f is! Map) continue;
      final filename = '${f['filename'] ?? ''}';
      final size = (f['size'] as num?)?.toInt() ?? 0;
      if (filename.isEmpty || size <= 0) continue;
      final file = SoulseekFile(
        filename: filename,
        size: size,
        bitRate: (f['bitRate'] as num?)?.toInt(),
        bitDepth: (f['bitDepth'] as num?)?.toInt(),
        sampleRate: (f['sampleRate'] as num?)?.toInt(),
        lengthSeconds: (f['lengthSeconds'] as num?)?.toInt(),
        isVbr: f['isVbr'] == true,
      );
      items.add(
        SearchResult(
          source: 'soulseek',
          kind: SearchKind.track,
          id: '$username|$filename',
          title: file.basename,
          filename: filename,
          peer: PeerOffer(username: username),
          size: size,
          quality: qualityOfFile(file),
          peerFiles: otherPeerOffers(
            others['$username|$filename'] ?? const [],
            username,
          ),
        ),
      );
    }
    if (items.length != raw.length) {
      throw const _Fail(
        'bad_args',
        'The job needs the exact name and size of each file.',
      );
    }
    final t = tier.isEmpty ? 'cd' : tier;
    final job = addressSelf(items, t);
    return {
      'jobId': job,
      'queued': items.length,
      'qualityTier': t,
      'soulseek': state(),
    };
  }

  Future<Map<String, Object?>> _transferAction(Map<String, Object?> p) async {
    final s = _s;
    switch (p['action']) {
      case 'cancel':
        final id = '${p['id'] ?? ''}';
        final t = s.transfers.where((t) => t.id == id).firstOrNull;
        if (t == null) throw _Fail('not_found', 'Unknown transfer "$id"');
        s.cancel(t);
      case 'clear_finished':
        s.clearFinished();
      case 'cancel_upload':
        final id = (p['id'] as num?)?.toInt();
        final u = s.uploads.where((u) => u.id == id).firstOrNull;
        if (u == null) throw _Fail('not_found', 'Unknown upload "$id"');
        await s.cancelUpload(u);
      case 'clear_finished_uploads':
        s.clearFinishedUploads();
      default:
        throw _Fail(
          'bad_args',
          'Unknown Soulseek transfer action "${p['action']}"',
        );
    }
    return {'ok': true, 'soulseek': state()};
  }

  // ── The phone through this Mac (D23) ──
  //
  // The phone searches and downloads through this Mac only while this Mac
  // is already online: it never logs this Mac in. Its answers are the raw
  // peer answers (the phone ranks them itself); its downloads are jobs for
  // this Mac, which reach the phone through the one library.

  final _phoneSearches = <String, _PhoneSearch>{};
  int _phoneSeq = 0;

  /// One phone call: `state`, `search`, `poll`, `stop` or `download`.
  Future<RpcResult> callForPhone(String method, Map<String, Object?> p) async {
    try {
      return RpcResult.ok(await _forPhone(method, p));
    } on _Fail catch (e) {
      return RpcResult.err(e.code, e.message);
    } on SoulseekBlockedException catch (e) {
      return RpcResult.err('denied', e.message);
    }
  }

  Future<Map<String, Object?>> _forPhone(
    String method,
    Map<String, Object?> p,
  ) async {
    _dropOldPhoneSearches();
    if (method == 'state') return phoneState();
    if (method == 'release') {
      // The phone takes over (D22): log out here, pausing what was running.
      final by = '${p['by'] ?? ''}'.trim();
      await _s.goOffline(
        OfflineReason.tookOver,
        detail: by.isEmpty ? 'Your phone' : by,
      );
      return phoneState();
    }
    final why = blocked();
    if (why != null) throw _Fail('unavailable', why);
    switch (method) {
      case 'search':
        if (!_s.isConnected) {
          throw const _Fail(
            'offline',
            'Soulseek is not online on this computer',
          );
        }
        final query = '${p['query'] ?? ''}'.trim();
        if (query.isEmpty) throw const _Fail('bad_args', 'Missing query');
        soulseek.touch();
        final stream = await _s.search(query);
        final id =
            'phone-${++_phoneSeq}-${DateTime.now().millisecondsSinceEpoch}';
        final run = _phoneSearches[id] = _PhoneSearch();
        // Kept by the Mac too, so its own page could show them.
        final answers = ranked.putSoulseek(id);
        late StreamSubscription<SoulseekResponse> sub;
        void finish() {
          if (run.done) return;
          run.done = true;
          unawaited(sub.cancel());
          soulseek.touch();
        }

        sub = stream.listen(
          (r) {
            run.responses.add(r);
            answers.add(r);
            if (run.responses.length >= maxResponses) finish();
          },
          onError: (Object _) => finish(),
          onDone: finish,
        );
        unawaited(
          Future.any([
            run.stop.future,
            Future<void>.delayed(searchTimeout),
          ]).then((_) => finish()),
        );
        return {'searchId': id};
      case 'poll':
        final run = _phoneSearches['${p['searchId'] ?? ''}'];
        if (run == null) {
          throw const _Fail('not_found', 'That search is no longer on the Mac');
        }
        run.touched = DateTime.now();
        final from = ((p['from'] as num?)?.toInt() ?? 0).clamp(
          0,
          run.responses.length,
        );
        return {
          'responses': [
            for (final r in run.responses.skip(from)) phoneResponseJson(r),
          ],
          'next': run.responses.length,
          'done': run.done,
        };
      case 'stop':
        final run = _phoneSearches['${p['searchId'] ?? ''}'];
        if (run != null && !run.stop.isCompleted) run.stop.complete();
        return {'ok': true};
      case 'download':
        if (!_s.isConnected) {
          throw const _Fail(
            'offline',
            'Soulseek is not online on this computer',
          );
        }
        soulseek.touch();
        return _download(p);
    }
    throw _Fail('not_found', 'Unknown method $method');
  }

  void _dropOldPhoneSearches() {
    final old = DateTime.now().subtract(const Duration(minutes: 10));
    _phoneSearches.removeWhere((_, r) {
      if (!r.touched.isBefore(old)) return false;
      if (!r.stop.isCompleted) r.stop.complete();
      return true;
    });
  }

  /// What the phone needs to choose between itself and this Mac.
  Map<String, Object?> phoneState() {
    final why = blocked();
    return {
      'available': why == null,
      'unavailable': why,
      'phase': _s.phase.name,
      'connected': why == null && _s.isConnected,
      'activeCount': _s.activeCount,
      'waitingCount': _s.waitingCount,
    };
  }

  /// A peer answer in the engine's own JSON ([parseSoulseekResponse]).
  static Map<String, Object?> phoneResponseJson(SoulseekResponse r) => {
    'username': r.username,
    'hasFreeUploadSlot': r.hasFreeUploadSlot,
    'uploadSpeed': r.uploadSpeed,
    'queueLength': r.queueLength,
    'files': [
      for (final f in r.files)
        {
          'filename': f.filename,
          'size': f.size,
          'bitRate': f.bitRate,
          'bitDepth': f.bitDepth,
          'sampleRate': f.sampleRate,
          'length': f.lengthSeconds,
          'isVbr': f.isVbr,
        },
    ],
  };

  Future<Map<String, Object?>> _wishlist() async {
    final s = _s;
    await s.chat.store.load();
    return {
      'max': SoulseekStore.maxWishlist,
      'terms': [
        for (final t in s.chat.store.wishlist)
          {
            'term': t,
            'hits': s.chat.hitsFor(t).length,
            'newHits': s.chat.newHitsFor(t),
          },
      ],
    };
  }

  static Map<String, Object?> fileJson(SoulseekFile f) => {
    'filename': f.filename,
    'basename': f.basename,
    'folder': f.folder,
    'extension': f.extension,
    'isLossless': f.isLossless,
    'size': f.size,
    'bitRate': f.bitRate,
    'bitDepth': f.bitDepth,
    'sampleRate': f.sampleRate,
    'lengthSeconds': f.lengthSeconds,
    'isVbr': f.isVbr,
  };

  static Map<String, Object?> responseJson(SoulseekResponse r) => {
    'username': r.username,
    'hasFreeUploadSlot': r.hasFreeUploadSlot,
    'uploadSpeed': r.uploadSpeed,
    'queueLength': r.queueLength,
    'files': [for (final f in r.files) fileJson(f)],
  };

  static Map<String, Object?> transferJson(SoulseekTransfer t) => {
    'id': t.id,
    'username': t.username,
    'filename': t.file.filename,
    'basename': t.file.basename,
    'size': t.file.size,
    'bytes': t.bytes,
    'state': t.state.name,
    'queuePosition': t.queuePosition,
    'message': t.message,
    'searchId': ?t.searchId,
    'groupId': ?t.groupId,
    'say': transferMessage(
      t,
      now: DateTime.now(),
      lastBytesAt: t.lastBytesAt,
    ).toJson(),
  };

  static Map<String, Object?> uploadJson(SoulseekUpload u) => {
    'id': u.id,
    'username': u.username,
    'filename': u.filename,
    'size': u.size,
    'bytes': u.bytes,
    'state': u.state.name,
  };
}

/// A search run for the phone: the raw answers, read in pages.
class _PhoneSearch {
  final responses = <SoulseekResponse>[];
  final stop = Completer<void>();
  bool done = false;
  DateTime touched = DateTime.now();
}

class _Fail implements Exception {
  const _Fail(this.code, this.message);
  final String code;
  final String message;
}
