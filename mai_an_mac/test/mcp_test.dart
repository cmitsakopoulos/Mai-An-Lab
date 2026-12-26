// Your library from any tool (4.1, step 3.1): the MCP tools on a phone
// snapshot plus a Mac folder, the protocol, the HTTP endpoint's gate and
// the `maian mcp` stdio bridge.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/metadata_objects.dart';
import 'package:mai_an_core/tagger.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/library_link.dart';
import '../src/library_where.dart';
import '../src/locations.dart';
import '../src/mcp.dart';
import '../src/mcp_bridge.dart';
import '../src/playback.dart';
import '../src/server.dart';
import '../src/song_page.dart';
import '../src/ui_server.dart';
import 'helpers/memory_vault.dart';
import 'seed_library.dart';

Map<String, Object?> _snapshot(List<Map<String, Object?>> songs) => {
  'rev': 'r',
  'epoch': 'e',
  'seq': 1,
  'loc': 'pixel',
  'playlists': const [],
  'tracks': [
    for (final s in songs)
      {
        'p': '/sdcard/${s['title']}.m4a',
        't': s['title'],
        'a': s['artist'],
        'al': s['album'],
        'd': 0,
        'u': s['u'],
        'f': 'M4A',
      },
  ],
  'songs': [
    for (final s in songs) {'rev': 1, 'd': 0.4, ...s},
  ],
};

