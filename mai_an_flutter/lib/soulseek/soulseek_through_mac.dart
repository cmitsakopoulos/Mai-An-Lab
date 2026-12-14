import 'dart:async';

import 'package:mai_an_core/soulseek.dart';

/// Searching and downloading Soulseek through the computer while it is
/// already online there (5.2 F9, D23): one login per account, so the phone
/// uses the computer's rather than logging in a second time. Downloads
/// land on the computer and reach this phone through the one library.
class SoulseekThroughMac {
  SoulseekThroughMac({
    required this.call,
    required this.name,
    this.pollEvery = const Duration(milliseconds: 400),
    this.askFor = const Duration(seconds: 2),
  });

  /// One call to the computer's `/api/v1/soulseek`.
  final Future<Map<String, Object?>> Function(
    String method,
    Map<String, Object?> params,
  )
  call;

  /// The computer's name, for "through *name*".
  final String name;
  final Duration pollEvery;

  /// How long to wait for the computer to say whether it is online (D22).
  final Duration askFor;

  /// Whether the computer is online on Soulseek now; no answer is a no.
  Future<bool> online() async {
    try {
      final s = await call('state', const {}).timeout(askFor);
      return s['connected'] == true;
    } catch (_) {
      return false;
    }
  }

  /// D22 before this phone logs in: the computer online on Soulseek means
  /// refuse, unless the user chose to take over: then the computer logs out
  /// (pausing its jobs) and this phone waits out the reconnect floor. No
  /// answer is a no: log in.
  Future<void> checkBeforeLogin(SoulseekSession s, {required String by}) async {
    if (!await online()) return;
    if (!s.takingOver) {
      throw SoulseekBlockedException(
        SoulseekBlock.inUseElsewhere,
        'Soulseek is online on $name. Use it there, or take over: $name '
        'logs out and this phone logs in.',
      );
    }
    try {
      await call('release', {'by': by});
    } catch (_) {
      throw SoulseekBlockedException(
        SoulseekBlock.loginFailed,
        '$name did not log out of Soulseek. Try again.',
      );
    }
    await s.waitOutFloor();
  }

  /// Starts a search on the computer; its peer answers arrive on the
  /// stream until it is done. Cancelling the subscription stops it there.
  Future<(String, Stream<SoulseekResponse>)> search(String query) async {
    final started = await call('search', {'query': query});
    final id = '${started['searchId']}';
    var from = 0;
    var stopped = false;
    late final StreamController<SoulseekResponse> out;
    Future<void> run() async {
      var failures = 0;
      while (!stopped) {
        try {
          final page = await call('poll', {'searchId': id, 'from': from});
          failures = 0;
          for (final r in (page['responses'] as List?) ?? const []) {
            final parsed = parseSoulseekResponse(r);
            if (parsed != null && !stopped) out.add(parsed);
          }
          from = (page['next'] as num?)?.toInt() ?? from;
          if (page['done'] == true) break;
        } catch (e) {
          if (++failures >= 3) {
            if (!stopped) out.addError(e);
            break;
          }
        }
        await Future<void>.delayed(pollEvery);
      }
      if (!out.isClosed) await out.close();
    }

    out = StreamController<SoulseekResponse>(
      onListen: () => unawaited(run()),
      onCancel: () {
        if (stopped) return;
        stopped = true;
        unawaited(
          call('stop', {'searchId': id}).then((_) {}, onError: (Object _) {}),
        );
      },
    );
    return (id, out.stream);
  }

  /// Queues one peer's [files] as a job on the computer; returns how many.
  Future<int> download(
    String username,
    List<SoulseekFile> files, {
    String? searchId,
    String? tier,
  }) async {
    final r = await call('download', {
      'username': username,
      'searchId': ?searchId,
      'qualityTier': ?tier,
      'files': [
        for (final f in files)
          {
            'filename': f.filename,
            'size': f.size,
            'bitRate': f.bitRate,
            'bitDepth': f.bitDepth,
            'sampleRate': f.sampleRate,
            'lengthSeconds': f.lengthSeconds,
            'isVbr': f.isVbr,
          },
      ],
    });
    return (r['queued'] as num?)?.toInt() ?? files.length;
  }
}
