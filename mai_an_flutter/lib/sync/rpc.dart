import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'remote_confirms.dart';

/// Structured error returned in a `result` frame when an RPC call fails.
class RpcException implements Exception {
  const RpcException(this.code, this.message, {this.details});

  static const notFound = 'not_found';
  static const badArgs = 'bad_args';
  static const conflict = 'conflict';
  static const unavailable = 'unavailable';
  static const cancelled = 'cancelled';
  static const denied = 'denied';
  static const internal = 'internal';

  final String code;
  final String message;
  final Object? details;

  Map<String, Object?> toJson() => {
    'code': code,
    'message': message,
    'details': ?details,
  };

  @override
  String toString() => 'RpcException($code): $message';
}

/// Execution context handed to every RPC method handler.
class RpcContext {
  RpcContext._({
    required this.id,
    required this.method,
    required void Function(Object? data, {String? sub}) emit,
    required String Function(void Function() onCancel, {String? id}) subscribe,
    required void Function(String sub) endSubscription,
  }) : _emit = emit,
       _subscribe = subscribe,
       _endSubscription = endSubscription;

  /// The call id from the Mac's `call` frame.
  final String id;

  /// The method being invoked.
  final String method;

  final void Function(Object? data, {String? sub}) _emit;
  final String Function(void Function() onCancel, {String? id}) _subscribe;
  final void Function(String sub) _endSubscription;

  final _cancelled = Completer<void>();

  /// True once the Mac cancelled this call or the live link dropped.
  bool get cancelled => _cancelled.isCompleted;

  /// Completes when the call is cancelled or the link drops.
  Future<void> get onCancel => _cancelled.future;

  /// Stream an `event {sub, data}` frame to the Mac. Defaults to [id] as the
  /// subscription id so call-scoped streams work without extra wiring.
  void emit(Object? data, {String? sub}) {
    if (cancelled && sub == null) return;
    _emit(data, sub: sub ?? id);
  }

  /// Register a long-lived subscription that keeps emitting after this call's
  /// `result` returns, until the Mac sends `cancel {id}` or the link drops.
  String subscribe(void Function() onCancel, {String? id}) =>
      _subscribe(onCancel, id: id);

  /// Unregister a long-lived subscription that completed on its own.
  void endSubscription(String sub) => _endSubscription(sub);

  void _cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }
}

typedef RpcHandler =
    FutureOr<Object?> Function(Map<String, Object?> params, RpcContext ctx);

/// One versioned method advertised in the phone's `can` map.
class RpcMethod {
  const RpcMethod({
    required this.name,
    this.version = 1,
    required this.handler,
    this.mutates = false,
    this.summarize,
  });

  final String name;
  final int version;
  final RpcHandler handler;

  /// Whether calls to this method change phone state and belong in the
  /// phone-side [RemoteAuditLog].
  final bool mutates;

  /// Safe, secret-free summary of [params] for the audit log.
  final String Function(Map<String, Object?> params)? summarize;
}

