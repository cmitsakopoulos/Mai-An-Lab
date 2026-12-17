// 5.2 M1: every transfer state, failure and engine end → one line, one
// action.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/search/search_result_menu.dart';
import 'package:mai_an_lab/settings/settings_kit.dart';
import 'package:mai_an_lab/soulseek/soulseek_results.dart';
import 'package:mai_an_lab/ui/tokens.dart';
import 'package:mai_an_lab/downloads/download_queue.dart';
import 'package:mai_an_lab/search/search_messages.dart';
import 'package:mai_an_lab/soulseek/soulseek_engine.dart';
import 'package:mai_an_lab/soulseek/soulseek_models.dart';

SoulseekTransfer t(
  TransferState s, {
  int? pos,
  String? message,
  int bytes = 0,
}) =>
    SoulseekTransfer(
        username: 'alice',
        file: const SoulseekFile(filename: r'm\A\B\01 - x.flac', size: 2097152),
        state: s,
      )
      ..queuePosition = pos
      ..message = message
      ..bytes = bytes;

void main() {
  test('Paused receipts retain exact offsets and handle unknown sizes', () {
    SoulseekTransfer receipt(int bytes, int total) => SoulseekTransfer(
      username: 'alice',
      file: SoulseekFile(filename: 'song.flac', size: total),
      state: TransferState.paused,
    )..bytes = bytes;
    for (final size in [0, -1, 13000000]) {
      expect(
        pausedDownload(receipt(0, size)),
        'Paused before the download started.',
      );
    }
    final partial = receipt(4194321, 13000000);
    expect(pausedDownload(partial), 'Paused at 4.0 MB of 12.4 MB.');
    expect(partial.bytes, 4194321);
    expect(partial.file.size, 13000000);
    expect(pausedDownload(receipt(1, -1)), 'Paused after 1 byte.');
    expect(pausedDownload(receipt(32768, 0)), 'Paused after 32 KB.');
    expect(transferSize(0), 'Size unknown');
    expect(transferSize(1 << 30), '1.0 GB');
    final unknown = receipt(0, 0)..state = TransferState.transferring;
    expect(transferMessage(unknown).line, 'Downloading from alice…');
    unknown.bytes = 32768;
    expect(transferMessage(unknown).line, '32 KB received from alice');
  });

  test('every transfer state has a line and the right action', () {
    final now = DateTime(2026, 12, 14, 12);
    final table = <(SoulseekTransfer, SearchMessage)>[
      (
        t(TransferState.requested),
        const SearchMessage(
          'Asking alice…',
          MessageTone.waiting,
          MessageAction.trySomeoneElse,
        ),
      ),
      (
        t(TransferState.queuedRemotely, pos: 14),
        const SearchMessage(
          "In alice's queue, position 14",
          MessageTone.waiting,
          MessageAction.trySomeoneElse,
        ),
      ),
      (
        t(TransferState.queuedRemotely),
        const SearchMessage(
          "In alice's queue",
          MessageTone.waiting,
          MessageAction.trySomeoneElse,
        ),
      ),
      (
        t(TransferState.transferring, bytes: 1048576),
        const SearchMessage(
          '50% of 2.0 MB from alice',
          MessageTone.working,
          MessageAction.stop,
        ),
      ),
      (
        t(TransferState.completed),
        const SearchMessage('Saved', MessageTone.done),
      ),
      (
        t(TransferState.cancelled),
        const SearchMessage(
          'Stopped',
          MessageTone.quiet,
          MessageAction.getAgain,
        ),
      ),
      (
        t(TransferState.paused),
        const SearchMessage(
          'Paused while Soulseek is offline; it continues when you go online',
          MessageTone.waiting,
          MessageAction.goOnline,
        ),
      ),
    ];
    for (final (tr, want) in table) {
      expect(transferMessage(tr, now: now, lastBytesAt: now), want);
    }
    // Every state is covered (failed has its own table below).
    expect({
      for (final (tr, _) in table) tr.state,
      TransferState.failed,
    }, TransferState.values.toSet());
  });

  test('a minute without bytes is Stalled, with Try someone else', () {
    final now = DateTime(2026, 12, 14, 12);
    final m = transferMessage(
      t(TransferState.transferring, bytes: 10),
      now: now,
      lastBytesAt: now.subtract(kStalledAfter),
    );
    expect(m.line, 'Stalled: nothing from alice for a minute');
    expect(m.loud, isTrue);
    expect(m.action, MessageAction.trySomeoneElse);
    expect(
      transferMessage(
        t(TransferState.transferring),
        now: now,
        lastBytesAt: now.subtract(const Duration(seconds: 59)),
      ).tone,
      MessageTone.working,
    );
  });

  test('saved says where and in what format', () {
    expect(
      transferMessage(
        t(TransferState.completed),
        savedAs: 'on Server · AAC 320',
      ).line,
      'Saved on Server · AAC 320',
    );
  });

  test(
    'failures: the engine reason in plain words; loud; the right way out',
    () {
      final table = <(String?, String, MessageAction)>[
        (
          'The peer is offline.',
          'they went offline',
          MessageAction.trySomeoneElse,
        ),
        (
          'The peer refused: Queued',
          'they refused',
          MessageAction.trySomeoneElse,
        ),
        (
          'The peer refused: Too many files',
          'they allow fewer files at once',
          MessageAction.trySomeoneElse,
        ),
        (
          'The peer refused: File not shared.',
          "they don't share it any more",
          MessageAction.trySomeoneElse,
        ),
        (
          "The peer didn't answer.",
          "they didn't answer",
          MessageAction.trySomeoneElse,
        ),
        (
          "The peer's file isn't the size it said.",
          "their file isn't the size it said",
          MessageAction.trySomeoneElse,
        ),
        (
          'Not enough free storage on the phone for this file.',
          'not enough free space on this phone',
          MessageAction.dismiss,
        ),
        (
          'Not connected to Soulseek.',
          "Soulseek wasn't connected",
          MessageAction.dismiss,
        ),
        (
          'The file is bigger than Mai-An downloads (4 GB).',
          'the file is bigger than 4 GB',
          MessageAction.dismiss,
        ),
        ('Disk on fire', 'Disk on fire', MessageAction.trySomeoneElse),
        (null, 'no reason given', MessageAction.trySomeoneElse),
      ];
      for (final (engine, why, action) in table) {
        final m = transferMessage(t(TransferState.failed, message: engine));
        expect(m.line, "Couldn't get it from alice: $why", reason: '$engine');
        expect(m.action, action, reason: '$engine');
        expect(m.loud, isTrue);
      }
    },
  );

  test('one notification per peer for failed files', () {
    final one = failureNotice('alice', [
      t(TransferState.failed, message: 'The peer is offline.'),
    ]);
    expect(one.title, "Couldn't get a file from alice");
    expect(one.body, startsWith('They went offline.'));
    final three = failureNotice('alice', [
      for (var i = 0; i < 3; i++)
        t(TransferState.failed, message: 'The peer is offline.'),
    ]);
    expect(three.title, "Couldn't get 3 files from alice");
    final mixed = failureNotice('alice', [
      t(TransferState.failed, message: 'The peer is offline.'),
      t(TransferState.failed, message: "The peer didn't answer."),
    ]);
    expect(mixed.body, startsWith('See Downloads for why.'));
    expect(mixed.body, contains('Nothing is retried on its own'));
  });

  test('engine ends', () {
    final table = <(EngineEnd, String, MessageAction)>[
      (
        const EngineEnd(EngineEndReason.network),
        'Your VPN dropped, so Soulseek went offline',
        MessageAction.checkVpn,
      ),
      (
        const EngineEnd(EngineEndReason.kicked, 'Logged in elsewhere'),
        'The Soulseek server ended the login: Logged in elsewhere',
        MessageAction.goOnline,
      ),
      (
        const EngineEnd(EngineEndReason.died),
        'The Soulseek engine stopped unexpectedly',
        MessageAction.goOnline,
      ),
      (
        const EngineEnd(EngineEndReason.drained),
        'Downloads finished, so Soulseek went offline',
        MessageAction.none,
      ),
    ];
    for (final (end, line, action) in table) {
      final m = engineEndMessage(end);
      expect(m.line, line);
      expect(m.action, action);
    }
    expect({
      for (final (e, _, _) in table) e.reason,
    }, EngineEndReason.values.toSet());
  });

  test('search progress and no answers', () {
    expect(
      soulseekSearchMessage(running: true, people: 34, files: 812).line,
      'Asking Soulseek… 34 people, 812 files',
    );
    expect(
      soulseekSearchMessage(running: true, people: 0, files: 0).action,
      MessageAction.stop,
    );
    expect(
      soulseekSearchMessage(running: false, people: 34, files: 812).line,
      'Done: 34 people answered',
    );
    expect(
      soulseekSearchMessage(running: false, people: 1, files: 2).line,
      'Done: 1 person answered',
    );
    final none = noAnswersMessage('sine 2001 flac');
    expect(
      none.line,
      contains('Nobody shared anything matching “sine 2001 flac”'),
    );
    expect(none.action, MessageAction.saveToWishlist);
  });

  test('messages serialise for the Companion page', () {
    expect(transferMessage(t(TransferState.queuedRemotely, pos: 2)).toJson(), {
      'line': "In alice's queue, position 2",
      'tone': 'waiting',
      'action': 'trySomeoneElse',
      'actionLabel': 'Try someone else',
    });
  });

  test('Qobuz/Deezer jobs: the same words everywhere (M4)', () {
    final queue = DownloadQueue(_Host())..holdWorker = true;
    final j = queue.enqueue({
      'source': 'qobuz',
      'media_type': 'track',
      'id': '1',
      'ui_title': 'Blue',
    }, qualityTier: 'cd');
    expect(jobMessage(j).line, 'Waiting to start');
    queue.set(
      j,
      state: JobState.downloading,
      status: 'Downloading',
      detail: '42%',
    );
    expect(jobMessage(j).line, 'Downloading · 42%');
    expect(jobMessage(j).action, MessageAction.stop);
    queue.set(
      j,
      state: JobState.failed,
      status: 'Failed',
      detail: 'Not streamable',
    );
    final failed = jobMessage(j);
    expect(failed.line, "Couldn't download it: Not streamable");
    expect(failed.loud, isTrue);
    expect(failed.action, MessageAction.getAgain);
    queue.set(j, state: JobState.done, detail: '');
    expect(jobMessage(j).line, 'Saved · CD');
    queue.set(j, state: JobState.cancelled);
    expect(jobMessage(j).line, 'Stopped');
  });

  testWidgets('ⓘ next to the details that need explaining (M5)', (
    tester,
  ) async {
    final row =
        (SoulseekResultSet()..add(
              const SoulseekResponse(
                username: 'alice',
                hasFreeUploadSlot: false,
                uploadSpeed: 2 << 20,
                queueLength: 4,
                files: [
                  SoulseekFile(
                    filename: r'm\A\B\01 - x.flac',
                    size: 3 << 20,
                    bitDepth: 24,
                    sampleRate: 96000,
                  ),
                ],
              ),
            ))
            .tracks
            .single;
    await tester.pumpWidget(
      MaterialApp(
        theme: Tokens.theme(),
        home: Scaffold(body: SearchResultCard(item: row)),
      ),
    );
    // Quality, Their queue, Speed.
    expect(find.byType(SettingsInfoButton), findsNWidgets(3));
    await tester.tap(find.bySemanticsLabel('About Queues and free slots'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Try someone else asks another person'),
      findsOneWidget,
    );
  });
}

class _Host implements DownloadHost {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
