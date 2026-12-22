import 'dart:async';
import 'dart:io';

import '../downloads/companion_download.dart' show DownloadError, JobCancelled;

/// Work that rides through a path change (PLAN_5.1_NETWORK.md, N2).
///
/// A transfer from the computer belongs to the session, not to the address
/// it was queued with: each try is made on the path in use now ([rebase]),
/// and resumes from the bytes already on disk (companion_download.dart's
/// pieces). When the link goes mid-transfer the job doesn't fail: it says
/// so, waits for the link to come back ([linkBack]) with a growing pause,
/// and carries on. Only a real refusal (not paired, no longer queued, a
/// bad file) fails at once; a link that stays away past [giveUpAfter]
/// fails too, and the computer offers the track again when it is back.

/// A job stopped after a drop because the link came back on a costlier
/// path: an automatic job waits for a free one, or the user said no
/// (5.3 C5).
class HeldForPath implements Exception {
  const HeldForPath();
  @override
  String toString() => 'Waits for home: the link moved to a costlier path';
}

/// Whether [e] means the path went, not that the computer said no.
bool isLinkLoss(Object e) {
  if (e is SocketException ||
      e is TimeoutException ||
      e is HttpException ||
      e is HandshakeException) {
    return true;
  }
  if (e is DownloadError) {
    // OSError: incomplete or a dropped stream. "Transfer restarted" and an
    // empty file are the computer's answer, worth one plain retry only.
    return e.pyType == 'OSError' &&
        e.message != 'Transfer restarted' &&
        e.message != 'The computer sent an empty file';
  }
  return false;
}

/// The pauses between tries after a link loss; the last one repeats.
const rideBackoff = [
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 15),
  Duration(seconds: 60),
];

/// Runs [attempt] on [url] as rebased by [rebase] (the session's path now;
/// null keeps it), again after each link loss, until it succeeds, fails for
/// another reason, is [cancelled], or the link has been gone for
/// [giveUpAfter], or [maxTries] tries have failed. After a loss [stillOk]
/// says whether to go on over the path the link came back on. [say]
/// reports the wait for the download dock.
Future<T> rideThrough<T>(
  String url,
  Future<T> Function(String url) attempt, {
  String? Function(String url)? rebase,
  Future<bool> Function(Duration max)? linkBack,
  Future<bool> Function()? stillOk,
  bool Function()? cancelled,
  void Function(String message)? say,
  Duration giveUpAfter = const Duration(minutes: 10),
  List<Duration> backoff = rideBackoff,
  Future<void> Function(Duration)? sleep,
  DateTime Function()? clock,
  bool Function(Object e) isLoss = isLinkLoss,
  int? maxTries,
}) async {
  final now = clock ?? DateTime.now;
  final nap = sleep ?? (d) => Future<void>.delayed(d);
  DateTime? lostAt;
  var tries = 0;
  while (true) {
    if (cancelled?.call() ?? false) throw const JobCancelled();
    final u = rebase?.call(url) ?? url;
    try {
      return await attempt(u);
    } catch (e) {
      if (e is JobCancelled || !isLoss(e)) rethrow;
      final since = lostAt ??= now();
      final gone = now().difference(since);
      if (gone >= giveUpAfter) rethrow;
      // A loss again and again while the link answers: not the path.
      if (maxTries != null && tries + 1 >= maxTries) rethrow;
      final wait = backoff[tries < backoff.length ? tries : backoff.length - 1];
      tries++;
      say?.call('The link dropped ($e). Carrying on in ${wait.inSeconds} s…');
      // In slices, so a cancel is heard.
      var left = wait;
      const slice = Duration(milliseconds: 500);
      while (left > Duration.zero) {
        if (cancelled?.call() ?? false) throw const JobCancelled();
        final d = left < slice ? left : slice;
        await nap(d);
        left -= d;
      }
      if (linkBack != null) {
        say?.call('Waiting for the computer…');
        final back = await linkBack(giveUpAfter - now().difference(since));
        if (!back) rethrow;
      }
      // Back, perhaps on another path: may it carry on there?
      if (stillOk != null && !await stillOk()) throw const HeldForPath();
    }
  }
}

/// [url] (`http://host:port/api/v1/…?…&token=t`) on [baseUrl], the path
/// the session uses now, when it is for the same computer ([token]);
/// otherwise null (leave it).
String? rebaseCompanionUrl(String url, String baseUrl, String? token) {
  final u = Uri.tryParse(url);
  final b = Uri.tryParse(baseUrl);
  if (u == null || b == null || !u.path.startsWith('/api/v1/')) return null;
  final t = u.queryParameters['token'];
  if (t != null && token != null && t != token) return null;
  if (u.host == b.host && u.port == b.port) return null;
  return u.replace(scheme: b.scheme, host: b.host, port: b.port).toString();
}
