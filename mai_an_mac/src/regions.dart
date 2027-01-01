import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Where an internet address is, by region: "Attica, Greece".
class Region {
  const Region({this.region, required this.country});
  final String? region;
  final String country;

  String get label =>
      region == null || region == country ? country : '$region, $country';
}

/// Regions on the Hub's map. The table of addresses (DB-IP's IP to City
/// Lite, CC BY 4.0) is fetched once, when asked for, and read on this
/// computer: no device's address is ever sent to anyone.
class Regions {
  Regions(
    Directory root, {
    this.onChange,
    this.source,
    DateTime Function()? now,
  }) : file = File('${root.path}/regions.mmdb'),
       _now = now ?? DateTime.now;

  final File file;
  final void Function()? onChange;

  /// Where the packed table is, for a `2027-01`; a test gives its own.
  final Uri Function(String month)? source;
  final DateTime Function() _now;

  bool busy = false;
  int got = 0, total = 0;
  String? error;
  MmdbReader? _db;
  final _seen = <String, Region?>{};

  bool get ready => file.existsSync();

  Map<String, Object?> toJson() => {
    'ready': ready,
    if (busy) 'busy': true,
    if (busy && total > 0) 'pct': (100 * got / total).floor().clamp(0, 99),
    'error': ?error,
  };

  /// The region of [ip], or null: not public, not known, or no table.
  Region? of(InternetAddress? ip) {
    if (ip == null || !isPublic(ip) || !ready) return null;
    return _seen.putIfAbsent(ip.address, () {
      try {
        final r = (_db ??= MmdbReader(file)).lookup(ip);
        String? name(Object? m) {
          final n = m is Map ? m['names'] : null;
          final en = n is Map ? n['en'] : null;
          return en is String && en.isNotEmpty ? en : null;
        }

        if (r is! Map) return null;
        final country = name(r['country']);
        if (country == null) return null;
        final subs = r['subdivisions'];
        return Region(
          region: subs is List && subs.isNotEmpty ? name(subs.first) : null,
          country: country,
        );
      } catch (_) {
        return null;
      }
    });
  }

  /// Fetches the table: this month's, or last month's while it isn't out.
  Future<void> fetch() async {
    if (busy) return;
    busy = true;
    got = total = 0;
    error = null;
    onChange?.call();
    final part = File('${file.path}.part');
    final client = HttpClient()
      ..autoUncompress = false
      ..connectionTimeout = const Duration(seconds: 15);
    try {
      final now = _now();
      HttpClientResponse? res;
      for (final m in [now, DateTime(now.year, now.month - 1)]) {
        final month = '${m.year}-${'${m.month}'.padLeft(2, '0')}';
        final at =
            source?.call(month) ??
            Uri.https(
              'download.db-ip.com',
              '/free/dbip-city-lite-$month.mmdb.gz',
            );
        final r = await (await client.getUrl(at)).close();
        if (r.statusCode == 200) {
          res = r;
          break;
        }
        await r.drain<void>();
      }
      if (res == null) throw const HttpException('not there');
      total = res.contentLength;
      var told = 0;
      final sink = part.openWrite();
      try {
        await sink.addStream(
          res
              .timeout(const Duration(seconds: 30))
              .map((b) {
                got += b.length;
                if (total > 0 && got - told > total ~/ 20) {
                  told = got;
                  onChange?.call();
                }
                return b;
              })
              .transform(gzip.decoder),
        );
      } finally {
        await sink.close();
      }
      // Read before it takes the old one's place.
      MmdbReader(part).close();
      _forget();
      await part.rename(file.path);
    } catch (_) {
      error = 'Couldn’t download the regions. Try again.';
      if (part.existsSync()) part.deleteSync();
    } finally {
      client.close(force: true);
      busy = false;
      onChange?.call();
    }
  }

  void remove() {
    if (busy) return;
    _forget();
    if (file.existsSync()) file.deleteSync();
    error = null;
    onChange?.call();
  }

  void _forget() {
    _db?.close();
    _db = null;
    _seen.clear();
  }
}

/// The address in `1.2.3.4:51820`, `[2001:db8::1]:51820` or a bare one.
InternetAddress? hostOf(Object? a) {
  if (a is! String) return null;
  final bare = InternetAddress.tryParse(a);
  if (bare != null) return bare;
  final i = a.lastIndexOf(':');
  if (i <= 0) return null;
  return InternetAddress.tryParse(
    a.substring(0, i).replaceAll(RegExp(r'^\[|\]$'), ''),
  );
}

/// Whether [a] is an address of the internet, not of a home, a VPN's
/// inside, or a provider's shared range.
bool isPublic(InternetAddress a) {
  final b = a.rawAddress;
  if (a.isLoopback || a.isLinkLocal || a.isMulticast) return false;
  if (b.length == 4) {
    return !(b[0] == 0 ||
        b[0] == 10 ||
        b[0] >= 224 ||
        b[0] == 172 && b[1] >= 16 && b[1] < 32 ||
        b[0] == 192 && b[1] == 168 ||
        b[0] == 100 && b[1] >= 64 && b[1] < 128);
  }
  // Only global unicast (2000::/3).
  return b[0] & 0xe0 == 0x20;
}

