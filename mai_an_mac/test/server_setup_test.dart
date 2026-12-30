// A new server's two questions, answered on the phone it was paired with (H2).
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/catalogue.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/os/os.dart';
import '../src/server.dart';

/// A computer whose other disks are [disks].
class _Os extends OtherOs {
  _Os(this.disks);
  final List<String> disks;
  final readOnly = <String>{};

  @override
  List<({String name, String path})> musicDisks() => [
    for (final d in disks) (name: d.split('/').last, path: d),
  ];

  @override
  Future<bool> canWrite(String path) async => !readOnly.contains(path);

  @override
  Future<({int free, int total})?> diskSpace(String path) async =>
      path.startsWith('${disks.first}') ? (free: 900, total: 1000) : null;
}

void main() {
  late Directory tmp;
  late _Os os;
  late String disk;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('setup');
    disk = '${tmp.path}/disk';
    Directory(disk).createSync();
    HostOs.current = os = _Os([disk, tmp.path]);
  });
  tearDown(() {
    HostOs.current = HostOs.detect();
    tmp.deleteSync(recursive: true);
  });

  Future<CompanionServer> server({String role = 'server'}) async {
    final home = MaiAnHome('${tmp.path}/home');
    final settings = Settings.load(home)
      ..set('role', role)
      ..set('receive_dir', '${tmp.path}/in');
    final s = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      pin: '1111',
      deviceName: 'Server',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
    )..notifier = (_, _) {};
    await s.start();
    addTearDown(s.stop);
    return s;
  }

  Future<(int, Map<String, Object?>)> ask(
    CompanionServer s,
    String method,
    String path, {
    String? key,
    Object? body,
  }) async {
    final c = HttpClient();
    try {
      final r = await c.open(method, '127.0.0.1', s.port, path);
      r.headers.set('x-link-protocol', '$linkProtocol');
      if (key != null) r.headers.set('authorization', 'Bearer $key');
      if (body != null) r.write(jsonEncode(body));
      final a = await r.close();
      final j = jsonDecode(await utf8.decodeStream(a));
      return (a.statusCode, (j as Map).cast<String, Object?>());
    } finally {
      c.close(force: true);
    }
  }

  Future<String> paired(CompanionServer s) async {
    final (_, j) = await ask(
      s,
      'POST',
      '/api/v1/pair',
      body: {'pin': '1111', 'device_name': 'Phone'},
    );
    return j['token']! as String;
  }

  test('a new server is set up from the phone, once', () async {
    final s = await server();
    // Anyone on the network sees that it is new; only a paired device asks.
    expect((await ask(s, 'GET', '/api/v1/ping')).$2['setup'], isTrue);
    expect((await ask(s, 'GET', '/api/v1/setup')).$1, 401);
    final key = await paired(s);
    final (_, j) = await ask(s, 'GET', '/api/v1/setup', key: key);
    expect(j['due'], isTrue);
    expect(j['places'], [
      {'path': '${tmp.path}/in', 'name': 'in', 'writable': true, 'now': true},
      {
        'path': '$disk/MaiAn',
        'name': 'disk',
        'free': 900,
        'total': 1000,
        'writable': true,
      },
      // The disk that holds its own files is not offered.
    ]);

    final (code, after) = await ask(
      s,
      'POST',
      '/api/v1/setup',
      key: key,
      body: {'choice': 'mirror', 'place': '$disk/MaiAn'},
    );
    expect(code, 200);
    expect(after, {'name': 'Server', 'due': false});
    expect(s.layout.choice, 'mirror');
    expect(s.receiveDir, '$disk/MaiAn');
    expect(Directory('$disk/MaiAn').listSync(), isEmpty);
    expect(s.firstRunDue, isFalse);
    expect(deviceRecord(s.home.catalogue, s.home.sync.deviceUid), isNotNull);
    expect((await ask(s, 'GET', '/api/v1/ping')).$2['setup'], isNull);

    // From here on its Settings change it, not a phone's leftover sheet.
    final (again, _) = await ask(
      s,
      'POST',
      '/api/v1/setup',
      key: key,
      body: {'choice': 'independent'},
    );
    expect(again, 409);
    expect(s.layout.choice, 'mirror');
  });

  test('an answer it can\'t take changes nothing', () async {
    final s = await server();
    final key = await paired(s);
    final file = File('${tmp.path}/plain')..writeAsStringSync('');
    for (final body in [
      {'choice': 'everything'},
      {'choice': 'mirror', 'format': 'aac_vbr_max'},
      // Only a folder it offered, never one named from outside.
      {'choice': 'mirror', 'place': '/etc'},
      {'choice': 'mirror', 'place': disk},
    ]) {
      final (code, _) = await ask(
        s,
        'POST',
        '/api/v1/setup',
        key: key,
        body: body,
      );
      expect(code, 400, reason: '$body');
    }
    // It says it can be written to, and can't.
    s.settings.set('receive_dir', '${file.path}/in');
    final (code, j) = await ask(
      s,
      'POST',
      '/api/v1/setup',
      key: key,
      body: {'choice': 'mirror'},
    );
    expect(code, 400);
    expect(j['error'], contains('may not write to ${file.path}/in on Server'));
    expect(s.setup.due, isTrue);
    expect(file.existsSync(), isTrue);
  });

  test('a smaller copy, where the music goes already', () async {
    final s = await server();
    await s.setup.answer({'choice': 'mirror', 'format': 'aac_192k'});
    expect(s.layout.choice, 'mirror');
    expect(s.layout.format, FormatProfile.aac192);
    expect(s.receiveDir, '${tmp.path}/in');
  });

  test('a disk it may not write to is said to be one', () async {
    final s = await server();
    os.readOnly.add(disk);
    expect((await s.setup.places()).last.writable, isFalse);
  });

  test('a Companion has nothing to set up from a phone', () async {
    final s = await server(role: 'companion');
    expect(s.setup.due, isFalse);
    expect((await ask(s, 'GET', '/api/v1/ping')).$2['setup'], isNull);
    await expectLater(s.setup.answer({'choice': 'mirror'}), throwsStateError);
  });
}