void main() {
  late Directory tmp;
  late MaiAnHome home;
  late LibraryLink link;
  late McpTools tools;
  var changes = 0;

  setUp(() async {
    tmp = Directory.systemTemp.createTempSync('mcp');
    home = MaiAnHome('${tmp.path}/home');
    final music = '${tmp.path}/Music';
    Directory(music).createSync(recursive: true);
    link = LibraryLink(home);
    seedPhone(
      home,
      _snapshot([
        {'u': 's1', 'title': 'Hyperballad', 'artist': 'Björk', 'album': 'Post'},
        {'u': 's2', 'title': 'Isobel', 'artist': 'Björk', 'album': 'Post'},
      ]),
    );
    final p = '$music/Joga.m4a';
    File('../mai_an_core/test/fixtures/tagged.m4a').copySync(p);
    await tagFile(
      p,
      TrackMetadata(
        id: p,
        title: 'Jóga',
        artist: 'Björk',
        album: AlbumMetadata(
          id: 'a',
          album: 'Homogenic',
          artist: 'Björk',
          year: '1997',
          tracktotal: 10,
          disctotal: 1,
        ),
        tracknumber: 2,
        discnumber: 1,
      ),
    );
    final locs = MacLocations(home, findFp: false);
    final id = locs.add(music);
    while (locs.scanning(id)) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final where = LibraryWhere(home.catalogue);
    changes = 0;
    tools = McpTools(
      cat: home.catalogue,
      songs: SongPage(home.catalogue, MacPlayback(home)),
      where: where,
      library: link,
      onChange: () => changes++,
    );
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  int idOf(String title) =>
      home.catalogue.db.select('SELECT id FROM songs WHERE title = ?', [
            title,
          ]).first['id']
          as int;

  Map<String, Object?> call(String name, Map<String, Object?> args) =>
      tools.call(name, args, by: 'mcp:Claude Code')! as Map<String, Object?>;

  test('search: words, accents, where filters, paging', () {
    var r = call('search_songs', {'query': 'bjork'});
    expect(r['total'], 3);
    r = call('search_songs', {'query': 'JOGA homogenic'});
    final joga = (r['songs']! as List).single as Map;
    expect(joga['title'], 'Jóga');
    expect((joga['copies'] as List).single, {
      'place': 'Music',
      'kind': 'folder',
      'format': 'M4A',
    });
    r = call('search_songs', {'where': 'mac_only'});
    expect((r['songs']! as List).map((s) => (s as Map)['title']), ['Jóga']);
    r = call('search_songs', {'where': 'phone_only'});
    expect(r['total'], 2);
    r = call('search_songs', {'limit': 1, 'offset': 1});
    expect(r['total'], 3);
    expect(r['songs'], hasLength(1));
    expect(
      () => call('search_songs', {'where': 'everywhere'}),
      throwsA(isA<McpToolError>()),
    );
  });

  test('a song this Mac holds: read, edit, history, undo', () {
    final id = idOf('Jóga');
    var s = call('get_song', {'id': id});
    expect(s['editable_here'], isTrue);
    expect((s['fields']! as Map)['album'], 'Homogenic');
    expect((s['files']! as List).single, containsPair('codec', 'M4A'));

    final e = call('edit_song', {
      'id': id,
      'changes': {'genre': 'Electronic', 'track_no': '2'},
    });
    expect(e['changed'], isTrue);
    expect(changes, 1);
    s = call('get_song', {'id': id});
    expect((s['fields']! as Map)['genre'], 'Electronic');
    final h = (s['history']! as List).first as Map;
    expect(h['author'], 'mcp:Claude Code');
    expect(h['changes'], {
      'genre': [null, 'Electronic'],
    });

    final u = call('undo_edit', {'id': id, 'rev': h['rev']});
    expect(u['note'], 'Undone.');
    expect(home.catalogue.song(id)!['genre'], isNull);

    // Same values: nothing changes, no revision.
    expect(
      call('edit_song', {
        'id': id,
        'changes': {'album': 'Homogenic'},
      })['changed'],
      isFalse,
    );
    expect(
      () => call('edit_song', {
        'id': id,
        'changes': {'lyrics': 'x'},
      }),
      throwsA(isA<McpToolError>()),
    );
    expect(
      () => call('edit_song', {
        'id': id,
        'changes': {'track_no': 'two'},
      }),
      throwsA(isA<McpToolError>()),
    );
    expect(() => call('get_song', {'id': 9999}), throwsA(isA<McpToolError>()));
  });

  test(
    'a song from the phone is edited here; bulk changes are suggestions',
    () {
      final hyper = idOf('Hyperballad'), isobel = idOf('Isobel');
      // One library: the phone's song is the same song, edited where you are
      // (and the change travels to the phone).
      final e = call('edit_song', {
        'id': hyper,
        'changes': {'year': 1995, 'composer': 'Björk'},
      });
      expect(e['changed'], isTrue);
      expect('${home.catalogue.song(hyper)!['year']}', '1995');
      final back = call('undo_edit', {'id': hyper, 'rev': e['rev']});
      expect(back['note'], 'Undone.');
      expect(home.catalogue.song(hyper)!['year'], isNull);

      expect(
        call('suggest_changes', {
          'songs': [
            {
              'id': hyper,
              'changes': {'year': 1995, 'composer': 'Björk'},
            },
          ],
        })['suggested'],
        2,
      );

      final b = call('suggest_changes', {
        'songs': [
          {
            'id': isobel,
            'changes': {'year': 1995},
          },
          {
            'id': hyper,
            'changes': {'year': 1995}, // already suggested
          },
          {
            'id': idOf('Jóga'),
            'changes': {'artwork': 'x'},
          },
          {
            'id': 9999,
            'changes': {'year': 1},
          },
        ],
      });
      expect(b['suggested'], 1);
      expect(b['problems'], hasLength(2));
      final open = home.catalogue.openProposals();
      expect(open, hasLength(3));
      expect(open.every((p) => p['source'] == 'mcp:Claude Code'), isTrue);
      expect(open.every((p) => p['file_id'] == null), isTrue);
      // The listener accepts one on a Mac song… (here: none are; the phone's
      // go through its editor, so the Mac only closes them).
      home.catalogue.rejectProposal(open.first['id'] as int);
      expect(home.catalogue.openProposals(), hasLength(2));
    },
  );

  test('gaps and duplicates', () {
    expect(call('find_gaps', {'kind': 'not_on_phone'})['total'], 1);
    expect(call('find_gaps', {'kind': 'only_on_phone'})['total'], 2);
    expect(call('find_gaps', {'kind': 'missing_year'})['total'], 2);
    expect(call('find_gaps', {'kind': 'missing_genre'})['total'], 3);
    expect(call('find_gaps', {'kind': 'low_bitrate'})['total'], 1);
    expect(
      () => call('find_gaps', {'kind': 'everything'}),
      throwsA(isA<McpToolError>()),
    );
    var d = call('find_duplicates', {});
    expect((d['same_artist_and_title']! as Map)['total'], 0);

    // The phone gets its own Jóga, on another album: it may be the same
    // recording, so the two stay songs of their own until someone says.
    seedPhone(
      home,
      _snapshot([
        {'u': 's3', 'title': 'Joga', 'artist': 'bjork', 'album': 'Live'},
      ]),
    );
    d = call('find_duplicates', {});
    final g = d['same_artist_and_title']! as Map;
    expect(g['total'], 1);
    expect(
      ((g['groups']! as List).single as List).map((s) => (s as Map)['title']),
      unorderedEquals(['Jóga', 'Joga']),
    );
  });

  test('listening counts the phone\'s and this Mac\'s plays', () {
    MacPlayback(home).played('song:${idOf('Jóga')}', seconds: 200);
    final l = call('listening', {'days': 7});
    expect(l['listens'], 1);
    expect(((l['top_songs']! as List).single as Map)['t'], 'Jóga');
  });

  test('the protocol: initialize, list, call, errors', () {
    final ep = McpEndpoint(tools, version: '4.1.0');
    final init = ep.handle({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {
        'protocolVersion': '2025-03-26',
        'clientInfo': {'name': 'Claude Desktop'},
        'capabilities': {},
      },
    });
    final r = init.reply!['result']! as Map;
    expect(r['protocolVersion'], '2025-03-26');
    expect((r['serverInfo']! as Map)['name'], 'mai-an');
    expect(init.session, isNotNull);
    expect(
      ep.handle({
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      }, session: init.session).reply,
      isNull,
    );
    final list = ep.handle({
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'tools/list',
    }, session: init.session).reply!;
    final names = [
      for (final t in ((list['result']! as Map)['tools'] as List))
        (t as Map)['name'],
    ];
    expect(names, contains('search_songs'));
    expect(names, hasLength(8));

    final id = idOf('Jóga');
    final ok = ep.handle({
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/call',
      'params': {
        'name': 'edit_song',
        'arguments': {
          'id': id,
          'changes': {'genre': 'Trip hop'},
        },
      },
    }, session: init.session).reply!;
    expect((ok['result']! as Map)['isError'], isFalse);
    expect(
      home.catalogue.history(id).first['author'],
      'mcp:Claude Desktop',
      reason: 'the client is the author',
    );
    expect(ep.used['Claude Desktop'], containsPair('writes', 1));

    final bad = ep.handle({
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': {
        'name': 'get_song',
        'arguments': {'id': 'x'},
      },
    }).reply!;
    expect((bad['result']! as Map)['isError'], isTrue);
    expect(
      (ep.handle({'jsonrpc': '2.0', 'id': 5, 'method': 'nope'}).reply!['error']
          as Map)['code'],
      -32601,
    );
    // An unknown protocol version gets ours.
    expect(
      ((ep.handle({
            'jsonrpc': '2.0',
            'id': 6,
            'method': 'initialize',
            'params': {'protocolVersion': '1999-01-01'},
          }).reply!['result'])
          as Map)['protocolVersion'],
      McpEndpoint.protocols.first,
    );
  });

  test('over HTTP: off, key, origin, sessions; and the stdio bridge', () async {
    final settings = Settings.load(home)..set('receive_dir', '${tmp.path}/r');
    final srv = CompanionServer(
      home: home,
      settings: settings,
      port: 0,
      pin: '4821',
      deviceName: 'Mac',
      trustLoopback: false,
      beaconUdpPort: 0,
      beaconTargets: const [],
      downloadCredentialVault: MemoryVault(),
    )..notifier = (_, _) {};
    await srv.start();
    addTearDown(srv.stop);
    final ui = UiServer(srv, port: 0);
    await ui.start();
    addTearDown(ui.stop);
    final c = HttpClient();
    addTearDown(() => c.close(force: true));

    Future<(int, String, String?)> post(
      Object body, {
      String? key,
      String? origin,
      String? session,
    }) async {
      final req = await c.postUrl(Uri.parse('http://127.0.0.1:${ui.port}/mcp'));
      req.headers.contentType = ContentType.json;
      if (key != null) req.headers.set('authorization', 'Bearer $key');
      if (origin != null) req.headers.set('origin', origin);
      if (session != null) req.headers.set('mcp-session-id', session);
      req.write(jsonEncode(body));
      final resp = await req.close();
      return (
        resp.statusCode,
        await utf8.decodeStream(resp),
        resp.headers.value('mcp-session-id'),
      );
    }

    const ping = {'jsonrpc': '2.0', 'id': 1, 'method': 'ping'};
    expect((await post(ping)).$1, 403, reason: 'off until turned on');
    srv.mcpKey.set(true);
    final key = srv.mcpKey.read()!;
    expect(key, hasLength(64));
    expect(
      (await home.mcpKeyFile.stat()).modeString(),
      'rw-------',
      reason: 'only this user reads the key',
    );
    expect((await post(ping)).$1, 401);
    expect((await post(ping, key: 'x' * 64)).$1, 401);
    expect(
      (await post(ping, key: key, origin: 'https://evil.example')).$1,
      403,
    );
    final init = await post({
      'jsonrpc': '2.0',
      'id': 1,
      'method': 'initialize',
      'params': {
        'protocolVersion': '2025-06-18',
        'clientInfo': {'name': 'curl'},
      },
    }, key: key);
    expect(init.$1, 200);
    expect(init.$3, isNotNull);
    final note = await post(
      {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
      key: key,
      session: init.$3,
    );
    expect(note.$1, 202);
    final batch = await post(
      [
        ping,
        {
          'jsonrpc': '2.0',
          'id': 2,
          'method': 'tools/call',
          'params': {
            'name': 'search_songs',
            'arguments': {'query': 'isobel'},
          },
        },
      ],
      key: key,
      session: init.$3,
    );
    final replies = jsonDecode(batch.$2) as List;
    expect(replies, hasLength(2));
    final text =
        (((replies[1] as Map)['result'] as Map)['content'] as List).first
            as Map;
    expect(jsonDecode(text['text'] as String)['total'], 1);

    // The bridge: one line in, one line out; a notification has no answer.
    final input = StreamController<List<int>>();
    final out = _Lines();
    final done = mcpBridge(
      home,
      port: ui.port,
      input: input.stream,
      output: out.sink,
    );
    for (final m in [
      {
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': {
          'clientInfo': {'name': 'Claude Code'},
        },
      },
      {'jsonrpc': '2.0', 'method': 'notifications/initialized'},
      {
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'tools/call',
        'params': {
          'name': 'find_gaps',
          'arguments': {'kind': 'not_on_phone'},
        },
      },
    ]) {
      input.add(utf8.encode('${jsonEncode(m)}\n'));
    }
    input.add(utf8.encode('not json\n'));
    await input.close();
    await done;
    final lines = out.lines.map(jsonDecode).cast<Map>().toList();
    expect(lines, hasLength(3));
    expect(lines[0]['id'], 1);
    expect(lines[1]['id'], 2);
    expect(srv.mcp.used.keys, contains('Claude Code'));
    expect((lines[2]['error'] as Map)['code'], -32700);

    // Turned off: the key goes, and the bridge says how to turn it on.
    srv.mcpKey.set(false);
    expect(home.mcpKeyFile.existsSync(), isFalse);
    final out2 = _Lines();
    await mcpBridge(
      home,
      port: ui.port,
      input: Stream.value(utf8.encode('${jsonEncode(ping)}\n')),
      output: out2.sink,
    );
    expect(
      ((jsonDecode(out2.lines.single) as Map)['error'] as Map)['message'],
      contains('Settings'),
    );
  });
}

/// Collects what the bridge writes, line by line.
class _Lines {
  final _buf = StringBuffer();
  late final IOSink sink = IOSink(_Into(_buf));
  List<String> get lines =>
      _buf.toString().split('\n').where((l) => l.isNotEmpty).toList();
}

class _Into implements StreamConsumer<List<int>> {
  _Into(this.buf);
  final StringBuffer buf;
  @override
  Future<void> addStream(Stream<List<int>> s) async {
    await for (final b in s) {
      buf.write(utf8.decode(b));
    }
  }

  @override
  Future<void> close() async {}
}
