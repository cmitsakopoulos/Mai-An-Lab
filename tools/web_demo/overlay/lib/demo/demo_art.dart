// Artwork for the web demo: the picture embedded in a file the visitor
// opened (ID3 APIC, FLAC PICTURE, MP4 covr), and plain drawn covers for
// the made-up albums.
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';

/// The front cover embedded in [b], or null.
Uint8List? embeddedArt(Uint8List b) {
  try {
    if (_at(b, 0, 'ID3')) return _id3(b);
    if (_at(b, 0, 'fLaC')) return _flac(b);
    if (b.length > 8 && _at(b, 4, 'ftyp')) return _mp4(b);
  } catch (_) {}
  return null;
}

bool _at(Uint8List b, int o, String s) {
  if (o + s.length > b.length) return false;
  for (var i = 0; i < s.length; i++) {
    if (b[o + i] != s.codeUnitAt(i)) return false;
  }
  return true;
}

int _be(Uint8List b, int o, int n) {
  var v = 0;
  for (var i = 0; i < n; i++) {
    v = (v << 8) | b[o + i];
  }
  return v;
}

int _syncsafe(Uint8List b, int o) =>
    (b[o] << 21) | (b[o + 1] << 14) | (b[o + 2] << 7) | b[o + 3];

Uint8List? _id3(Uint8List b) {
  final major = b[3];
  final end = 10 + _syncsafe(b, 6);
  var o = 10;
  while (o + 10 < end && o + 10 < b.length) {
    final id = String.fromCharCodes(b.sublist(o, o + (major == 2 ? 3 : 4)));
    if (id.codeUnits.every((c) => c == 0)) break;
    final int size, hdr;
    if (major == 2) {
      size = _be(b, o + 3, 3);
      hdr = 6;
    } else {
      size = major == 4 ? _syncsafe(b, o + 4) : _be(b, o + 4, 4);
      hdr = 10;
    }
    final body = o + hdr;
    if (id == 'APIC' || id == 'PIC') {
      final enc = b[body];
      var p = body + 1;
      if (id == 'PIC') {
        p += 3; // image format
      } else {
        while (b[p] != 0) {
          p++; // MIME type
        }
        p++;
      }
      p++; // picture type
      // Description, terminated by one or two zero bytes per its encoding.
      if (enc == 1 || enc == 2) {
        while (!(b[p] == 0 && b[p + 1] == 0)) {
          p += 2;
        }
        p += 2;
      } else {
        while (b[p] != 0) {
          p++;
        }
        p++;
      }
      return Uint8List.fromList(b.sublist(p, body + size));
    }
    o = body + size;
  }
  return null;
}

Uint8List? _flac(Uint8List b) {
  var o = 4;
  while (o + 4 <= b.length) {
    final last = b[o] & 0x80 != 0;
    final type = b[o] & 0x7f;
    final len = _be(b, o + 1, 3);
    final body = o + 4;
    if (type == 6) {
      var p = body + 4; // picture type
      p += 4 + _be(b, p, 4); // MIME
      p += 4 + _be(b, p, 4); // description
      p += 16; // width, height, depth, colours
      final n = _be(b, p, 4);
      return Uint8List.fromList(b.sublist(p + 4, p + 4 + n));
    }
    if (last) break;
    o = body + len;
  }
  return null;
}

Uint8List? _mp4(Uint8List b) {
  // The covr atom sits deep in moov/udta/meta/ilst; its first data atom
  // holds the image after an 8-byte type/locale header.
  for (var i = 4; i + 8 < b.length; i++) {
    if (b[i] == 0x63 && _at(b, i, 'covr')) {
      final d = i + 4;
      if (_at(b, d + 4, 'data')) {
        final len = _be(b, d, 4);
        return Uint8List.fromList(b.sublist(d + 16, d + len));
      }
    }
  }
  return null;
}

