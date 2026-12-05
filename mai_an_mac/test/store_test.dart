import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/features.dart';
import '../src/health.dart';
import '../src/home.dart';
import '../src/library_link.dart';
import '../src/reports.dart';
import '../src/server.dart';
import '../src/store.dart';
import '../src/transfers.dart';

/// Step 6a: companion.db replaces the Mac's JSON files.

late Directory tmp;

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('maian_store_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('the store', () {
    test('a new database gets the whole schema', () {
      final s = Store.open('${tmp.path}/a.db');
      expect(s.db.userVersion, Store.version);
      final tables = {
        for (final r in s.db.select(
          "SELECT name FROM sqlite_master WHERE type = 'table'",
        ))
          r['name'],
      };
      expect(
        tables,
        containsAll([
          'settings',
          'meta',
          'tracks',
          'tracks_fts',
          'playlists',
          'playlist_tracks',
          'health_samples',
          'features',
          'reports',
          'transfers',
          'received',
          'sent',
          'sessions',
          'update_history',
          'library_ops',
        ]),
      );
      expect(s.db.select('PRAGMA journal_mode').first.values.first, 'wal');
      s.close();
    });

    test('values and lists round-trip', () {
      final s = Store.open('${tmp.path}/a.db');
      s.setValue('settings', 'token', 'abc');
      s.setValue('settings', 'notify', false);
      s.setValue('meta', 'm', {'x': 1});
      s.saveList('sent', [
        {'id': 'a'},
        {'id': 'b'},
      ]);
      s.close();
      final again = Store.open('${tmp.path}/a.db');
      expect(again.values('settings'), {'token': 'abc', 'notify': false});
      expect(again.value('meta', 'm'), {'x': 1});
      expect(again.list('sent').map((r) => r['id']), ['a', 'b']);
      again.setValue('settings', 'token', null);
      expect(again.value('settings', 'token'), isNull);
      expect(() => again.list('nope'), throwsArgumentError);
    });

    test('a failing nested transaction undoes only its own writes', () {
      final s = Store.open('${tmp.path}/a.db');
      s.tx(() {
        s.setValue('meta', 'outer', 1);
        expect(
          () => s.tx(() {
            s.setValue('meta', 'inner', 2);
            throw StateError('no');
          }),
          throwsStateError,
        );
      });
      expect(s.value('meta', 'outer'), 1);
      expect(s.value('meta', 'inner'), isNull);
      expect(s.db.autocommit, true);
    });

    test('snapshots are whole databases, the newest few kept', () {
      final s = Store.open('${tmp.path}/a.db');
      s.setValue('settings', 'token', 'abc');
      final dir = Directory('${tmp.path}/snaps');
      for (var i = 0; i < Store.keepSnapshots + 2; i++) {
        s.snapshotTo(dir, 'n$i');
      }
      final files = dir.listSync().whereType<File>().toList();
      expect(files, hasLength(Store.keepSnapshots));
      final copy = Store.open(files.first.path);
      expect(copy.value('settings', 'token'), 'abc');
    });
  });

  group('importing the JSON files', () {
    late String root;
    late String audio;

    setUp(() {
      root = '${tmp.path}/home';
      Directory('$root/updates').createSync(recursive: true);
      Directory('$root/reports').createSync(recursive: true);
      audio = '${tmp.path}/a.flac';
      File(audio).writeAsBytesSync([1, 2, 3]);
      void write(String name, Object v) =>
          File('$root/$name').writeAsStringSync(jsonEncode(v));
      write('state.json', {
        'token': 'tok123',
        'receive_dir': '/r',
        'notify': false,
        'reports_seen_at': 5,
      });
      write('transfers.json', [
        {'id': 't1', 'path': audio, 'title': 'A'},
        {'id': 't2', 'path': '/gone.flac', 'title': 'Gone'},
      ]);
      write('received.json', [
        {'name': 'a.flac', 'path': audio, 'at': 2},
        {'name': 'gone.flac', 'path': '/gone.flac', 'at': 1},
      ]);
      write('sent.json', [
        {'id': 's1', 'title': 'X', 'at': 3},
      ]);
      File('$root/features.jsonl').writeAsStringSync(
        '${jsonEncode({'path': '/p/a.wav', 'bpm': 120, 'features_version': featuresVersion})}\n'
        '${jsonEncode({'path': '/p/old.wav', 'bpm': 90, 'features_version': 1})}\n'
        '${jsonEncode({'path': '/p/a.wav', 'bpm': 121, 'features_version': featuresVersion})}\n'
        '{"path": "/p/torn',
      );
      File('$root/health.jsonl').writeAsStringSync(
        '${jsonEncode({'t': 1000, 'battery': 82, 'free': 44, 'tracks': 1226})}\n'
        '${jsonEncode({'t': 2000, 'battery': 76.5, 'seconds': 275844})}\n',
      );
      write('health_latest.json', {
        'at': 2000,
        'name': 'Pixel 8',
        'battery': {'level': 76},
      });
      write('sessions.json', [
        {'device': 'Pixel 8', 'start': 1, 'last': 9, 'end': null},
      ]);
      write('library.json', {
        'rev': 'r9',
        'at': 1796129740789,
        'device': 'Pixel 8',
        'playlists': [
          {
            'id': 4,
            'name': 'Road',
            'color': '#FF8800',
            'created': 17,
            'paths': ['/m/b.m4a', '/m/a.m4a'],
          },
        ],
        'tracks': [
          {
            'p': '/m/a.m4a',
            't': 'Hide And Seek',
            'a': '163Margs, Digga D',
            'al': 'Hide And Seek',
            'd': 125,
            'f': 'M4A',
          },
          {
            'p': '/m/b.m4a',
            't': 'redrum',
            'a': '21 Savage',
            'al': 'american dream',
            'd': 271,
            'f': 'M4A',
          },
        ],
      });
      write('library_ops.json', {
        'seq': 3,
        'pending': [
          {'id': 'e3', 'op': 'rename', 'playlist': 4, 'name': 'Trip', 'at': 1},
        ],
      });
      write('updates/history.json', [
        {'target': 'app', 'version_name': '1.0', 'sha256': 'x', 'at': 1},
      ]);
      final report = {
        'id': '1700-bug',
        'at': 1700,
        'kind': 'bug',
        'device': 'Pixel 8',
        'text': 'It broke\nbadly',
        'error': '',
        'logs': ['a', 'b'],
      };
      write('reports/1700-bug.json', report);
    });

    test('every file lands in companion.db and is renamed', () {
      final home = MaiAnHome(root);
      final settings = Settings.load(home);
      expect(settings.token, 'tok123');
      expect(settings.receiveDir, '/r');
      expect(settings.notify, false);

      final srv = CompanionServer(
        home: home,
        settings: settings,
        port: 0,
        beaconUdpPort: 0,
      );
      srv.cache.load();
      srv.queue.load();
      expect(srv.token, 'tok123', reason: 'the pairing survives');
      expect(srv.queue.items.map((t) => t['id']), ['t1']);
      expect(srv.cache.get('/p/a.wav')?['bpm'], 121);
      expect(srv.cache.get('/p/old.wav'), isNull, reason: 'stale version');
      expect(srv.cache.length, 2);

      final h = srv.health;
      expect(h.latest?['name'], 'Pixel 8');
      expect(h.history, [
        {'t': 1000, 'battery': 82, 'free': 44, 'tracks': 1226},
        {'t': 2000, 'battery': 76.5, 'seconds': 275844},
      ]);
      expect(h.sessions.single['end'], 9);

      final lib = srv.library;
      expect(lib.rev, 'r9');
      expect(lib.device, 'Pixel 8');
      expect(lib.at, 1796129740789);
      expect(lib.catalogue.keys, ['/m/a.m4a', '/m/b.m4a']);
      expect(lib.playlists.single['paths'], ['/m/b.m4a', '/m/a.m4a']);
      expect(lib.playlists.single['color'], '#FF8800');
      expect(lib.pending.single['id'], 'e3');
      expect(
        lib.enqueue({'op': 'color', 'playlist': 4, 'color': '#00ff00'})['id'],
        'e4',
        reason: 'the op counter carried over',
      );

      expect(srv.updates.history.single['version_name'], '1.0');
      expect(srv.reports.items.single['title'], 'It broke');

      for (final f in [
        'state.json',
        'transfers.json',
        'features.jsonl',
        'health.jsonl',
        'health_latest.json',
        'sessions.json',
        'library.json',
        'library_ops.json',
        'updates/history.json',
      ]) {
        expect(File('$root/$f').existsSync(), false, reason: f);
        expect(File('$root/$f.imported').existsSync(), true, reason: f);
      }
      // Report attachments stay files.
      expect(File('$root/reports/1700-bug.json').existsSync(), true);
    });

    test('received and sent come back through a start', () async {
      final home = MaiAnHome(root);
      final srv = CompanionServer(
        home: home,
        settings: Settings.load(home),
        port: 0,
        beaconUdpPort: 0,
      );
      await srv.start();
      try {
        expect(srv.received.map((r) => r['name']), ['a.flac']);
        expect(srv.sent.single['id'], 's1');
        expect(File('$root/received.json.imported').existsSync(), true);
        expect(File('$root/sent.json.imported').existsSync(), true);
      } finally {
        await srv.stop();
      }
    });

    test('a second launch reads the database, not the files', () {
      final home = MaiAnHome(root);
      Settings.load(home).set('quality', 'alac');
      LibraryLink(home);
      // A stray legacy file appearing later is imported over the old rows,
      // never merged: the import replaces what it writes.
      File('$root/state.json').writeAsStringSync(jsonEncode({'token': 'new'}));
      final again = MaiAnHome(root);
      final s = Settings.load(again);
      expect(s.token, 'new');
      expect(s.get('quality'), isNull);
      expect(LibraryLink(again).catalogue, hasLength(2));
    });

    test('a corrupt file imports as nothing and leaves no half rows', () {
      File('$root/library.json').writeAsStringSync(
        jsonEncode({
          'rev': 'r1',
          'at': 5,
          'device': 'P',
          // Tracks fine, playlists of the wrong shape: _take throws late.
          'tracks': [
            {'p': '/m/a.m4a', 't': 'A'},
          ],
          'playlists': 7,
        }),
      );
      File('$root/state.json').writeAsStringSync('{"token": "tok');
      final home = MaiAnHome(root);
      expect(Settings.load(home).token, isNull);
      final lib = LibraryLink(home);
      expect(lib.known, false);
      expect(lib.catalogue, isEmpty);
      expect(
        home.store.db.select('SELECT count(*) AS n FROM tracks').first['n'],
        0,
      );
      expect(File('$root/library.json.imported').existsSync(), true);
    });
  });

  group('the library copy', () {
    Map<String, Object?> snap(String rev, {String artist = 'Ana'}) => {
      'rev': rev,
      'playlists': [
        {
          'id': 1,
          'name': 'Road trip',
          'paths': ['/m/b.flac', '/m/a.flac', '/m/a.flac'],
        },
        {'id': 2, 'name': 'Calm', 'paths': <String>[]},
      ],
      'tracks': [
        {'p': '/m/a.flac', 't': 'Alpha', 'a': artist, 'al': 'One', 'd': 200},
        {'p': '/m/b.flac', 't': 'Beta', 'a': 'Ben', 'al': 'Two', 'd': 100},
        {'p': '/m/Ω/c.flac', 't': 'Γάμμα', 'a': 'Ο Δρόμος', 'al': 'Ε', 'd': 1},
      ],
    };

    test('a snapshot persists, renames included', () {
      final home = MaiAnHome('${tmp.path}/h');
      LibraryLink(home).ingest(snap('r1'), device: 'P');
      LibraryLink(home).ingest(snap('r2', artist: 'Anastasia'), device: 'P');
      final again = LibraryLink(MaiAnHome('${tmp.path}/h'));
      expect(again.rev, 'r2');
      expect(again.catalogue['/m/a.flac']?['a'], 'Anastasia');
      // By name, as the phone lists them (deltas don't carry an order).
      expect(again.playlists.map((p) => p['name']), ['Calm', 'Road trip']);
      expect(again.playlists.last['paths'], [
        '/m/b.flac',
        '/m/a.flac',
        '/m/a.flac',
      ]);
      expect(again.search('anastasia').single['p'], '/m/a.flac');
      expect(again.search('Ana'), hasLength(1), reason: 'the old name left');
    });

    test('only changed tracks are rewritten; gone ones are deleted', () {
      final home = MaiAnHome('${tmp.path}/h');
      final l = LibraryLink(home)..ingest(snap('r1'), device: 'P');
      final db = home.store.db;
      int rowid(String p) =>
          db.select('SELECT rowid FROM tracks WHERE path = ?', [
                p,
              ]).first['rowid']
              as int;
      final b = rowid('/m/b.flac');
      final s2 = snap('r2', artist: 'Anna');
      (s2['tracks'] as List).removeLast();
      l.ingest(s2, device: 'P');
      expect(rowid('/m/b.flac'), b, reason: 'untouched row kept');
      expect(db.select('SELECT count(*) AS n FROM tracks').first['n'], 2);
      expect(l.search('γάμμα'), isEmpty);
    });

    test('search: every word a substring, short words too, any script', () {
      final l = LibraryLink(MaiAnHome('${tmp.path}/h'))
        ..ingest(snap('r1'), device: 'P');
      expect(l.search('alp one').single['p'], '/m/a.flac');
      expect(l.search('BEN two').single['p'], '/m/b.flac');
      expect(l.search('be'), hasLength(1), reason: 'under three letters');
      expect(l.search('δρόμος').single['p'], '/m/Ω/c.flac');
      expect(l.search('c.flac').single['t'], 'Γάμμα');
      expect(l.search('flac'), hasLength(3));
      expect(l.search('flac', limit: 2), hasLength(2));
      expect(l.search('"quoted'), isEmpty);
      expect(l.search('alpha beta'), isEmpty);
      expect(l.search('   '), isEmpty);
    });

    test('browsing: sorted, filtered, paged; groups; play history', () {
      final l =
          LibraryLink(
            MaiAnHome('${tmp.path}/h'),
            now: () => DateTime.fromMillisecondsSinceEpoch(1000000 * 1000),
          )..ingest({
            ...snap('r1'),
            'plays': [
              {'id': 1, 'p': '/m/a.flac', 'at': 999000, 'e': 'completed'},
              {'id': 2, 'p': '/m/a.flac', 'at': 999500, 'e': 'completed'},
              {'id': 3, 'p': '/m/b.flac', 'at': 999900, 'e': 'skipped', 's': 4},
              {'id': 4, 'p': '/gone.flac', 'at': 1, 'e': 'completed'},
              {'id': 5, 'p': '/m/b.flac', 'at': 999800, 'e': 'played'},
            ],
          }, device: 'P');
      // Listens only: not the skip, not the assistant's pick.
      expect(l.plays, 3);
      List<String?> titles(Map r) => [
        for (final t in r['rows'] as List) t['t'],
      ];
      expect(titles(l.browse(sort: 'title')), ['Alpha', 'Beta', 'Γάμμα']);
      expect(titles(l.browse(sort: 'time', desc: true)), [
        'Alpha',
        'Beta',
        'Γάμμα',
      ]);
      expect(l.browse()['seconds'], 301);
      // Last played first; a song never played sinks either way.
      expect(titles(l.browse(sort: 'played', desc: true)), [
        'Beta',
        'Alpha',
        'Γάμμα',
      ]);
      expect(titles(l.browse(sort: 'played')), ['Alpha', 'Beta', 'Γάμμα']);
      final byTitle = {
        for (final t in l.browse(sort: 'title')['rows'] as List)
          t['t']: t['lp'],
      };
      expect(byTitle, {'Alpha': 999500000, 'Beta': 999900000, 'Γάμμα': null});
      expect(titles(l.browse(artist: 'Ben')), ['Beta']);
      expect(titles(l.browse(query: 'one')), ['Alpha']);
      final page = l.browse(sort: 'title', offset: 1, limit: 1);
      expect(
        [page['total'], titles(page)],
        [
          3,
          ['Beta'],
        ],
      );
      expect(
        [
          for (final g in l.groups('album'))
            [g['name'], g['artist'], g['count']],
        ],
        [
          ['One', 'Ana', 1],
          ['Two', 'Ben', 1],
          ['Ε', 'Ο Δρόμος', 1],
        ],
      );
      final recent = l.history()['rows'] as List;
      expect(
        [for (final r in recent) r['p']],
        ['/m/b.flac', '/m/b.flac', '/m/a.flac', '/m/a.flac', '/gone.flac'],
      );
      expect(recent.first['t'], 'Beta');
      expect(recent.first['at'], 999900000);
      expect(recent.last['missing'], true);
      // Skips and picks don't count; plays older than the window neither.
      final top = l.history(top: true, days: 1)['rows'] as List;
      expect(
        [
          for (final r in top) [r['p'], r['n']],
        ],
        [
          ['/m/a.flac', 2],
        ],
      );
    });
  });

  test('transfers, health and reports keep their rows across launches', () {
    final root = '${tmp.path}/h';
    final f = File('${tmp.path}/x.flac')..writeAsBytesSync([1]);
    TransferQueue(MaiAnHome(root))
      ..load()
      ..addAll([
        {'id': 'q1', 'path': f.path},
      ]);
    final q = TransferQueue(MaiAnHome(root))..load();
    expect(q.items.single['id'], 'q1');

    var now = DateTime(2026, 12, 1);
    final h = PhoneHealth(MaiAnHome(root), now: () => now);
    for (var i = 0; i < 3; i++) {
      h.record({
        'battery': {'level': 50 + i},
      }, 'P');
      now = now.add(PhoneHealth.sampleEvery);
    }
    final h2 = PhoneHealth(MaiAnHome(root), now: () => now);
    expect(h2.history.map((s) => s['battery']), [50, 51, 52]);
    expect((h2.latest?['battery'] as Map)['level'], 52);

    final home = MaiAnHome(root);
    final r = ProblemReports(home, Settings.load(home), keep: 2);
    for (final t in ['one', 'two', 'three']) {
      r.add({'text': t}, device: 'P');
    }
    final r2 = ProblemReports(home, Settings.load(home));
    expect(r2.items.map((x) => x['title']), ['three', 'two']);
  });
}
