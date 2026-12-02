import 'dart:async';

import '../assistant/agent_progress.dart';
import '../assistant/assistant_controller.dart';
import '../core/app_config.dart';
import 'rpc.dart';

/// Phone-side RPC service for the Jarvis assistant (Phase B9):
/// state snapshot, streamed turns with live tool-call trail and token drafts,
/// live subscription so phone + Mac stay in sync, history clear, and TTS
/// toggle. API keys are never returned — only provider/model/configured flags.
class RemoteAssistantService {
  RemoteAssistantService({
    required this.assistant,
    this.loadConfig,
  });

  final AssistantController assistant;
  final FutureOr<AssistantConfig?> Function()? loadConfig;

  static const rpcMethodNames = [
    'assistant.state',
    'assistant.send',
    'assistant.subscribe',
    'assistant.clear',
    'assistant.set_tts',
  ];

  void registerRpc(RpcRegistry rpc) {
    rpc.registerAll([
      RpcMethod(
        name: 'assistant.state',
        version: 1,
        mutates: false,
        handler: _state,
      ),
      RpcMethod(
        name: 'assistant.send',
        version: 1,
        mutates: true,
        summarize: (p) {
          final t = '${p['text'] ?? ''}'.trim();
          return t.length > 48 ? '${t.substring(0, 47)}…' : t;
        },
        handler: _send,
      ),
      RpcMethod(
        name: 'assistant.subscribe',
        version: 1,
        mutates: false,
        handler: _subscribe,
      ),
      RpcMethod(
        name: 'assistant.clear',
        version: 1,
        mutates: true,
        summarize: (_) => 'clear chat',
        handler: _clear,
      ),
      RpcMethod(
        name: 'assistant.set_tts',
        version: 1,
        mutates: true,
        summarize: (p) => 'tts=${p['enabled']}',
        handler: _setTts,
      ),
    ]);
  }

  Future<Map<String, Object?>> _state(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    unawaited(assistant.onShow());
    return _snapshot();
  }

  Future<Map<String, Object?>> _send(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    final raw = params['text'];
    final text = raw is String ? raw.trim() : '';
    if (text.isEmpty) {
      throw const RpcException(RpcException.badArgs, 'text is required');
    }
    if (assistant.thinking) {
      throw const RpcException(
        'busy',
        'Jarvis is already working on a reply',
      );
    }
    final speak = params['speak'] == true;

    Timer? throttle;
    var lastSteps = -1;
    var lastDraftLen = -1;
    var lastInterim = '';

    void emitLive({bool force = false}) {
      if (ctx.cancelled) return;
      final live = _serializeLive(assistant.liveTurn);
      if (live == null) return;
      final steps = assistant.liveTurn?.steps.length ?? 0;
      final draftLen = assistant.liveTurn?.draft.length ?? 0;
      final interim = assistant.liveTurn?.interim ?? '';
      if (!force &&
          steps == lastSteps &&
          draftLen == lastDraftLen &&
          interim == lastInterim) {
        return;
      }
      lastSteps = steps;
      lastDraftLen = draftLen;
      lastInterim = interim;
      ctx.emit({'type': 'live', 'live': live});
    }

    void onChange() {
      if (ctx.cancelled) return;
      final steps = assistant.liveTurn?.steps.length ?? 0;
      if (steps != lastSteps) {
        throttle?.cancel();
        throttle = null;
        emitLive(force: true);
      } else {
        throttle ??= Timer(const Duration(milliseconds: 75), () {
          throttle = null;
          emitLive();
        });
      }
    }

    assistant.addListener(onChange);
    try {
      await assistant.sendUserText(text, speak: speak);
    } finally {
      throttle?.cancel();
      assistant.removeListener(onChange);
    }

    final snap = await _snapshot();
    final msgs = snap['messages'] as List<Object?>? ?? const [];
    Map<String, Object?>? reply;
    for (var i = msgs.length - 1; i >= 0; i--) {
      final m = msgs[i];
      if (m is Map<String, Object?> && m['sender'] == 'assistant') {
        reply = m;
        break;
      }
    }
    return {...snap, 'reply': ?reply};
  }

