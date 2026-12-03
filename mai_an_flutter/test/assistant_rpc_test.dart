import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mai_an_lab/assistant/agent_progress.dart';
import 'package:mai_an_lab/assistant/assistant_controller.dart';
import 'package:mai_an_lab/assistant/chat_memory.dart';
import 'package:mai_an_lab/assistant/runner.dart';
import 'package:mai_an_lab/core/app_config.dart';
import 'package:mai_an_lab/sync/assistant_rpc.dart';
import 'package:mai_an_lab/sync/rpc.dart';

class _NoopLibrary implements AssistantLibrary {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _NoopPlayer implements AssistantPlayer {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeRunner extends AssistantRunner {
  _FakeRunner() : super(library: _NoopLibrary(), player: _NoopPlayer());

  Completer<void>? gate;
  int calls = 0;

  @override
  Future<AssistantResponse> dispatchText(
    String text, {
    HistoryProvider? historyProvider,
    AgentEventSink? onEvent,
  }) async {
    calls++;
    onEvent?.call(const AgentStepStarted(0));
    onEvent?.call(AgentToolStarted('t1', 'search_library', {'query': text}));
    if (gate != null && !gate!.isCompleted) {
      await gate!.future;
    }
    onEvent?.call(
      const AgentToolFinished(
        't1',
        'search_library',
        ok: true,
        summary: '3 results',
      ),
    );
    onEvent?.call(const AgentReplyDelta('Found '));
    await Future<void>.delayed(const Duration(milliseconds: 90));
    onEvent?.call(const AgentReplyDelta('3 tracks for you.'));
    return AssistantResponse(
      spoken: 'Found 3 tracks for you.',
      displayed: 'Found 3 tracks for you.',
    );
  }
}

void main() {
  late Directory tmp;
  late ChatMemory memory;
  late _FakeRunner runner;
  late List<String> spoken;
  late AssistantController controller;
  late RpcRegistry rpc;
  var callSeq = 0;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('maian_assistant_rpc_');
    memory = ChatMemory(tmp.path);
    runner = _FakeRunner();
    spoken = [];
    controller = AssistantController(
      memory: memory,
      runner: runner,
      initDelay: Duration.zero,
      onSpeak: (t) async => spoken.add(t),
      loadAssistantConfig: () => const AssistantConfig(
        llmEnabled: true,
        llmProvider: 'gemini',
        geminiApiKey: 'super-secret-api-key-1234',
        geminiModel: 'gemini-2.5-flash',
      ),
    );
    rpc = RpcRegistry();
    RemoteAssistantService(
      assistant: controller,
      loadConfig: () => const AssistantConfig(
        llmEnabled: true,
        llmProvider: 'gemini',
        geminiApiKey: 'super-secret-api-key-1234',
        geminiModel: 'gemini-2.5-flash',
      ),
    ).registerRpc(rpc);
  });

  tearDown(() {
    controller.dispose();
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<({Map<String, Object?> res, List<Map<String, Object?>> events})> call(
    String method, [
    Map<String, Object?> params = const {},
  ]) async {
    final id = 'a${++callSeq}';
    final sent = <Map<String, Object?>>[];
    rpc.handleCall({'t': 'call', 'id': id, 'm': method, 'p': params}, sent.add);
    for (var i = 0; i < 400; i++) {
      final results = sent.where((f) => f['t'] == 'result').toList();
      if (results.isNotEmpty) {
        final events = [
          for (final f in sent)
            if (f['t'] == 'event' && f['data'] is Map)
              (f['data'] as Map).cast<String, Object?>(),
        ];
        return (res: results.first, events: events);
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    throw StateError('RPC $method timed out');
  }

  test('assistant.state returns metadata without leaking API key', () async {
    final out = await call('assistant.state');
    expect(out.res['ok'], isTrue);
    final data = (out.res['data'] as Map).cast<String, Object?>();
    expect(data['provider'], 'gemini');
    expect(data['model'], 'gemini-2.5-flash');
    expect(data['configured'], isTrue);
    expect(data['thinking'], isFalse);
    expect(jsonEncode(data), isNot(contains('super-secret-api-key-1234')));
  });

  test(
    'assistant.send streams tool trail + draft and suppresses TTS by default',
    () async {
      final out = await call('assistant.send', {'text': 'chill jazz'});
      expect(out.res['ok'], isTrue);
      expect(out.events, isNotEmpty);
      expect(
        out.events.any((e) {
          final live = e['live'] as Map?;
          final steps = live?['steps'] as List?;
          return steps != null && steps.isNotEmpty;
        }),
        isTrue,
      );
      final data = (out.res['data'] as Map).cast<String, Object?>();
      final reply = (data['reply'] as Map).cast<String, Object?>();
      expect(reply['text'], 'Found 3 tracks for you.');
      expect((reply['tools'] as List).length, 1);
      expect(spoken, isEmpty);

      // Explicitly opting into phone voice reply speaks it.
      final outSpeak = await call('assistant.send', {
        'text': 'ambient',
        'speak': true,
      });
      expect(outSpeak.res['ok'], isTrue);
      expect(spoken, ['Found 3 tracks for you.']);
    },
  );

  test(
    'assistant.send validates empty text and rejects concurrent turns',
    () async {
      final empty = await call('assistant.send', {'text': '   '});
      expect(empty.res['ok'], isFalse);
      expect((empty.res['err'] as Map)['code'], RpcException.badArgs);

      final gate = Completer<void>();
      runner.gate = gate;
      final first = call('assistant.send', {'text': 'first'});
      await Future<void>.delayed(const Duration(milliseconds: 25));

      final second = await call('assistant.send', {'text': 'second'});
      expect(second.res['ok'], isFalse);
      expect((second.res['err'] as Map)['code'], 'busy');

      gate.complete();
      final firstOut = await first;
      expect(firstOut.res['ok'], isTrue);
    },
  );

  test(
    'assistant.clear and assistant.set_tts update controller state',
    () async {
      await call('assistant.send', {'text': 'hello'});
      expect(controller.messages.length, 2);

      final cleared = await call('assistant.clear');
      expect(cleared.res['ok'], isTrue);
      expect(controller.messages, isEmpty);
      expect(((cleared.res['data'] as Map)['messages'] as List), isEmpty);

      final ttsOff = await call('assistant.set_tts', {'enabled': false});
      expect(ttsOff.res['ok'], isTrue);
      expect(controller.ttsEnabled, isFalse);

      final badTts = await call('assistant.set_tts', {'enabled': 'nope'});
      expect(badTts.res['ok'], isFalse);
      expect((badTts.res['err'] as Map)['code'], RpcException.badArgs);
    },
  );

  test('assistant.subscribe pushes state updates until cancelled', () async {
    final sent = <Map<String, Object?>>[];
    rpc.handleCall({
      't': 'call',
      'id': 'sub1',
      'm': 'assistant.subscribe',
      'p': <String, Object?>{},
    }, sent.add);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final res = sent.firstWhere((f) => f['t'] == 'result');
    expect(res['ok'], isTrue);
    final subId = (res['data'] as Map)['sub'] as String;

    // Trigger a change on controller -> subscription emits an event.
    controller.clearChat();
    await controller.sendUserText('ping', speak: false);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent.any((f) => f['t'] == 'event' && f['sub'] == subId), isTrue);

    final countBeforeCancel = sent.length;
    rpc.handleCancel({'t': 'cancel', 'id': subId}, sent.add);
    controller.clearChat();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(sent.length, countBeforeCancel);
  });
}