/// A plain cover for a made-up album: a two-tone gradient from its name,
/// with its initials. PNG bytes.
Future<Uint8List> drawnCover(String album, String artist) async {
  const size = 480.0;
  final h = utf8.encode('$album/$artist').fold<int>(7, (a, c) => (a * 31 + c) & 0x7fffffff);
  final r = math.Random(h);
  final hue = r.nextDouble() * 360;
  Color hsl(double dh, double s, double l, [double a = 1]) =>
      HSLColor.fromAHSL(a, (hue + dh) % 360, s, l).toColor();
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  const full = Rect.fromLTWH(0, 0, size, size);
  // A dark base, then soft fields of colour.
  canvas.drawRect(
    full,
    Paint()
      ..shader = ui.Gradient.linear(Offset.zero, const Offset(size, size), [
        hsl(0, 0.35, 0.14),
        hsl(30, 0.40, 0.07),
      ]),
  );
  final style = r.nextInt(4);
  for (var i = 0; i < 4; i++) {
    final c = Offset(r.nextDouble() * size, r.nextDouble() * size);
    final rad = size * (0.22 + r.nextDouble() * 0.3);
    canvas.drawCircle(
      c,
      rad,
      Paint()
        ..color = hsl(i * 47.0 + r.nextDouble() * 30, 0.7, 0.45 + r.nextDouble() * 0.2, 0.75)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 70),
    );
  }
  // One crisp figure on top.
  final ink = Paint()
    ..color = const Color(0xE6FFFFFF)
    ..style = PaintingStyle.stroke
    ..strokeWidth = 3;
  final mid = Offset(size * (0.35 + r.nextDouble() * 0.3), size * (0.35 + r.nextDouble() * 0.25));
  switch (style) {
    case 0: // concentric rings
      for (var k = 1; k <= 5; k++) {
        canvas.drawCircle(mid, k * size * 0.045, ink..color = Color.fromARGB(230 - k * 35, 255, 255, 255));
      }
    case 1: // horizon lines
      for (var k = 0; k < 9; k++) {
        final y = size * 0.52 + k * k * 3.2;
        canvas.drawLine(Offset(0, y), Offset(size, y), ink..color = Color.fromARGB(200 - k * 18, 255, 255, 255)..strokeWidth = 2);
      }
      canvas.drawCircle(Offset(mid.dx, size * 0.5), size * 0.14, Paint()..color = hsl(180, 0.6, 0.75));
    case 2: // a solid disc and its shadow
      canvas.drawCircle(mid.translate(14, 14), size * 0.2, Paint()..color = const Color(0x55000000)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 18));
      canvas.drawCircle(mid, size * 0.2, Paint()..color = hsl(200, 0.55, 0.82));
    default: // a tilted frame
      canvas.save();
      canvas.translate(mid.dx, mid.dy);
      canvas.rotate((r.nextDouble() - 0.5) * 0.6);
      canvas.drawRect(Rect.fromCenter(center: Offset.zero, width: size * 0.42, height: size * 0.42), ink..strokeWidth = 4);
      canvas.restore();
  }
  // Grain.
  final grain = Paint()..strokeWidth = 1.2;
  final pts = <Offset>[];
  for (var i = 0; i < 2600; i++) {
    pts.add(Offset(r.nextDouble() * size, r.nextDouble() * size));
  }
  canvas.drawPoints(ui.PointMode.points, pts, grain..color = const Color(0x22FFFFFF));
  // Title, small, in a corner.
  final tp = TextPainter(
    text: TextSpan(
      text: album.toUpperCase(),
      style: const TextStyle(
        color: Color(0xEEFFFFFF),
        fontSize: 22,
        fontWeight: FontWeight.w600,
        letterSpacing: 3,
      ),
    ),
    textDirection: TextDirection.ltr,
    maxLines: 2,
  )..layout(maxWidth: size - 56);
  tp.paint(canvas, Offset(28, size - tp.height - 26));
  final img = await rec.endRecording().toImage(size.toInt(), size.toInt());
  final data = await img.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}
