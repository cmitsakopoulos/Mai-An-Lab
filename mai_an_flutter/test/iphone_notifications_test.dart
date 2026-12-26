// Dart-side contract tests for N3 (friend alert channel + mute/switch gating)
// and F2/N4 (ProgressNotifier.finish passes look['keep'] for failure/paused
// summaries so iOS never auto-expires them). Native N3/N2/N4/N5 wiring is
// exercised by host_harness/test_notifications.sh and RunnerTests.swift.
import 'package:flutter_test/flutter_test.dart';
import 'package:maian_native/maian_native.dart';
import 'package:mai_an_lab/core/notify.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:mai_an_lab/sync/friends_phone.dart';

class _RecordingBridge implements NotificationBridge {
  final alerts = <Map<String, Object?>>[];
  final progress = <Map<String, Object?>>[];

  @override
  Stream<NotificationAction> get actions => const Stream.empty();

  @override
  Future<void> showProgress({
    required String job,
    required String title,
    required String content,
    required int progress,
    required int total,
    required bool done,
    required bool cancellable,
    String? actionLabel,
    String? actionTarget,
    Map<String, Object?> look = const {},
  }) async => this.progress.add({
    'job': job,
    'content': content,
    'done': done,
    'look': look,
  });

  @override
  Future<void> showAlert({
    required String key,
    required String title,
    required String content,
    String navigateTo = '',
    String? actionLabel,
    String? actionTarget,
    bool urgent = false,
    String icon = '',
    String channel = '',
    int timeoutMs = 0,
    String? replyTo,
  }) async => alerts.add({'key': key, 'channel': channel, 'urgent': urgent});

  @override
  Future<void> cancelAlert(String key) async {}
}

void main() {
  late _RecordingBridge bridge;
  setUp(() => Notices.bridge = bridge = _RecordingBridge());
  tearDown(() => Notices.bridge = null);

  test(
    'N3 contract: friend alerts use friend channel while confirm/problem/done do not',
    () {
      notify('Ana', 'hello', kind: NoticeKind.friend, key: 'friend:ana');
      notify('Library', 'Saved', kind: NoticeKind.confirm);
      notify('Sync', 'Offline', kind: NoticeKind.problem);
      notify('Backup', 'Done', kind: NoticeKind.done);

      expect(bridge.alerts[0]['channel'], 'friend');
      expect(bridge.alerts[0]['urgent'], isFalse);
      expect(bridge.alerts[1]['channel'], 'confirm');
      expect(bridge.alerts[2]['channel'], 'problem');
      expect(bridge.alerts[3]['channel'], '');
    },
  );

  test(
    'N3 contract: friend switches and muted friends gate friend notices',
    () {
      final state = <String, Object?>{
        'notify': {
          'off': ['listen', 'playlist'],
          'muted': ['bob'],
        },
      };
      expect(PhoneFriends.wants(state, 'message', 'ana'), isTrue);
      expect(PhoneFriends.wants(state, 'message', 'bob'), isFalse);
      expect(PhoneFriends.wants(state, 'song', 'bob'), isFalse);
      expect(PhoneFriends.wants(state, 'listen', 'ana'), isFalse);
      expect(PhoneFriends.wants(state, 'playlist'), isFalse);
      expect(PhoneFriends.wants(state, 'request'), isTrue);
    },
  );

  test('F2: ProgressNotifier.finish marks kept failure summaries in look', () {
    final plain = ProgressNotifier('backup', 'Backup', bridge: bridge)
      ..stage('Uploading…');
    plain.finish('Backup saved');
    final plainDone = bridge.progress.last;
    expect(plainDone['done'], isTrue);
    expect((plainDone['look'] as Map)['keep'], isNull);

    final failed = ProgressNotifier('backup', 'Backup', bridge: bridge)
      ..stage('Uploading…');
    failed.finish('Backup failed: offline', null, null, true);
    final failedDone = bridge.progress.last;
    expect(failedDone['done'], isTrue);
    expect((failedDone['look'] as Map)['keep'], isTrue);
  });
}
