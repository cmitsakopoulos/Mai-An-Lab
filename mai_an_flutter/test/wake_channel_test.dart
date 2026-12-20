// 5.1 N3: wake-ups. The phone registers with the gateway, gives its ticket
// to the computers it is paired with, and a wake keeps the link up until
// the work is done.
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/network/wake_channel.dart';

class _Platform implements WakePlatform {
  String? token = 'fcm-token-1';
  Map<String, Object?>? options;
  bool wokenAtStart = false;
  final said = <String>[];
  int finished = 0;
  void Function()? woken;
  void Function(String)? newToken;

  @override
  Future<String?> setup(Map<String, Object?> o) async {
    options = o;
    return token;
  }

  @override
  Future<Map<String, Object?>> state() async => {'woken': wokenAtStart};
  @override
  Future<void> status(Map<String, Object?> card) async =>
      said.add('${card['title'] ?? ''} ${card['text'] ?? ''}'.trim());
  final summaries = <String>[];
  @override
  Future<void> done({String summary = ''}) async {
    finished++;
    summaries.add(summary);
  }

  void Function()? disconnect;
  @override
  set onDisconnect(void Function()? f) => disconnect = f;
  int kept = 0;
  @override
  Future<void> keep() async => kept++;
  @override
  set onWoken(void Function()? f) => woken = f;
  @override
  set onToken(void Function(String)? f) => newToken = f;
}

void main() {
  late _Platform platform;
  late Map<String, Object?> prefs;
  late List<String> calls;
  late FirebaseWake wake;
  var registers = 0;

  FirebaseWake make({String gateway = 'https://wake.example'}) => FirebaseWake(
    platform,
    pref: (k) => prefs[k],
    savePref: (k, v) async => prefs[k] = v,
    defaultGateway: gateway,
    call: (method, url, [body]) async {
      calls.add('$method ${url.path}');
      if (url.path == '/config') {
        return (
          200,
          <String, Object?>{'appId': '1:2:android:3', 'apiKey': 'k'},
        );
      }
      registers++;
      return (
        200,
        <String, Object?>{'ticket': '1.ticket-$registers-${body!['token']}'},
      );
    },
  );

  setUp(() {
    platform = _Platform();
    prefs = {};
    calls = [];
    registers = 0;
    wake = make();
  });

  test('registers once per token; a new token registers again', () async {
    expect(await wake.register(), isTrue);
    expect(platform.options?['appId'], '1:2:android:3');
    expect(wake.ticket, '1.ticket-1-fcm-token-1');
    expect(wake.gateway, 'https://wake.example/');
    expect(await wake.register(), isTrue);
    expect(registers, 1, reason: 'same token: the ticket is kept');
    platform.token = 'fcm-token-2';
    expect(await wake.register(), isTrue);
    expect(wake.ticket, '1.ticket-2-fcm-token-2');
    expect(calls, [
      'GET /config',
      'POST /register',
      'GET /config',
      'GET /config',
      'POST /register',
    ]);
  });

  test('no gateway, or no Firebase: not wakeable, nothing asked', () async {
    wake = make(gateway: '');
    expect(await wake.register(), isFalse);
    expect(calls, isEmpty);
    expect(wake.ticket, isNull);
    wake = make();
    platform.token = null;
    expect(await wake.register(), isFalse);
    expect(wake.ticket, isNull);
  });

  test(
    'the ticket goes to each computer once, again when it changes',
    () async {
      await wake.register();
      final posts = <String>[];
      Future<bool> post(String? t, String? g) async {
        posts.add('$t@$g');
        return true;
      }

      await wake.offerTo('mac-token', post);
      await wake.offerTo('mac-token', post);
      await wake.offerTo('box-token', post);
      expect(posts, [
        '1.ticket-1-fcm-token-1@https://wake.example/',
        '1.ticket-1-fcm-token-1@https://wake.example/',
      ]);
      platform.token = 'fcm-token-2';
      await wake.register();
      await wake.offerTo('mac-token', post);
      expect(posts.last, '1.ticket-2-fcm-token-2@https://wake.example/');
    },
  );

  test('a wake at start or while running; finish ends it once', () {
    fakeAsync((async) {
      platform.wokenAtStart = true;
      var heard = 0;
      wake.onWoken = () => heard++;
      wake.init();
      async.flushMicrotasks();
      expect(wake.woken, isTrue);
      expect(heard, 1);
      wake.say({'title': 'Reaching Studio Mac…'});
      wake.say({'title': 'Reaching Studio Mac…'});
      async.flushMicrotasks();
      expect(platform.said, ['Reaching Studio Mac…']);
      wake.finish();
      wake.finish();
      async.flushMicrotasks();
      expect(platform.finished, 1);
      expect(wake.woken, isFalse);
      platform.woken!();
      expect(wake.woken, isTrue);
      expect(heard, 2);
    });
  });
}
