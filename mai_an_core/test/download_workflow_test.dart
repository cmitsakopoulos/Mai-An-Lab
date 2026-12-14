import 'package:mai_an_core/download_workflow.dart';
import 'package:test/test.dart';

void main() {
  test('Stop while waiting to retry keeps the job at one attempt', () async {
    var cancelled = false;
    var attempts = 0;
    var destinations = 0;
    await expectLater(
      runDownloadWorkflow(
        downloadDir: () async {
          destinations++;
          return '/fixture';
        },
        download: (directory, {required progress, required isCancelled}) async {
          expect(directory, '/fixture');
          attempts++;
          throw StateError('offline');
        },
        progress: (status, _, _) {
          if (status == 'Retrying') cancelled = true;
        },
        isCancelled: () => cancelled,
        retryDelay: (_) => const Duration(seconds: 1),
      ),
      throwsA(isA<JobCancelled>()),
    );
    expect(destinations, 1);
    expect(attempts, 1);
  });

  test('a single attempt returns the original failure to its caller', () async {
    final failure = StateError('connection rejected');
    await expectLater(
      runDownloadWorkflow(
        downloadDir: () async => '/fixture',
        download: (_, {required progress, required isCancelled}) async =>
            throw failure,
        progress: (_, _, _) {},
        isCancelled: () => false,
        maxAttempts: 1,
      ),
      throwsA(same(failure)),
    );
  });
}
