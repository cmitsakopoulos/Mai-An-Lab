// notify(): every message as an OS notification (PLAN_NOTIFICATIONS.md, N0).
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:maian_native/maian_native.dart';
import 'package:mai_an_lab/core/notify.dart';
import 'package:mai_an_lab/core/progress_notify.dart';

class _Bridge implements NotificationBridge {
  final alerts = <Map<String, Object?>>[];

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
  }) async {}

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
  }) async => alerts.add({
    'key': key,
    'title': title,
    'content': content,
    'navigate_to': navigateTo,
    'action_label': actionLabel,
    'action_target': actionTarget,
    'channel': channel,
    'timeout': timeoutMs,
    'reply_to': replyTo,
  });

  @override
  Future<void> cancelAlert(String key) async {}
}

void main() {
  late _Bridge b;
  setUp(() => Notices.bridge = b = _Bridge());
  tearDown(() => Notices.bridge = null);

  test('a friend notice stays, on the Friends channel, with Reply', () {
    notify(
      'Ana',
      'hello',
      kind: NoticeKind.friend,
      key: 'friend:abc',
      navigateTo: 'together:chat:abc',
      replyTo: 'abc',
    );
    expect(b.alerts.single['channel'], 'friend');
    expect(b.alerts.single['key'], 'friend:abc');
    expect(b.alerts.single['timeout'], 0);
    expect(b.alerts.single['reply_to'], 'abc');
    expect(b.alerts.single['navigate_to'], 'together:chat:abc');
  });

  test('a confirmation shares one notification and goes away by itself', () {
    notify('Queue', 'Plays next');
    notify('Library', 'Saved 3 songs');
    expect(b.alerts.map((a) => a['key']), ['confirm', 'confirm']);
    expect(b.alerts.first['channel'], 'confirm');
    expect(b.alerts.first['timeout'], confirmFor.inMilliseconds);
    expect(b.alerts.first['navigate_to'], kOpenApp);
    expect(b.alerts.first['action_label'], isNull);
  });

  test('a problem is kept, one per area', () {
    notify('Sync', 'Can\'t reach the Mac', kind: NoticeKind.problem);
    notify('Playlists', 'Couldn\'t save', kind: NoticeKind.problem);
    expect(b.alerts.map((a) => a['key']), [
      'problem:Sync',
      'problem:Playlists',
    ]);
    expect(b.alerts.first['channel'], 'problem');
    expect(b.alerts.first['timeout'], 0);
  });

  test('a done message goes on Task Results', () {
    notify(
      'Scan',
      '120 songs added',
      kind: NoticeKind.done,
      navigateTo: 'library:open',
    );
    expect(b.alerts.single['key'], 'done:Scan');
    expect(b.alerts.single['channel'], '');
    expect(b.alerts.single['navigate_to'], 'library:open');
  });

  test('a button keeps the confirmation longer', () {
    notify('Downloads', 'Failed', action: ('Retry', 'downloads:retry'));
    expect(b.alerts.single['timeout'], confirmWithButtonFor.inMilliseconds);
    expect(b.alerts.single['action_target'], 'downloads:retry');
  });

  test('an empty message posts nothing', () {
    notify('Library', '  ');
    expect(b.alerts, isEmpty);
  });

  test('Undo runs once, and not after the notification is gone', () {
    var t = DateTime(2026, 12, 12);
    Notices.now = () => t;
    addTearDown(() => Notices.now = DateTime.now);
    var undone = 0;
    notify('Playlists', 'Removed 2 songs', undo: () => undone++);
    final target = b.alerts.single['action_target']! as String;
    expect(b.alerts.single['action_label'], 'Undo');
    expect(target, startsWith('run:'));
    final id = target.substring('run:'.length);
    Notices.run(id);
    Notices.run(id);
    expect(undone, 1);

    notify('Playlists', 'Removed 1 song', undo: () => undone++);
    final gone = (b.alerts.last['action_target']! as String).substring(4);
    expect(Notices.pendingButtons, 1);
    t = t.add(confirmWithButtonFor + const Duration(seconds: 31));
    expect(Notices.pendingButtons, 0);
    Notices.run(gone);
    expect(undone, 1);
    expect(
      b.alerts.last['content'],
      'That button has expired. Do it again from the app.',
    );
  });

  test("a problem's button works for longer", () {
    var t = DateTime(2026, 12, 12);
    Notices.now = () => t;
    addTearDown(() => Notices.now = DateTime.now);
    var installs = 0;
    notify(
      'Soulseek',
      'The engine is missing',
      kind: NoticeKind.problem,
      press: ('Install', () => installs++),
    );
    expect(b.alerts.single['action_label'], 'Install');
    expect(b.alerts.single['timeout'], 0);
    t = t.add(const Duration(minutes: 20));
    Notices.run((b.alerts.single['action_target']! as String).substring(4));
    expect(installs, 1);
  });

  test('until messages say their kind, failures read as problems', () {
    for (final t in [
      'Backup failed: HTTP 500',
      "Couldn't save the playlist",
      'Could not load details: x',
      "Can't reach the computer",
      '✗ Connection failed',
      'Speech error: busy',
    ]) {
      expect(kindOf(t), NoticeKind.problem, reason: t);
    }
    for (final t in [
      'Plays next',
      'Saved 3 songs',
      'Offload complete: 3 tracks analysed.',
    ]) {
      expect(kindOf(t), NoticeKind.confirm, reason: t);
    }
    expect(kindOf('Plays next', problem: true), NoticeKind.problem);
    notifyText('Sync', 'Upload failed');
    expect(b.alerts.single['key'], 'problem:Sync');
  });
}
