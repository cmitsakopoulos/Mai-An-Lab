// Play the original when connected (5.3): a song kept small here plays from
// the lossless file another device holds, and from the phone's own whenever
// that isn't to be had at once.
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart'
    show FormatProfile, SongCopy, StreamCache, StreamDevice;
import 'package:mai_an_lab/stream/song_audio_source.dart';
import 'package:mai_an_lab/stream/streamer.dart';

import 'streaming_test.dart' show bytesOf, copy;

void main() {
  late Directory dir;
  late SongStreamer st;
  late String own;
  late Map<String, String> prefs;
  late List<SongCopy> copies;
  final small = bytesOf(400, 3), flac = bytesOf(3000);
  var connected = true, asked = 0;
  var net = (relayed: false, metered: false);
  Future<({Uint8List bytes, int total})> Function(int, int)? answers;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('original_first');
    own = '${dir.path}/a.m4a';
    File(own).writeAsBytesSync(small);
    connected = true;
    asked = 0;
    net = (relayed: false, metered: false);
    answers = null;
    prefs = {SongStreamer.originalsHerePref: 'true'};
    copies = [
      copy(
        file: 1,
        device: 'phone',
        here: true,
        codec: 'opus',
        bitrate: 192,
        size: 400,
        path: own,
      ),
      copy(
        file: 2,
        device: 'srv',
        name: 'OptiPlex',
        size: 3000,
        bitDepth: 16,
        sampleRate: 44100,
        sha: '${sha256.convert(flac)}',
      ),
    ];
    st =
        SongStreamer(
            cache: StreamCache(Directory('${dir.path}/cache')),
            copies: (_) async => copies,
            devices: ({fill = false}) => [
              StreamDevice(
                uid: 'srv',
                name: 'OptiPlex',
                connected: connected,
                fetch: (c, start, n) {
                  asked++;
                  if (answers case final a?) return a(start, n);
                  final end = (start + n).clamp(0, flac.length);
                  return Future.value((
                    bytes: Uint8List.sublistView(flac, start, end),
                    total: flac.length,
                  ));
                },
              ),
            ],
            metered: () async => net.metered,
            pref: (k) => prefs[k],
            savePref: (k, v) async => prefs[k] = v,
          )
          ..songAt = ((p) async => p == own ? 'song-1' : null)
          ..network = () => net;
  });
  tearDown(() {
    st.dispose();
    dir.deleteSync(recursive: true);
  });

  OriginalFirstSource source() => OriginalFirstSource(st, own);
  Future<List<int>> play(OriginalFirstSource s, [int? from]) async {
    final r = await s.request(from);
    return [await for (final part in r.stream) ...part];
  }

  test('the original plays, and the menu says so', () async {
    final s = source();
    expect(await play(s), flac);
    expect(s.playsOther, isTrue);
    expect(st.playsOriginal(own), isTrue);
    final now = (await st.choices('song-1', path: own)).where((c) => c.chosen);
    expect(now.single.copy.device, 'srv');
    // The file here is as it was.
    expect(File(own).readAsBytesSync(), small);
  });

  group('the phone\'s own plays', () {
    Future<void> isOwn({int fetched = 0}) async {
      final s = source();
      expect(await play(s), small);
      expect(s.playsOther, isFalse);
      expect(st.playsOriginal(own), isFalse);
      expect(asked, fetched);
      // Settled for this source, whatever comes back.
      expect(await play(s, 100), small.sublist(100));
    }

    test('with the switch off, as it is at first', () async {
      prefs.clear();
      expect(st.playOriginals, isFalse);
      await isOwn();
    });
    test('without a connection', () async {
      connected = false;
      await isOwn();
    });
    test('on mobile data', () async {
      net = (relayed: false, metered: true);
      prefs[StreamMode.pref] = 'always';
      await isOwn();
    });
    test('through the relay', () async {
      net = (relayed: true, metered: false);
      await isOwn();
    });
    test('with streaming off', () async {
      prefs[StreamMode.pref] = 'off';
      await isOwn();
    });
    test('when nothing better is elsewhere', () async {
      copies[1] = copy(file: 2, device: 'srv', codec: 'opus', bitrate: 192);
      await isOwn();
    });
    test('when a smaller copy was picked in the player', () async {
      await st.pickQuality(FormatProfile.opus192);
      final s = source();
      // No cap on this fake device, so the pick alone decides.
      expect(await play(s), small);
    });
    test('when it is asked for in the menu, for that play', () async {
      st.askOwn(own);
      await isOwn();
      st.unpin();
      expect(await play(source()), flac);
    });
    test('when the computer refuses', () async {
      answers = (_, _) => throw const SocketException('gone');
      final s = source();
      expect(await play(s), small);
      expect(s.playsOther, isFalse);
    });
    test('when the drive takes too long to wake', () async {
      final was = SongStreamer.originalWait;
      SongStreamer.originalWait = const Duration(milliseconds: 50);
      addTearDown(() => SongStreamer.originalWait = was);
      final late = Completer<({Uint8List bytes, int total})>();
      answers = (_, _) => late.future;
      final s = source();
      expect(await play(s), small);
      late.complete((bytes: flac, total: flac.length));
      await pumpEventQueue();
      // Too late for this play.
      expect(await play(s), small);
      expect(st.playsOriginal(own), isFalse);
      expect(st.streams, isEmpty);
    });
  });

  test('broken off, it goes on from the phone\'s own', () async {
    final s = source();
    await play(s);
    s.useOwn();
    expect(s.playsOther, isFalse);
    expect(st.playsOriginal(own), isFalse);
    expect(await play(s), small);
  });

  test('only files that can be a small copy ask', () {
    expect(OriginalFirstSource.suits('/m/a.m4a'), isTrue);
    expect(OriginalFirstSource.suits('/m/a.OPUS'), isTrue);
    expect(OriginalFirstSource.suits('/m/a.flac'), isFalse);
    expect(OriginalFirstSource.suits('/m/a.mp3'), isFalse);
  });
}
