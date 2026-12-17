import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:mai_an_core/download_workflow.dart';
import 'package:mai_an_core/formats.dart';

import '../sync/link_protocol.dart';
import 'file_names.dart';

export 'package:mai_an_core/download_workflow.dart'
    show DownloadProgress, JobCancelled, isCompanionUrl;

/// streamrip_api.py `download`, the `companion` branch: one track the Mac
/// queued for this phone, streamed into the download folder.

/// An error the download dock shows as `str(exc)`; [pyType] is the Python
/// exception class Flet raises for the same case.
class DownloadError implements Exception {
  const DownloadError(this.pyType, this.message);
  final String pyType;
  final String message;
  @override
  String toString() => message;
}

const _connectTimeout = Duration(seconds: 10);

/// No total cap: a lossless album track over slow Wi-Fi, after a server-side
/// transcode, legitimately takes minutes. A stalled read is what fails.
const _readStall = Duration(seconds: 120);

/// `urllib.parse.parse_qs(query).get(key, [fallback])[0]`: blank values are
/// dropped, `+` is a space.
String _queryFirst(String url, String key, String fallback) {
  final q = url.indexOf('?');
  if (q < 0) return fallback;
  var query = url.substring(q + 1);
  final hash = query.indexOf('#');
  if (hash >= 0) query = query.substring(0, hash);
  for (final pair in query.split('&')) {
    final eq = pair.indexOf('=');
    if (eq < 0) continue;
    final value = pair.substring(eq + 1);
    if (value.isEmpty) continue;
    if (_unquotePlus(pair.substring(0, eq)) == key) return _unquotePlus(value);
  }
  return fallback;
}

String _unquotePlus(String s) {
  try {
    return Uri.decodeQueryComponent(s);
  } on ArgumentError {
    return s.replaceAll('+', ' ');
  }
}

/// The file name a transfer is saved under (before the no-overwrite suffix):
/// the Mac's file name, with `.m4a` when the Mac transcodes to AAC.
String companionFileName(String url) {
  final remote = _queryFirst(url, 'path', 'track.audio');
  final parts = pyPathParts(remote);
  final ext =
      FormatProfile.tryParse(_queryFirst(url, 'quality', ''))?.extension ??
      (parts.suffix.isEmpty ? 'flac' : parts.suffix.substring(1));
  return cleanFilename('${parts.stem}.$ext');
}

String _receivedName(HttpHeaders headers, String fallback) {
  final said =
      headers.value('x-file-name') ??
      RegExp(
        r"filename\*=UTF-8''([^;]+)",
        caseSensitive: false,
      ).firstMatch(headers.value('content-disposition') ?? '')?.group(1);
  if (said != null) {
    try {
      final name = Uri.decodeComponent(said);
      if (name.isNotEmpty &&
          !RegExp(r'[/\\\x00-\x1f]').hasMatch(name) &&
          pyPathParts(name).suffix.isNotEmpty) {
        return cleanFilename(name);
      }
    } on ArgumentError {
      // An older host may omit or misencode the name.
    }
  }
  final extension = switch (headers.contentType?.mimeType) {
    'audio/flac' || 'audio/x-flac' => 'flac',
    'audio/mp4' || 'audio/x-m4a' => 'm4a',
    'audio/mpeg' => 'mp3',
    'audio/wav' || 'audio/x-wav' => 'wav',
    _ => null,
  };
  return extension == null
      ? fallback
      : '${pyPathParts(fallback).stem}.$extension';
}

