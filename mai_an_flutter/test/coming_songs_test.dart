// The songs on their way to this phone (5.3): each has a state of its own,
// Cancel takes its mark away so it stays cancelled, and one that failed waits
// for Try again.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show
        FormatProfile,
        KeepMode,
        SongCopy,
        StreamCache,
        StreamDevice,
        StreamNotNow;
import 'package:mai_an_lab/data/library_repository.dart';
import 'package:mai_an_lab/library/coming_ui.dart';
import 'package:mai_an_lab/library/grey_actions.dart';
import 'package:mai_an_lab/stream/streamer.dart';
import 'package:mai_an_lab/sync/coming.dart';
import 'package:mai_an_lab/sync/sync_manager.dart';
import 'package:mai_an_lab/ui/tokens.dart';

import 'notice_log.dart';
import 'sync_fakes.dart';

class _Host implements SyncHost {
  final prefs = <String, Object?>{};
  @override
  Object? pref(String key) => prefs[key];
  @override
  Future<void> savePref(String key, Object? value) async => prefs[key] = value;
  @override
  bool inBackground = false;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Sync extends CompanionSyncManager {
  _Sync() : super(_Host(), listenerFactory: (f) => FakeListener(f, []));
  int fills = 0;
  KeepWhen when = KeepWhen.now;
  @override
  KeepWhen get keepWhen => when;
  @override
  Future<int> fillKeep() async {
    fills++;
    return 0;
  }
}

Track _song(String uid, {bool canGet = true}) => Track(
  id: -1,
  path: '',
  title: 'Song $uid',
  artist: 'Ana',
  album: 'One',
  duration: 200,
  format: 'flac',
  bitrate: 900,
  size: 22500000,
  songUid: uid,
  onPhone: false,
  place: 'On Studio',
  canGet: canGet,
);

void main() {
  late NoticeLog notices;
  setUp(() => notices = NoticeLog.start());

  group('the states', () {
    late _Sync sync;
    setUp(() => sync = _Sync());
    tearDown(() => sync.dispose());

    test('a song waits, comes, is here; and the marks decide', () async {
      final c = sync.coming;
      expect(c.of('a'), isNull);
      await sync.keepSongs(['a', 'b']);
      expect(sync.fills, 1);
      expect(c.of('a'), ComingState.waiting);
      c.begin('a', done: 0, total: 2);
      c.got('a', .5);
      expect(c.of('a'), ComingState.now);
      expect(c.fraction, .25);
      c.got('b', .9); // not the one under way
      expect(c.part, .5);
      c.arrived(['a']);
      expect(c.of('a'), ComingState.came);
      expect(c.done, 1);
      c.rest();
      expect(c.of('a'), ComingState.came, reason: 'until the library has it');
      c.listed();
      expect(c.of('a'), ComingState.waiting);
      expect(c.of(null), isNull);
    });

    test('Cancel takes the marks away, so nothing starts again', () async {
      await sync.keepSongs(['a', 'b', 'c']);
      expect(await sync.stopComing(['a', 'x']), ['a']);
      expect(sync.coming.of('a'), isNull);
      expect(sync.keepHere.isKept('a'), isFalse);
      expect(sync.coming.of('b'), ComingState.waiting);
      expect(sync.coming.paused, isFalse);
    });

    test('Mirror has no marks: Cancel holds everything until Go on', () async {
      await sync.keepHere.setMode(KeepMode.all);
      expect(sync.coming.of('any'), ComingState.waiting);
      expect(await sync.stopComing(), isEmpty);
      expect(sync.coming.paused, isTrue);
      expect(sync.coming.of('any'), isNull);
      await sync.resumeComing();
      expect(sync.coming.paused, isFalse);
      expect(sync.coming.of('any'), ComingState.waiting);
      expect(sync.fills, 1);
    });

    test('a song that failed waits for Try again, or for being asked for '
        'again', () async {
      await sync.keepSongs(['a', 'b']);
      sync.coming
        ..begin('a', done: 0, total: 2)
        ..fail('a', 'Studio no longer has the file')
        ..begin('b', done: 0, total: 2);
      expect(sync.coming.of('a'), ComingState.failed);
      await sync.resumeComing(['a']);
      expect(sync.coming.of('a'), ComingState.waiting);
      expect(sync.fills, 2);
      sync.coming.fail('a', 'Again');
      await sync.keepSongs(['a']);
      expect(sync.coming.of('a'), ComingState.waiting);
      sync.coming.fail('a', 'Again');
      await sync.stopComing(['a']);
      expect(sync.coming.failed, isEmpty);
      expect(sync.coming.of('a'), isNull);
    });
  });

  test('a song is let go of while it comes', () async {
    final dir = Directory.systemTemp.createTempSync('coming');
    addTearDown(() => dir.deleteSync(recursive: true));
    const total = 3 << 20;
    late SongStreamer st;
    final parts = <double>[];
    var asked = 0;
    st =
        SongStreamer(
            cache: StreamCache(Directory('${dir.path}/cache')),
            copies: (_) async => [
              SongCopy.fromRow({
                'id': 1,
                'song_id': 1,
                'dev': 'mac',
                'device_name': 'Studio',
                'path': '/m/a.flac',
                'location': 'Music',
                'kind': 'folder',
                'loc_uid': 'l',
                'codec': 'flac',
                'size': total,
                'duration': 200.0,
              }, here: 'phone'),
            ],
            devices: ({fill = false}) => [
              StreamDevice(
                uid: 'mac',
                name: 'Studio',
                connected: true,
                fetch: (c, s, n) async {
                  if (++asked == 3) st.stopFill('s1');
                  final end = (s + n).clamp(0, total);
                  return (bytes: Uint8List(end - s), total: total);
                },
              ),
            ],
            metered: () async => false,
            pref: (_) => null,
            savePref: (_, _) async {},
          )
          ..receiveDir = (() async => '${dir.path}/music')
          ..folders = ((_) async => (artist: 'A', album: 'B'))
          ..join = ((path, uid, c, size, sha) async {})
          ..onFill = (uid, part) => parts.add(part);
    await expectLater(st.fill('s1'), throwsA(isA<StreamNotNow>()));
    expect(asked, 3, reason: 'nothing is fetched after that');
    expect(parts, isNotEmpty);
    expect(parts.last, lessThan(1));
    // Asked for again it goes on from there, and is kept.
    expect(await st.fill('s1'), isTrue);
  });

  testWidgets('a row of the Downloads page: Download, Cancel, and Try again', (
    t,
  ) async {
    final sync = _Sync();
    addTearDown(sync.dispose);
    await sync.keepHere.setFormat(FormatProfile.original);
    final song = _song('a');
    await t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: ComingRow(sync: sync, track: song, say: (_) {}),
        ),
      ),
    );
    Future<void> tap() async {
      await t.tap(find.byType(ComingButton));
      await t.pumpAndSettle();
    }

