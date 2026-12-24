// An open chat follows its messages: what is sent changes from "Sending…"
// to how it went, and what arrives shows, without leaving the page.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_core/friends.dart' show FriendActionRefused;
import 'package:mai_an_lab/sync/friends_phone.dart';
import 'package:mai_an_lab/sync/household_login_bridge.dart';
import 'package:mai_an_lab/together/chat_page.dart';

class _NoLogins implements HouseholdLoginBridge {
  @override
  Object? noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

const _raul = 'raul';

/// The friends runtime as the page sees it: one thread, and a state that
/// carries the thread's stamp.
class _Fake extends PhoneFriends {
  _Fake()
    : super(
        repository: () => null,
        logins: _NoLogins(),
        pref: (_) => null,
        savePref: (_, _) async {},
        lib: () => null,
      ) {
    _state();
  }

  final thread = <Map<String, Object?>>[];
  final acts = <String>[];
  bool opening = false;
  String? refuse;
  int _stamp = 0;

  void _state() => state = {
    'available': true,
    'friends': [
      {'identity': _raul, 'name': 'Raul', 'state': 'friend', 'chat': _stamp},
    ],
  };

  /// The thread moved on: what the database isolate pushes.
  void moved() {
    _stamp++;
    _state();
    notifyListeners();
  }

  void arrives(String text) {
    thread.add({
      'key': 'in:${thread.length}',
      'type': 'message',
      'out': false,
      'at': DateTime.now().millisecondsSinceEpoch,
      'text': text,
      'read': false,
    });
    moved();
  }

  @override
  Future<void> tick() async {}

  @override
  Future<Map<String, Object?>> act(
    String action, [
    Map<String, Object?> body = const {},
  ]) async {
    acts.add(action);
    if (opening) return state;
    if (action == 'chat/send') {
      if (refuse != null) throw FriendActionRefused(refuse!, 400);
      thread.add({
        'key': 'out:${body['id']}',
        'type': 'message',
        'out': true,
        'at': DateTime.now().millisecondsSinceEpoch,
        'text': body['text'],
        'state': 'sending',
      });
      _stamp++;
      _state();
    }
    if (action == 'chat/read') {
      for (final x in thread) {
        if (x['out'] != true) x['read'] = true;
      }
    }
    if (action == 'shared') return {...state, 'incoming': const []};
    return {
      ...state,
      'thread': [for (final x in thread) Map<String, Object?>.of(x)],
      'more': false,
    };
  }
}

Future<void> _open(WidgetTester t, _Fake f) async {
  await t.pumpWidget(
    MaterialApp(
      home: ChatPage(friends: f, identity: _raul, name: 'Raul'),
    ),
  );
  await t.pumpAndSettle();
}

Future<void> _type(WidgetTester t, String text) async {
  await t.enterText(find.byType(TextField), text);
  await t.pumpAndSettle();
  await t.tap(find.byTooltip('Send'));
  await t.pump();
}

void main() {
  testWidgets('a sent message says how it goes while the chat is open', (
    t,
  ) async {
    final f = _Fake();
    await _open(t, f);
    await _type(t, 'hello');
    await t.pumpAndSettle();
    expect(find.text('Sending…'), findsOneWidget);

    f.thread.single['state'] = 'waiting';
    f.moved();
    await t.pumpAndSettle();
    expect(find.text('Sending…'), findsNothing);
    expect(find.text('Pending · goes when Raul is online'), findsOneWidget);

    f.thread.single['state'] = 'delivered';
    f.moved();
    await t.pumpAndSettle();
    expect(find.text('Delivered'), findsOneWidget);
  });

  testWidgets('what arrives shows at once and is read', (t) async {
    final f = _Fake();
    await _open(t, f);
    f.arrives('are you there');
    await t.pumpAndSettle();
    expect(find.textContaining('are you there'), findsOneWidget);
    expect(f.thread.single['read'], isTrue);
  });

  testWidgets('the same words twice are two messages', (t) async {
    final f = _Fake();
    await _open(t, f);
    await _type(t, 'ha');
    await _type(t, 'ha');
    await t.pumpAndSettle();
    expect(f.thread.length, 2);
    expect({for (final x in f.thread) x['key']}.length, 2);
    expect(find.textContaining('ha', findRichText: true), findsWidgets);
    // One line of words, under the newest only.
    expect(find.text('Sending…'), findsOneWidget);
  });

  testWidgets('behind another app, what arrives stays unread', (t) async {
    final f = _Fake();
    await _open(t, f);
    expect(f.chatOnScreen, _raul);
    for (final s in const [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    expect(f.chatOnScreen, isNull, reason: 'so it is announced');
    f.arrives('psst');
    await t.pump(const Duration(seconds: 1));
    expect(f.thread.single['read'], isFalse);

    for (final s in const [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      t.binding.handleAppLifecycleStateChanged(s);
    }
    await t.pumpAndSettle();
    expect(f.chatOnScreen, _raul);
    expect(f.thread.single['read'], isTrue);
    expect(find.textContaining('psst'), findsOneWidget);
  });

  testWidgets('words not kept come back to the box', (t) async {
    final f = _Fake();
    await _open(t, f);
    String box() =>
        t.widget<TextField>(find.byType(TextField)).controller!.text;

    f.opening = true;
    await _type(t, 'too early');
    await t.pumpAndSettle();
    expect(f.acts.last, 'chat/send');
    expect(box(), 'too early');
    expect(find.text('Sending…'), findsNothing);

    f
      ..opening = false
      ..refuse = 'No.';
    await _type(t, 'refused');
    await t.pumpAndSettle();
    expect(box(), 'refused');
    expect(f.thread, isEmpty);
  });

  testWidgets('a draft waits for the chat to be opened again', (t) async {
    final f = _Fake();
    await _open(t, f);
    await t.enterText(find.byType(TextField), 'half a thou');
    await t.pumpWidget(const SizedBox());
    await _open(t, f);
    expect(
      t.widget<TextField>(find.byType(TextField)).controller!.text,
      'half a thou',
    );
    await _type(t, 'half a thought');
    await t.pumpAndSettle();
    expect(f.drafts, isEmpty);
  });
}
