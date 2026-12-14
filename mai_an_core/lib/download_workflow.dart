/// Runs one queued download, with progress and cooperative cancellation.
library;

typedef DownloadProgress =
    void Function(String status, int? percent, String message);

class JobCancelled implements Exception {
  const JobCancelled();

  @override
  String toString() => 'Job cancelled';
}

/// The existing URL form for a Companion transfer to the phone.
bool isCompanionUrl(String url) =>
    url.contains('/api/v1/tracks/stream') || url.startsWith('companion://');

typedef DownloadAttempt =
    Future<List<String>> Function(
      String directory, {
      required DownloadProgress progress,
      required bool Function() isCancelled,
    });

Duration defaultDownloadRetryDelay(int attempt) =>
    Duration(seconds: 5 * (1 << attempt));

/// Resolves the destination once, then runs a cancellable download.
///
/// The phone queue uses three attempts. Callers handling their own failure
/// policy may set [maxAttempts] to one to get the original exception.
Future<List<String>> runDownloadWorkflow({
  required Future<String> Function() downloadDir,
  required DownloadAttempt download,
  required DownloadProgress progress,
  required bool Function() isCancelled,
  Duration Function(int attempt) retryDelay = defaultDownloadRetryDelay,
  int maxAttempts = 3,
  Stopwatch? clock,
}) async {
  if (maxAttempts < 1) throw ArgumentError.value(maxAttempts, 'maxAttempts');
  final watch = clock ?? (Stopwatch()..start());
  var lastUpdate = const Duration(days: -1);
  void report(String status, int? percent, String message) {
    final now = watch.elapsed;
    if (percent == null ||
        percent >= 100 ||
        now - lastUpdate > const Duration(milliseconds: 250)) {
      lastUpdate = now;
      final display = status.isEmpty
          ? 'Downloading'
          : status[0].toUpperCase() + status.substring(1).toLowerCase();
      progress(display, percent, message);
    }
  }

  final target = await downloadDir();
  for (var attempt = 0; ; attempt++) {
    if (isCancelled()) throw const JobCancelled();
    try {
      progress(
        'Initializing…',
        5,
        attempt == 0
            ? 'Contacting API…'
            : 'Contacting API… (attempt ${attempt + 1} of $maxAttempts)',
      );
      return await download(target, progress: report, isCancelled: isCancelled);
    } on JobCancelled {
      rethrow;
    } catch (error) {
      if (maxAttempts == 1) rethrow;
      if (attempt + 1 == maxAttempts) {
        throw _AttemptsFailed(maxAttempts, error);
      }
      final wait = retryDelay(attempt);
      progress('Retrying', 0, '$error. Retrying in ${wait.inSeconds}s…');
      for (var i = 0; i < wait.inMilliseconds ~/ 500; i++) {
        if (isCancelled()) throw const JobCancelled();
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
    }
  }
}

class _AttemptsFailed implements Exception {
  const _AttemptsFailed(this.attempts, this.cause);

  final int attempts;
  final Object cause;

  @override
  String toString() => 'Failed after $attempts attempts: $cause';
}
