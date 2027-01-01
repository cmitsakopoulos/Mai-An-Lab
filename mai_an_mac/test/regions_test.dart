import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../src/regions.dart';

List<int> _str(String s) {
  final b = utf8.encode(s);
  return [0x40 | b.length, ...b];
}

List<int> _map(Map<String, List<int>> m) => [
  0xe0 | m.length,
  for (final e in m.entries) ...[..._str(e.key), ...e.value],
];

/// A table that knows 81.0.0.0/8 only.
Uint8List _table() {
  const bits = [0, 1, 0, 1, 0, 0, 0, 1], nodes = 8;
  List<int> n24(int n) => [n >> 16, n >> 8 & 255, n & 255];
  List<int> named(String s) => _map({
    'names': _map({'en': _str(s)}),
  });
  return Uint8List.fromList([
    for (var i = 0; i < nodes; i++)
      for (var side = 0; side < 2; side++)
        ...n24(
          side != bits[i]
              ? nodes
              : i == nodes - 1
              ? nodes + 16
              : i + 1,
        ),
    ...List.filled(16, 0),
    ..._map({
      'country': named('Greece'),
      'subdivisions': [0x01, 0x04, ...named('Attica')],
    }),
    0xab,
    0xcd,
    0xef,
    ...utf8.encode('MaxMind.com'),
    ..._map({
      'node_count': [0xc1, nodes],
      'record_size': [0xa1, 24],
      'ip_version': [0xa1, 4],
    }),
  ]);
}

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('maian_regions_'));
  tearDown(() => dir.deleteSync(recursive: true));
  InternetAddress ip(String s) => InternetAddress(s);

  test('only an address of the internet has a region', () {
    for (final a in [
      '192.168.1.4',
      '10.0.0.1',
      '172.20.1.1',
      '100.64.0.1',
      '127.0.0.1',
      'fe80::1',
      'fd00::1',
    ]) {
      expect(isPublic(ip(a)), isFalse, reason: a);
    }
    for (final a in ['81.1.2.3', '172.32.0.1', '100.128.0.1', '2a02:587::1']) {
      expect(isPublic(ip(a)), isTrue, reason: a);
    }
    expect(hostOf('81.1.2.3:51820')?.address, '81.1.2.3');
    expect(hostOf('[2a02:587::1]:443')?.address, '2a02:587::1');
    expect(hostOf('https://relay.example/'), isNull);
    expect(hostOf(null), isNull);
  });

  test('the table comes only when asked for, and goes again', () async {
    final web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final asked = <String>[];
    web.listen((req) async {
      asked.add(req.uri.path);
      // This month's isn't out yet.
      if (req.uri.path == '/2027-01') {
        req.response.statusCode = 404;
      } else {
        req.response.add(gzip.encode(_table()));
      }
      await req.response.close();
    });
    addTearDown(() => web.close(force: true));
    final r = Regions(
      dir,
      source: (m) => Uri.parse('http://127.0.0.1:${web.port}/$m'),
      now: () => DateTime(2027, 1, 1),
    );
    expect(r.of(ip('81.1.2.3')), isNull);
    expect(asked, isEmpty);
    await r.fetch();
    expect(asked, ['/2027-01', '/2026-12']);
    expect(r.toJson(), {'ready': true});
    expect(r.of(ip('81.1.2.3'))?.label, 'Attica, Greece');
    expect(r.of(ip('82.1.2.3')), isNull);
    expect(r.of(ip('192.168.1.4')), isNull);
    r.remove();
    expect(r.ready, isFalse);
    expect(r.of(ip('81.1.2.3')), isNull);
  });

  test('a broken download leaves nothing behind and says so', () async {
    final web = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    web.listen((req) async {
      req.response.add(gzip.encode(utf8.encode('not a table')));
      await req.response.close();
    });
    addTearDown(() => web.close(force: true));
    final r = Regions(
      dir,
      source: (_) => Uri.parse('http://127.0.0.1:${web.port}/'),
    );
    await r.fetch();
    expect(r.ready, isFalse);
    expect(r.error, isNotNull);
    expect(dir.listSync(), isEmpty);
  });
}
