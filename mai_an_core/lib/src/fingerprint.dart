import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Audio fingerprints (Chromaprint, through its `fpcalc` tool) and how alike
/// two are. A FLAC and its AAC give fingerprints a few bits apart, never
/// equal, so files are compared by bit error rate, not by equality.
///
/// Stored form: `cp1:` + base64 of the raw fingerprint's 32-bit words
/// (little-endian), about 8 words a second. Anything else is an opaque
/// fingerprint that only matches itself.

/// Seconds of audio fingerprinted: enough to tell recordings apart, and
/// fast (fpcalc decodes only this much).
const kFingerprintSeconds = 30;

/// At least this alike: the same recording.
const kSameRecording = 0.85;

/// At most this alike: certainly not the same recording (unrelated audio
/// sits near 0.5).
const kOtherRecording = 0.65;

const _prefix = 'cp1:';

String encodeFingerprint(List<int> words) {
  final b = ByteData(words.length * 4);
  for (var i = 0; i < words.length; i++) {
    b.setUint32(i * 4, words[i] & 0xffffffff, Endian.little);
  }
  return '$_prefix${base64.encode(b.buffer.asUint8List())}';
}

Uint32List? decodeFingerprint(String fp) {
  if (!fp.startsWith(_prefix)) return null;
  try {
    final bytes = base64.decode(fp.substring(_prefix.length));
    if (bytes.length % 4 != 0) return null;
    final b = ByteData.sublistView(bytes);
    return Uint32List.fromList([
      for (var i = 0; i < bytes.length; i += 4) b.getUint32(i, Endian.little),
    ]);
  } on FormatException {
    return null;
  }
}

int _bits(int x) {
  x = x - ((x >> 1) & 0x55555555);
  x = (x & 0x33333333) + ((x >> 2) & 0x33333333);
  x = (x + (x >> 4)) & 0x0f0f0f0f;
  return ((x * 0x01010101) & 0xffffffff) >> 24;
}

/// How alike [a] and [b] are, 0–1: the best share of equal bits over small
/// shifts (encoders add different delays). Opaque fingerprints are 1 when
/// equal, else 0.
double fingerprintSimilarity(String a, String b, {int maxShift = 8}) {
  final x = decodeFingerprint(a), y = decodeFingerprint(b);
  if (x == null || y == null) return a == b ? 1 : 0;
  var best = 0.0;
  for (var s = -maxShift; s <= maxShift; s++) {
    var errors = 0, n = 0;
    for (var i = 0; i < x.length; i++) {
      final j = i + s;
      if (j < 0 || j >= y.length) continue;
      errors += _bits(x[i] ^ y[j]);
      n++;
    }
    // Too little overlap says nothing.
    if (n < 16) continue;
    final sim = 1 - errors / (32 * n);
    if (sim > best) best = sim;
  }
  return best;
}

/// The fingerprint of a file, or null when it can't be made.
typedef Fingerprinter = String? Function(String path);

/// `fpcalc` on this computer (Homebrew's `chromaprint`), or null.
String? findFpcalc() {
  for (final p in [
    '/opt/homebrew/bin/fpcalc',
    '/usr/local/bin/fpcalc',
    '/usr/bin/fpcalc',
  ]) {
    if (File(p).existsSync()) return p;
  }
  try {
    final r = Process.runSync('which', ['fpcalc']);
    final p = '${r.stdout}'.trim();
    return r.exitCode == 0 && p.isNotEmpty ? p : null;
  } on ProcessException {
    return null;
  }
}

/// A [Fingerprinter] running [exe] (`fpcalc -raw -json`).
Fingerprinter fpcalcFingerprinter(String exe) => (path) {
  try {
    final r = Process.runSync(exe, [
      '-raw',
      '-json',
      '-length',
      '$kFingerprintSeconds',
      path,
    ]);
    if (r.exitCode != 0) return null;
    final v = jsonDecode('${r.stdout}');
    final words = v is Map ? v['fingerprint'] : null;
    if (words is! List || words.isEmpty) return null;
    return encodeFingerprint([for (final w in words) (w as num).toInt()]);
  } catch (_) {
    return null;
  }
};
