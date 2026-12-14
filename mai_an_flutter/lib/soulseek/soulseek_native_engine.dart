import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:maian_native/maian_native.dart';

import 'soulseek_engine.dart';
import 'soulseek_models.dart';

/// The wire between Dart and SoulseekEngineLink.kt (the binder client of
/// the engine APK). A seam so the mapping below runs in tests.
abstract class EngineWire {
  /// One call (`soulseekEngineBind`, `…Connect`, …). Throws
  /// [SoulseekEngineException] with the engine's or Android's reason.
  Future<Object?> call(String method, [Map<String, Object?>? args]);

  /// `{kind: searchResponse|searchDone|transfer|ended|event, …}`.
  Stream<Map<String, Object?>> get events;
}

class NativeEngineWire implements EngineWire {
  const NativeEngineWire();

  @override
  Future<Object?> call(String method, [Map<String, Object?>? args]) async {
    try {
      return await MaianNative.soulseekEngine(method, args);
    } on PlatformException catch (e) {
      throw SoulseekEngineException(e.message ?? e.code);
    } on UnsupportedError catch (e) {
      throw SoulseekEngineException('${e.message}');
    }
  }

  @override
  Stream<Map<String, Object?>> get events => MaianNative.soulseekEngineEvents;
}

/// [SoulseekEngine] on the engine APK, over its AIDL service
/// (docs/SOULSEEK_ENGINE_CONTRACT.md). One instance per session: [connect]
/// binds (the Kotlin side checks the engine's signature and API version),
/// [disconnect] or the engine's `ended` unbinds, so the engine's process
/// doesn't outlive the session.
class NativeSoulseekEngine implements SoulseekEngine {
  NativeSoulseekEngine({EngineWire? wire})
    : wire = wire ?? const NativeEngineWire();

  /// ISoulseekEngine.aidl's version; SoulseekEngineLink.API_VERSION.
  static const apiVersion = 2;

  /// The largest `call` argument object, in UTF-8 bytes (the engine's
  /// `Calls.MaxArgsBytes`).
  static const maxCallArgsBytes = 64 * 1024;

  final EngineWire wire;

  // Ids are unique across instances, so a late callback from an earlier
  // session can never land in this one's streams.
  static int _nextId = 1;

  StreamSubscription<Map<String, Object?>>? _sub;
  final _ended = StreamController<EngineEnd>.broadcast();
  final _events = StreamController<EngineEvent>.broadcast();
  final _searches = <int, StreamController<SoulseekResponse>>{};
  final _downloads = <int, StreamController<TransferUpdate>>{};
  final _files = <int, SoulseekFile>{};

  /// From [connect] until [disconnect] or the engine ends the session.
  bool _inSession = false;

  @override
  Stream<EngineEnd> get ended => _ended.stream;

  @override
  Stream<EngineEvent> get events => _events.stream;

  /// Attach the shared v2 event decoder before opening a transport.
  @protected
  void attachWire() {
    _sub ??= wire.events.listen(_onEvent);
    _inSession = true;
  }

  @override
  Future<void> connect({
    required String username,
    required String password,
    required int listenPort,
    required String networkId,
    EngineSetup setup = const EngineSetup(),
  }) async {
    attachWire();
    final info = await wire.call('soulseekEngineBind');
    final v = info is Map ? info['apiVersion'] : null;
    if (v != apiVersion) {
      await _unbind();
      throw SoulseekEngineException(
        'The Soulseek engine speaks version $v; this Mai-An needs '
        '$apiVersion. Update both from your computer.',
      );
    }
    try {
      // Shares first, then limits: the engine answers peers from the
      // moment it logs in.
      for (final part in setup.shareParts) {
        await call('setShares', part);
      }
      // The identity the network sees; required, so an older engine that
      // can't take it fails here instead of logging in as something else.
      await call('setClientVersion', {'version': setup.clientVersion});
      await call('setUploadLimits', {
        'wifi': setup.uploadSlotsWifi,
        'cellular': setup.uploadSlotsCellular,
      });
      // Always sent, so an emptied wishlist clears the engine's too. A
      // wishlist is no reason to stay offline.
      try {
        await call('setWishlist', {'terms': setup.wishlist});
      } on SoulseekEngineException catch (e) {
        debugPrint('Soulseek setWishlist: $e');
      }
      // The engine is its own app: it needs its own permission to read
      // the shared files. Android asks once, on the engine's behalf.
      if (setup.shareParts.any(
        (p) => (p['files'] as List?)?.isNotEmpty ?? false,
      )) {
        final access = await call('storageAccess');
        if (access['granted'] != true) {
          await wire.call('soulseekEngineGrantStorage');
          throw SoulseekEngineException(
            'Allow the Soulseek engine to read your music (Android is '
            'asking now), then go online again. It reads only your shared '
            'folder.',
          );
        }
      }
    } catch (_) {
      _inSession = false;
      await _unbind();
      rethrow;
    }
    final error = await wire.call('soulseekEngineConnect', {
      'username': username,
      'password': password,
      'listenPort': listenPort,
      'networkId': networkId,
    });
    if (error is String && error.isNotEmpty) {
      _inSession = false;
      await _unbind();
      throw SoulseekEngineException(error);
    }
  }

