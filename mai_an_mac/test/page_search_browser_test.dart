import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import '../src/ui_server.dart';

const _chromeEnv = 'MAIAN_TEST_CHROME';
typedef Json = Map<String, Object?>;

Future<Object?> _json(HttpClient client, Uri url, [Json? body]) async {
  final request = body == null
      ? await client.getUrl(url)
      : await client.postUrl(url);
  if (body != null) {
    request.headers.contentType = ContentType.json;
    request.write(jsonEncode(body));
  }
  final response = await request.close();
  final text = await utf8.decodeStream(response);
  expect(response.statusCode, 200, reason: text);
  return jsonDecode(text);
}

class _Browser {
  _Browser(this.socket) {
    socket.listen((data) {
      final frame = jsonDecode(data as String) as Json;
      final reply = pending.remove(frame['id']);
      if (reply == null) return;
      if (frame['error'] case final error?) {
        reply.completeError(StateError('$error'));
      } else {
        reply.complete(frame['result'] as Json);
      }
    });
  }

  final WebSocket socket;
  final pending = <int, Completer<Json>>{};
  int _sequence = 0;

  Future<Json> send(String method, [Json params = const {}]) {
    final id = ++_sequence;
    final reply = pending[id] = Completer<Json>();
    socket.add(jsonEncode({'id': id, 'method': method, 'params': params}));
    return reply.future.timeout(const Duration(seconds: 6));
  }

  Future<Object?> eval(String expression) async {
    final response = await send('Runtime.evaluate', {
      'expression': expression,
      'returnByValue': true,
    });
    expect(response['exceptionDetails'], isNull, reason: expression);
    return (response['result'] as Json)['value'];
  }

  Future<void> waitFor(String expression) async {
    final deadline = DateTime.now().add(const Duration(seconds: 7));
    while (DateTime.now().isBefore(deadline)) {
      if (await eval('Boolean($expression)') == true) return;
      await Future<void>.delayed(const Duration(milliseconds: 35));
    }
    fail('Page never satisfied $expression');
  }

  Future<void> click(String selector) async {
    final query = 'document.querySelector(${jsonEncode(selector)})';
    await waitFor('$query && !$query.disabled');
    await eval('$query.click()');
  }

  Future<void> text(String selector, String text) => waitFor(
    'document.querySelector(${jsonEncode(selector)})?.textContent.includes(${jsonEncode(text)})',
  );
}

class _Phone {
  _Phone(this.socket) {
    socket.listen((data) {
      final call = jsonDecode(data as String) as Json;
      if (call['t'] != 'call') return;
      final method = call['m'];
      final params = call['p'] as Json;
      switch (method) {
        case 'search.vpn':
          reply(call, {'vpnUp': true});
        case 'search.landing':
          reply(call, {});
        case 'search.palette':
          reply(call, {
            'style': 'category',
            'accent': '#FFD60A',
            'sources': {
              'qobuz': '#4C8DFF',
              'deezer': '#B26BFF',
              'soulseek': '#3DBE7A',
            },
          });
        case 'downloads.subscribe':
          reply(call, {
            'sub': 'fixture-downloads',
            'state': {'soulseek': state()},
          });
        case 'downloads.targets':
          reply(call, {
            'targets': [
              {
                'uid': 'p',
                'name': 'Fixture phone',
                'kind': 'phone',
                'can': ['soulseek', 'qobuz'],
                'reachable': true,
                'vpn': 'on',
              },
              {
                'uid': 's',
                'name': 'Server',
                'kind': 'server',
                'can': ['soulseek', 'qobuz'],
                'reachable': true,
                'vpn': 'on',
              },
            ],
            'defaults': {'soulseek': 's', 'qobuz': 'p'},
            'defaultTier': 'mp3',
          });
        case 'soulseek.search':
          search = call;
          emitRows([_track], view: params['view'] as String);
        case 'search.rows':
          final view = params['view'] as String;
          final refine = params['refine'] as Json;
          final rows = params['source'] == 'qobuz'
              ? [_onlineAlbum]
              : view == 'folders'
              ? [_folder, _incomplete]
              : [_better, _track];
          reply(call, {
            ...ranked(refine['text'] == '' ? rows : [], view),
            'source': params['source'],
            'total': rows.length,
          });
        case 'search.online':
          reply(call, {
            'searchId': call['id'],
            'items': [_onlineAlbum],
          });
        case 'search.album_tracks':
          expect(params['albumId'], _onlineAlbum['id']);
          reply(call, {
            'items': [_onlineTrack],
          });
        case 'soulseek.download':
          downloads.add(params);
          reply(call, {
            'queued': 1,
            'soulseek': state([_failed(search!['id'] as String)]),
          });
        case 'soulseek.try_else':
          retries.add(params);
          reply(call, {
            'queued': 1,
            'from': 'sine_library',
            'soulseek': state([
              _failed(search!['id'] as String),
              {
                'id': 'replacement',
                'username': 'sine_library',
                'filename': _alternateFile['filename'],
                'basename': 'Overtones',
                'state': 'transferring',
                'bytes': 42,
                'size': 100,
                'groupId': _folder['group_id'],
                'searchId': search!['id'],
                'say': {
                  'line': 'Downloading on Server — 42%',
                  'tone': 'working',
                },
              },
            ]),
          });
        case 'jobs.run_here':
          handovers.add(params);
          reply(call, {
            'state': {'soulseek': state()},
          });
        default:
          reply(call, {});
      }
    });
  }

