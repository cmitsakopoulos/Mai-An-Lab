import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:isolate';
import 'iphone_file_destination.dart';
import 'soulseek_models.dart';

import 'package:ffi/ffi.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'soulseek_engine.dart';
import 'soulseek_native_engine.dart';
import 'soulseek_session.dart'
    show DirectRouteException, directVerifiedVpnNetwork;

/// The protocol engine runs inside Runner. Each Dart isolate opens the same
/// embedded dylib. Handles isolate callbacks and cancellation between logins.
class IPhoneDirectWire implements EngineWire {
  IPhoneDirectWire({required this.music}) : fixture = null, fixtureDns = null;

  IPhoneDirectWire.simulatorFixture({
    required this.music,
    required this.fixture,
    this.fixtureDns,
  });

  /// Simulator only: a loopback resolver and the name it answers, so the
  /// verified-VPN mode runs its bound DNS query against the fixture.
  final ({String name, int port})? fixtureDns;

  static bool get available {
    try {
      return _library.providesSymbol('maian_direct_open');
    } on ArgumentError {
      return false;
    }
  }

  final Future<String> Function() music;
  final ({String host, int port})? fixture;
  final _events = StreamController<Map<String, Object?>>.broadcast();
  Timer? _timer;
  int _handle = 0;
  final _starting = <int, int>{};

  @override
  Stream<Map<String, Object?>> get events => _events.stream;

  @override
  Future<Object?> call(String method, [Map<String, Object?>? args]) async {
    switch (method) {
      case 'soulseekEngineStageDownloads':
        return _runNative(_handle, {
          'command': 'stageDownloads',
          'files': args!['files'],
        });
      case 'soulseekEngineQueueAdd':
        return _runNative(_handle, {
          'command': 'queueAdd',
          'files': args!['files'],
        });
      case 'soulseekEngineQueueExecution':
        // One continued-processing request per explicitly started album run.
        // iOS only admits it while the app is in the foreground.
        const execution = MethodChannel('mai_an/direct_downloads');
        return await execution.invokeMethod<bool>('start', {
              'handle': _handle,
              'id': 0,
              'size': args?['size'] ?? 1,
              'queue': true,
            }) ==
            true;
      case 'soulseekEngineVerifyRoute':
        return _runNative(0, {'command': 'verifyRoute'});
      case 'soulseekEngineQueueClearFinished' when args?['username'] == null:
        return _runNative(_handle, {
          'command': 'setup',
          'method': 'queueClearFinished',
          'args': jsonEncode(args),
        });
      case 'soulseekEngineQueueClearFinished':
      case 'soulseekEngineInspectQueue':
        return _runNative(0, {
          'command': method == 'soulseekEngineInspectQueue'
              ? 'inspectQueue'
              : 'clearSavedQueue',
          'username': args!['username'],
          if (args.containsKey('targets')) 'targets': args['targets'],
          if (fixture case final endpoint?) 'fixtureHost': endpoint.host,
          'music': await music(),
          ...await _roots(),
        });
      case 'soulseekEngineBind':
        _handle = _library.lookupFunction<Int32 Function(), int Function()>(
          'maian_direct_open',
        )();
        return {'apiVersion': 2};
      case 'soulseekEngineDisconnect':
      case 'soulseekEngineUnbind':
        _timer?.cancel();
        _starting.clear();
        if (_handle != 0) {
          final id = _handle;
          _handle = 0;
          await _close(id);
        }
        return null;
      case 'soulseekEngineConnect':
        final id = _handle;
        final request = <String, Object?>{
          ...?args,
          'command': 'connect',
          if (fixture case final endpoint?) ...{
            'fixtureHost': endpoint.host,
            'fixturePort': endpoint.port,
          },
          if (fixtureDns case final dns?) ...{
            'fixtureName': dns.name,
            'fixtureDnsPort': dns.port,
          },
          'routePolicy': args?['networkId'] == directVerifiedVpnNetwork
              ? 'continueOverVpn'
              : 'disconnect',
          'music': await music(),
          ...await _roots(),
        };
        await _runNative(id, request);
        if (_handle != id) {
          throw SoulseekEngineException('Session ended during login.');
        }
        _timer = Timer.periodic(const Duration(milliseconds: 60), (_) {
          try {
            final batch = _invoke(id, {'command': 'poll'}) as List;
            for (final event in batch.cast<Map<String, Object?>>()) {
              _events.add(event.cast<String, Object?>());
            }
          } catch (_) {
            _timer?.cancel();
            _events.add({
              'kind': 'ended',
              'reason': 'died',
              'message': 'The iPhone engine stopped responding.',
            });
          }
        });
        return null;
      default:
        final command = switch (method) {
          'soulseekEngineCall' => 'setup',
          'soulseekEngineSearch' => 'search',
          'soulseekEngineDownload' => 'download',
          'soulseekEngineCancelSearch' ||
          'soulseekEngineCancelDownload' => 'cancel',
          _ => throw SoulseekEngineException(
            'Unsupported iPhone engine operation.',
          ),
        };
        final handle = _handle;
        if (command == 'cancel') _starting.remove(args?['id']);
        if (command == 'download') {
          final id = args!['id'] as int;
          _starting[id] = handle;
          try {
            final file = SoulseekFile(
              filename: args['filename'] as String,
              size: args['size'] as int,
            );
            if (handle != _handle || _starting[id] != handle) return null;
            final result = _invoke(handle, {
              ...args,
              'command': command,
              'musicFile': indexesSoulseekFile(file),
            });
            const execution = MethodChannel('mai_an/direct_downloads');
            final submitted = await execution.invokeMethod<bool>('start', {
              'handle': handle,
              'id': id,
              'size': file.size,
            });
            if (submitted != true && handle == _handle) {
              _invoke(handle, {'command': 'limited', 'id': id});
            }
            return result;
          } finally {
            if (_starting[id] == handle) _starting.remove(id);
          }
        }
        final request = {...?args, 'command': command};
        return command == 'setup'
            ? _runNative(handle, request)
            : _invoke(handle, request);
    }
  }
}

Future<Map<String, String>> _roots() async => {
  'queueRoot':
      '${(await getApplicationSupportDirectory()).path}/Soulseek Queue',
  'downloadsRoot':
      '${(await getApplicationDocumentsDirectory()).path}/Downloads',
};

final _library = DynamicLibrary.open('MaianDirect.framework/MaianDirect');
final _command = _library
    .lookupFunction<
      Pointer<Utf8> Function(Int32, Pointer<Utf8>),
      Pointer<Utf8> Function(int, Pointer<Utf8>)
    >('maian_direct_command');
final _free = _library
    .lookupFunction<Void Function(Pointer<Utf8>), void Function(Pointer<Utf8>)>(
      'maian_direct_free',
    );

Future<Object?> _close(int handle) =>
    Isolate.run(() => _invoke(handle, {'command': 'close'}));

Future<Object?> _runNative(int handle, Map<String, Object?> args) =>
    Isolate.run(() => _invoke(handle, args));

Object? _invoke(int handle, Map<String, Object?> args) {
  final input = jsonEncode(args).toNativeUtf8();
  try {
    final output = _command(handle, input);
    try {
      final result = jsonDecode(output.toDartString());
      if (result is Map && result['error'] is String) {
        throw result['code'] == 'vpn'
            ? DirectRouteException(result['error'] as String)
            : SoulseekEngineException(result['error'] as String);
      }
      return result;
    } finally {
      _free(output);
    }
  } finally {
    malloc.free(input);
  }
}
