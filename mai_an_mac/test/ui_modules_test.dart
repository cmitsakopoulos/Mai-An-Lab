import 'dart:convert';
import 'dart:io';

import 'package:mai_an_core/song_fork.dart';
import 'package:mai_an_core/song_road.dart';
import 'package:test/test.dart';

import '../src/home.dart';
import '../src/server.dart';
import '../src/ui_page.dart';
import '../src/ui_server.dart';

void main() {
  test('every ES module import resolves to an existing module and export', () {
    final importRe = RegExp(
      r'''import\s*\{([^}]+)\}\s*from\s*['"]([^'"]+)['"]''',
      multiLine: true,
    );

    Map<String, Set<String>> exportsOf(String source) {
      final names = <String>{};
      for (final m in RegExp(
        r'export\s+(?:async\s+)?(?:function|const|let|var|class)\s+([A-Za-z_$][\w$]*)',
      ).allMatches(source)) {
        names.add(m.group(1)!);
      }
      for (final m in RegExp(r'export\s*\{([^}]+)\}').allMatches(source)) {
        for (final part in m.group(1)!.split(',')) {
          final t = part.trim();
          if (t.isEmpty) continue;
          final asParts = t.split(RegExp(r'\s+as\s+'));
          names.add(asParts.last.trim());
        }
      }
      return {'names': names};
    }

    final exportMap = {
      for (final e in uiModules.entries) e.key: exportsOf(e.value)['names']!,
    };

    for (final entry in uiModules.entries) {
      for (final m in importRe.allMatches(entry.value)) {
        final rawNames = m.group(1)!;
        final target = m.group(2)!;
        expect(
          uiModules.containsKey(target),
          isTrue,
          reason: '${entry.key} imports missing module $target',
        );
        final targetExports = exportMap[target]!;
        for (final raw in rawNames.split(',')) {
          final cleaned = raw.trim();
          if (cleaned.isEmpty) continue;
          final imported = cleaned.split(RegExp(r'\s+as\s+')).first.trim();
          expect(
            targetExports.contains(imported),
            isTrue,
            reason:
                '${entry.key} imports "$imported" which $target does not export',
          );
        }
      }
    }
  });

  test('no module calls a function it does not have', () {
    // A shared function deleted, or its import forgotten: the page dies when
    // it gets there, which a syntax check does not see.
    expect(_unknownCalls('const a = () => b(1); c.d(); `\${e(2)} f(`'), {
      'b',
      'e',
    });
    expect(
      _unknownCalls('import {a} from "x"; a(); const o = {m(x) { x(); }};'),
      isEmpty,
    );
    expect({
      for (final e in uiModules.entries)
        if (_unknownCalls(e.value) case final names when names.isNotEmpty)
          e.key: names,
    }, isEmpty);
  });

  test('every icon asked for by name is there', () {
    final core = uiModules['/js/core.js']!;
    final from = core.indexOf('ICON = {');
    final have = {
      for (final m in RegExp(
        r"([\w-]+)'?:\s*'",
      ).allMatches(core.substring(from, core.indexOf('\n};', from))))
        m.group(1),
    };
    expect(have, contains('search'));
    for (final entry in uiModules.entries) {
      for (final m in RegExp(
        r"\b(?:icon\(|icon: |empty\()'([\w-]+)'",
      ).allMatches(entry.value)) {
        expect(have, contains(m.group(1)), reason: entry.key);
      }
    }
  });

  test('no page module calls raw browser confirm()', () {
    final rawConfirm = RegExp(r'(^|[^.\w])confirm\s*\(');
    for (final entry in uiModules.entries) {
      expect(
        rawConfirm.hasMatch(entry.value),
        isFalse,
        reason:
            '${entry.key} should use confirmPrompt or confirmAction instead of window.confirm()',
      );
    }
  });

  test('welcome page pairing text says your phone, not Android phone', () {
    final welcome = uiModules['/js/pages/welcome.js']!;
    expect(welcome, contains('Pair the Mai-An app on your phone.'));
    expect(welcome, isNot(contains('on your Android phone')));
  });

  test('how to pair is said once, in the words the phone app uses', () {
    final core = uiModules['/js/core.js']!;
    final steps = [
      for (final m in RegExp(
        r"(?:ADD_COMPUTER = '|ADD_COMPUTER \+ ')([^']+)'",
      ).allMatches(core))
        ...m[1]!.split('→').map((s) => s.trim()).where((s) => s.isNotEmpty),
    ];
    expect(steps, [
      'Hub',
      'Devices & Sync',
      'Add a computer',
      'Find it nearby',
      'Scan its QR code',
    ]);
    final phone = '../mai_an_flutter/lib/settings';
    final app =
        File('$phone/sync_hub.dart').readAsStringSync() +
        File('$phone/settings_search.dart').readAsStringSync();
    for (final step in steps.skip(1)) {
      expect(app, contains("'$step'"), reason: 'the phone has "$step"');
    }
    for (final MapEntry(key: path, value: js) in uiModules.entries) {
      expect(
        'Sync → Add a computer'.allMatches(js).length,
        path == '/js/core.js' ? 1 : 0,
        reason: '$path: PAIR_BY_PIN or qrPair say it',
      );
    }
  });

  test('every ES module passes JavaScript syntax check via node', () async {
    final which = await Process.run('which', ['node']);
    if (which.exitCode != 0) return;

    for (final entry in uiModules.entries) {
      final p = await Process.start('node', ['--input-type=module', '--check']);
      p.stdin.write(entry.value);
      await p.stdin.close();
      final stderr = await utf8.decodeStream(p.stderr);
      final code = await p.exitCode;
      expect(code, 0, reason: 'JS syntax error in ${entry.key}:\n$stderr');
    }
  });

  test('a phone in the Hub graph is matched to its own key', () async {
    final which = await Process.run('which', ['node']);
    if (which.exitCode != 0) return;
    final src = uiModules['/js/pages/devices.js']!;
    final from = src.indexOf('function graphPhone');
    final fn = src.substring(from, src.indexOf('\n}\n', from) + 3);
    final r = await Process.run('node', [
      '-e',
      "const A=require('assert');\n$fn$_graphPhoneChecks",
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  });

  // One menu for a playlist, on its card and on its page, grouped, and with
  // only what that kind of playlist can do.
  test('a playlist\'s menu and its line fit the kind of playlist', () async {
    final which = await Process.run('which', ['node']);
    if (which.exitCode != 0) return;
    final src = uiModules['/js/pages/playlists.js']!;
    String cut(String head, String end) {
      final from = src.indexOf(head);
      expect(from, isNonNegative, reason: head);
      return src.substring(from, src.indexOf(end, from) + end.length);
    }

    final r = await Process.run('node', [
      '-e',
      [
        "const A=require('assert');",
        cut('const SMART =', ';\n'),
        cut('const SIZES =', ';\n'),
        cut('const isLive =', ';\n'),
        _playlistStubs,
        cut('function playlistItems', '\n}\n'),
        cut('export function describe', '\n}\n').replaceFirst('export ', ''),
        _playlistChecks,
      ].join('\n'),
    ]);
    expect(r.exitCode, 0, reason: '${r.stderr}');
  });

  test(
    'UiServer serves HTML entry and all ES modules with JS content-type',
    () async {
      final tmp = Directory.systemTemp.createTempSync('maian_uimod_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final home = MaiAnHome('${tmp.path}/home');
      final settings = Settings.load(home)
        ..set('receive_dir', '${tmp.path}/recv');
      final srv = CompanionServer(
        home: home,
        settings: settings,
        port: 0,
        pin: '4821',
        deviceName: 'Mac',
        trustLoopback: false,
        beaconUdpPort: 0,
        beaconTargets: const [],
      )..notifier = (_, _) {};
      await srv.start();
      addTearDown(srv.stop);
      final ui = UiServer(srv, port: 0);
      await ui.start();
      addTearDown(ui.stop);

      final c = HttpClient();
      addTearDown(() => c.close(force: true));

      final rootReq = await c.getUrl(Uri.parse('http://localhost:${ui.port}/'));
      final rootResp = await rootReq.close();
      final html = await utf8.decodeStream(rootResp);
      expect(rootResp.statusCode, 200);
      expect(
        html,
        contains('<script type="module" src="/js/app.js"></script>'),
      );

      for (final path in uiModules.keys) {
        final r = await c.getUrl(Uri.parse('http://localhost:${ui.port}$path'));
        final resp = await r.close();
        final body = await utf8.decodeStream(resp);
        expect(resp.statusCode, 200, reason: path);
        expect(
          resp.headers.value(HttpHeaders.contentTypeHeader),
          contains('text/javascript'),
          reason: path,
        );
        expect(body, uiModules[path]);
      }

      // The road's geometry is core's, as the phone draws it.
      Future<Map<String, Object?>> road(Map<String, Object?> body) async {
        final r = await c.postUrl(
          Uri.parse('http://localhost:${ui.port}/api/road'),
        );
        r.headers
          ..set('x-maian', '1')
          ..contentType = ContentType.json;
        r.write(jsonEncode(body));
        final resp = await r.close();
        expect(resp.statusCode, 200);
        return (jsonDecode(await utf8.decodeStream(resp)) as Map).cast();
      }

      final laid = await road({'w': 370, 'h': 520, 'stops': 6, 'turns': 2});
      expect(
        jsonEncode(laid['road']),
        jsonEncode(
          SongRoad.lay(
            width: 370,
            height: 520,
            stops: 6,
            turns: 2,
            preview: 0,
          ).toJson(),
        ),
      );
      expect(await road({'w': 'x', 'ref': 'song:99'}), {'phone': null});

      // And so are the roads at the fork, and what a turn makes of them.
      final offered = await road({
        'w': 370,
        'h': 520,
        'stops': 3,
        'fork': {
          'found': ['Jazz', 'Calmer', 'House', 4],
        },
      });
      expect(
        jsonEncode(offered['fork']),
        jsonEncode(SongFork.offer(['Jazz', 'Calmer']).toJson()),
      );
      expect((offered['road']! as Map)['turns'], hasLength(2));
      final turned = await road({
        'w': 370,
        'h': 520,
        'stops': 3,
        'fork': {...offered['fork']! as Map, 'on': 'Calmer', 'away': false},
      });
      expect(turned['taken'], 1);
      expect(turned['main'], 0);
      expect(((turned['fork']! as Map)['ways'] as List).first, {
        'label': 'My queue',
        'kind': 'home',
      });
      // The only road left turns right, and is drawn there.
      final single = await road({
        'w': 370,
        'h': 520,
        'stops': 3,
        'fork': {
          'found': ['Jazz'],
          'on': 'Jazz',
        },
      });
      final only = ((single['road']! as Map)['turns'] as List).single as Map;
      expect(only['left'], isFalse);

      final missReq = await c.getUrl(
        Uri.parse('http://localhost:${ui.port}/js/does_not_exist.js'),
      );
      final missResp = await missReq.close();
      await missResp.drain<void>();
      expect(missResp.statusCode, 404);
    },
  );

  test('Search is its own page, with one Filters and one status button', () {
    final start = uiHtml.indexOf('<section class="page" data-page="search"');
    expect(start, greaterThan(0));
    final page = uiHtml.substring(start, uiHtml.indexOf('</section>', start));
    expect(uiHtml, contains('href="#search"'));
    for (final id in [
      'searchQ',
      'searchFilters',
      'slskStatusBtn',
      'searchHidden',
      'searchBody',
    ]) {
      expect('id="$id"'.allMatches(uiHtml), hasLength(1), reason: id);
      expect(page, contains('id="$id"'));
    }
    // Sort is one of the filters.
    expect(
      page.indexOf('id="searchSort"'),
      greaterThan(page.indexOf('id="searchRefine"')),
    );
    // The controls that said the same thing twice are gone.
    expect(uiHtml, isNot(contains('id="searchSettings"')));
    expect(uiHtml, isNot(contains('id="searchSrc"')));
    // Home searches the library and points to Search.
    final homeStart = uiHtml.indexOf('<section class="page" data-page="home"');
    final home = uiHtml.substring(
      homeStart,
      uiHtml.indexOf('</section>', homeStart),
    );
    expect(home, contains('id="homeQ"'));
    expect('id="downloadsBtn"'.allMatches(uiHtml), hasLength(1));
    expect(home, isNot(contains('id="slskStatusBtn"')));
    expect(
      uiModules['/js/pages/home_search.js'],
      contains("btn('Search Soulseek'"),
    );
    expect(uiModules['/js/omni.js'], contains('Search Soulseek for “'));
  });

  test('a finished search reads its whole list before saying what it found, '
      'and leaving the page keeps it', () {
    final js = uiModules['/js/pages/search.js']!;
    final run = js.substring(
      js.indexOf('async function runSearch('),
      js.indexOf('// ── Recent searches'),
    );
    expect(
      run.lastIndexOf('await loadRows()'),
      greaterThan(run.lastIndexOf('endSearch()')),
    );
    expect(js, contains('SR.rows && !SR.searchId && !SR.error'));
    final leave = js.substring(
      js.indexOf('export function leaveSearch('),
      js.indexOf('/// Opens the page and searches'),
    );
    expect(leave, isNot(contains('forgetSearch')));
    expect(leave, isNot(contains('rpcCancel')));
  });

  test('Top segmented header replaces left sidebar', () {
    expect(uiHtml, contains('class="topbar"'));
    expect(uiHtml, isNot(contains('<aside class="side">')));
    expect(uiHtml, isNot(contains('class="page-head"')));
    expect(uiHtml, contains('class="top-title ell" id="pageTitle"'));
    expect(uiHtml, contains('class="menu top-nav" id="menu"'));
    expect(uiHtml, isNot(contains('id="quit"')));
    final topLeftEnd = uiHtml.indexOf('<nav class="menu top-nav"');
    final topLeftHtml = uiHtml.substring(
      uiHtml.indexOf('class="top-left"'),
      topLeftEnd,
    );
    expect(
      topLeftHtml.indexOf('class="logo"'),
      lessThan(topLeftHtml.indexOf('id="pageTitle"')),
    );
    final navStart = uiHtml.indexOf('id="menu"');
    final navEnd = uiHtml.indexOf('</nav>', navStart);
    final navHtml = uiHtml.substring(navStart, navEnd);
    expect(navHtml, contains('class="top-gear"'));
    expect(navHtml, contains('id="powerBtn"'));
    expect(topLeftHtml, contains('id="whoTrans"'));
    expect(topLeftHtml, contains('id="whoBat"'));
    expect(topLeftHtml, contains('id="whoMore"'));
    expect(uiModules['/js/app.js'], contains('Low-power relay mode'));
    expect(uiModules['/js/app.js'], contains('Under development'));
    expect(uiModules['/js/app.js'], contains('Quit Companion'));
  });

  test('Downloads is a page of its own, one icon in the menu', () {
    expect(uiHtml, contains('data-page="downloads"'));
    expect(uiHtml, contains('href="#downloads"'));
    expect(uiHtml, contains('id="dlBody"'));
    expect(uiModules.containsKey('/js/pages/downloads.js'), isTrue);
    expect(
      uiModules['/js/pages/downloads.js']!,
      contains(r"Phone not connected: its live queue isn\'t shown."),
    );
  });

  test(
    'Metadata has Albums & Tracks and Lyrics, and edits with the one Edit',
    () {
      expect(uiHtml, contains('id="metaViews"'));
      expect(uiHtml, contains('data-mv="tracks"'));
      expect(uiHtml, contains('data-mv="lyrics"'));
      expect(uiHtml, contains('id="metaKpis"'));
      final metaJs = uiModules['/js/pages/metadata.js']!;
      expect(metaJs, contains('/api/meta/songs'));
      expect(metaJs, contains("editForm(kind, data"));
      expect(metaJs, contains('Tap-to-Sync'));
    },
  );

  test('one Edit, and nothing asks for the editors before it', () {
    for (final page in ['library', 'playlists', 'home', 'home_search']) {
      expect(uiModules['/js/pages/$page.js'], contains('openEdit('));
    }
    expect(uiModules['/js/player.js'], contains('openEdit('));
    expect(uiModules['/js/song.js'], contains('openEdit('));
    for (final MapEntry(key: name, value: js) in uiModules.entries) {
      for (final gone in [
        '/api/song/edit',
        '/api/meta/artwork',
        '/api/meta/covers/search',
        '/api/covers/forget',
        'openTrackTagEditor',
        "'meta.",
      ]) {
        expect(js, isNot(contains(gone)), reason: '$name: $gone');
      }
    }
  });

  test('every name a module takes from another is one it gives', () {
    // `node --check` reads each module by itself and does not see this.
    final given = {
      for (final MapEntry(key: path, value: js) in uiModules.entries)
        path: {
          for (final m in RegExp(
            r'^export (?:async )?(?:function\*?|const|let|class) ([\w$]+)',
            multiLine: true,
          ).allMatches(js))
            m[1]!,
          for (final m in RegExp(
            r'^export \{([^}]*)\}',
            multiLine: true,
          ).allMatches(js))
            for (final n in m[1]!.split(',')) n.split(' as ').last.trim(),
        },
    };
    for (final MapEntry(key: path, value: js) in uiModules.entries) {
      for (final m in RegExp(
        r"^import \{([^}]*)\} from '([^']+)'",
        multiLine: true,
      ).allMatches(js)) {
        for (final n in m[1]!.split(',').map((n) => n.split(' as ').first)) {
          if (n.trim().isEmpty) continue;
          expect(given[m[2]], contains(n.trim()), reason: '$path: ${m[2]}');
        }
      }
    }
  });

  test(
    'Library context menu organizes secondary actions into cascading submenus',
    () {
      final coreJs = uiModules['/js/core.js']!;
      final libJs = uiModules['/js/pages/library.js']!;
      expect(coreJs, contains('openSubMenu'));
      expect(libJs, contains("'Playlists'"));
      expect(libJs, contains("openEdit('song', {ref: t.p})"));
      expect(libJs, contains("'Go to & Radio'"));
      expect(libJs, contains("'Files & Convert'"));
      expect(libJs, contains("'Delete'"));
    },
  );

  test(
    'the menu has four pages; the rest opens one step in, and can be pinned',
    () {
      final navStart = uiHtml.indexOf('id="menu"');
      final navEnd = uiHtml.indexOf('</nav>', navStart);
      final navHtml = uiHtml.substring(navStart, navEnd);
      for (final p in ['home', 'search', 'library', 'hub', 'settings']) {
        expect(navHtml, contains('href="#$p"'));
      }
      expect(navHtml, contains('id="powerBtn"'));
      expect(navHtml, contains('id="navPins"'));
      expect(navHtml, isNot(contains('href="#tools"')));
      expect(navHtml, isNot(contains('href="#audio"')));
      for (final id in ['libOpenMeta', 'setOpenDiag', 'setOpenUpdates']) {
        expect(uiHtml, contains('id="$id"'));
      }
      expect(uiHtml, contains('id="miniSound"'));
      expect(navHtml, isNot(contains('href="#playlists"')));
      expect(navHtml, isNot(contains('href="#jarvis"')));
      expect(uiHtml, contains('data-page="tools"'));
      expect(uiHtml, contains('id="libPlaylists"'));
      expect(uiHtml, isNot(contains('data-page="playlists"')));
      expect(uiHtml, isNot(contains('data-page="jarvis"')));
    },
  );

  test(
    'Library opens on Albums, as plain covers; Home is music, health is in Settings',
    () {
      final libJs = uiModules['/js/pages/library.js']!;
      final plJs = uiModules['/js/pages/playlists.js']!;
      expect(uiHtml, contains('id="libBrowser"'));
      expect(uiHtml, contains('id="libGrid"'));
      expect(uiHtml, isNot(contains('data-v="overview"')));
      expect(uiHtml, contains('data-v="albums"'));
      expect(uiHtml, contains('data-v="artists"'));
      expect(uiHtml, contains('data-v="genres"'));
      expect(uiHtml, contains('data-v="playlists"'));
      expect(uiHtml, contains('id="plGrid"'));
      expect(uiHtml, contains('id="plBackGrid"'));
      expect(libJs, isNot(contains('overview')));
      expect(libJs, contains("view: 'albums'"));
      expect(libJs, contains('lib-tile'));
      expect(plJs, contains('drawPlaylistGrid'));
      // Home: played first, no health card; an alarm marks Settings instead.
      final order = [
        for (final id in ['played', 'added', 'mine', 'releases', 'listening'])
          uiHtml.indexOf('id="sec-$id"'),
      ];
      expect(order, everyElement(greaterThan(0)));
      expect(order, orderedEquals([...order]..sort()));
      expect(uiHtml, isNot(contains('healthCard')));
      expect(uiHtml, contains('id="healthSetBody"'));
      expect(uiModules['/js/health.js'], contains('app.libraryAlarm'));
      expect(
        uiModules['/js/app.js'],
        contains('app.libraryAlarm || s.reports.unseen'),
      );
      expect(uiCss, contains('@keyframes lib-tile-in'));
    },
  );

  test(
    'The Network page folded in (5.3): household + inspector on the Hub, Transfers/Updates/Diagnostics in Tools',
    () {
      final devJs = uiModules['/js/pages/devices.js']!;
      final phoneJs = uiModules['/js/pages/phone.js']!;
      final ngJs = uiModules['/js/netgraph.js']!;
      final hubStart = uiHtml.indexOf('<section class="page" data-page="hub"');
      final hubHtml = uiHtml.substring(
        hubStart,
        uiHtml.indexOf('</section>\n', hubStart),
      );
      expect(hubHtml, contains('id="netWorkspace"'));
      expect(hubHtml, contains('id="nodeInspector"'));
      expect(hubHtml, contains('id="netDock"'));
      // Map or Devices; adding one and the library's health wait in the park
      // until their sheet is opened.
      expect(hubHtml, contains('data-view="map"'));
      expect(hubHtml, contains('data-view="devices"'));
      expect(
        hubHtml.indexOf('id="pairCard"'),
        greaterThan(hubHtml.indexOf('id="hubPark"')),
      );
      expect(hubHtml, contains('id="sec-attention"'));
      expect(uiHtml, isNot(contains('data-page="devices"')));
      expect(uiHtml, isNot(contains('href="#devices"')));
      expect(uiHtml, isNot(contains('id="devTabs"')));
      expect(uiHtml, isNot(contains('id="devCards"')));
      expect(uiHtml, isNot(contains('id="cacheList"')));
      final toolsStart = uiHtml.indexOf(
        '<section class="page" data-page="tools"',
      );
      final toolsHtml = uiHtml.substring(
        toolsStart,
        uiHtml.indexOf('<!-- ── Audio', toolsStart),
      );
      // Transfers is part of Downloads since 5.3; old links go there.
      expect(toolsHtml, isNot(contains('data-tab="transfers"')));
      expect(
        uiModules['/js/pages/downloads.js'],
        allOf(contains("'Between your devices'"), contains('movingSongs(s')),
      );
      expect(uiModules.keys, isNot(contains('/js/pages/transfers.js')));
      for (final t in ['updates', 'diagnostics']) {
        expect(toolsHtml, contains('class="dev-panel" data-tab="$t"'));
      }
      final appJs = uiModules['/js/app.js']!;
      expect(appJs, isNot(contains('renderDevices')));
      expect(
        appJs,
        contains("if (first === 'devices' || first === 'network')"),
      );
      expect(devJs, contains('renderInspector'));
      expect(devJs, contains('netSigOf'));
      expect(phoneJs, contains('chartsDrawnSig'));
      expect(ngJs, contains('ng-sel-ring'));
      expect(uiCss, contains('.ng-arrow'));
      expect(uiCss, contains('.ng-mark'));
      expect(uiCss, contains('.net-workspace'));
    },
  );

  test(
    'Quit skips second confirmation, offline phone notice lives in topbar, and Home search bar is large',
    () {
      final appJs = uiModules['/js/app.js']!;
      final homeJs = uiModules['/js/pages/home.js']!;
      // The pairing card redraws when a QR code comes or goes, not only with
      // a new PIN or address.
      expect(homeJs, contains('qr.expires_at'));
      expect(appJs, isNot(contains('Stop Mai An Companion?')));
      expect(appJs, isNot(contains('confirmPrompt')));
      expect(appJs, contains("s.last_client + ' not connected'"));
      expect(
        homeJs,
        contains('if (live || s.last_client) { hero.hidden = true;'),
      );
      expect(uiCss, contains('.home-search-bar .sbox{max-width:none'));
      expect(uiCss, contains('min-height:54px'));
    },
  );

  test('a picture that is missing never shows as a broken one', () {
    for (final MapEntry(key: module, value: js) in uiModules.entries) {
      for (final m in "el('img'".allMatches(js)) {
        final near = js.substring(m.start, (m.start + 260).clamp(0, js.length));
        expect(
          near.contains('onerror') || near.contains("'error'"),
          isTrue,
          reason: '$module makes a picture with nothing to show in its place',
        );
      }
    }
    expect(uiModules['/js/player.js'], contains('pictureOr(coverUrl(n.art)'));
  });
}

/// The code of [js] without its comments, strings and patterns; what a
/// template string computes stays.
String _bare(String js) {
  final out = StringBuffer();
  final open = <int>[]; // braces open inside each `${`
  var i = 0;
  var last = ''; // the last character that means something
  void template() {
    while (i < js.length) {
      if (js[i] == r'\') {
        i += 2;
      } else if (js[i] == '`') {
        i++;
        return;
      } else if (js.startsWith(r'${', i)) {
        i += 2;
        open.add(0);
        out.write(' ');
        last = '(';
        return;
      } else {
        i++;
      }
    }
  }

  while (i < js.length) {
    final c = js[i];
    if (js.startsWith('//', i)) {
      final end = js.indexOf('\n', i);
      i = end < 0 ? js.length : end;
    } else if (js.startsWith('/*', i)) {
      i = js.indexOf('*/', i) + 2;
    } else if (c == "'" || c == '"') {
      for (i++; js[i] != c; i++) {
        if (js[i] == r'\') i++;
      }
      i++;
      out.write('0');
      last = '0';
    } else if (c == '`') {
      i++;
      out.write('0');
      last = '0';
      template();
    } else if (c == '/' &&
        ('(,=:[!&|?{};>+'.contains(last) ||
            RegExp(
              r'\breturn\s*$',
            ).hasMatch(js.substring(i < 12 ? 0 : i - 12, i)))) {
      var set = false;
      for (i++; set || js[i] != '/'; i++) {
        if (js[i] == r'\') {
          i++;
        } else if (js[i] == '[') {
          set = true;
        } else if (js[i] == ']') {
          set = false;
        }
      }
      i++;
      out.write('0');
      last = '0';
    } else if (c == '}' && open.isNotEmpty && open.last == 0) {
      open.removeLast();
      i++;
      out.write(' 0');
      last = '0';
      template();
    } else {
      if (open.isNotEmpty && c == '{') open.last++;
      if (open.isNotEmpty && c == '}') open.last--;
      out.write(c);
      if (c.trim().isNotEmpty) last = c;
      i++;
    }
  }
  return '$out';
}

/// The names [js] only ever calls: nothing declares, imports or takes them.
Set<String> _unknownCalls(String js) {
  final code = _bare(js);
  final called = <String>{}, known = <String>{..._browser};
  for (final m in RegExp(
    r'(?<![\w$])(?<!(?<!\.\.)\.)([A-Za-z_$][\w$]*)(\s*\()?',
  ).allMatches(code)) {
    final name = m.group(1)!;
    if (m.group(2) == null) {
      known.add(name);
      continue;
    }
    if (RegExp(
      r'\bfunction\s*\*?\s*$',
    ).hasMatch(code.substring(m.start < 20 ? 0 : m.start - 20, m.start))) {
      known.add(name);
      continue;
    }
    // `name(…) {` is a method, not a call.
    var depth = 1, i = m.end;
    for (; i < code.length && depth > 0; i++) {
      if (code[i] == '(') depth++;
      if (code[i] == ')') depth--;
    }
    if (!code.substring(i).trimLeft().startsWith('{')) called.add(name);
  }
  return called.difference(known);
}

/// What the browser and the language bring.
const _browser = {
  'AbortController', 'AbortSignal', 'Array', 'Audio', 'AudioContext', //
  'AudioBuffer',
  'AudioWorkletNode',
  'BigInt',
  'Blob',
  'Boolean',
  'CustomEvent',
  'Date',
  'Error', 'Event', 'EventSource', 'FileReader', 'FormData', 'Image',
  'IntersectionObserver', 'Map', 'MutationObserver', 'Number', 'Object',
  'Path2D', 'Promise', 'RegExp', 'ResizeObserver', 'Set', 'String', 'Symbol',
  'URL', 'URLSearchParams', 'WeakMap', 'WeakSet', 'WebSocket',
  'addEventListener', 'removeEventListener',
  'alert',
  'atob',
  'btoa',
  'cancelAnimationFrame',
  'clearInterval',
  'clearTimeout',
  'decodeURIComponent',
  'encodeURIComponent',
  'fetch',
  'Float32Array',
  'Float64Array',
  'Uint8Array',
  'createImageBitmap',
  'getComputedStyle',
  'getSelection',
  'isFinite',
  'isNaN',
  'matchMedia',
  'parseFloat',
  'parseInt', 'queueMicrotask', 'registerProcessor', 'requestAnimationFrame',
  'requestIdleCallback',
  'scrollTo',
  'setInterval',
  'setTimeout',
  'structuredClone',
  'catch', 'for', 'if', 'import', 'new', 'return', 'super', 'switch',
  'typeof', 'while', 'await', 'async', 'in', 'of', 'case', 'throw', 'void',
};

const _graphPhoneChecks = r'''
const N=(uid,name,state,seen)=>({uid,name,role:'phone',state,seen});
const qr={name:'Pixel 8',live:true,key:{id:1,device_id:'pair:1'},client:{device_id:'pair:1'}};
const n1=N('a','Pixel 8','up',9), old=N('b','Pixel 8','away',2);
A.equal(graphPhone([qr],n1,[n1]),qr);            // QR phone keeps its key
A.equal(graphPhone([qr],n1,[old,n1]),qr);        // and with an old twin
A.equal(graphPhone([qr],old,[old,n1]).key,undefined);
const u={name:'Pixel 8',live:false,key:{id:2,device_id:'uid:b'}};
A.equal(graphPhone([qr,u],old,[old,n1]),u); A.equal(graphPhone([qr,u],n1,[old,n1]),qr);
const q2={name:'Pixel 8',live:false,key:{id:3,device_id:'pair:3'}};
A.equal(graphPhone([q2,qr],n1,[n1]),qr);
A.equal(graphPhone([q2,{...q2}],n1,[n1]).key,undefined); // can't tell: no Remove
''';

const _playlistStubs = r'''
const nTracks = n => n + ' tracks';
const sortItems = () => [];
const sent = [];
const op = o => sent.push(o);
const deleteItem = () => ({label: 'Delete…'});
let app = {S: {friends: {can_send: false}}};
''';

const _playlistChecks = r'''
const menu = p => playlistItems(p).filter(Boolean).map(i => i === '-' ? '-' : i.label);
const end = ['-', 'Name and cover…', 'Duplicate', 'Export as M3U', '-', 'Delete…'];
const live = {id: 1, name: 'Recently added', count: 25, smart: {kind: 'recentlyAdded', size: 25}};
const walk = {id: 2, name: 'Walk from Alpha', count: 9, smart: {kind: 'walk', size: 10, seed_label: 'Alpha · Ana'}};
const plain = {id: 3, name: 'Mine', count: 4};
A.deepStrictEqual(menu(plain), ['Sort', ...end]);
A.deepStrictEqual(menu(walk), ['Sort', 'Rebuild…', ...end]);
A.deepStrictEqual(menu(live), ['Length: 25 tracks', 'Refresh', 'Edit it by hand…', ...end]);
// One not on the phone yet can only be exported.
A.deepStrictEqual(menu({...plain, new: true}).filter(x => x !== '-'), ['Export as M3U']);
app.S.friends.can_send = true;
A(menu(plain).includes('Share with friends…'));
// The length in use is ticked, and another asks the phone for it.
const sizes = playlistItems(live).find(i => i?.children).children;
A.deepStrictEqual(sizes.filter(s => s.on).map(s => s.label), ['25 tracks']);
sizes[2].run();
A.deepStrictEqual(sent, [{op: 'refresh', playlist: 1, size: 50}]);
// The line says only what the name does not.
A.strictEqual(describe(plain), null);
A.strictEqual(describe(live), 'Updates itself');
A.strictEqual(describe(walk), null);
A.strictEqual(describe({...walk, name: 'Evening'}), 'From Alpha · Ana');
A.strictEqual(describe({...live, name: 'New stuff'}), 'Recently added · Updates itself');
''';
