// The look tests forgive how another system draws an edge, and nothing else.
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'support/look.dart';

const _width = 100, _height = 100;

/// A black page with a box on it.
Uint8List _page({
  int left = 20,
  int top = 20,
  int size = 30,
  int shade = 255,
  int edge = 255,
  int back = 0,
}) {
  final out = Uint8List(_width * _height * 4);
  for (var y = 0; y < _height; y++) {
    for (var x = 0; x < _width; x++) {
      final inX = x >= left && x < left + size;
      final inY = y >= top && y < top + size;
      final rim = y == top || y == top + size - 1;
      final s = inX && inY ? (rim ? edge : shade) : back;
      final i = (y * _width + x) * 4;
      out[i] = out[i + 1] = out[i + 2] = s;
      out[i + 3] = 255;
    }
  }
  return out;
}

void main() {
  bool same(Uint8List a, Uint8List b) {
    final out = sameButEdges(a, b, _width);
    expect(sameButEdges(b, a, _width), out, reason: 'either way round');
    return out;
  }

  test('an edge drawn another way is the same look', () {
    expect(same(_page(), _page()), isTrue);
    expect(same(_page(), _page(left: 21)), isTrue);
    expect(same(_page(), _page(edge: 120)), isTrue);
  });

  test('what moved, changed colour, came or went is not', () {
    expect(same(_page(), _page(left: 22)), isFalse);
    expect(same(_page(), _page(top: 23)), isFalse);
    expect(same(_page(), _page(size: 33)), isFalse);
    expect(same(_page(), _page(size: 0)), isFalse);
    expect(same(_page(), _page(shade: 150)), isFalse);
    // A small change of colour, over more than an edge.
    expect(same(_page(), _page(shade: 240, edge: 240)), isFalse);
    expect(same(_page(), _page(back: 12)), isFalse);
    expect(same(_page(), Uint8List(8)), isFalse);
  });
}
