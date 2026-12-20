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
/// * [NoticeKind.friend]: something from a friend (Together, T5), on the
///   Friends channel, with a sound; one per key (one card per friend).
enum NoticeKind { confirm, problem, done, friend }

/// How long a confirmation stays; longer when it has a button.
const confirmFor = Duration(seconds: 4);
const confirmWithButtonFor = Duration(seconds: 8);

/// How long a button on a problem or a result still works.
const keepProblemButtonFor = Duration(minutes: 30);

/// Where a tap on a notification with no target of its own goes: the app,
/// as it was ([Notices.openApp] is registered for it).
const kOpenApp = 'app';

class Notices {
  Notices._();

  /// Stands in for the real one in tests.
  static NotificationBridge? bridge;

  /// Told of every message posted ([AppNotifications.missed]: one that
  /// can't be seen brings the closed card back).
  static VoidCallback? onPost;

  /// The clock button lifetimes are measured on (tests move it).
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  static final _buttons = <String, (VoidCallback, DateTime)>{};
  static int _seq = 0;
  static final _pressed = <String>{};

  /// The `run:<id>` button (Undo, Install…): runs the action it was posted
  /// with, once, while its notification can still be showing.
  ///
  /// A button whose action is gone (Android closed the app since, or it
  /// expired) says so instead of opening the app to nothing.
  static void run(String id) {
    _forget();
    final f = _buttons.remove(id)?.$1;
    if (f == null) {
      if (_pressed.contains(id)) return;
      notify(
        'Mai An',
        'That button has expired. Do it again from the app.',
        key: 'button-expired',
      );
      return;
    }
    _pressed.add(id);
    try {
      f();
    } catch (e) {
      debugPrint('notification button $id failed: $e');
    }
  }

  /// The [kOpenApp] target: opening the app was all it asked.
  static void openApp(String _) {}

  /// Buttons still waiting (tests).
  @visibleForTesting
  static int get pendingButtons {
    _forget();
    return _buttons.length;
  }

  /// A notification button target that runs [f] once (a `run:` target), for a
  /// card's action such as a finished job's Retry.
  static String button(
    VoidCallback f, {
    Duration until = keepProblemButtonFor,
  }) => 'run:${_keep(f, until)}';

  static String _keep(VoidCallback f, Duration until) {
    _forget();
    final id = '${++_seq}';
    // The notification is gone by then; a press after that does nothing.
    _buttons[id] = (f, now().add(until + const Duration(seconds: 30)));
    return id;
  }

  static void _forget() {
    final t = now();
    _buttons.removeWhere((_, b) => b.$2.isBefore(t));
  }
}

/// Posts a message as an OS notification ([NoticeKind]). [title] says where
/// it's from ("Library", "Sync"); [body] what happened. [navigateTo] opens
/// a screen on tap (a [NotificationRouter] target); [action] adds a button
/// that does the same; [press] adds a button that runs a callback, once, and
/// [undo] is that button labelled Undo. [replyTo] (a friend's identity)
/// adds Android's inline Reply.
void notify(
  String title,
  String body, {
  NoticeKind kind = NoticeKind.confirm,
  String? key,
  String navigateTo = kOpenApp,
  NotifyAction? action,
  VoidCallback? undo,
  (String, VoidCallback)? press,
  String icon = '',
  String? replyTo,
}) {
  if (undo != null) press = ('Undo', undo);
  if (body.trim().isEmpty) return;
  Notices.onPost?.call();
  final button = press != null || action != null;
  final stay = button ? confirmWithButtonFor : confirmFor;
  if (press != null) {
    // A problem stays until dismissed; its button works for a while longer.
    final lasts = kind == NoticeKind.confirm ? stay : keepProblemButtonFor;
    action = (press.$1, 'run:${Notices._keep(press.$2, lasts)}');
  }
  final (channel, k, timeout) = switch (kind) {
    NoticeKind.confirm => ('confirm', 'confirm', stay),
    NoticeKind.problem => ('problem', key ?? 'problem:$title', Duration.zero),
    NoticeKind.done => ('', key ?? 'done:$title', Duration.zero),
    NoticeKind.friend => ('friend', key ?? 'friend:$title', Duration.zero),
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
        replyTo: replyTo,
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