/// Reads a MaxMind DB file in place: a lookup is some 40 short reads, and
/// the table (over 100 MB) never goes into memory.
class MmdbReader {
  MmdbReader(File file) : _f = file.openSync() {
    try {
      final len = _f.lengthSync(), tail = len < 131072 ? len : 131072;
      final end = _read(len - tail, tail);
      const mark = [
        0xab,
        0xcd,
        0xef,
        77,
        97,
        120,
        77,
        105,
        110,
        100,
        46,
        99,
        111,
        109,
      ];
      var at = -1;
      for (var i = end.length - mark.length; i >= 0 && at < 0; i--) {
        var same = true;
        for (var j = 0; j < mark.length && same; j++) {
          same = end[i + j] == mark[j];
        }
        if (same) at = i;
      }
      if (at < 0) throw const FormatException('not a region table');
      _data = len - tail + at + mark.length;
      final meta = _value(_data).$1 as Map;
      _nodes = meta['node_count'] as int;
      _bits = meta['record_size'] as int;
      _v6 = meta['ip_version'] == 6;
      if (!const [24, 28, 32].contains(_bits)) {
        throw const FormatException('unknown record size');
      }
      _data = _nodes * _bits ~/ 4 + 16;
    } catch (_) {
      _f.closeSync();
      rethrow;
    }
  }

  final RandomAccessFile _f;
  late int _data, _nodes, _bits;
  late bool _v6;

  void close() => _f.closeSync();

  Uint8List _read(int at, int n) {
    _f.setPositionSync(at);
    final b = _f.readSync(n);
    if (b.length != n) throw const FormatException('cut short');
    return b;
  }

  Object? lookup(InternetAddress ip) {
    final raw = ip.rawAddress;
    if (raw.length == 16 && !_v6) return null;
    final bytes = raw.length == 4 && _v6
        ? [...List.filled(12, 0), ...raw]
        : raw;
    var node = 0;
    for (var i = 0; i < bytes.length * 8 && node < _nodes; i++) {
      node = _child(node, (bytes[i >> 3] >> (7 - (i & 7))) & 1);
    }
    return node <= _nodes ? null : _value(_data + node - _nodes - 16).$1;
  }

  int _child(int node, int right) {
    final size = _bits ~/ 4, b = _read(node * size, size);
    if (_bits == 28) {
      return right == 0
          ? (b[3] >> 4) << 24 | b[0] << 16 | b[1] << 8 | b[2]
          : (b[3] & 15) << 24 | b[4] << 16 | b[5] << 8 | b[6];
    }
    return _int(b.sublist(right * size ~/ 2, (right + 1) * size ~/ 2));
  }

  static int _int(List<int> b) => b.fold(0, (n, x) => n << 8 | x);

  /// The value at [at], and where the next one starts.
  (Object?, int) _value(int at, [int deep = 0]) {
    if (deep > 32) throw const FormatException('too deep');
    final c = _read(at++, 1)[0];
    var type = c >> 5;
    if (type == 1) {
      final n = (c >> 3) & 3, b = _read(at, n + 1);
      final low = _int(b);
      final to = switch (n) {
        0 => (c & 7) << 8 | low,
        1 => ((c & 7) << 16 | low) + 2048,
        2 => ((c & 7) << 24 | low) + 526336,
        _ => low,
      };
      return (_value(_data + to, deep + 1).$1, at + n + 1);
    }
    if (type == 0) type = 7 + _read(at++, 1)[0];
    var size = c & 31;
    if (size >= 29) {
      final n = size - 28;
      size = _int(_read(at, n)) + const [0, 29, 285, 65821][n];
      at += n;
    }
    switch (type) {
      case 7:
        final m = <String, Object?>{};
        for (var i = 0; i < size; i++) {
          final (k, a) = _value(at, deep + 1);
          final (v, b) = _value(a, deep + 1);
          m['$k'] = v;
          at = b;
        }
        return (m, at);
      case 11:
        final l = <Object?>[];
        for (var i = 0; i < size; i++) {
          final (v, a) = _value(at, deep + 1);
          l.add(v);
          at = a;
        }
        return (l, at);
      case 14:
        return (size != 0, at);
    }
    final b = _read(at, size);
    return (
      switch (type) {
        2 => utf8.decode(b, allowMalformed: true),
        3 => ByteData.sublistView(b).getFloat64(0),
        5 || 6 || 8 || 9 => _int(b),
        15 => ByteData.sublistView(b).getFloat32(0),
        _ => b,
      },
      at + size,
    );
  }
}