/// Download [url] into [downloadDir]. Returns the saved file's path (one,
/// as Python's list). [isCancelled] is polled between chunks. [onSaved]
/// runs once the file is in place (Android: the media scan).
Future<List<String>> companionDownload(
  String url,
  String downloadDir, {
  DownloadProgress? progress,
  bool Function()? isCancelled,
  bool Function(String dir)? isAppPrivate,
  Future<void> Function(String path)? onBeforeSave,
  Future<void> Function(String path)? onSaved,
  HttpClient Function()? httpClient,
}) async {
  if (isAppPrivate?.call(downloadDir) ?? false) {
    // Last line of defence: a file saved in the sandbox can't be reached
    // by any files app on modern Android.
    throw DownloadError(
      'PermissionError',
      'Refusing to download into app-private storage: $downloadDir',
    );
  }
  await Directory(downloadDir).create(recursive: true);
  if (!isCompanionUrl(url)) {
    throw DownloadError(
      'Exception',
      'Could not parse Qobuz, Deezer, or Companion URL: $url',
    );
  }

  final filename = companionFileName(url);
  late String destPath;
  progress?.call('Transferring', 0, 'Receiving $filename from the computer...');

  final dir = _withSlash(downloadDir);
  _prunePieces(dir);
  final http = (httpClient ?? HttpClient.new)()
    ..connectionTimeout = _connectTimeout;
  // Streamed to a hidden piece file and renamed only once complete and
  // size-checked: a dropped link used to leave a truncated file under the
  // real name, which the scanner then imported. The piece is named after
  // the Mac's tag for the file and kept when the link drops, so the next
  // try asks only for the rest (A5).
  final stem = '.$filename.${_pieceKey(url)}';
  var piece = _findPiece(dir, stem);
  // A piece survives a failed try unless there is a reason to drop it.
  var keep = true;
  try {
    final req = await http.getUrl(Uri.parse(url));
    // The Mac turns away a phone that doesn't say which link it speaks.
    req.headers.set('X-Link-Protocol', '$kLinkProtocol');
    final have = piece == null ? 0 : await File(piece.path).length();
    if (piece != null && have > 0) {
      req.headers
        ..set(HttpHeaders.rangeHeader, 'bytes=$have-')
        ..set(HttpHeaders.ifRangeHeader, '"${piece.tag}"');
    }
    final resp = await req.close().timeout(_readStall);
    if (resp.statusCode == 401) {
      await resp.drain<void>().catchError((_) {});
      throw const DownloadError(
        'PermissionError',
        'The computer rejected the transfer (not paired)',
      );
    }
    if (resp.statusCode == 404) {
      await resp.drain<void>().catchError((_) {});
      throw const DownloadError(
        'FileNotFoundError',
        'Track is no longer queued on the computer',
      );
    }
    if (resp.statusCode == 416) {
      // The piece is no use (the whole file, or longer than it now is):
      // the retry fetches it whole.
      await resp.drain<void>().catchError((_) {});
      throw const DownloadError('OSError', 'Transfer restarted');
    }
    if (resp.statusCode >= 400) {
      await resp.drain<void>().catchError((_) {});
      // aiohttp's ClientResponseError.
      throw DownloadError(
        'ClientResponseError',
        "${resp.statusCode}, message='${resp.reasonPhrase}', url='$url'",
      );
    }
    destPath = normalizeNfc('$dir${_receivedName(resp.headers, filename)}');
    var downloaded = 0;
    int totalBytes;
    final resumed = resp.statusCode == 206;
    if (resumed) {
      final cr = _contentRange(resp.headers.value('content-range'));
      if (cr == null ||
          cr.first != have ||
          piece == null ||
          _safeTag(resp.headers.value('etag')) != piece.tag) {
        await resp.drain<void>().catchError((_) {});
        throw const DownloadError('OSError', 'Transfer restarted');
      }
      downloaded = have;
      totalBytes = cr.total;
    } else {
      totalBytes = resp.contentLength > 0 ? resp.contentLength : 0;
      // Whole file: whatever piece we had is of something else.
      if (piece != null) await _delete(piece.path);
      final tag = _safeTag(resp.headers.value('etag'));
      piece = (path: '$dir$stem.${tag ?? 'whole'}.part', tag: tag ?? '');
    }
    // Only a tagged piece can be picked up again: without the tag the next
    // try couldn't tell whether the Mac still has the same file.
    keep = piece.tag.isNotEmpty;
    final sink = File(
      piece.path,
    ).openWrite(mode: resumed ? FileMode.append : FileMode.write);
    try {
      await for (final chunk in resp.timeout(_readStall)) {
        if (isCancelled?.call() ?? false) {
          keep = false;
          throw const JobCancelled();
        }
        sink.add(chunk);
        downloaded += chunk.length;
        if (progress != null) {
          final pct = totalBytes > 0 ? downloaded * 100 ~/ totalBytes : 50;
          progress(
            'Transferring',
            pct < 99 ? pct : 99,
            '${_mb(downloaded)}/${_mb(totalBytes)} MB'
                '${resumed ? ' (resumed)' : ''}',
          );
        }
      }
    } finally {
      await sink.close();
    }
    if (totalBytes > 0 && downloaded > totalBytes) keep = false;
    if (totalBytes > 0 && downloaded != totalBytes) {
      throw DownloadError(
        'OSError',
        'Transfer incomplete ($downloaded of $totalBytes bytes)',
      );
    }
    if (downloaded == 0) {
      keep = false;
      throw const DownloadError('OSError', 'The computer sent an empty file');
    }
    final input = File(piece.path);
    final dot = _extIndex(destPath);
    final base = destPath.substring(0, dot), ext = destPath.substring(dot);
    Digest? digest;
    for (
      var n = 2;
      FileSystemEntity.typeSync(destPath, followLinks: false) !=
          FileSystemEntityType.notFound;
      n++
    ) {
      final existing = File(destPath);
      if (!FileSystemEntity.isLinkSync(destPath) &&
          existing.existsSync() &&
          existing.lengthSync() == downloaded) {
        digest ??= await sha256.bind(input.openRead()).first;
        if (digest == await sha256.bind(existing.openRead()).first) {
          await _delete(input.path);
          piece = null;
          progress?.call('Finished', 100, 'Already on this device.');
          return [destPath];
        }
      }
      destPath = '$base ($n)$ext';
    }
    if (onBeforeSave != null) await onBeforeSave(destPath);
    input.renameSync(destPath);
    piece = null;
  } catch (e) {
    // A refusal (not paired, no longer queued) or a bad file isn't worth
    // keeping; a dropped link is.
    if (e is DownloadError && e.pyType != 'OSError') keep = false;
    if (e is DownloadError && e.message == 'Transfer restarted') keep = false;
    rethrow;
  } finally {
    http.close(force: true);
    if (piece != null && !keep) await _delete(piece.path);
  }

  if (onSaved != null) {
    try {
      await onSaved(destPath);
    } catch (_) {}
  }
  progress?.call('Finished', 100, 'Transfer complete.');
  return [destPath];
}

