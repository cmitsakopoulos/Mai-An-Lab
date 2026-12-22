import 'dart:async';

import 'package:mai_an_core/download_jobs.dart';

typedef AddressedDownloadWork = Future<void> Function(ActiveDownload job);

class DownloadFailure implements Exception {
  const DownloadFailure(this.code, this.message);

  final String code;
  final String message;
}

/// The target owns progress and claims work only once, including across
/// separate sync deliveries and process restarts.
class AddressedDownloadRunner {
  AddressedDownloadRunner({
    required this.jobs,
    required this.device,
    required this.workers,
    required this.onChange,
    this.held,
  });

  final DownloadJobs jobs;
  final String device;
  final Map<String, AddressedDownloadWork> workers;
  final void Function(DownloadJob? finished) onChange;

  /// Whether jobs of a source wait (low power, 5.3: Convert copies). One
  /// already running waits between its own songs, set aside in [_parked] so
  /// the other downloads don't wait behind it.
  final bool Function(String source)? held;
  ActiveDownload? _active, _parked;
  final _running = <ActiveDownload, Future<void>>{};
  bool _checkedInterrupted = false;
  bool _closed = false;

  void tick() {
    if (_closed) return;
    for (final active in [?_active, ?_parked]) {
      if (jobs.get(active.request.uid)?.cancelRequested == true) active.stop();
      if (jobs.pauseRequested(active.request)) active.pause();
    }
    bool waits(String source) => held?.call(source) ?? false;
    if (_active case final active?
        when _parked == null && waits(active.request.source)) {
      _parked = active;
      _active = null;
    } else if (_active == null &&
        _parked != null &&
        !waits(_parked!.request.source)) {
      _active = _parked;
      _parked = null;
    }
    if (_active != null) return;
    final own = jobs.list(targetDevice: device).reversed;
    if (!_checkedInterrupted) {
      _checkedInterrupted = true;
      for (final job in own) {
        if (!job.phase.terminal &&
            job.progress.phase != DownloadJobPhase.queued &&
            job.phase != DownloadJobPhase.pausedInUse) {
          final active = ActiveDownload(jobs, job, onChange);
          active.finish(
            failure: const DownloadFailure(
              'hostRestarted',
              'The download stopped when this device restarted.',
            ),
          );
        }
      }
    }
    for (final job in own) {
      final resuming = job.phase == DownloadJobPhase.pausedInUse;
      if (job.phase != DownloadJobPhase.queued && !resuming) continue;
      if (waits(job.source) && !job.cancelRequested) continue;
      final work = workers[job.source];
      if (resuming && job.cancelRequested) {
        ActiveDownload(jobs, job, onChange)
          ..stop()
          ..finish();
        continue;
      }
      if (!resuming && !jobs.tryStart(job.uid)) {
        if (job.cancelRequested) onChange(jobs.get(job.uid));
        continue;
      }
      if (jobs.pauseRequested(job)) {
        if (!resuming)
          ActiveDownload(jobs, job, onChange)
            ..pause()
            ..finish();
        continue;
      }
      if (work == null) {
        ActiveDownload(jobs, job, onChange).finish(
          failure: const DownloadFailure(
            'unsupported',
            'This device cannot download from that source.',
          ),
        );
        continue;
      }
      if (resuming &&
          !jobs.reportProgress(
            job.uid,
            DownloadJobProgress(
              phase: DownloadJobPhase.transferring,
              items: job.progress.items,
            ),
          ))
        continue;
      final active = _active = ActiveDownload(jobs, job, onChange);
      _running[active] = _run(active, work);
      break;
    }
  }

  Future<void> _run(ActiveDownload active, AddressedDownloadWork work) async {
    DownloadFailure? failure;
    try {
      active.changed();
      await work(active);
    } on DownloadFailure catch (error) {
      failure = error;
    } catch (_) {
      failure = const DownloadFailure('downloadFailed', 'The download failed.');
    } finally {
      try {
        active.finish(failure: failure);
      } finally {
        if (identical(_active, active)) _active = null;
        if (identical(_parked, active)) _parked = null;
        unawaited(_running.remove(active));
      }
    }
  }

