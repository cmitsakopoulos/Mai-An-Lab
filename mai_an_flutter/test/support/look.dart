import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

/// Compares the look tests' pictures with those in `goldens/`, which were made
/// on a Mac. A Mac must match them exactly. Other systems draw the edges of
/// text and curves a little differently, and may differ in those alone
/// ([sameButEdges]). Call it first in a look test's `main`.
///
/// Make new pictures (`flutter test --update-goldens`) on a Mac.
void compareLooks() {
  final before = goldenFileComparator;
  if (before is! LocalFileComparator || Platform.isMacOS) return;
  setUpAll(() => goldenFileComparator = _Looks(before.basedir));
  tearDownAll(() => goldenFileComparator = before);
}

class _Looks extends LocalFileComparator {
  _Looks(Uri folder) : super(folder.resolve('look_test.dart'));

  @override
  Future<bool> compare(Uint8List imageBytes, Uri golden) async {
    final file = File.fromUri(basedir.resolveUri(golden));
    if (file.existsSync()) {
      final (w, h, now) = await _pixels(imageBytes);
      final (gw, gh, was) = await _pixels(file.readAsBytesSync());
      if (w == gw && h == gh && sameButEdges(now, was, w)) return true;
    }
    // Says what differs, and leaves the pictures in `failures/`.
    return super.compare(imageBytes, golden);
  }

  static Future<(int, int, Uint8List)> _pixels(Uint8List png) async {
    final codec = await ui.instantiateImageCodec(png);
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    final data = await image.toByteData();
    final out = (image.width, image.height, data!.buffer.asUint8List());
    image.dispose();
    return out;
  }
}

/// How far a shade may be from every shade around its place, of 255. Mac and
/// Linux are up to 63 apart, on the rims of small rounded things.
const _shade = 72;

/// How many pixels may be off by more than [_faint], as a share of all: Mac
/// and Linux 0.6 %.
const _share = 0.01, _faint = 8;

/// Whether two RGBA pictures [width] wide differ only in how edges are drawn:
/// each pixel is, near enough, among the shades the other picture has at that
/// place or one pixel beside it. Anything that moved by two pixels, came, went
/// or changed colour is a difference.
bool sameButEdges(Uint8List a, Uint8List b, int width) {
  if (a.length != b.length) return false;
  final height = a.length ~/ 4 ~/ width;
  var off = 0;
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final i = (y * width + x) * 4;
      if (a[i] == b[i] && a[i + 1] == b[i + 1] && a[i + 2] == b[i + 2]) {
        continue;
      }
      var worst = 0;
      for (var c = 0; c < 3; c++) {
        for (final (p, q) in [(a, b), (b, a)]) {
          var low = 255, high = 0;
          for (var v = y - 1; v <= y + 1; v++) {
            if (v < 0 || v >= height) continue;
            for (var u = x - 1; u <= x + 1; u++) {
              if (u < 0 || u >= width) continue;
              final s = q[(v * width + u) * 4 + c];
              if (s < low) low = s;
              if (s > high) high = s;
            }
          }
          final s = p[i + c];
          final far = s < low ? low - s : s - high;
          if (far > worst) worst = far;
        }
      }
      if (worst > _shade) return false;
      if (worst > _faint) off++;
    }
  }
  return off <= width * height * _share;
}
