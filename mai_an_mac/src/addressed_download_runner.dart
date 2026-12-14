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
  });

  final DownloadJobs jobs;
  final String device;
  final Map<String, AddressedDownloadWork> workers;
  final void Function(DownloadJob? finished) onChange;
  ActiveDownload? _active;
  Future<void>? _running;
  bool _checkedInterrupted = false;
  bool _closed = false;

  void tick() {
    if (_closed) return;
    if (_active case final active?) {
      if (jobs.get(active.request.uid)?.cancelRequested == true) active.stop();
      return;
    }
    final own = jobs.list(targetDevice: device).reversed;
    if (!_checkedInterrupted) {
      _checkedInterrupted = true;
      for (final job in own) {
        if (!job.phase.terminal &&
            job.progress.phase != DownloadJobPhase.queued) {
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
      if (job.phase != DownloadJobPhase.queued) continue;
      final work = workers[job.source];
      if (!jobs.tryStart(job.uid)) {
        if (job.cancelRequested) onChange(jobs.get(job.uid));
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
      final active = _active = ActiveDownload(jobs, job, onChange);
      _running = _run(active, work);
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
        _active = null;
      }
    }
  }

  Future<void> close() async {
    _closed = true;
    _active?.stop();
    await _running;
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

  bool get stopped => _stop.isCompleted;
  Future<void> get whenStopped => _stop.future;
  void stop() {
    if (!stopped) _stop.complete();
  }

  void changed() => _notify(null);

  void transferring(int index, {int received = 0, int? total}) {
    _current = index;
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
    if (stopped || _jobs.get(request.uid)?.cancelRequested == true) {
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
