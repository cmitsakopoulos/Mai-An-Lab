import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'aoa_mux.dart';
import 'os/os.dart';
import 'usb_host.dart';

/// The phone over a USB cable, with no USB debugging: [UsbHost] switches
/// it into Android Open Accessory mode and holds the bulk pipe, [AoaMux]
/// carries the phone app's connections over it to [port] on loopback (the
/// phone-facing server, which trusts loopback as it trusted `adb reverse`).
class UsbLink {
  UsbLink({required this.name, required this.port, this.onChange, this.log});

  /// This Mac's name, for the phone.
  final String name;

  /// The phone-facing server's port, read when a connection opens.
  final int Function() port;
  final void Function()? onChange;
  final void Function(String)? log;

  /// off · nolib · idle · switching · waiting · live · noaoa · error
  String state = 'off';
  String detail = '';

  /// The phone's model, once the pipe opened.
  String? phone;

  Isolate? _iso;
  ReceivePort? _rp;
  SendPort? _device, _writer;
  bool _writing = false;
  Completer<void>? _stopped;
  late final AoaMux _mux = AoaMux(
    name: name,
    connect: () => Socket.connect(
      InternetAddress.loopbackIPv4,
      port(),
      timeout: const Duration(seconds: 3),
    ),
    onOutbox: _pump,
    onLive: _onLive,
    log: log,
  );

  /// Re-enumerate a phone whose app hasn't answered: its accessory intent
  /// fires again and the app opens it afresh. Backs off so a phone without
  /// the app, or one whose owner said no, isn't asked over and over.
  Timer? _kick;
  Duration _kickAfter = _firstKick;
  static const _firstKick = Duration(seconds: 60);
  static const _maxKick = Duration(minutes: 10);

  bool get live => state == 'live';

  Map<String, Object?> toJson() => {
    'state': state,
    'detail': detail,
    'phone': phone,
    'streams': _mux.streams,
    'bytes_in': _mux.bytesIn,
    'bytes_out': _mux.bytesOut,
  };

  void _set(String s, [String d = '']) {
    if (s == state && d == detail) return;
    state = s;
    detail = d;
    onChange?.call();
  }

  Future<void> start() async {
    if (_iso != null) return;
    final lib = UsbHost.findLibrary();
    if (lib == null) {
      _set(
        'nolib',
        'Install libusb (${HostOs.current.installHint('libusb')}) for USB',
      );
      return;
    }
    _set('idle');
    final rp = _rp = ReceivePort();
    rp.listen(_onMsg);
    _stopped = Completer<void>();
    _iso = await UsbHost.spawn(lib, rp.sendPort);
  }

  Future<void> stop() async {
    final iso = _iso;
    if (iso == null) {
      _set('off');
      return;
    }
    if (_mux.live && _writer != null) {
      _mux.bye();
      // A moment for the BYE to go out.
      for (var i = 0; i < 10 && (_writing || _mux.hasOutbox); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 30));
      }
    }
    _kick?.cancel();
    _device?.send('stop');
    try {
      await _stopped!.future.timeout(const Duration(seconds: 4));
    } catch (_) {}
    iso.kill(priority: Isolate.immediate);
    _iso = null;
    _rp?.close();
    _rp = null;
    _device = _writer = null;
    _mux.linkDown();
    phone = null;
    _set('off');
  }

  void _onMsg(Object? m) {
    if (m is! List || m.isEmpty) return;
    switch (m[0]) {
      case 'port':
        _device = m[1] as SendPort;
      case 'status':
        final code = m[1] as String, d = m[2] as String;
        if (code == 'switching') {
          _set('switching', '$d: switching to accessory mode');
        } else if (code == 'locked') {
          // Android ignores the switch while the phone is locked.
          _set('switching', '$d: unlock the phone to connect over the cable');
        } else if (code == 'idle') {
          _set('idle');
        } else {
          _set(code, d);
          if (code == 'error') log?.call('USB: $d');
        }
      case 'up':
        _writer = m[1] as SendPort;
        _writing = false;
        final info = m[2] as Map;
        phone = info['phone'] as String?;
        _mux.linkUp();
        _set(
          'waiting',
          '${phone ?? 'The phone'}: waiting for Mai An to answer',
        );
        _armKick();
        _pump();
      case 'data':
        _mux.receive(
          (m[1] as TransferableTypedData).materialize().asUint8List(),
        );
      case 'wrote':
        _writing = false;
        _pump();
      case 'werr':
        log?.call('USB: write failed (${m[1]})');
        _writing = false;
      case 'down':
        final why = m[1] as String;
        final was = _mux.live;
        _writer = null;
        _writing = false;
        _kick?.cancel();
        _mux.linkDown();
        if (was && why != 'stopped') {
          log?.call('USB: ${phone ?? 'phone'} disconnected ($why)');
        }
        _set('idle');
      case 'stopped':
        _stopped?.complete();
    }
  }

  void _pump() {
    final w = _writer;
    if (w == null || _writing) return;
    final b = _mux.takeBatch();
    if (b == null) return;
    _writing = true;
    w.send(TransferableTypedData.fromList([b]));
  }

  void _onLive(bool up, String? peer) {
    if (up) {
      _kick?.cancel();
      _kickAfter = _firstKick;
      if (peer != null && peer.isNotEmpty) phone = peer;
      log?.call('USB: ${phone ?? 'phone'} connected over the cable');
      _set('live', phone ?? '');
    } else if (_writer != null) {
      _set('waiting', '${phone ?? 'The phone'}: waiting for Mai An to answer');
      _armKick();
    }
  }

  void _armKick() {
    _kick?.cancel();
    _kick = Timer(_kickAfter, () {
      if (_mux.live || _device == null) return;
      log?.call(
        'USB: ${phone ?? 'the phone'} has not answered in '
        '${_kickAfter.inSeconds} s; reconnecting it',
      );
      final next = _kickAfter * 2;
      _kickAfter = next > _maxKick ? _maxKick : next;
      _device!.send('reenumerate');
    });
  }
}
