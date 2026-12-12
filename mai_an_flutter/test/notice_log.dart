// Records the app's OS notifications (lib/core/notify.dart) in widget
// tests: what used to be a toast on screen is now a notification.
import 'package:maian_native/maian_native.dart';
import 'package:mai_an_lab/core/notify.dart';
import 'package:mai_an_lab/core/progress_notify.dart';
import 'package:flutter_test/flutter_test.dart';

class NoticeLog implements NotificationBridge {
  /// (title, body, key) of every notification posted.
  final posted = <({String title, String body, String key})>[];

  /// Starts recording for the current test.
  static NoticeLog start() {
    final log = NoticeLog();
    Notices.bridge = log;
    addTearDown(() {
      if (identical(Notices.bridge, log)) Notices.bridge = null;
    });
    return log;
  }

  Iterable<String> get bodies => posted.map((n) => n.body);

  /// Whether a notification said [text] (or, with [containing], included it).
  bool said(String text, {bool containing = false}) =>
      bodies.any((b) => containing ? b.contains(text) : b == text);

  /// The kind [text] was posted as, read from its key.
  bool problem(String text) =>
      posted.any((n) => n.body == text && n.key.startsWith('problem'));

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
  }) async => posted.add((title: title, body: content, key: key));

  @override
  Future<void> cancelAlert(String key) async {}
}

/// Matches a [NoticeLog] that posted [text].
Matcher noticed(String text, {bool containing = false}) => predicate<NoticeLog>(
  (l) => l.said(text, containing: containing),
  'a notification saying "$text"',
);