String _withSlash(String dir) => dir.endsWith('/') ? dir : '$dir/';

typedef _Piece = ({String path, String tag});

/// The Mac's ETag, made safe for a file name (it is `"size-mtime"` or
/// `"sha256"`), or null when it has none (an older Mac: no resume).
String? _safeTag(String? etag) {
  if (etag == null) return null;
  final t = etag.trim().replaceAll('"', '');
  return RegExp(r'^[A-Za-z0-9-]{1,80}$').hasMatch(t) ? t : null;
}

/// Which track a piece belongs to: the Mac's path and the quality, so two
/// "01. Intro.flac" from different albums never share one. FNV-1a, so it
/// stays the same across runs.
String _pieceKey(String url) {
  var h = 0x811c9dc5;
  final key =
      '${_queryFirst(url, 'path', '')}\u0000'
      '${_queryFirst(url, 'quality', '')}';
  for (final b in utf8.encode(key)) {
    h = ((h ^ b) * 0x01000193) & 0xffffffff;
  }
  return h.toRadixString(16).padLeft(8, '0');
}

/// A piece kept from an earlier try of the track whose pieces start with
/// [stem], if any.
_Piece? _findPiece(String dir, String stem) {
  final prefix = '$stem.';
  try {
    for (final e in Directory(dir).listSync(followLinks: false)) {
      if (e is! File) continue;
      final name = e.path.substring(e.path.lastIndexOf('/') + 1);
      if (!name.startsWith(prefix) || !name.endsWith('.part')) continue;
      final tag = _safeTag(
        name.substring(prefix.length, name.length - '.part'.length),
      );
      if (tag != null && tag != 'whole') return (path: e.path, tag: tag);
    }
  } on FileSystemException {
    // No piece, then.
  }
  return null;
}

/// Pieces nobody came back for within a week: the Mac dropped the track,
/// or the phone stopped asking.
void _prunePieces(String dir) {
  final old = DateTime.now().subtract(const Duration(days: 7));
  try {
    for (final e in Directory(dir).listSync(followLinks: false)) {
      if (e is! File) continue;
      final name = e.path.substring(e.path.lastIndexOf('/') + 1);
      if (!name.startsWith('.') || !name.endsWith('.part')) continue;
      if (e.statSync().modified.isBefore(old)) e.deleteSync();
    }
  } on FileSystemException {
    // Best effort.
  }
}

Future<void> _delete(String path) async {
  try {
    final f = File(path);
    if (await f.exists()) await f.delete();
  } on FileSystemException {
    // Python ignores it too.
  }
}

/// `Content-Range: bytes first-last/total`.
({int first, int total})? _contentRange(String? v) {
  final m = RegExp(r'^bytes (\d+)-(\d+)/(\d+)$').firstMatch(v?.trim() ?? '');
  if (m == null) return null;
  return (first: int.parse(m[1]!), total: int.parse(m[3]!));
}

/// `os.path.splitext`'s split point: the last dot of the name, unless the
/// name is all leading dots.
int _extIndex(String path) {
  final slash = path.lastIndexOf('/');
  final dot = path.lastIndexOf('.');
  if (dot <= slash) return path.length;
  var i = slash + 1;
  while (i < dot && path[i] == '.') {
    i++;
  }
  return i == dot ? path.length : dot;
}

/// `f"{n/1e6:.1f}"`. Python rounds the double's exact value half to even,
/// Dart's toStringAsFixed rounds the tie up. A tie needs the quotient to be
/// exactly m.x5 in binary, i.e. m.25 or m.75, and only m.25 rounds
/// differently (m.2 against m.3).
String _mb(int bytes) => bytes % 1000000 == 250000
    ? '${bytes ~/ 1000000}.2'
    : (bytes / 1e6).toStringAsFixed(1);
