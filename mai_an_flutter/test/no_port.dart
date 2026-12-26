import 'dart:async';
import 'dart:io';

class _Port extends Stream<Socket> implements ServerSocket {
  @override
  int get port => 1;
  @override
  InternetAddress get address => InternetAddress.loopbackIPv4;
  @override
  Future<ServerSocket> close() async => this;
  @override
  StreamSubscription<Socket> listen(
    void Function(Socket)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => const Stream<Socket>.empty().listen(onData, onError: onError);
}

/// just_audio serves streams to the phone's player from a port of its own. In
/// a test nobody calls it, so none is opened.
final class NoPort extends IOOverrides {
  @override
  Future<ServerSocket> serverSocketBind(
    Object? address,
    int port, {
    int backlog = 0,
    bool v6Only = false,
    bool shared = false,
  }) async => _Port();
}