/// Bounded audit log on the phone recording mutating actions performed by the
/// Mac over the live link. Never stores secret values — callers supply a safe
/// summary per method.
class RemoteAuditLog {
  RemoteAuditLog({
    this.file,
    this.maxEntries = 500,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now {
    _load();
  }

  final File? file;
  final int maxEntries;
  final DateTime Function() _now;
  final _entries = <Map<String, Object?>>[];
  int _fileLines = 0;

  int get length => _entries.length;

  void _load() {
    final f = file;
    if (f == null || !f.existsSync()) return;
    try {
      final lines = const LineSplitter().convert(f.readAsStringSync());
      _fileLines = lines.length;
      for (final line in lines) {
        if (line.trim().isEmpty) continue;
        try {
          final v = jsonDecode(line);
          if (v is Map<String, Object?>) _entries.add(v);
        } catch (_) {}
      }
      if (_entries.length > maxEntries) {
        _entries.removeRange(0, _entries.length - maxEntries);
      }
    } catch (_) {}
  }

  void record({
    required String method,
    required bool ok,
    String? summary,
    String? error,
    String? device,
  }) {
    final entry = <String, Object?>{
      'at': _now().millisecondsSinceEpoch,
      'm': method,
      'ok': ok,
      if (summary != null && summary.isNotEmpty) 'summary': _cap(summary, 240),
      if (error != null && error.isNotEmpty) 'err': _cap(error, 240),
      if (device != null && device.isNotEmpty) 'device': _cap(device, 80),
    };
    _entries.add(entry);
    if (_entries.length > maxEntries) {
      _entries.removeRange(0, _entries.length - maxEntries);
    }
    final f = file;
    if (f == null) return;
    try {
      f.parent.createSync(recursive: true);
      _fileLines++;
      if (_fileLines > (maxEntries * 5) ~/ 4) {
        final buf = StringBuffer();
        for (final e in _entries) {
          buf.writeln(jsonEncode(e));
        }
        f.writeAsStringSync(buf.toString(), flush: false);
        _fileLines = _entries.length;
      } else {
        f.writeAsStringSync(
          '${jsonEncode(entry)}\n',
          mode: FileMode.append,
          flush: false,
        );
      }
    } catch (_) {}
  }

  /// Most recent entries, newest first.
  List<Map<String, Object?>> recent({int limit = 100}) {
    final n = limit.clamp(1, maxEntries);
    final start = (_entries.length - n).clamp(0, _entries.length);
    return _entries.sublist(start).reversed.toList();
  }

  static String _cap(String s, int max) =>
      s.length <= max ? s : s.substring(0, max);
}

class _InFlight {
  _InFlight(this.ctx, this.send);
  final RpcContext ctx;
  final void Function(Map<String, Object?>) send;
  bool replied = false;
}

/// Phone-side RPC method registry over the live WebSocket (link protocol 2).
///
/// Handles:
/// - `call {id, m, p}` → `result {id, ok, data | err}`
/// - `cancel {id}` → cancels an in-flight call or long-lived subscription
/// - `event {sub, data}` → emitted from handlers via [RpcContext.emit]
class RpcRegistry {
  RpcRegistry({
    RemoteAuditLog? audit,
    this.onMethodsChanged,
    this.maxInFlight = 64,
  }) : audit = audit ?? RemoteAuditLog() {
    registerCore();
  }

  RemoteAuditLog audit;

  /// Fired whenever methods are added or removed so the live link can push an
  /// updated `can` frame.
  void Function(Map<String, int> can)? onMethodsChanged;

  final int maxInFlight;

  final _methods = <String, RpcMethod>{};
  final _inFlight = <String, _InFlight>{};
  final _subs = <String, void Function()>{};
  int _subSeq = 0;

  /// Versioned method map advertised in `hello.can` and `can.methods`.
  Map<String, int> get can {
    final keys = _methods.keys.toList()..sort();
    return {for (final k in keys) k: _methods[k]!.version};
  }

  int get inFlightCount => _inFlight.length;
  int get subscriptionCount => _subs.length;

  void registerCore() {
    register(
      RpcMethod(
        name: 'rpc.methods',
        version: 1,
        handler: (_, _) => {'methods': can},
      ),
      notify: false,
    );
    register(
      RpcMethod(
        name: 'audit.list',
        version: 1,
        handler: (p, _) {
          final raw = p['limit'];
          final limit = raw is num ? raw.toInt() : 100;
          return {'entries': audit.recent(limit: limit)};
        },
      ),
      notify: false,
    );
    register(
      RpcMethod(
        name: 'ui.confirms',
        version: 1,
        handler: (_, _) => {'confirms': kRemoteConfirms},
      ),
      notify: false,
    );
  }

  void register(RpcMethod method, {bool notify = true}) {
    final prev = _methods[method.name];
    _methods[method.name] = method;
    if (notify && (prev == null || prev.version != method.version)) {
      onMethodsChanged?.call(can);
    }
  }

  void registerAll(Iterable<RpcMethod> methods) {
    var changed = false;
    for (final m in methods) {
      final prev = _methods[m.name];
      _methods[m.name] = m;
      if (prev == null || prev.version != m.version) changed = true;
    }
    if (changed) onMethodsChanged?.call(can);
  }

  void unregister(String name, {bool notify = true}) {
    if (_methods.remove(name) != null && notify) {
      onMethodsChanged?.call(can);
    }
  }

  void unregisterAll(Iterable<String> names) {
    var changed = false;
    for (final n in names) {
      if (_methods.remove(n) != null) changed = true;
    }
    if (changed) onMethodsChanged?.call(can);
  }

  /// Dispatch an incoming `call` frame and send its `result` through [send].
  void handleCall(
    Map<String, Object?> frame,
    void Function(Map<String, Object?>) send, {
    String? device,
  }) {
    final id = frame['id'];
    if (id is! String || id.isEmpty || id.length > 64) return;
    final name = frame['m'];
    if (name is! String || name.isEmpty) {
      _sendErr(send, id, RpcException.badArgs, 'Missing method name');
      return;
    }
    final method = _methods[name];
    if (method == null) {
      _sendErr(send, id, RpcException.notFound, 'Unknown method $name');
      return;
    }
    final rawParams = frame['p'];
    if (rawParams != null && rawParams is! Map) {
      _sendErr(send, id, RpcException.badArgs, 'Parameters must be an object');
      return;
    }
    final params = rawParams == null
        ? const <String, Object?>{}
        : {
            for (final e in (rawParams as Map).entries)
              '${e.key}': e.value,
          };
    if (_inFlight.containsKey(id)) {
      _sendErr(send, id, RpcException.badArgs, 'Duplicate call id $id');
      return;
    }
    if (_inFlight.length >= maxInFlight) {
      _sendErr(send, id, RpcException.unavailable, 'Too many calls in flight');
      return;
    }

    final ctx = RpcContext._(
      id: id,
      method: name,
      emit: (data, {String? sub}) {
        final targetSub = sub ?? id;
        if (targetSub == id) {
          final active = _inFlight[id];
          if (active == null || active.replied) return;
        } else if (!_subs.containsKey(targetSub)) {
          return;
        }
        send({'t': 'event', 'sub': targetSub, 'data': data});
      },
      subscribe: (onCancel, {String? id}) {
        final subId = (id != null && id.isNotEmpty && !_subs.containsKey(id))
            ? id
            : 's${++_subSeq}';
        _subs[subId] = onCancel;
        return subId;
      },
      endSubscription: (sub) {
        _subs.remove(sub);
      },
    );
    final flight = _InFlight(ctx, send);
    _inFlight[id] = flight;

    Future<void>(() async {
      try {
        final data = await method.handler(params, ctx);
        if (_finish(id, flight)) {
          send({
            't': 'result',
            'id': id,
            'ok': true,
            'data': ?data,
          });
          if (method.mutates) {
            audit.record(
              method: name,
              ok: true,
              summary: _safeSummary(method, params),
              device: device,
            );
          }
        }
      } on RpcException catch (e) {
        if (_finish(id, flight)) {
          _sendErr(send, id, e.code, e.message, details: e.details);
          if (method.mutates) {
            audit.record(
              method: name,
              ok: false,
              summary: _safeSummary(method, params),
              error: e.message,
              device: device,
            );
          }
        }
      } catch (e) {
        if (_finish(id, flight)) {
          _sendErr(send, id, RpcException.internal, '$e');
          if (method.mutates) {
            audit.record(
              method: name,
              ok: false,
              summary: _safeSummary(method, params),
              error: '$e',
              device: device,
            );
          }
        }
      }
    });
  }

  /// Handle an incoming `cancel {id}` frame from the Mac.
  void handleCancel(
    Map<String, Object?> frame,
    void Function(Map<String, Object?>) send,
  ) {
    final id = frame['id'];
    if (id is! String || id.isEmpty) return;

    final flight = _inFlight.remove(id);
    if (flight != null) {
      flight.ctx._cancel();
      if (!flight.replied) {
        flight.replied = true;
        _sendErr(send, id, RpcException.cancelled, 'Cancelled');
      }
    }

    final subCancel = _subs.remove(id);
    if (subCancel != null) {
      try {
        subCancel();
      } catch (_) {}
    }
  }

  /// Cancel every in-flight call and subscription (called when the live link
  /// drops or stops).
  void cancelAll() {
    final flights = _inFlight.values.toList();
    _inFlight.clear();
    for (final f in flights) {
      f.replied = true;
      f.ctx._cancel();
    }
    final subs = _subs.values.toList();
    _subs.clear();
    for (final s in subs) {
      try {
        s();
      } catch (_) {}
    }
  }

  bool _finish(String id, _InFlight flight) {
    if (flight.replied) return false;
    flight.replied = true;
    if (identical(_inFlight[id], flight)) _inFlight.remove(id);
    return true;
  }

  static void _sendErr(
    void Function(Map<String, Object?>) send,
    String id,
    String code,
    String message, {
    Object? details,
  }) {
    send({
      't': 'result',
      'id': id,
      'ok': false,
      'err': {
        'code': code,
        'message': message,
        'details': ?details,
      },
    });
  }

  static String? _safeSummary(RpcMethod m, Map<String, Object?> p) {
    try {
      return m.summarize?.call(p);
    } catch (_) {
      return null;
    }
  }
}