  final WebSocket socket;
  final downloads = <Json>[];
  final retries = <Json>[];
  final handovers = <Json>[];
  Json? search;

  void send(Json value) => socket.add(jsonEncode(value));
  void reply(Json call, Json data) =>
      send({'t': 'result', 'id': call['id'], 'ok': true, 'data': data});
  Json state([List<Json> transfers = const []]) => {
    'phase': 'online',
    'enabled': true,
    'connected': true,
    'transfers': transfers,
  };
  Json ranked(List<Json> rows, String view) => {
    'kind': 'rows',
    'source': 'soulseek',
    'view': view,
    'total': rows.length,
    'shown': rows.length,
    'files': rows.length,
    'responses': 2,
    'rows': rows,
  };
  void emitRows(List<Json> rows, {String view = 'files'}) =>
      send({'t': 'event', 'sub': search!['id'], 'data': ranked(rows, view)});
}

const _file = {
  'filename': 'Frequency Studies\\01 Overtones.flac',
  'basename': 'Overtones',
  'extension': 'flac',
  'bitDepth': 16,
  'isLossless': true,
  'size': 100,
};
final _alternateFile = {
  ..._file,
  'filename': 'Different folder\\01 Overtones.flac',
};
const _peer = {'username': 'tone_archive', 'free_slot': true, 'file': _file};
final _alternate = {
  'username': 'sine_library',
  'free_slot': false,
  'queue_length': 3,
  'file': _alternateFile,
};
final _track = {
  ..._peer,
  'id': 'g:track',
  'group_id': 'g:track',
  'source': 'soulseek',
  'media_type': 'track',
  'ui_title': 'Overtones',
  'ui_subtitle': 'Tone Ensemble',
  'lossless': true,
  'is_in_library': true,
  'source_count': 2,
  'best_source': 0,
  'sources': [_peer, _alternate],
};
final _better = {
  ..._track,
  'id': 'g:better',
  'group_id': 'g:better',
  'ui_title': 'Better match',
};
final _folder = {
  'id': 'g:folder',
  'group_id': 'g:folder',
  'source': 'soulseek',
  'media_type': 'album',
  'ui_title': 'Frequency Studies',
  'ui_subtitle': 'Tone Ensemble',
  'username': 'tone_archive',
  'free_slot': true,
  'num_tracks': 1,
  'lossless': true,
  'source_count': 2,
  'best_source': 0,
  'files': [_track],
  'sources': [
    {
      ..._peer,
      'files': [_track],
    },
    {
      ..._alternate,
      'files': [
        {..._track, 'file': _alternateFile},
      ],
    },
  ],
};
final _incomplete = {
  ..._folder,
  'id': 'g:incomplete',
  'group_id': 'g:incomplete',
  'incomplete': true,
  'source_count': 1,
};
const _onlineAlbum = {
  'id': 'online-album',
  'source': 'qobuz',
  'media_type': 'album',
  'ui_title': 'Streaming album',
  'artist': 'Tone Ensemble',
};
const _onlineTrack = {
  'id': 'online-track',
  'source': 'qobuz',
  'media_type': 'track',
  'ui_title': 'Streaming track',
  'artist': 'Tone Ensemble',
};

Json _failed(String searchId) => {
  'id': 'refused',
  'username': 'tone_archive',
  'filename': _file['filename'],
  'basename': 'Overtones',
  'groupId': 'g:folder',
  'searchId': searchId,
  'state': 'failed',
  'message': 'Raw engine diagnostic',
  'say': {
    'line': 'tone_archive declined the transfer.',
    'tone': 'problem',
    'action': 'trySomeoneElse',
    'actionLabel': 'Try someone else',
  },
};

