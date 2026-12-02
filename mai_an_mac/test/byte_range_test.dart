import 'package:test/test.dart';

import '../src/transfers.dart';

void main() {
  const tag = '"10-1"';
  test('no Range, or one we do not do: the whole file', () {
    expect(byteRange(null, null, tag, 10), isNull);
    expect(byteRange('bytes=0-1,4-5', null, tag, 10), isNull);
    expect(byteRange('items=0-1', null, tag, 10), isNull);
    expect(byteRange('bytes=5-2', null, tag, 10), isNull);
    expect(byteRange('bytes=-', null, tag, 10), isNull);
  });

  test('open, closed and suffix ranges', () {
    expect(byteRange('bytes=4-', null, tag, 10), (4, 9));
    expect(byteRange('bytes=2-5', null, tag, 10), (2, 5));
    expect(byteRange('bytes=2-50', null, tag, 10), (2, 9));
    expect(byteRange('bytes=-3', null, tag, 10), (7, 9));
    expect(byteRange('bytes=-30', null, tag, 10), (0, 9));
  });

  test('past the end is 416', () {
    expect(byteRange('bytes=10-', null, tag, 10), (10, -1));
    expect(byteRange('bytes=-0', null, tag, 10), (0, -1));
  });

  test('If-Range: only the same file resumes', () {
    expect(byteRange('bytes=4-', tag, tag, 10), (4, 9));
    expect(byteRange('bytes=4-', '"other"', tag, 10), isNull);
  });
}
