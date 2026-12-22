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
class NativeSoulseekEngine implements SoulseekEngine, DirectSearchEngine {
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
  final _answered = <int?>{};
  final _controls = <int, DirectSearchControl>{};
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
  Stream<SoulseekResponse> search(String query) => _search(query, null);

  @override
  Stream<SoulseekResponse> searchControlled(
    String query,
    DirectSearchControl control,
  ) => _search(query, control);

  Stream<SoulseekResponse> _search(String query, DirectSearchControl? control) {
    final id = _nextId++;
    if (control != null) {
      _controls[id] = control;
      control.send = (reason) {
        if (_searches.containsKey(id)) {
          unawaited(
            _quiet('soulseekEngineCancelSearch', {
              'id': id,
              'reason': reason.name,
            }),
          );
        }
      };
    }
    late final StreamController<SoulseekResponse> c;
    c = StreamController<SoulseekResponse>(
      onListen: () => wire
          .call('soulseekEngineSearch', {'id': id, 'query': query})
          .then<void>(
            (_) {},
            onError: (Object e) {
              _controls.remove(id)?.send = null;
              _finish(_searches, id, e);
            },
          ),
      onCancel: () {
        _answered.remove(id);
        if (_searches.remove(id) != null) {
          _controls.remove(id)?.send = null;
          unawaited(
            _quiet('soulseekEngineCancelSearch', {
              'id': id,
              if (control != null)
                'reason': control.requested?.name ?? 'replaced',
            }),
          );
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
    } else if (method == 'queueClearFinished') {
      reply = await wire.call('soulseekEngineQueueClearFinished', args);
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
      // An older Direct framework ignores extra fields on setShares.
      // Require a method it will reject for a part carrying reviewed files.
      final reviewed =
          method == 'setShares' &&
          args['files'] is List &&
          (args['files'] as List).any(
            (f) => f is Map && f.containsKey('sha256'),
          );
      reply = await wire.call('soulseekEngineCall', {
        'method': reviewed ? 'setReviewedShares' : method,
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
        if (r != null) {
          c!.add(r);
          _answered.add(id);
        }
      case 'searchDone':
        final err = '${e['error'] ?? ''}';
        final answered = _answered.remove(id);
        final stats = _object(e['stats']);
        final turnedAway =
            ((stats?['refused'] as num?)?.toInt() ?? 0) +
            ((stats?['routeRefused'] as num?)?.toInt() ?? 0);
        final control = _controls.remove(id);
        if (control != null) {
          control.send = null;
          control.locked = (stats?['locked'] as num?)?.toInt() ?? 0;
          control.incomplete = turnedAway > 0;
          control.stopped = stats?['reason'] == 'stop';
          control.truncated =
              stats?['reason'] == 'cap' || stats?['outcome'] == 'truncated';
        }
        // An intentional Stop may also finish with the older engine's
        // cancellation error. A genuine failure always takes priority.
        final expectedCancel =
            control?.requested != null && stats?['outcome'] == 'cancelled';
        _finish(
          _searches,
          id,
          err.isNotEmpty && !expectedCancel
              ? SoulseekEngineException(err)
              // Peers turned away: busy, not empty (partial when some answered).
              : turnedAway > 0
              ? SoulseekSearchIncomplete(turnedAway, answered: answered)
              : null,
        );
      case 'transfer':
        final c = _downloads[id];
        final u = c == null ? null : parseTransfer(e['json']);
        if (u == null) return;
        final file = _files[id];
        if (u.state == TransferState.completed &&
            (u.localPath?.trim().isNotEmpty != true ||
                file == null ||
                file.size != u.bytes)) {
          c!.add(
            const TransferUpdate(
              TransferState.failed,
              message: 'The downloaded file is missing or incomplete.',
            ),
          );
        } else {
          c!.add(u);
        }
        if (u.state.isFinished || u.state == TransferState.paused) {
          _finish(_downloads, id);
        }
      case 'ended':
        if (!_inSession) return;
        _inSession = false;
        _closeAll();
        _ended.add(
          EngineEnd.fromWire(
            e['reason'],
            e['message'],
            e['code'] as String?,
            _object(e['check']),
          ),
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
    _answered.clear();
    for (final c in _controls.values) {
      c.send = null;
    }
    _controls.clear();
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

  static Map<String, Object?>? _object(Object? json) {
    try {
      final v = json is String ? jsonDecode(json) : json;
      return v is Map ? v.cast<String, Object?>() : null;
    } catch (_) {
      return null;
    }
  }

  // ── the contract's JSON: shared with the Companion since 5.2 F8 ──────

  /// One peer's answer, or null when it isn't one.
  static SoulseekResponse? parseResponse(Object? json) =>
      parseSoulseekResponse(json);

  /// One download update, or null when it isn't one.
  static TransferUpdate? parseTransfer(Object? json) =>
      parseSoulseekTransfer(json);
}
