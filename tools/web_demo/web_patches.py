"""Make the copied app code safe for dart2js, where an int is a JavaScript
number: 64-bit ByteData accessors throw, and bit operations work on 32 bits.

Also one change for the page itself: a file the visitor adds with neither a
title nor an artist tag is listed under its file name instead of being
skipped, so music added in the browser always shows up.

Each replacement must match exactly once, so a change in the app's code stops
the build instead of being silently skipped. The app's own sources are not
touched: this runs on the copy in work/.
"""
import sys
from pathlib import Path

work = Path(sys.argv[1])

PATCHES = {
    "mai_an_core/lib/src/py_num.dart": [
        (
            """  final bits = (ByteData(8)..setFloat64(0, x)).getUint64(0);
  final negative = (bits >> 63) != 0;
  final exp = (bits >> 52) & 0x7FF;
  final frac = bits & 0xFFFFFFFFFFFFF;""",
            """  final bd = ByteData(8)..setFloat64(0, x);
  final hi = bd.getUint32(0), lo = bd.getUint32(4);
  final negative = hi >= 0x80000000;
  final exp = (hi ~/ 0x100000) & 0x7FF;
  final frac = (hi & 0xFFFFF) * 0x100000000 + lo;""",
        ),
        ("frac | (1 << 52)", "frac + 0x10000000000000"),
        (
            """  final bits = (ByteData(8)..setFloat64(0, x)).getUint64(0);
  final exp = (bits >> 52) & 0x7FF;""",
            """  final exp =
      ((ByteData(8)..setFloat64(0, x)).getUint32(0) ~/ 0x100000) & 0x7FF;""",
        ),
        (
            "(ByteData(8)..setUint64(0, (e + 1023) << 52)).getFloat64(0)",
            "(ByteData(8)..setUint32(0, (e + 1023) * 0x100000)).getFloat64(0)",
        ),
    ],
    "mai_an_core/lib/src/tinytag.dart": [
        (
            "int _u64be(Uint8List b, int o) => _bd(b).getUint64(o, Endian.big);",
            "int _u64be(Uint8List b, int o) =>\n"
            "    _bd(b).getUint32(o, Endian.big) * 0x100000000 + _bd(b).getUint32(o + 4, Endian.big);",
        ),
        (
            "int _i64le(Uint8List b, int o) => _bd(b).getInt64(o, Endian.little);",
            "int _i64le(Uint8List b, int o) =>\n"
            "    _bd(b).getInt32(o + 4, Endian.little) * 0x100000000 + _bd(b).getUint32(o, Endian.little);",
        ),
        (
            "value = '${bd.getInt64(0, Endian.big)}';",
            "value = '${bd.getInt32(0, Endian.big) * 0x100000000 + bd.getUint32(4, Endian.big)}';",
        ),
        (
            """        final infoByte = _u64be(head, 10);
        // >>> on the 64-bit pattern: unpack('>Q') is unsigned.
        final samplerate = (infoByte >>> 44) & ((1 << 20) - 1);
        final channels = ((infoByte >>> 41) & 0x7) + 1;
        final bitdepth = ((infoByte >>> 36) & 0x1F) + 1;
        final totalSamples = infoByte & ((1 << 36) - 1);""",
            """        // STREAMINFO's packed fields, read byte by byte.
        final samplerate = (head[10] << 12) | (head[11] << 4) | (head[12] >> 4);
        final channels = ((head[12] >> 1) & 0x7) + 1;
        final bitdepth = (((head[12] & 1) << 4) | (head[13] >> 4)) + 1;
        final totalSamples =
            (head[13] & 0xF) * 0x100000000 + _u32be(head, 14);""",
        ),
    ],
    "mai_an_flutter/lib/scan/library_scanner.dart": [
        (
            "      if (!_truthy(tag.title) && !_truthy(tag.artist)) continue;\n",
            "      if (!_truthy(tag.title) && !_truthy(tag.artist) &&\n"
            "          !path.contains('/Your music/')) {\n"
            "        continue;\n"
            "      }\n",
        ),
    ],
}

for rel, edits in PATCHES.items():
    p = work / rel
    s = p.read_text()
    for old, new in edits:
        n = s.count(old)
        if n != 1:
            sys.exit(f"web_patches: {rel}: expected one match, found {n}:\n{old}")
        s = s.replace(old, new)
    p.write_text(s)
print("web_patches: applied")