  Future<Map<String, Object?>> _subscribe(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    unawaited(assistant.onShow());
    Timer? throttle;
    var active = true;
    var lastCount = assistant.messages.length;
    var lastThinking = assistant.thinking;
    late final String subId;

    Future<void> push() async {
      if (!active) return;
      ctx.emit({'type': 'state', 'state': await _snapshot()}, sub: subId);
    }

    void onChange() {
      if (!active) return;
      final count = assistant.messages.length;
      final thinking = assistant.thinking;
      if (count != lastCount || thinking != lastThinking) {
        lastCount = count;
        lastThinking = thinking;
        throttle?.cancel();
        throttle = null;
        unawaited(push());
      } else {
        throttle ??= Timer(const Duration(milliseconds: 100), () {
          throttle = null;
          unawaited(push());
        });
      }
    }

    subId = ctx.subscribe(() {
      active = false;
      throttle?.cancel();
      assistant.removeListener(onChange);
    });
    assistant.addListener(onChange);

    final snap = await _snapshot();
    return {'sub': subId, 'state': snap};
  }

  Future<Map<String, Object?>> _clear(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    assistant.clearChat();
    return _snapshot();
  }

  Future<Map<String, Object?>> _setTts(
    Map<String, Object?> params,
    RpcContext ctx,
  ) async {
    final enabled = params['enabled'];
    if (enabled is! bool) {
      throw const RpcException(
        RpcException.badArgs,
        'enabled (bool) is required',
      );
    }
    assistant.setTtsEnabled(enabled);
    return _snapshot();
  }

  Future<Map<String, Object?>> _snapshot() async {
    AssistantConfig? cfg;
    try {
      cfg = await (loadConfig ?? assistant.loadAssistantConfig)?.call();
    } catch (_) {}

    final provider = cfg?.llmProvider ?? 'gemini';
    final llmEnabled = cfg?.llmEnabled ?? false;
    final model = provider == 'ollama'
        ? (cfg?.ollamaModel ?? '')
        : (cfg?.geminiModel ?? '');
    final configured =
        llmEnabled &&
        (provider == 'ollama'
            ? (cfg?.ollamaEndpoint.trim().isNotEmpty ?? false)
            : (cfg?.geminiApiKey.trim().isNotEmpty ?? false));

    return {
      'messages': [for (final m in assistant.messages) _serializeMessage(m)],
      'thinking': assistant.thinking,
      'ttsEnabled': assistant.ttsEnabled,
      'hasVoice': assistant.hasVoice,
      'llmEnabled': llmEnabled,
      'provider': provider,
      'model': model,
      'configured': configured,
      'live': _serializeLive(assistant.liveTurn),
    };
  }

  static Map<String, Object?> _serializeMessage(Map<String, Object?> m) {
    final out = <String, Object?>{
      'sender': '${m['sender'] ?? 'assistant'}',
      'text': '${m['text'] ?? ''}',
    };
    final tools = m['tools'];
    if (tools is List && tools.isNotEmpty) {
      out['tools'] = [
        for (final t in tools)
          if (t is Map)
            {
              'name': '${t['name'] ?? ''}',
              'label': '${t['label'] ?? ''}',
              'ok': t['ok'] != false,
              if (t['summary'] is String && (t['summary'] as String).isNotEmpty)
                'summary': t['summary'],
            },
      ];
    }
    final intent = m['intent'];
    if (intent is Map) {
      final extras = intent['extras'];
      if (extras is Map) {
        final opts = extras['options'];
        if (opts is List && opts.isNotEmpty) {
          out['options'] = [
            for (final o in opts)
              if (o is Map)
                {
                  'id': '${o['id'] ?? o['label'] ?? ''}',
                  'label': '${o['label'] ?? o['title'] ?? o['id'] ?? ''}',
                  if (o['subtitle'] is String &&
                      (o['subtitle'] as String).isNotEmpty)
                    'subtitle': o['subtitle'],
                },
          ];
        }
      }
    }
    return out;
  }

  static Map<String, Object?>? _serializeLive(LiveTurn? live) {
    if (live == null) return null;
    return {
      'modelSteps': live.modelSteps,
      'draft': live.draft,
      'interim': live.interim,
      'awaitingModel': live.awaitingModel,
      'steps': [
        for (final s in live.steps)
          {
            'id': s.id,
            'name': s.name,
            'label': s.label,
            'state': s.state.name,
            if (s.summary.isNotEmpty) 'summary': s.summary,
          },
      ],
    };
  }
}
