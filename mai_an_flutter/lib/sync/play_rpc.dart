import 'dart:async';
import 'dart:io';

import 'link_cost.dart';
import 'rpc.dart';

/// Sends [file] (or why it can't: [error]) to the Mac under [token].
typedef PlayUpload =
    Future<void> Function(String token, {File? file, String? error});

/// Play anywhere (Library 4.0 step 2.9b): the Mac plays a song only the
/// phone holds by asking for its file.
///
/// - `play.send {path, token, confirmed?}`: the phone sends the file to the
///   Mac's `POST /api/v1/play/upload?token=` and answers at once
///   `{started, bytes}`; a failure on the way is sent there too
///   (`&error=`). Only library tracks are sent.
/// - On a costly link (relay, mobile data) the "Heavy jobs away from home"
///   setting applies as to every heavy job: unless it says Always, the
///   answer is `{needsConfirm, title, message, confirm, cancel}` and the
///   Mac asks before calling again with `confirmed: true`.
class RemotePlayService {
  RemotePlayService({
    required this.hasTrack,
    required this.upload,
    required this.cost,
  });

  final Future<bool> Function(String path) hasTrack;

  /// The way to the Mac now, or null when it isn't connected.
  final PlayUpload? Function() upload;

  /// The link's cost now and what the setting says about it.
  final Future<(LinkCost?, HeavyVerdict)> Function() cost;

  void registerRpc(RpcRegistry rpc) {
    rpc.register(
      RpcMethod(
        name: 'play.send',
        summarize: (p) => 'confirmed=${p['confirmed'] == true}',
        handler: (p, _) => send(p),
      ),
    );
  }

  Future<Map<String, Object?>> send(Map<String, Object?> p) async {
    final path = p['path'], token = p['token'];
    if (path is! String || path.isEmpty || token is! String || token.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'path and token');
    }
    final up = upload();
    if (up == null) {
      throw const RpcException(
        RpcException.unavailable,
        'The phone isn\'t connected to the computer',
      );
    }
    if (!await hasTrack(path)) {
      throw const RpcException(
        RpcException.notFound,
        'That song isn\'t in the phone\'s library',
      );
    }
    final f = File(path);
    if (!f.existsSync()) {
      throw const RpcException(
        RpcException.notFound,
        'The file is missing on the phone',
      );
    }
    final bytes = f.lengthSync();
    if (p['confirmed'] != true) {
      final (c, verdict) = await cost();
      if (c != null && verdict != HeavyVerdict.go) {
        return {
          'started': false,
          'needsConfirm': true,
          'title': 'Stream from the phone?',
          'message': c.notice(bytes),
          'confirm': 'Stream',
          'cancel': 'Not now',
        };
      }
    }
    unawaited(() async {
      try {
        await up(token, file: f);
      } catch (e) {
        try {
          await up(token, error: '$e');
        } catch (_) {
          // The Mac gives up on its own after a while.
        }
      }
    }());
    return {'started': true, 'bytes': bytes};
  }
}
