import 'dart:async';

import 'package:flutter/foundation.dart';

import 'progress_notify.dart';

/// The app's messages, as OS notifications only (PLAN_NOTIFICATIONS.md, N).
/// Nothing is shown inside the app any more: every message goes through
/// [notify].
///
/// * [NoticeKind.confirm]: what a tap did ("Plays next", "Saved 3 songs").
///   One notification for all of them, so they replace each other and never
///   pile up; it pops up and goes away by itself.
/// * [NoticeKind.problem]: something didn't work. One per [Notice.title]
///   (the area: "Playlists", "Sync"), kept until dismissed.
/// * [NoticeKind.done]: a job's outcome, on Task Results, one per title.
enum NoticeKind { confirm, problem, done }

/// How long a confirmation stays; longer when it has a button.
const confirmFor = Duration(seconds: 4);
const confirmWithButtonFor = Duration(seconds: 8);

/// Where a tap on a notification with no target of its own goes: the app,
/// as it was ([Notices.openApp] is registered for it).
const kOpenApp = 'app';

class Notices {
  Notices._();

  /// Stands in for the real one in tests.
  static NotificationBridge? bridge;

  static final _undo = <String, VoidCallback>{};
  static int _seq = 0;

  /// The `undo:<id>` button: runs the action it was posted with, once.
  static void runUndo(String id) {
    final f = _undo.remove(id);
    if (f == null) return;
    try {
      f();
    } catch (e) {
      debugPrint('undo $id failed: $e');
    }
  }

  /// The [kOpenApp] target: opening the app was all it asked.
  static void openApp(String _) {}

  /// Undo actions still waiting (tests).
  @visibleForTesting
  static int get pendingUndos => _undo.length;

  static String _keep(VoidCallback f, Duration until) {
    final id = '${++_seq}';
    _undo[id] = f;
    // The notification is gone by then; a press after that does nothing.
    Timer(until + const Duration(seconds: 30), () => _undo.remove(id));
    return id;
  }
}

/// Posts a message as an OS notification ([NoticeKind]). [title] says where
/// it's from ("Library", "Sync"); [body] what happened. [navigateTo] opens
/// a screen on tap (a [NotificationRouter] target); [action] adds a button
/// that does the same; [undo] adds an Undo button that runs it.
void notify(
  String title,
  String body, {
  NoticeKind kind = NoticeKind.confirm,
  String? key,
  String navigateTo = kOpenApp,
  NotifyAction? action,
  VoidCallback? undo,
  String icon = '',
}) {
  if (body.trim().isEmpty) return;
  final button = undo != null || action != null;
  final stay = button ? confirmWithButtonFor : confirmFor;
  if (undo != null) action = ('Undo', 'undo:${Notices._keep(undo, stay)}');
  final (channel, k, timeout) = switch (kind) {
    NoticeKind.confirm => ('confirm', 'confirm', stay),
    NoticeKind.problem => ('problem', key ?? 'problem:$title', Duration.zero),
    NoticeKind.done => ('', key ?? 'done:$title', Duration.zero),
  };
  (Notices.bridge ?? NotificationBridge.instance)
      .showAlert(
        key: k,
        title: title,
        content: body,
        navigateTo: navigateTo,
        actionLabel: action?.$1,
        actionTarget: action?.$2,
        icon: icon,
        channel: channel,
        timeoutMs: timeout.inMilliseconds,
      )
      .catchError((Object e) => debugPrint('notice ($k) failed: $e'));
}

/// Until each message says its kind (N4), one that reads like a failure is
/// a problem and the rest are confirmations.
NoticeKind kindOf(String text, {bool problem = false}) =>
    problem || _failed.hasMatch(text) ? NoticeKind.problem : NoticeKind.confirm;

final _failed = RegExp(
  r"^\s*✗|\b(fail(s|ed|ure)?|error|couldn.t|could not|can.t|cannot|unable)\b",
  caseSensitive: false,
);

/// [notify] for the old one-string message helpers: [title] is their area.
void notifyText(String title, String text, {bool problem = false}) =>
    notify(title, text, kind: kindOf(text, problem: problem));