void main() {
  final chrome = Platform.environment[_chromeEnv];
  test(
    'real Companion Search renders grouped rows and only recovers after confirmation',
    () async {
      final tmp = await Directory.systemTemp.createTemp('maian_search_page_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final home = MaiAnHome('${tmp.path}/home');
      final settings = Settings.load(home)
        ..set('receive_dir', '${tmp.path}/recv');
      final server = CompanionServer(
        home: home,
        settings: settings,
        port: 0,
        pin: '4821',
        deviceName: 'Fixture Mac',
        trustLoopback: false,
        beaconUdpPort: 0,
        beaconTargets: const [],
      )..notifier = (_, _) {};
      await server.start();
      addTearDown(server.stop);
      final ui = UiServer(server, port: 0);
      await ui.start();
      addTearDown(ui.stop);
      final http = HttpClient();
      addTearDown(() => http.close(force: true));
      final paired =
          await _json(
                http,
                Uri.parse('http://127.0.0.1:${server.port}/api/v1/pair'),
                {'pin': server.pin, 'device_name': 'Fixture phone'},
              )
              as Json;
      final phone = _Phone(
        await WebSocket.connect(
          'ws://127.0.0.1:${server.port}/api/v1/live',
          headers: {
            'authorization': 'Bearer ${paired['token']}',
            'x-device-name': 'Fixture%20phone',
            'x-link-protocol': '3',
          },
        ),
      );
      addTearDown(phone.socket.close);
      phone.send({
        't': 'hello',
        'v': 2,
        'device': 'Fixture phone',
        'can': {
          for (final name in [
            'search.online',
            'search.rows',
            'search.vpn',
            'search.palette',
            'search.landing',
            'search.album_tracks',
            'soulseek.state',
            'soulseek.search',
            'soulseek.download',
            'soulseek.try_else',
            'downloads.subscribe',
            'downloads.targets',
            'jobs.run_here',
          ])
            name: 1,
        },
      });

      final process = await Process.start(chrome!, [
        '--headless',
        '--disable-gpu',
        '--no-first-run',
        '--disable-background-networking',
        '--user-data-dir=${tmp.path}/browser',
        '--remote-debugging-port=0',
        'about:blank',
      ]);
      process.stdout.drain<void>();
      process.stderr.drain<void>();
      addTearDown(() async {
        process.kill();
        await process.exitCode.timeout(const Duration(seconds: 6));
      });
      final portFile = File('${tmp.path}/browser/DevToolsActivePort');
      final deadline = DateTime.now().add(const Duration(seconds: 7));
      while ((!portFile.existsSync() || portFile.lengthSync() == 0) &&
          DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 35));
      }
      final port = (await portFile.readAsLines()).first;
      final tabs =
          (await _json(http, Uri.parse('http://127.0.0.1:$port/json/list')))
              as List;
      final browser = _Browser(
        await WebSocket.connect(
          (tabs.first as Json)['webSocketDebuggerUrl'] as String,
        ),
      );
      addTearDown(browser.socket.close);
      await browser.send('Emulation.setDeviceMetricsOverride', {
        'width': 1140,
        'height': 900,
        'deviceScaleFactor': 1,
        'mobile': false,
      });
      await browser.send('Page.navigate', {'url': '${ui.url}/#search'});
      await browser.waitFor(
        "document.querySelector('#whoName')?.textContent === 'Fixture phone'",
      );
      expect(
        await browser.eval(
          "document.querySelector('#searchSrc').parentElement.id",
        ),
        'searchBox',
      );
      await browser.click('#searchSrc');
      await browser.click('.src-pop .mi:last-child');
      await browser.waitFor(
        "document.querySelector('#searchBox')?.dataset.src === 'soulseek'",
      );
      await browser.eval("document.documentElement.dataset.theme='dark'");
      await browser.waitFor(
        "getComputedStyle(document.querySelector('#searchSrc')).color === 'rgb(61, 190, 122)'",
      );
      await browser.waitFor(
        "document.querySelector('#searchBody')?.textContent.includes('Soulseek is online')",
      );
      await browser.eval(
        "{const q=document.querySelector('#searchQ'); q.value='frequency studies'; q.dispatchEvent(new Event('input',{bubbles:true}));}",
      );
      await browser.click('#searchGo');
      await browser.text(
        '#searchProgress',
        'Asking Soulseek… 2 people, 1 file',
      );
      await browser.text('.search-result:first-child', 'Overtones');
      phone.emitRows([_better, _track]);
      await browser.text('.search-better', '1 better match');
      await browser.text('.search-result:first-child', 'Overtones');
      await browser.click('.search-better button');
      await browser.text('.search-result:first-child', 'Better match');
      await browser.click('#searchProgress button');
      await browser.text('.search-result:first-child', 'Better match');
      await browser.click('#slskView [data-v="folders"]');
      await browser.text('.search-list', 'Incomplete');
      await browser.click('.search-toggle');
      await browser.text('.search-children .search-result', 'Overtones');
      await browser.text('.search-get', 'Get · High · on Server');
      await browser.send('Emulation.setDeviceMetricsOverride', {
        'width': 340,
        'height': 850,
        'deviceScaleFactor': 1,
        'mobile': false,
      });
      await browser.eval("document.documentElement.dataset.theme='light'");
      expect(
        await browser.eval(
          "getComputedStyle(document.querySelector('#searchSrc')).color",
        ),
        isNot('rgb(61, 190, 122)'),
      );
      expect(
        await browser.eval(
          'document.documentElement.scrollWidth <= innerWidth',
        ),
        true,
      );
      await browser.click('.search-get button');
      await browser.text('.sheet.open', 'converted to AAC 320');
      await browser.click('.sheet.open .primary');
      await browser.text(
        '.search-children .search-result.problem',
        'tone_archive declined the transfer.',
      );
      expect(phone.downloads.single, {
        'username': 'tone_archive',
        'files': [_file],
        'on': 's',
        'qualityTier': 'mp3',
        'groupId': 'g:folder',
        'searchId': phone.search!['id'],
      });
      expect(phone.retries, isEmpty);

      await browser.click('#searchActivity button:last-child');
      await browser.text('.sheet.open', 'tone_archive declined the transfer.');
      expect(
        await browser.eval(
          "document.querySelector('.sheet.open').textContent.includes('Raw engine diagnostic')",
        ),
        false,
      );
      await browser.click('.sheet.open .end button');
      await browser.text('[role="alertdialog"]', 'Try someone else');
      await browser.click('[role="alertdialog"] button.ghost');
      expect(phone.retries, isEmpty);
      await browser.click('.sheet.open .end button');
      await browser.click('[role="alertdialog"] button.primary');
      await browser.text('.sheet.open', 'Downloading on Server — 42%');
      expect(phone.retries.single, {'transferId': 'refused'});
      expect(phone.downloads, hasLength(1));
      await browser.click('.sheet.open [aria-label="Close"]');
      await browser.waitFor(
        "document.querySelector('.search-children [aria-label=\"Download progress, 42%\"]')",
      );

      await browser.click('.search-children [aria-label="More for Overtones"]');
      await browser.click('.sheet.open .search-menu button:last-child');
      await browser.text('#searchSelection', '1 selected');
      await browser.click('.search-children [type="checkbox"]');
      await browser.text('#searchSelection', '0 selected');
      await browser.click('#searchSelection [aria-label="Cancel selection"]');

      await browser.click('#searchFilters');
      await browser.eval(
        "{const f=document.querySelector('#searchFilter'); f.value='no match'; f.dispatchEvent(new Event('input',{bubbles:true}));}",
      );
      await browser.text('.search-empty', 'No results match these filters.');
      await browser.click('.search-empty button');
      await browser.text('.search-list', 'Frequency Studies');

      phone.send({
        't': 'event',
        'sub': 'fixture-downloads',
        'data': {
          'soulseek': phone.state(),
          'jobs': [
            {
              'jobId': 'job-1',
              'title': 'Frequency Studies',
              'source': 'soulseek',
              'phase': 'failed',
              'say': {
                'line': 'Server can’t download now: its VPN is off',
                'tone': 'problem',
                'action': 'downloadHere',
                'actionLabel': 'Download on this phone instead',
              },
            },
          ],
        },
      });
      await browser.text('#searchActivity', '1 failed');
      await browser.click('#searchActivity button:last-child');
      await browser.text(
        '.sheet.open',
        'Server can’t download now: its VPN is off',
      );
      expect(phone.handovers, isEmpty);
      await browser.click('.sheet.open .end button');
      await browser.text('.sheet.open', 'No downloads');
      expect(phone.handovers.single, {'jobId': 'job-1'});
      await browser.click('.sheet.open [aria-label="Close"]');

      await browser.eval(
        "import('/js/pages/search.js').then(page => page.searchOnline('tone ensemble','qobuz','album'))",
      );
      await browser.text('.search-list', 'Streaming album');
      await browser.click('.search-toggle');
      await browser.text('.search-children .search-result', 'Streaming track');
      await browser.send('Emulation.setDeviceMetricsOverride', {
        'width': 340,
        'height': 850,
        'deviceScaleFactor': 1,
        'mobile': false,
      });
      await browser.eval("document.documentElement.dataset.theme='light'");
      expect(
        await browser.eval(
          'document.documentElement.scrollWidth <= innerWidth',
        ),
        true,
      );
    },
    timeout: const Timeout(Duration(seconds: 70)),
    skip: chrome == null
        ? 'Set $_chromeEnv to a Chrome or Chromium executable.'
        : false,
  );
}