    expect(find.bySemanticsLabel(RegExp('Download')), findsWidgets);
    await tap();
    expect(sync.coming.of('a'), ComingState.waiting);
    expect(find.byIcon(Icons.close_rounded), findsOneWidget);
    await tap();
    expect(sync.coming.of('a'), isNull);
    expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    await tap();
    sync.coming.fail('a', 'Studio no longer has the file');
    await t.pumpAndSettle();
    expect(find.text('Studio no longer has the file'), findsOneWidget);
    await tap();
    expect(sync.coming.of('a'), ComingState.waiting);
    sync.coming
      ..begin('a', done: 0, total: 1)
      ..arrived(['a']);
    await t.pumpAndSettle();
    expect(
      t.widget<ArrivingCover>(find.byType(ArrivingCover)).state,
      ComingState.came,
    );
    expect(notices.posted, isEmpty, reason: 'the row says it');
  });

  testWidgets('the card: one button for all, then how far, and Try again', (
    t,
  ) async {
    final sync = _Sync();
    addTearDown(sync.dispose);
    await sync.keepHere.setFormat(FormatProfile.opus192);
    var songs = [
      for (var i = 0; i < 4; i++) _song('u$i'),
      _song('far', canGet: false),
    ];
    Future<void> show() => t.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(
          body: ComingCard(sync: sync, songs: songs, offer: true, say: (_) {}),
        ),
      ),
    );
    await show();
    // 200 s at 192 kbit/s is 4.6 MB a song, not the 21.5 MB of its FLAC.
    expect(
      find.text('4 songs · ${sizeLabel(4 * 4800000)} · Opus 192'),
      findsOneWidget,
    );
    await t.tap(find.text('Download'));
    await t.pumpAndSettle();
    expect(find.text('4 songs are waiting'), findsOneWidget);
    expect(find.text('Download'), findsNothing);
    sync.when = KeepWhen.freePath;
    sync.coming
      ..begin('u0', done: 0, total: 4)
      ..got('u0', .5);
    await t.pumpAndSettle();
    expect(find.text('Downloading 1 of 4'), findsOneWidget);
    expect(find.text('Song u0'), findsOneWidget);
    sync.coming.fail('u0', 'Studio no longer has the file');
    sync.coming.rest();
    await t.pumpAndSettle();
    expect(find.text("1 song couldn't be downloaded"), findsOneWidget);
    expect(find.text('3 songs are waiting'), findsOneWidget);
    expect(find.textContaining('Wi-Fi or the cable'), findsOneWidget);
    await t.tap(find.text('Try again'));
    await t.pumpAndSettle();
    expect(find.text('4 songs are waiting'), findsOneWidget);
    sync.coming.noRoom(on: true);
    await t.pumpAndSettle();
    expect(find.text('This phone is full'), findsOneWidget);
    expect(find.text('Make some room for 4 more songs'), findsOneWidget);
  });
}
