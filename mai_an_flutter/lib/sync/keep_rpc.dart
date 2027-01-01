import 'package:mai_an_core/catalogue.dart' show FormatProfile, KeepRule;

import 'drive_here.dart';
import 'rpc.dart';
import 'sync_manager.dart';

/// What is kept on this phone, asked for at the computer (5.3):
/// `keep.playlist`, a playlist's songs; and `keep.drive`, the phone as a
/// drive, with the words of [DriveHere.ask] (`{}` reads).
void registerKeepRpc(
  RpcRegistry rpc,
  CompanionSyncManager sync,
  DriveHere drive,
) => rpc.registerAll([
  RpcMethod(
    name: 'keep.drive',
    version: 1,
    mutates: true,
    summarize: (p) => '${p['do'] ?? 'read'}',
    handler: (p, _) async {
      try {
        return await drive.ask(p);
      } on StateError catch (e) {
        throw RpcException(RpcException.unavailable, e.message);
      } on ArgumentError catch (e) {
        throw RpcException(RpcException.badArgs, '${e.message}');
      }
    },
  ),
  RpcMethod(
    name: 'keep.playlist',
    version: 1,
    mutates: true,
    summarize: (p) => p['what'] != null
        ? 'copy once${p['check'] == true ? ', check' : ''}'
        : p['uid'] != null
        ? 'keep=${p['on']}'
        : 'read',
    handler: (p, _) => keepPlaylistRpc(sync, p),
  ),
]);

/// `{}` reads, `{uid, on}` keeps a playlist here or no longer, and
/// `{what: 'list:<uid>', format, check}` brings its songs once.
Future<Map<String, Object?>> keepPlaylistRpc(
  CompanionSyncManager sync,
  Map<String, Object?> p,
) async {
  final keep = sync.keepHere;
  final known = {for (final l in await sync.keepablePlaylists()) l.uid};
  String list(Object? uid) => known.contains(uid)
      ? uid! as String
      : throw const RpcException(
          RpcException.notFound,
          'This phone doesn’t have that playlist yet',
        );

  if (p['what'] case final String what when what.startsWith('list:')) {
    final format = FormatProfile.tryParse(p['format']);
    if (format == null) {
      throw const RpcException(RpcException.badArgs, 'Pick a quality');
    }
    final rule = KeepRule(playlists: {list(what.substring(5))}, format: format);
    if (p['check'] != true) return {'songs': await sync.copyOnce(rule)};
    final look = await sync.lookAt(rule);
    if (look == null) {
      throw const RpcException(
        RpcException.unavailable,
        'The library isn’t open yet',
      );
    }
    return {
      'songs': look.coming,
      'have': look.songs - look.coming,
      'bytes': look.comes[format.wire] ?? 0,
    };
  }
  if (p['uid'] case final Object uid) {
    final l = list(uid), now = {...keep.rule.playlists};
    await sync.keepPlaylists(
      p['on'] == true ? {...now, l} : ({...now}..remove(l)),
    );
  }
  return {
    'rule': keep.rule.toJson(),
    'format_label': keep.format.shortLabel,
    'formats': [
      for (final f in FormatProfile.keepable(iphone: sync.iphone)) f.wire,
    ],
  };
}
