import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../downloads/companion_download.dart' show JobCancelled;
import 'downloadable.dart';
import 'source_client.dart';

/// Only plain audio with a freshly probed strong validator and byte length
/// is eligible. Decryption streams and unvalidated HTTP start at byte zero.
Future<void> downloadWithValidator(
  BasicDownloadable audio,
  Directory directory,
  String track,
  File output,
  BytesProgressCallback progress,
  bool Function()? cancelled,
) async {
  final uri = Uri.parse(audio.url);
  final etag = audio.strongEtag!;
  final size = audio.cachedSize!;
  // A rotated URL query is fine only for the same authorized track, resource
  // path, quality, length and strong representation validator. No URL, tag
  // or query string is saved in the on-disk filename.
  final key = sha256.convert(
    utf8.encode(jsonEncode([track, uri.origin, uri.path, size, etag])),
  );
  await directory.create(recursive: true);
  final partial = File('${directory.path}/$key.part');
  var offset = await partial.exists() ? await partial.length() : 0;
  if (offset >= size) offset = 0; // No successful EOF / validation receipt.
  void check() {
    if (cancelled?.call() ?? false) throw const JobCancelled();
  }

  Future<SourceStreamResponse> open(int start) {
    check();
    return audio.http.openStream(
      uri,
      headers: {
        'Accept-Encoding': 'identity',
        if (start > 0) 'Range': 'bytes=$start-',
        if (start > 0) 'If-Range': etag,
      },
    );
  }

  var response = await open(offset);
  if (offset > 0 &&
      (response.statusCode == HttpStatus.requestedRangeNotSatisfiable ||
          (response.statusCode == HttpStatus.partialContent &&
              (response.header('content-range') !=
                      'bytes $offset-${size - 1}/$size' ||
                  response.header('etag') != etag)))) {
    // Never append a different representation or accept a disjoint range.
    await response.stream.listen((_) {}).cancel();
    await partial.delete();
    offset = 0;
    response = await open(0);
  }
  if (response.statusCode == HttpStatus.ok) {
    offset = 0; // Range ignored, or If-Range selected a new representation.
  } else if (offset == 0 || response.statusCode != HttpStatus.partialContent) {
    await response.stream.listen((_) {}).cancel();
    throw HttpException(
      'Catalogue audio request returned HTTP ${response.statusCode}.',
    );
  }
  final encoding = response.header('content-encoding')?.toLowerCase();
  if (!isAudioResponse(response) ||
      (encoding != null && encoding != 'identity') ||
      (response.contentLength > 0 && response.contentLength != size - offset)) {
    await response.stream.listen((_) {}).cancel();
    throw const HttpException('Invalid catalogue audio response.');
  }
  final canKeep = response.header('etag') == etag;
  // If GET changed or omitted the HEAD validator, download once without any
  // reusable partial. A prior partial still belongs to the old validator.
  final target = canKeep ? partial : output;
  final file = await target.open(
    mode: offset > 0 ? FileMode.append : FileMode.write,
  );
  var received = offset;
  try {
    if (offset > 0) progress(offset);
    await for (final chunk in response.stream) {
      check();
      received += chunk.length;
      if (received > size) {
        throw const HttpException('Oversized catalogue audio response.');
      }
      await file.writeFrom(chunk);
      progress(chunk.length);
    }
    check();
    if (received != size) {
      throw const HttpException('Incomplete catalogue audio response.');
    }
    await file.flush();
  } finally {
    await file.close();
  }
  if (canKeep) {
    // The selected music folder may be on another volume. Publish only from
    // its own staging directory after all bytes and tags have been written.
    await partial.copy(output.path);
    await partial.delete();
  }
}
