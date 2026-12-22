import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/player/ios_audio_activation.dart';

void main() {
  late IosAudioActivation session;
  late bool local;
  late List<String> events;
  setUp(() {
    session = IosAudioActivation();
    local = true;
    events = [];
  });

  Future<void> start(Future<bool> Function() activate) => session.start(
    activate: activate,
    local: () => local,
    play: () => events.add('play'),
    denied: () => events.add('denied'),
  );

  test('!int leaves playback paused until the next explicit play', () async {
    await start(() async => throw PlatformException(code: '560557684'));
    expect(events, ['denied']);
    await start(() async => true);
    expect(events, ['denied', 'play']);
  });

  test('false is a denial, unrelated failures remain visible', () async {
    await start(() async => false);
    await expectLater(
      start(() async => throw PlatformException(code: 'other')),
      throwsA(isA<PlatformException>()),
    );
    expect(events, ['denied']);
  });

  test('pause and Mac handover supersede an activation in flight', () async {
    for (final handover in [false, true]) {
      final answer = Completer<bool>();
      final pending = start(() => answer.future);
      if (handover) {
        local = false;
      } else {
        session.cancel();
      }
      answer.complete(true);
      await pending;
    }
    await start(() => fail('never activate while the Mac owns playback'));
    expect(events, isEmpty);
  });

  test('only a permitted and still wanted interruption resume plays once', () {
    session.interrupted(playing: true);
    expect(session.resumeIfAllowed(allowed: false), isFalse);
    expect(session.resumeIfAllowed(allowed: true), isFalse);
    session.interrupted(playing: true);
    session.cancel();
    expect(session.resumeIfAllowed(allowed: true), isFalse);
    session.interrupted(playing: false);
    expect(session.resumeIfAllowed(allowed: true), isFalse);
    session.interrupted(playing: true);
    expect(session.resumeIfAllowed(allowed: true), isTrue);
    expect(session.resumeIfAllowed(allowed: true), isFalse);
  });
}
