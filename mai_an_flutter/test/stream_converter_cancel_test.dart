import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/catalogue.dart' show FormatProfile;
import 'package:mai_an_lab/convert/fake_transcoder.dart';
import 'package:mai_an_lab/convert/transcoder.dart';
import 'package:mai_an_lab/stream/stream_converter.dart';
import 'package:mai_an_lab/sync/rpc.dart';

/// One conversion under way in the test.
class _Going {
  _Going(this.src, this.dst, this.cancel);
  final String src, dst;
  final TranscodeCancel cancel;
  final _done = Completer<TranscodeOutcome>();

  void finish() {
    File(dst).writeAsStringSync('aac');
    _done.complete(
      const TranscodeOutcome.success(
        outputPath: '',
        durationMs: 1,
        inputDurationMs: 1,
      ),
    );
  }
}

void main() {
  late Directory dir;
  late List<_Going> going;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('mai_an_cancel');
    going = [];
  });
  tearDown(() => dir.deleteSync(recursive: true));

  StreamConverter converter({Duration? patience}) => StreamConverter(
    dir: Directory('${dir.path}/conv'),
    patience: patience ?? const Duration(minutes: 1),
    toAac: (src, dst, kbps, cancel) {
      final it = _Going(src, dst, cancel);
      cancel.addListener(() {
        if (!it._done.isCompleted) {
          it._done.complete(const TranscodeOutcome.cancelled());
        }
      });
      going.add(it);
      return it._done.future;
    },
  );

  String song(String name) =>
      (File('${dir.path}/$name.flac')..writeAsStringSync(name)).path;

  /// Until [n] conversions have begun: the files they need are looked at first,
  /// which takes as long as it takes.
  Future<void> begun(int n) async {
    for (var i = 0; i < 500 && going.length < n; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    await pumpEventQueue();
  }

  final cancelled = throwsA(
    isA<RpcException>().having((e) => e.code, 'code', RpcException.cancelled),
  );

  test('a skipped song makes way for the one asked for next', () async {
    final conv = converter();
    final skip = Completer<void>();
    final first = conv.convert(
      song('a'),
      FormatProfile.aac192,
      cancel: skip.future,
    );
    await begun(1);
    skip.complete();
    await expectLater(first, cancelled);
    expect(going.single.cancel.isCancelled, isFalse, reason: 'may come back');

    final second = conv.convert(song('b'), FormatProfile.aac192);
    await begun(2);
    expect(going.first.cancel.isCancelled, isTrue);
    going.last.finish();
    expect(File(await second).readAsStringSync(), 'aac');
    expect(conv.dir.listSync(), hasLength(1), reason: 'no half file left');
  });

  test('it stops at once when another already waits', () async {
    final conv = converter();
    final skip = Completer<void>();
    final first = conv.convert(
      song('a'),
      FormatProfile.aac192,
      cancel: skip.future,
    );
    final second = conv.convert(song('b'), FormatProfile.aac192);
    await begun(2);
    skip.complete();
    await expectLater(first, cancelled);
    expect(going.first.cancel.isCancelled, isTrue);
    expect(going.last.cancel.isCancelled, isFalse);
    going.last.finish();
    await second;
  });

  test('an ask cut off by the link finds its conversion again', () async {
    final conv = converter(patience: const Duration(milliseconds: 200));
    final a = song('a'), cut = Completer<void>();
    final first = conv.convert(a, FormatProfile.aac192, cancel: cut.future);
    await begun(1);
    cut.complete();
    await expectLater(first, cancelled);
    final again = conv.convert(a, FormatProfile.aac192);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(going, hasLength(1));
    expect(going.single.cancel.isCancelled, isFalse);
    going.single.finish();
    await again;
  });

  test('one nobody comes back for stops, and can start anew', () async {
    final conv = converter(patience: const Duration(milliseconds: 20));
    final a = song('a'), skip = Completer<void>();
    final first = conv.convert(a, FormatProfile.aac192, cancel: skip.future);
    await begun(1);
    skip.complete();
    await expectLater(first, cancelled);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(going.single.cancel.isCancelled, isTrue);

    final again = conv.convert(a, FormatProfile.aac192);
    await begun(2);
    expect(going, hasLength(2));
    expect(going.last.dst, isNot(going.first.dst));
    going.last.finish();
    expect(File(await again).existsSync(), isTrue);
  });

  test('one of two who wait leaves: the other still gets it', () async {
    final conv = converter();
    final a = song('a'), skip = Completer<void>();
    final first = conv.convert(a, FormatProfile.aac192, cancel: skip.future);
    final second = conv.convert(a, FormatProfile.aac192);
    await begun(1);
    skip.complete();
    await expectLater(first, cancelled);
    expect(going.single.cancel.isCancelled, isFalse);
    going.single.finish();
    await second;
  });

  test('only a passing copy asks for the quick check', () async {
    final backend = FakeTranscodeBackend();
    final t = Transcoder(backend: backend);
    await t.toAac(song('a'), '${dir.path}/a.m4a');
    await t.toAac(song('b'), '${dir.path}/b.m4a', quickCheck: true);
    expect(backend.calls.map((c) => c.quickCheck), [false, true]);
  });
}