  @override
  Future<void> disconnect() async {
    _inSession = false;
    try {
      await wire.call('soulseekEngineDisconnect');
    } catch (e) {
      // Not bound or already gone: nothing is connected either way.
      debugPrint('Soulseek engine disconnect: $e');
    }
    _closeAll();
    await _unbind();
  }

  @override
  Future<void> setDraining(bool on) =>
      wire.call('soulseekEngineSetDraining', {'on': on});

  @override
  Stream<SoulseekResponse> search(String query) {
    final id = _nextId++;
    late final StreamController<SoulseekResponse> c;
    c = StreamController<SoulseekResponse>(
      onListen: () => wire
          .call('soulseekEngineSearch', {'id': id, 'query': query})
          .then<void>((_) {}, onError: (Object e) => _finish(_searches, id, e)),
      onCancel: () {
        if (_searches.remove(id) != null) {
          unawaited(_quiet('soulseekEngineCancelSearch', {'id': id}));
        }
      },
    );
    _searches[id] = c;
    return c.stream;
  }

  @override
  Stream<TransferUpdate> download(String username, SoulseekFile file) {
    final id = _nextId++;
    late final StreamController<TransferUpdate> c;
    c = StreamController<TransferUpdate>(
      onListen: () => wire
          .call('soulseekEngineDownload', {
            'id': id,
            'username': username,
            'filename': file.filename,
            if (file.latin1Filename) 'latin1Filename': true,
            'size': file.size,
          })
          .then<void>(
            (_) {},
            onError: (Object e) => _finish(_downloads, id, e),
          ),
      onCancel: () {
        _files.remove(id);
        if (_downloads.remove(id) != null) {
          unawaited(_quiet('soulseekEngineCancelDownload', {'id': id}));
        }
      },
    );
    _downloads[id] = c;
    _files[id] = file;
    return c.stream;
  }

  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    final Object? reply;
    if (method == 'stageDirectDownloads') {
      // The private iPhone queue uses in-process FFI. A confirmed folder can
      // be larger than the Android binder payload limit.
      reply = await wire.call('soulseekEngineStageDownloads', args);
    } else if (method == 'queueAdd') {
      reply = await wire.call('soulseekEngineQueueAdd', args);
    } else if (method == 'verifyRoute') {
      reply = await wire.call('soulseekEngineVerifyRoute', args);
    } else if (method == 'inspectQueue') {
      reply = await wire.call('soulseekEngineInspectQueue', args);
    } else if (method == 'queueExecution') {
      reply = {
        'granted': await wire.call('soulseekEngineQueueExecution', args),
      };
    } else {
      final json = jsonEncode(args);
      if (utf8.encode(json).length > maxCallArgsBytes) {
        throw SoulseekEngineException(
          'Too much to send to the Soulseek engine at once.',
        );
      }
      reply = await wire.call('soulseekEngineCall', {
        'method': method,
        'args': json,
      });
    }
    final m = _object(reply);
    if (m == null) {
      throw SoulseekEngineException(
        "The Soulseek engine answered $method with something Mai-An can't read.",
      );
    }
    final error = m['error'];
    if (error is String && error.isNotEmpty) {
      throw SoulseekEngineException(error);
    }
    return m;
  }

  // ── events ──────────────────────────────────────────────────────────────

  void _onEvent(Map<String, Object?> e) {
    final id = (e['id'] as num?)?.toInt();
    switch (e['kind']) {
      case 'searchResponse':
        final c = _searches[id];
        final r = c == null ? null : parseResponse(e['json']);
        if (r != null) c!.add(r);
      case 'searchDone':
        final err = '${e['error'] ?? ''}';
        _finish(
          _searches,
          id,
          err.isEmpty ? null : SoulseekEngineException(err),
        );
      case 'transfer':
        final c = _downloads[id];
        final u = c == null ? null : parseTransfer(e['json']);
        if (u == null) return;
        c!.add(u);
        if (u.state.isFinished || u.state == TransferState.paused) {
          _finish(_downloads, id);
        }
      case 'ended':
        if (!_inSession) return;
        _inSession = false;
        _closeAll();
        _ended.add(
          EngineEnd(switch (e['reason']) {
            'network' => EngineEndReason.network,
            'drained' => EngineEndReason.drained,
            'died' => EngineEndReason.died,
            _ => EngineEndReason.kicked,
          }, e['message'] as String?),
        );
        unawaited(_unbind());
      case 'event':
        // Only the session's own: nothing late from an ended one.
        final type = e['type'];
        final data = _object(e['json']);
        if (!_inSession || type is! String || data == null) return;
        _events.add(EngineEvent(type, data));
    }
  }

  void _finish<T>(Map<int, StreamController<T>> m, int? id, [Object? error]) {
    final c = m.remove(id);
    if (c == null) return;
    _files.remove(id);
    if (error != null) c.addError(error);
    unawaited(c.close());
  }

  void _closeAll() {
    for (final id in [..._searches.keys]) {
      _finish(_searches, id);
    }
    for (final id in [..._downloads.keys]) {
      _finish(_downloads, id);
    }
  }

  Future<void> _unbind() async {
    await _quiet('soulseekEngineUnbind');
    await _sub?.cancel();
    _sub = null;
  }

  Future<void> _quiet(String method, [Map<String, Object?>? args]) async {
    try {
      await wire.call(method, args);
    } catch (e) {
      debugPrint('Soulseek engine $method: $e');
    }
  }

  // ── the contract's JSON ─────────────────────────────────────────────────

  static Map<String, Object?>? _object(Object? json) {
    try {
      final v = json is String ? jsonDecode(json) : json;
      return v is Map ? v.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  static int? _int(Object? v) => v is num ? v.toInt() : null;

  /// One peer's answer, or null when it isn't one.
  static SoulseekResponse? parseResponse(Object? json) {
    final m = _object(json);
    final user = m?['username'];
    final files = m?['files'];
    if (m == null || user is! String || user.isEmpty || files is! List) {
      return null;
    }
    return SoulseekResponse(
      username: user,
      files: [
        for (final f in files)
          if (f is Map && f['filename'] is String && f['size'] is num)
            SoulseekFile(
              filename: f['filename'] as String,
              latin1Filename: f['latin1Filename'] == true,
              size: (f['size'] as num).toInt(),
              bitRate: _int(f['bitRate']),
              bitDepth: _int(f['bitDepth']),
              sampleRate: _int(f['sampleRate']),
              lengthSeconds: _int(f['length']),
              isVbr: f['isVbr'] == true,
            ),
      ],
      hasFreeUploadSlot: m['hasFreeUploadSlot'] == true,
      uploadSpeed: _int(m['uploadSpeed']) ?? 0,
      queueLength: _int(m['queueLength']) ?? 0,
    );
  }

  /// One download update, including a recoverable iPhone interruption.
  static TransferUpdate? parseTransfer(Object? json) {
    final m = _object(json);
    if (m == null) return null;
    final state = switch (m['state']) {
      'requested' => TransferState.requested,
      'queuedRemotely' => TransferState.queuedRemotely,
      'transferring' => TransferState.transferring,
      'completed' => TransferState.completed,
      'interrupted' => TransferState.paused,
      'failed' => TransferState.failed,
      'cancelled' => TransferState.cancelled,
      _ => null,
    };
    if (state == null) return null;
    return TransferUpdate(
      state,
      bytes: _int(m['bytes']) ?? 0,
      queuePosition: _int(m['queuePosition']),
      message: m['message'] as String?,
      localPath: m['localPath'] as String?,
    );
  }
}
