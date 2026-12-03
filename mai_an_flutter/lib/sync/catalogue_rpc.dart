import '../data/library_repository.dart';
import 'rpc.dart';

/// The phone's review list for the Mac (Library 4.0 step 2.8): matches the
/// phone's scan wasn't sure of, and tags a file says differently from its
/// song.
///
/// - `catalogue.inbox` → `{reviews, proposals}`. Each proposal names the
///   phone file to change (`phone_path`) and the tag editor's field
///   (`phone_field`): accepting a field the editor sets goes through
///   `meta.apply`, so the phone's library rows and the file change together.
/// - `catalogue.review {id, same}`: same song (merge) or not.
/// - `catalogue.settle {ids, accept}`: accept (fields the editor can't set:
///   composer, ISRC, lyrics) or keep the song's value (the file is rewritten
///   from the song).
///
/// [afterChange] runs after a settle: a quiet scan, whose projection pass
/// rewrites the files that are now behind their songs.
class RemoteCatalogueService {
  RemoteCatalogueService({required this.repository, this.afterChange});

  final LibraryRepository? Function() repository;
  final void Function()? afterChange;

  static const maxIds = 200;

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(name: 'catalogue.inbox', handler: (_, _) => inbox()),
      RpcMethod(
        name: 'catalogue.review',
        mutates: true,
        summarize: (p) => 'id=${p['id']} same=${p['same']}',
        handler: (p, _) => review(p),
      ),
      RpcMethod(
        name: 'catalogue.settle',
        mutates: true,
        summarize: (p) =>
            'n=${p['ids'] is List ? (p['ids']! as List).length : 0} '
            'accept=${p['accept']}',
        handler: (p, _) => settle(p),
      ),
    ]);
  }

  LibraryRepository _repo({bool write = false}) {
    final r = repository();
    if (r == null || (write && !r.writable)) {
      throw const RpcException(
        RpcException.unavailable,
        'The library isn\'t open on the phone',
      );
    }
    return r;
  }

  Future<Map<String, Object?>> inbox() => _repo().catalogueInbox();

  Future<Map<String, Object?>> review(Map<String, Object?> p) async {
    final id = p['id'], same = p['same'];
    if (id is! int || same is! bool) {
      throw const RpcException(RpcException.badArgs, 'Missing id or same');
    }
    final ok = await _repo(write: true).catalogueReview(id, same: same);
    if (!ok) {
      throw const RpcException(
        RpcException.notFound,
        'Already settled, or the file is gone',
      );
    }
    afterChange?.call();
    return {'ok': true};
  }

  Future<Map<String, Object?>> settle(Map<String, Object?> p) async {
    final ids = p['ids'], accept = p['accept'];
    if (ids is! List ||
        ids.isEmpty ||
        ids.length > maxIds ||
        ids.any((i) => i is! int) ||
        accept is! bool) {
      throw const RpcException(RpcException.badArgs, 'Missing ids or accept');
    }
    final n = await _repo(
      write: true,
    ).catalogueSettle(ids.cast<int>(), accept: accept);
    if (n > 0) afterChange?.call();
    return {'settled': n};
  }
}