  /// Stops the running job, if its source is one of [sources], and records
  /// [failure] as the reason: it is failed loudly, never resumed.
  void stopActive(DownloadFailure failure, {required Set<String> sources}) {
    for (final active in [?_active, ?_parked]) {
      if (sources.contains(active.request.source)) active.stopWith(failure);
    }
  }

  Future<void> close() async {
    _closed = true;
    _active?.stop();
    _parked?.stop();
    await Future.wait(_running.values.toList());
  }
}

class ActiveDownload {
  ActiveDownload(this._jobs, this.request, this._notify)
    : _items = request.progress.items.toList();

  final DownloadJobs _jobs;
  final DownloadJob request;
  final void Function(DownloadJob? finished) _notify;
  final List<DownloadItemProgress> _items;
  final _stop = Completer<void>();
  int _current = 0;

  bool _pause = false;
  void pause() {
    if (request.source != 'soulseek') return;
    _pause = true;
    stop();
  }

  DownloadFailure? _stopFailure;

  /// Stops and fails the job with [failure], instead of cancelling it.
  void stopWith(DownloadFailure failure) {
    _stopFailure ??= failure;
    _pause = false;
    stop();
  }

  bool get stopped => _stop.isCompleted;
  Future<void> get whenStopped => _stop.future;
  void stop() {
    if (!stopped) _stop.complete();
  }

  void changed() => _notify(null);

  void transferring(int index, {int received = 0, int? total}) {
    _current = index;
    if (received < _items[index].bytesReceived) return;
    _items[index] = DownloadItemProgress(
      state: DownloadItemState.transferring,
      bytesReceived: received,
      bytesTotal: total,
    );
    _report(DownloadJobPhase.transferring);
  }

  void complete(int index, String format, String deviceName) {
    final previous = _items[index];
    _items[index] = DownloadItemProgress(
      state: DownloadItemState.done,
      bytesReceived: previous.bytesReceived,
      bytesTotal: previous.bytesTotal,
      resultFormat: format,
      resultDevice: deviceName,
    );
    _report(DownloadJobPhase.transferring);
  }

  void finish({DownloadFailure? failure}) {
    final cancelled = _jobs.get(request.uid)?.cancelRequested == true;
    if (_stopFailure case final reason?
        when !cancelled &&
            !_items.every((i) => i.state == DownloadItemState.done)) {
      failure = reason;
    }
    if (_pause &&
        !cancelled &&
        !_items.every((i) => i.state == DownloadItemState.done)) {
      _report(
        DownloadJobPhase.pausedInUse,
        failure: const DownloadFailure(
          'phoneOnline',
          'Soulseek is in use on your phone.',
        ),
      );
      return;
    }
    if ((stopped && !_pause && _stopFailure == null) || cancelled) {
      _report(DownloadJobPhase.cancelled);
      return;
    }
    if (failure == null &&
        _items.every((it) => it.state == DownloadItemState.done)) {
      _report(DownloadJobPhase.done);
      return;
    }
    failure ??= const DownloadFailure(
      'noFiles',
      'The download did not finish.',
    );
    final previous = _items[_current];
    if (previous.state != DownloadItemState.done &&
        previous.state != DownloadItemState.failed) {
      _items[_current] = DownloadItemProgress(
        state: DownloadItemState.failed,
        bytesReceived: previous.bytesReceived,
        bytesTotal: previous.bytesTotal,
        failureCode: failure.code,
        message: failure.message,
      );
    }
    _report(DownloadJobPhase.failed, failure: failure);
  }

  void _report(DownloadJobPhase phase, {DownloadFailure? failure}) {
    if (_jobs.reportProgress(
      request.uid,
      DownloadJobProgress(
        phase: phase,
        items: _items,
        failureCode: failure?.code,
        message: failure?.message,
      ),
    )) {
      _notify(phase.terminal ? _jobs.get(request.uid) : null);
    }
  }
}
