// dart:isolate for the web demo: Isolate.run runs the job inline.
import 'dart:async';
import 'dart:isolate' as iso;
export 'dart:isolate' hide Isolate;

class Isolate {
  Isolate._();
  static final Isolate current = Isolate._();
  static const immediate = iso.Isolate.immediate;
  static Future<R> run<R>(FutureOr<R> Function() job, {String? debugName}) async =>
      await job();
  static Future<Isolate> spawn<T>(void Function(T) entry, T message,
          {bool paused = false, bool errorsAreFatal = true, iso.SendPort? onExit,
          iso.SendPort? onError, String? debugName}) =>
      throw UnsupportedError('no isolates in the web demo');
  void kill({int priority = iso.Isolate.beforeNextEvent}) {}
}
