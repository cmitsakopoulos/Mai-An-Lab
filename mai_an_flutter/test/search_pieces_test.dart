import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/core/config_file.dart';
import 'package:mai_an_lab/player/queue_store.dart';
import 'package:mai_an_lab/search/local_search.dart';
import 'package:mai_an_lab/search/preview_player.dart';
import 'package:mai_an_lab/search/result_list.dart';
import 'package:mai_an_lab/search/result_selection.dart';
import 'package:mai_an_lab/search/search_refine.dart';
import 'package:mai_an_lab/search/search_sources.dart';
import 'package:mai_an_lab/settings/config_controller.dart';
import 'package:mai_an_lab/sources/source_config.dart';

/// 5.2 R2: the pieces SearchTabController is composed of, each on its own.
Map<String, Object?> row(String type, String id, {String source = 'qobuz'}) => {
  'source': source,
  'media_type': type,
  'id': id,
  'ui_title': 'T$id',
};

void main() {
  group('ResultSelection', () {
    late ResultSelection sel;
    var changes = 0;
    setUp(() {
      changes = 0;
      sel = ResultSelection(fallbackSource: () => 'deezer')
        ..addListener(() => changes++);
    });

    test('opens with the long-pressed row ticked; keeps pick order', () {
      expect(sel.enable(row('track', '2')), isTrue);
      expect(sel.active, isTrue);
      sel.toggle(row('album', '1'));
      sel.toggle(row('track', '3'));
      expect([for (final r in sel.records) r['id']], ['2', '1', '3']);
      expect(sel.enable(), isFalse, reason: 'already on');
    });

    test('artists and list rows are not selectable', () {
      expect(sel.enable(row('artist', '9')), isFalse);
      expect(sel.active, isFalse);
      expect(sel.toggle(row('load_more_artist', 'x')), isFalse);
      expect(changes, 0);
    });

    test('toggle twice unticks; exit clears and notifies once', () {
      sel.enable();
      sel.toggle(row('track', '1'));
      sel.toggle(row('track', '1'));
      expect(sel.count, 0);
      sel.toggle(row('track', '1'));
      final before = changes;
      sel.exit();
      expect(sel.active, isFalse);
      expect(sel.count, 0);
      expect(changes, before + 1);
      sel.exit();
      expect(changes, before + 1, reason: 'nothing to do');
    });

    test('addAll ticks only new selectable rows', () {
      sel.enable(row('track', '1'));
      final added = sel.addAll([
        row('track', '1'),
        row('track', '2'),
        row('artist', '3'),
        row('album', '4'),
      ]);
      expect(added, 2);
      expect(sel.count, 3);
    });

    test('the key falls back to the current source', () {
      expect(sel.keyOf({'media_type': 'track', 'id': 'a'}), 'deezer:track:a');
      expect(
        sel.keyOf(row('album', 'b', source: 'soulseek')),
        'soulseek:album:b',
      );
    });
  });

  group('SearchSources', () {
    late Directory dir;
    late ConfigController config;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('srch_sources');
      config = await ConfigController.load(
        ConfigStore(dir.path, template: () async => ''),
      );
    });
    tearDown(() => dir.delete(recursive: true));

    test('Qobuz by default; the saved choice comes back', () async {
      expect(SearchSources(config: config).selected, 'qobuz');
      final prefs = Prefs(dir.path);
      await prefs.set('search_source', 'deezer');
      final s = SearchSources(config: config, prefs: prefs);
      expect(s.selected, 'deezer');
      expect(s.label, 'Deezer');
    });

    test('Soulseek needs a session and the setting', () {
      final s = SearchSources(config: config);
      expect(s.switchable, ['qobuz', 'deezer']);
      expect(s.select('soulseek'), isFalse);
      expect(s.status('soulseek'), (text: 'Unavailable', ready: false));
    });

    test('status says what is missing; select persists', () async {
      final prefs = Prefs(dir.path);
      final s = SearchSources(config: config, prefs: prefs);
      expect(s.status('qobuz').ready, isFalse);
      await config.update({
        'deezer': {'arl': 'abc'},
      });
      expect(s.status('deezer'), (text: 'Ready', ready: true));
      expect(s.select('deezer'), isTrue);
      expect(s.select('deezer'), isFalse, reason: 'no change');
      expect(prefs['search_source'], 'deezer');
      await prefs.flush();
    });

    test('syncToConfig moves to a source that is set up', () async {
      final s = SearchSources(config: config);
      expect(s.syncToConfig(), isFalse, reason: 'nothing set up: stay');
      await config.update({
        'deezer': {'arl': 'abc'},
      });
      expect(s.configured, ['deezer']);
      expect(s.syncToConfig(), isTrue);
      expect(s.selected, 'deezer');
    });

    test('credential hints are unchanged', () {
      expect(
        missingCredentialsFor('qobuz', const SourceConfig()),
        kMissingCredsHint['qobuz'],
      );
      expect(
        missingCredentialsFor('tidal', const SourceConfig()),
        'Tidal is not configured.',
      );
    });
  });

  group('ResultList', () {
    var source = 'qobuz';
    late ResultList list;

    List<Map<String, Object?>> rows(String type, int n) => [
      for (var i = 0; i < n; i++) row(type, '$type$i', source: source),
    ];

    setUp(() {
      source = 'qobuz';
      list = ResultList(source: () => source);
    });

    test('answers are kept per source and marked fresh per query', () {
      list.put('qobuz', {
        ...emptyBuckets(),
        'track': rows('track', 3),
      }, query: 'sine');
      expect(list.isFresh('qobuz', 'sine'), isTrue);
      expect(list.isFresh('qobuz', 'other'), isFalse);
      expect(list.tracks.length, 3);
      source = 'deezer';
      expect(list.tracks, isEmpty);
      expect(list.hasAnswers, isFalse);
      source = 'qobuz';
      expect(list.hasAnswers, isTrue);
      list.put('qobuz', emptyBuckets());
      expect(list.isFresh('qobuz', 'sine'), isFalse);
    });

    test('a refine is per source and filters the visible rows', () {
      list.put('qobuz', {...emptyBuckets(), 'track': rows('track', 5)});
      list.setRefine(const SearchRefine(text: 'track3'));
      expect(list.tracks.map((r) => r['id']), ['track3']);
      expect(list.counts, (shown: 1, total: 5));
      source = 'deezer';
      expect(list.refine.isDefault, isTrue);
      source = 'qobuz';
      list.clearTextFilters();
      expect(list.tracks.length, 5);
      list.setRefine(const SearchRefine(text: 'zzz'));
      expect(list.filteredToNothing, isTrue);
    });

    test('views follow the source', () {
      expect(list.viewModes.first, SearchViewMode.tracks);
      list.setViewMode(SearchViewMode.artists);
      source = 'soulseek';
      expect(list.viewModes, [SearchViewMode.albums, SearchViewMode.tracks]);
      expect(list.viewModeLabel(SearchViewMode.albums), 'Folders');
      list.fitViewMode();
      expect(list.viewMode, SearchViewMode.albums);
    });

    test('pages of 35; opening a row puts its children under it', () {
      list.put('qobuz', {...emptyBuckets(), 'album': rows('album', 80)});
      list.setViewMode(SearchViewMode.albums);
      expect(list.totalPages, 3);
      expect(list.pageRows().length, 35);
      final first = list.activeList.first;
      final nid = ResultList.nodeId(first);
      list.expand(nid);
      list.setChildren(nid, rows('track', 4));
      final page = list.pageRows();
      expect(page.length, 39);
      expect(page[1].depth, 1);
      expect(list.isExpanded(first), isTrue);
      list.collapse(nid);
      expect(list.pageRows().length, 35);
      list.setPage(2);
      expect(list.pageRows().length, 10);
      list.setPage(99);
      expect(list.page, 2);
    });

    test('Load more replaces its row; repeats are refused', () {
      final more = {'media_type': 'load_more_artist', 'id': 'a', 'offset': 30};
      list.setChildren('artist_a', [row('album', '1'), more]);
      expect(list.startLoadingMore('a:30'), isTrue);
      expect(list.startLoadingMore('a:30'), isFalse);
      list.replaceSentinel('artist_a', more, rows('album', 2));
      list.endLoadingMore('a:30');
      expect(list.childrenOf('artist_a')!.length, 3);
      expect(list.isLoadingMore('a:30'), isFalse);
    });

    test('refine survives a restart through prefs', () async {
      final dir = await Directory.systemTemp.createTemp('srch_list');
      addTearDown(() => dir.delete(recursive: true));
      final prefs = Prefs(dir.path);
      addTearDown(prefs.flush);
      ResultList(
        source: () => 'qobuz',
        prefs: prefs,
      ).setRefine(const SearchRefine(sort: SearchSort.title, hideOwned: true));
      final again = ResultList(source: () => 'qobuz', prefs: prefs);
      expect(again.refine.sort, SearchSort.title);
      expect(again.refine.hideOwned, isTrue);
    });
  });

  group('PreviewPlayer', () {
    late PreviewPlayer p;
    final snacks = <String>[];
    setUp(() {
      snacks.clear();
      p = PreviewPlayer(
        keyOf: (r) => '${r['id']}',
        sourceConfig: () => const SourceConfig(),
        onSnack: snacks.add,
      );
    });
    tearDown(() => p.dispose());

    test('Soulseek has no previews', () async {
      await p.toggle(0, row('track', '1', source: 'soulseek'));
      expect(snacks.single, contains('Soulseek has no previews'));
      expect(p.stateFor(row('track', '1')), 'idle');
    });

    test('without a player it says so and stays idle', () async {
      await p.toggle(0, row('track', '1'));
      expect(snacks.single, 'The player is still starting.');
      expect(p.cardVisible, isFalse);
    });

    test('cancel hides the card and notifies', () {
      var n = 0;
      p.addListener(() => n++);
      p.cancel();
      expect(p.cardVisible, isFalse);
      expect(n, 1);
    });
  });
}
