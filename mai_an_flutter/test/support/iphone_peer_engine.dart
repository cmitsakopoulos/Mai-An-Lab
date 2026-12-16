import 'package:mai_an_lab/soulseek/soulseek_engine.dart';

import '../soulseek_test.dart' show ManualEngine;

/// Deterministic engine for widget and simulator UI tests. The native queue
/// is exercised separately by soulseek_ios/tests/RunnerTests.
class IPhonePeerEngine extends ManualEngine implements CompanionCommunity {
  @override
  String get communityScope => 'fixture/account';
  bool reject = false;
  Map<String, Object?>? original;
  String? browseError;
  bool empty = false;
  bool offline = false;
  @override
  Future<Map<String, Object?>> call(
    String method, [
    Map<String, Object?> args = const {},
  ]) async {
    if (method == 'communityInfo') return {'version': 1};
    if (method == 'userInfo') {
      return {'presence': offline ? 'offline' : 'online'};
    }
    if (method == 'browse') {
      if (!empty && browseError == null) {
        eventsCtl.add(
          EngineEvent('browse', {
            ...args,
            'hasFreeUploadSlot': true,
            'uploadSpeed': 100,
            'queueLength': 0,
            'files': [
              {'filename': r'Music\Album\01 - One.flac', 'size': 13200000},
            ],
          }),
        );
      }
      eventsCtl.add(
        EngineEvent('browseDone', {'id': args['id'], 'error': browseError}),
      );
    }
    if (method == 'queueReplace') {
      engineCalls.add((method, args));
      if (reject) throw SoulseekEngineException('Saving failed');
      final index = queue.indexWhere((row) => row['key'] == args['key']);
      final before = queue[index];
      original = before;
      final next = args['file']! as Map<String, Object?>;
      queue[index] = {
        ...next,
        'key': '${next['username']}|${next['filename']}',
        'queueState': 'active',
        'bytes': 0,
        'replaces': before['key'],
        'triedPeers': [before['username'], next['username']],
        'hasOriginal': true,
        'sourceNote':
            'Trying ${next['username']} instead of ${before['username']}.',
      };
      return snapshot();
    }
    if (method == 'queueCancel' &&
        args['by'] == 'restore' &&
        original != null) {
      final index = queue.indexWhere((row) => row['key'] == args['key']);
      queue[index] = {
        ...original!,
        'queueState': 'pending',
        'triedPeers': queue[index]['triedPeers'],
        'sourceNote':
            '${queue[index]['username']}: Stopped this alternative. '
            'Your place with ${original!['username']} is saved. Tap Resume to continue.',
      };
      queueState = 'paused';
      original = null;
      return snapshot();
    }
    return super.call(method, args);
  }
}
