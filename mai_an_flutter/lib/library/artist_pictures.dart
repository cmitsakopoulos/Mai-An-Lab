import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../stations/credit_keys.dart';

/// Artist pictures, found online and kept on the phone (4.2.0).
///
/// [find] gives a picture URL for an artist ('' for none, null when the
/// service can't be reached); [download] fetches its bytes. Each artist is
/// looked up once: a picture is kept as a file, and "none" is remembered
/// for [missFor] so the phone doesn't ask again every time.
class ArtistPictures {
  ArtistPictures({
    required this.dir,
    required this.find,
    required this.download,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final Directory dir;
  final Future<String?> Function(String name) find;
  final Future<List<int>?> Function(Uri url) download;
  final DateTime Function() _clock;

  static const missFor = Duration(days: 30);

  /// Pictures above this are skipped (Deezer's 500 px ones are ~40 kB).
  static const maxBytes = 1 << 20; // the Mac art store limit

  File get _indexFile => File('${dir.path}/index.json');

  /// normName → [file name or null, when it was looked up (ms)].
  Map<String, List<Object?>>? _index;
  Future<void> _lock = Future<void>.value();
  Timer? _save;

  Map<String, List<Object?>> get _entries => _index ??= _load();

  Map<String, List<Object?>> _load() {
    try {
      final j = jsonDecode(_indexFile.readAsStringSync());
      if (j is! Map) return {};
      return {
        for (final e in j.entries)
          if (e.value is List && (e.value as List).length == 2)
            '${e.key}': List<Object?>.of(e.value as List),
      };
    } catch (_) {
      return {};
    }
  }

  /// The picture file already found for [name], without going online.
  String? known(String name) {
    final e = _entries[normName(name)];
    final f = e == null ? null : e[0];
    if (f is! String) return null;
    final file = File('${dir.path}/$f');
    return file.existsSync() ? file.path : null;
  }

  /// Whether [name] was looked up recently and has no picture.
  bool knownMissing(String name) {
    final e = _entries[normName(name)];
    if (e == null || e[0] != null) return false;
    final at = e[1] is int ? e[1] as int : 0;
    return _clock().millisecondsSinceEpoch - at < missFor.inMilliseconds;
  }

  /// The picture file for [name], looking it up online if needed. Null for
  /// no picture (or the service being unreachable: asked again next time).
  /// Lookups run one at a time.
  Future<String?> fileFor(String name) {
    final done = Completer<String?>();
    _lock = _lock.then((_) async {
      try {
        done.complete(await _fileFor(name));
      } catch (e, st) {
        done.completeError(e, st);
      }
    });
    return done.future;
  }

  Future<String?> _fileFor(String name) async {
    final k = normName(name);
    if (k.isEmpty) return null;
    final have = known(name);
    if (have != null) return have;
    if (knownMissing(name)) return null;
    final url = await find(name);
    if (url == null) return null; // offline: not remembered
    String? file;
    final u = url.isEmpty ? null : Uri.tryParse(url);
    if (u != null) {
      final bytes = await download(u);
      if (bytes == null) return null; // a failed fetch is tried again later
      if (bytes.isNotEmpty && bytes.length <= maxBytes) {
        dir.createSync(recursive: true);
        file =
            '${sha1.convert(utf8.encode(k)).toString().substring(0, 20)}.jpg';
        File('${dir.path}/$file').writeAsBytesSync(bytes, flush: true);
      }
    }
    _entries[k] = [file, _clock().millisecondsSinceEpoch];
    _scheduleSave();
    return file == null ? null : '${dir.path}/$file';
  }

  void _scheduleSave() {
    _save?.cancel();
    _save = Timer(const Duration(seconds: 2), flush);
  }

  void flush() {
    _save?.cancel();
    final m = _index;
    if (m == null) return;
    try {
      dir.createSync(recursive: true);
      _indexFile.writeAsStringSync(jsonEncode(m));
    } catch (_) {}
  }
}
