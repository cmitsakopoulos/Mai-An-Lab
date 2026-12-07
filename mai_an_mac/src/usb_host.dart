import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import 'os/os.dart';

/// The Mac's half of the Android Open Accessory (AOA) handshake and the
/// bulk pipe after it, on libusb through dart:ffi.
///
/// libusb's calls block, so the work runs in two isolates of its own: the
/// device isolate finds the phone, switches it into accessory mode, opens
/// it and then loops on bulk reads; the writer isolate it spawns does the
/// bulk writes. Messages to the main isolate's port:
///
///   ['status', code, detail]   idle | switching | locked | noaoa | error
///   ['up', writer SendPort, {phone, packet}]   the pipe is open
///   ['data', TransferableTypedData]   bytes the phone sent
///   ['wrote']   (from the writer) one batch fully sent
///   ['down', reason]   the pipe closed
///   ['stopped']   after a 'stop', the isolate is about to exit
///
/// The main isolate sends the device isolate 'stop' or 'reenumerate'
/// (switch the phone again: its app opens the accessory afresh).
abstract final class UsbHost {
  /// libusb: the bundle's own copy, else the system's ([HostOs.libusbPaths]).
  static String? findLibrary({HostOs? os}) {
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    for (final p in (os ?? HostOs.current).libusbPaths(exeDir)) {
      if (p.contains('/')) {
        if (File(p).existsSync()) return p;
        continue;
      }
      // A bare name: only if the loader finds it.
      try {
        DynamicLibrary.open(p);
        return p;
      } catch (_) {}
    }
    return null;
  }

  /// Start the device isolate; it reports to [main] and sends its own port
  /// first, as ['port', SendPort].
  static Future<Isolate> spawn(String libPath, SendPort main) =>
      Isolate.spawn(_deviceMain, [libPath, main], debugName: 'usb');
}

/// What the Mac tells the phone in the AOA handshake. The phone's
/// accessory_filter.xml matches manufacturer, model and version.
const aoaManufacturer = 'Mai An';
const aoaModel = 'Companion';
const aoaDescription = 'Mai An Companion';
const aoaVersion = '1';
const aoaUri = 'https://github.com/cmitsakopoulos/Mai-An-Lab';
const aoaSerial = 'maian-companion';

const _googleVid = 0x18d1;
const _accessoryPids = {0x2d00, 0x2d01};

/// The vendors the Linux udev rule lets the Companion open (B.2); a test
/// keeps tool/linux/70-maian-phone.rules in step with this list.
Set<int> get androidVendorIds => {..._androidVendors, _googleVid};

/// Phone makers' USB vendor IDs: only these (and devices showing an ADB
/// interface) get the AOA probe, so keyboards, docks and drives are left
/// alone.
const _androidVendors = {
  0x18d1, // Google
  0x04e8, // Samsung
  0x22b8, // Motorola
  0x1004, // LG
  0x0fce, // Sony
  0x0bb4, // HTC
  0x12d1, // Huawei
  0x2717, // Xiaomi
  0x2a70, // OnePlus
  0x22d9, // OPPO
  0x2d95, // vivo
  0x19d2, // ZTE
  0x2ae5, // Fairphone
  0x2e17, // Essential
};

// libusb error codes.
const _errIo = -1, _errNoDevice = -4, _errTimeout = -7, _errPipe = -9;

// ── bindings ────────────────────────────────────────────────────────────────

final class _DevDesc extends Struct {
  @Uint8()
  external int bLength;
  @Uint8()
  external int bDescriptorType;
  @Uint16()
  external int bcdUSB;
  @Uint8()
  external int bDeviceClass;
  @Uint8()
  external int bDeviceSubClass;
  @Uint8()
  external int bDeviceProtocol;
  @Uint8()
  external int bMaxPacketSize0;
  @Uint16()
  external int idVendor;
  @Uint16()
  external int idProduct;
  @Uint16()
  external int bcdDevice;
  @Uint8()
  external int iManufacturer;
  @Uint8()
  external int iProduct;
  @Uint8()
  external int iSerialNumber;
  @Uint8()
  external int bNumConfigurations;
}

final class _EpDesc extends Struct {
  @Uint8()
  external int bLength;
  @Uint8()
  external int bDescriptorType;
  @Uint8()
  external int bEndpointAddress;
  @Uint8()
  external int bmAttributes;
  @Uint16()
  external int wMaxPacketSize;
  @Uint8()
  external int bInterval;
  @Uint8()
  external int bRefresh;
  @Uint8()
  external int bSynchAddress;
  external Pointer<Uint8> extra;
  @Int32()
  external int extraLength;
}

final class _IfDesc extends Struct {
  @Uint8()
  external int bLength;
  @Uint8()
  external int bDescriptorType;
  @Uint8()
  external int bInterfaceNumber;
  @Uint8()
  external int bAlternateSetting;
  @Uint8()
  external int bNumEndpoints;
  @Uint8()
  external int bInterfaceClass;
  @Uint8()
  external int bInterfaceSubClass;
  @Uint8()
  external int bInterfaceProtocol;
  @Uint8()
  external int iInterface;
  external Pointer<_EpDesc> endpoint;
  external Pointer<Uint8> extra;
  @Int32()
  external int extraLength;
}

final class _Iface extends Struct {
  external Pointer<_IfDesc> altsetting;
  @Int32()
  external int numAltsetting;
}

final class _ConfDesc extends Struct {
  @Uint8()
  external int bLength;
  @Uint8()
  external int bDescriptorType;
  @Uint16()
  external int wTotalLength;
  @Uint8()
  external int bNumInterfaces;
  @Uint8()
  external int bConfigurationValue;
  @Uint8()
  external int iConfiguration;
  @Uint8()
  external int bmAttributes;
  @Uint8()
  external int maxPower;
  external Pointer<_Iface> iface;
  external Pointer<Uint8> extra;
  @Int32()
  external int extraLength;
}

typedef _Ctx = Pointer<Void>;
typedef _Dev = Pointer<Void>;
typedef _Handle = Pointer<Void>;

class _Lib {
  _Lib(String path) : this._(DynamicLibrary.open(path));
  _Lib._(DynamicLibrary d)
    : init = d
          .lookupFunction<
            Int32 Function(Pointer<_Ctx>),
            int Function(Pointer<_Ctx>)
          >('libusb_init'),
      exit = d.lookupFunction<Void Function(_Ctx), void Function(_Ctx)>(
        'libusb_exit',
      ),
      getDeviceList = d
          .lookupFunction<
            IntPtr Function(_Ctx, Pointer<Pointer<_Dev>>),
            int Function(_Ctx, Pointer<Pointer<_Dev>>)
          >('libusb_get_device_list'),
      freeDeviceList = d
          .lookupFunction<
            Void Function(Pointer<_Dev>, Int32),
            void Function(Pointer<_Dev>, int)
          >('libusb_free_device_list'),
      refDevice = d.lookupFunction<_Dev Function(_Dev), _Dev Function(_Dev)>(
        'libusb_ref_device',
      ),
      unrefDevice = d.lookupFunction<Void Function(_Dev), void Function(_Dev)>(
        'libusb_unref_device',
      ),
      getDeviceDescriptor = d
          .lookupFunction<
            Int32 Function(_Dev, Pointer<_DevDesc>),
            int Function(_Dev, Pointer<_DevDesc>)
          >('libusb_get_device_descriptor'),
      getActiveConfig = d
          .lookupFunction<
            Int32 Function(_Dev, Pointer<Pointer<_ConfDesc>>),
            int Function(_Dev, Pointer<Pointer<_ConfDesc>>)
          >('libusb_get_active_config_descriptor'),
      freeConfig = d
          .lookupFunction<
            Void Function(Pointer<_ConfDesc>),
            void Function(Pointer<_ConfDesc>)
          >('libusb_free_config_descriptor'),
      busNumber = d.lookupFunction<Uint8 Function(_Dev), int Function(_Dev)>(
        'libusb_get_bus_number',
      ),
      portNumbers = d
          .lookupFunction<
            Int32 Function(_Dev, Pointer<Uint8>, Int32),
            int Function(_Dev, Pointer<Uint8>, int)
          >('libusb_get_port_numbers'),
      open = d
          .lookupFunction<
            Int32 Function(_Dev, Pointer<_Handle>),
            int Function(_Dev, Pointer<_Handle>)
          >('libusb_open'),
      close = d.lookupFunction<Void Function(_Handle), void Function(_Handle)>(
        'libusb_close',
      ),
      claimInterface = d
          .lookupFunction<
            Int32 Function(_Handle, Int32),
            int Function(_Handle, int)
          >('libusb_claim_interface'),
      releaseInterface = d
          .lookupFunction<
            Int32 Function(_Handle, Int32),
            int Function(_Handle, int)
          >('libusb_release_interface'),
      clearHalt = d
          .lookupFunction<
            Int32 Function(_Handle, Uint8),
            int Function(_Handle, int)
          >('libusb_clear_halt'),
      resetDevice = d
          .lookupFunction<Int32 Function(_Handle), int Function(_Handle)>(
            'libusb_reset_device',
          ),
      controlTransfer = d
          .lookupFunction<
            Int32 Function(
              _Handle,
              Uint8,
              Uint8,
              Uint16,
              Uint16,
              Pointer<Uint8>,
              Uint16,
              Uint32,
            ),
            int Function(_Handle, int, int, int, int, Pointer<Uint8>, int, int)
          >('libusb_control_transfer'),
      bulkTransfer = d
          .lookupFunction<
            Int32 Function(
              _Handle,
              Uint8,
              Pointer<Uint8>,
              Int32,
              Pointer<Int32>,
              Uint32,
            ),
            int Function(_Handle, int, Pointer<Uint8>, int, Pointer<Int32>, int)
          >('libusb_bulk_transfer'),
      stringAscii = d
          .lookupFunction<
            Int32 Function(_Handle, Uint8, Pointer<Uint8>, Int32),
            int Function(_Handle, int, Pointer<Uint8>, int)
          >('libusb_get_string_descriptor_ascii'),
      errorName = d
          .lookupFunction<
            Pointer<Utf8> Function(Int32),
            Pointer<Utf8> Function(int)
          >('libusb_error_name');

  final int Function(Pointer<_Ctx>) init;
  final void Function(_Ctx) exit;
  final int Function(_Ctx, Pointer<Pointer<_Dev>>) getDeviceList;
  final void Function(Pointer<_Dev>, int) freeDeviceList;
  final _Dev Function(_Dev) refDevice;
  final void Function(_Dev) unrefDevice;
  final int Function(_Dev, Pointer<_DevDesc>) getDeviceDescriptor;
  final int Function(_Dev, Pointer<Pointer<_ConfDesc>>) getActiveConfig;
  final void Function(Pointer<_ConfDesc>) freeConfig;
  final int Function(_Dev) busNumber;
  final int Function(_Dev, Pointer<Uint8>, int) portNumbers;
  final int Function(_Dev, Pointer<_Handle>) open;
  final void Function(_Handle) close;
  final int Function(_Handle, int) claimInterface;
  final int Function(_Handle, int) releaseInterface;
  final int Function(_Handle, int) clearHalt;
  final int Function(_Handle) resetDevice;
  final int Function(_Handle, int, int, int, int, Pointer<Uint8>, int, int)
  controlTransfer;
  final int Function(_Handle, int, Pointer<Uint8>, int, Pointer<Int32>, int)
  bulkTransfer;
  final int Function(_Handle, int, Pointer<Uint8>, int) stringAscii;
  final Pointer<Utf8> Function(int) errorName;

  String err(int code) => errorName(code).toDartString();
}

// ── device isolate ──────────────────────────────────────────────────────────

class _Found {
  _Found(this.dev, this.key, this.vid, this.pid);
  final _Dev dev; // referenced: unref when done
  final String key;
  final int vid, pid;
}

class _Device {
  _Device(this.lib, this.main);
  final _Lib lib;
  final SendPort main;
  late final _Ctx ctx;

  bool stopping = false, reenumerate = false;

  /// Locations (bus-port path) already probed while plugged in.
  final _tried = <String>{};

  /// Locations we switched into accessory mode, and when: an accessory we
  /// didn't just switch is a stale session (this Mac restarted), which we
  /// renew by switching again.
  final _switched = <String, DateTime>{};

  /// Locations asked to switch that haven't come back as an accessory yet,
  /// and when they were asked. Android refuses while the phone is locked
  /// and stays a plain phone: ask again every [retrySwitch] until it
  /// switches (unlocked) or is unplugged. A phone that did switch once is
  /// not asked again, so one the owner set to another USB mode stays so.
  final _asked = <String, DateTime>{};
  static const retrySwitch = Duration(seconds: 15);
  final _names = <String, String>{};
  String _lastStatus = '';

  void status(String code, [String detail = '']) {
    if ('$code|$detail' == _lastStatus) return;
    _lastStatus = '$code|$detail';
    main.send(['status', code, detail]);
  }

  Future<void> run(ReceivePort inbox) async {
    final p = calloc<_Ctx>();
    final r = lib.init(p);
    if (r != 0) {
      main.send(['status', 'error', 'libusb did not start (${lib.err(r)})']);
      main.send(['stopped']);
      return;
    }
    ctx = p.value;
    calloc.free(p);
    inbox.listen((m) {
      if (m == 'stop') stopping = true;
      if (m == 'reenumerate') reenumerate = true;
    });
    while (!stopping) {
      try {
        final f = _scan();
        if (f != null) {
          await _session(f);
          lib.unrefDevice(f.dev);
          continue;
        }
      } catch (e) {
        status('error', '$e');
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    lib.exit(ctx);
    main.send(['stopped']);
  }

  String _key(_Dev d) {
    final ports = calloc<Uint8>(8);
    try {
      final n = lib.portNumbers(d, ports, 8);
      return [lib.busNumber(d), for (var i = 0; i < n; i++) ports[i]].join('-');
    } finally {
      calloc.free(ports);
    }
  }

  /// One pass over the bus: returns an accessory-mode phone (referenced),
  /// switching a newly plugged-in phone on the way.
  _Found? _scan() {
    final list = calloc<Pointer<_Dev>>();
    final desc = calloc<_DevDesc>();
    try {
      final n = lib.getDeviceList(ctx, list);
      if (n < 0) return null;
      final present = <String>{};
      _Found? acc;
      String? phoneSeen;
      for (var i = 0; i < n; i++) {
        final d = list.value[i];
        if (lib.getDeviceDescriptor(d, desc) != 0) continue;
        final vid = desc.ref.idVendor, pid = desc.ref.idProduct;
        final key = _key(d);
        present.add(key);
        if (vid == _googleVid && _accessoryPids.contains(pid)) {
          _asked.remove(key);
          acc ??= _Found(lib.refDevice(d), key, vid, pid);
          continue;
        }
        if (!_androidVendors.contains(vid) && !_hasAdb(d)) continue;
        phoneSeen = key;
        if (_tried.add(key)) {
          _switch(d, key, desc.ref.iProduct);
        } else if (_asked[key] case final at?
            when DateTime.now().difference(at) >= retrySwitch) {
          _switch(d, key, desc.ref.iProduct, true);
        }
      }
      lib.freeDeviceList(list.value, 1);
      _tried.retainWhere(present.contains);
      _switched.removeWhere((k, _) => !present.contains(k));
      _asked.removeWhere((k, _) => !present.contains(k));
      if (acc == null && phoneSeen == null) status('idle');
      return acc;
    } finally {
      calloc.free(list);
      calloc.free(desc);
    }
  }

  bool _hasAdb(_Dev d) {
    final cp = calloc<Pointer<_ConfDesc>>();
    try {
      if (lib.getActiveConfig(d, cp) != 0) return false;
      final c = cp.value.ref;
      var adb = false;
      for (var i = 0; i < c.bNumInterfaces && !adb; i++) {
        final it = c.iface[i];
        for (var a = 0; a < it.numAltsetting; a++) {
          final s = it.altsetting[a];
          if (s.bInterfaceClass == 0xff &&
              s.bInterfaceSubClass == 0x42 &&
              s.bInterfaceProtocol == 0x01) {
            adb = true;
          }
        }
      }
      lib.freeConfig(cp.value);
      return adb;
    } finally {
      calloc.free(cp);
    }
  }

  String? _string(_Handle h, int index) {
    if (index == 0) return null;
    final b = calloc<Uint8>(128);
    try {
      final n = lib.stringAscii(h, index, b, 128);
      if (n <= 0) return null;
      return String.fromCharCodes(b.asTypedList(n)).trim();
    } finally {
      calloc.free(b);
    }
  }

  /// The AOA handshake: protocol version, our identity strings, start. The
  /// phone drops off the bus and comes back as an accessory (18d1:2d0x).
  /// [again]: the phone ignored the last request (locked).
  bool _switch(_Dev d, String key, [int iProduct = 0, bool again = false]) {
    final hp = calloc<_Handle>();
    try {
      final r = lib.open(d, hp);
      if (r != 0) {
        status('error', 'Could not open the phone (${lib.err(r)})');
        return false;
      }
      final h = hp.value;
      try {
        final name = _string(h, iProduct);
        if (name != null && name.isNotEmpty) _names[key] = name;
        final who = _names[key] ?? 'The phone';
        final v = calloc<Uint8>(2);
        final n = lib.controlTransfer(h, 0xC0, 51, 0, 0, v, 2, 1000);
        final version = n == 2 ? v[0] | (v[1] << 8) : 0;
        calloc.free(v);
        if (version < 1) {
          status('noaoa', '$who does not offer accessory mode');
          return false;
        }
        final strings = [
          aoaManufacturer,
          aoaModel,
          aoaDescription,
          aoaVersion,
          aoaUri,
          aoaSerial,
        ];
        for (var i = 0; i < strings.length; i++) {
          final s = strings[i].toNativeUtf8();
          final len = s.length + 1;
          final r = lib.controlTransfer(h, 0x40, 52, 0, i, s.cast(), len, 1000);
          calloc.free(s);
          if (r < 0) {
            status('error', '$who refused the handshake (${lib.err(r)})');
            return false;
          }
        }
        final s = lib.controlTransfer(h, 0x40, 53, 0, 0, nullptr, 0, 1000);
        if (s < 0) {
          status('error', '$who refused accessory mode (${lib.err(s)})');
          return false;
        }
        _switched[key] = _asked[key] = DateTime.now();
        status(again ? 'locked' : 'switching', who);
        return true;
      } finally {
        lib.close(h);
      }
    } finally {
      calloc.free(hp);
    }
  }

  Future<void> _session(_Found f) async {
    final fresh =
        _switched[f.key] != null &&
        DateTime.now().difference(_switched[f.key]!) <
            const Duration(seconds: 30);
    if (!fresh) {
      // Left in accessory mode by an earlier run: start a clean session.
      _switch(f.dev, f.key);
      await Future<void>.delayed(const Duration(seconds: 2));
      return;
    }
    final who = _names[f.key] ?? 'Phone';

    // The accessory interface (0) and its two bulk endpoints.
    var epIn = 0, epOut = 0, packet = 512;
    final cp = calloc<Pointer<_ConfDesc>>();
    if (lib.getActiveConfig(f.dev, cp) == 0) {
      final c = cp.value.ref;
      if (c.bNumInterfaces > 0 && c.iface[0].numAltsetting > 0) {
        final s = c.iface[0].altsetting[0];
        for (var e = 0; e < s.bNumEndpoints; e++) {
          final ep = s.endpoint[e];
          if (ep.bmAttributes & 3 != 2) continue;
          if (ep.bEndpointAddress & 0x80 != 0) {
            epIn = ep.bEndpointAddress;
          } else {
            epOut = ep.bEndpointAddress;
          }
          packet = ep.wMaxPacketSize;
        }
      }
      lib.freeConfig(cp.value);
    }
    calloc.free(cp);
    if (epIn == 0 || epOut == 0) {
      status('error', '$who is in accessory mode without its endpoints');
      await Future<void>.delayed(const Duration(seconds: 5));
      return;
    }

    final hp = calloc<_Handle>();
    final r = lib.open(f.dev, hp);
    final h = hp.value;
    calloc.free(hp);
    if (r != 0) {
      status('error', 'Could not open $who (${lib.err(r)})');
      await Future<void>.delayed(const Duration(seconds: 5));
      return;
    }
    final c = lib.claimInterface(h, 0);
    if (c != 0) {
      lib.close(h);
      status('error', '$who is busy: another app holds it (${lib.err(c)})');
      await Future<void>.delayed(const Duration(seconds: 5));
      return;
    }

    // The writer isolate, sharing the handle (libusb is thread-safe).
    final stop = calloc<Int32>()..value = 0;
    final fromWriter = ReceivePort();
    final writerMsgs = StreamIterator(fromWriter);
    await Isolate.spawn(_writerMain, [
      _libPath,
      h.address,
      epOut,
      stop.address,
      main,
      fromWriter.sendPort,
    ], debugName: 'usb-writer');
    await writerMsgs.moveNext();
    final writer = writerMsgs.current as SendPort;
    main.send([
      'up',
      writer,
      {'phone': who, 'packet': packet},
    ]);
    _lastStatus = '';

    const size = 64 * 1024;
    final buf = calloc<Uint8>(size);
    final got = calloc<Int32>();
    var reason = '';
    var reads = 0, halts = 0;
    while (!stopping && !reenumerate) {
      final rr = lib.bulkTransfer(h, epIn, buf, size, got, 200);
      final n = got.value;
      if (n > 0) {
        main.send([
          'data',
          TransferableTypedData.fromList([
            Uint8List.fromList(buf.asTypedList(n)),
          ]),
        ]);
      }
      if (rr == 0 || rr == _errTimeout) {
        if (rr == _errTimeout || ++reads % 8 == 0) {
          await Future<void>.delayed(Duration.zero);
        }
        continue;
      }
      if (rr == _errPipe && halts++ < 3) {
        lib.clearHalt(h, epIn);
        continue;
      }
      reason = rr == _errNoDevice
          ? 'unplugged'
          : rr == _errIo
          ? 'the cable connection broke'
          : 'read failed (${lib.err(rr)})';
      break;
    }
    calloc.free(buf);
    calloc.free(got);

    // Stop the writer before the handle goes.
    stop.value = 1;
    writer.send('exit');
    try {
      await writerMsgs.moveNext().timeout(const Duration(seconds: 3));
    } catch (_) {}
    fromWriter.close();
    calloc.free(stop);

    lib.releaseInterface(h, 0);
    if (stopping) {
      // Hand the phone back as it was (charging, file transfer).
      lib.resetDevice(h);
      reason = 'stopped';
    }
    lib.close(h);
    if (reenumerate && !stopping) {
      reenumerate = false;
      _switch(f.dev, f.key);
      reason = 'switched again';
    }
    main.send(['down', reason]);
  }
}

late String _libPath;

Future<void> _deviceMain(List<Object?> args) async {
  _libPath = args[0]! as String;
  final main = args[1]! as SendPort;
  final inbox = ReceivePort();
  main.send(['port', inbox.sendPort]);
  final _Lib lib;
  try {
    lib = _Lib(_libPath);
  } catch (e) {
    main.send(['status', 'error', 'libusb did not load: $e']);
    main.send(['stopped']);
    inbox.close();
    return;
  }
  await _Device(lib, main).run(inbox);
  inbox.close();
}

void _writerMain(List<Object?> a) {
  final lib = _Lib(a[0]! as String);
  final h = Pointer<Void>.fromAddress(a[1]! as int);
  final ep = a[2]! as int;
  final stop = Pointer<Int32>.fromAddress(a[3]! as int);
  final main = a[4]! as SendPort;
  final device = a[5]! as SendPort;
  final inbox = ReceivePort();
  device.send(inbox.sendPort);
  const cap = 64 * 1024;
  final buf = calloc<Uint8>(cap);
  final sent = calloc<Int32>();
  var open = true;
  void finish() {
    if (!open) return;
    open = false;
    inbox.close();
    calloc.free(buf);
    calloc.free(sent);
    device.send('exited');
  }

  inbox.listen((m) {
    if (!open) return;
    if (m == 'exit' || stop.value != 0) {
      finish();
      return;
    }
    final bytes = (m as TransferableTypedData).materialize().asUint8List();
    if (bytes.length > cap) {
      main.send(['werr', 'batch too large']);
      return;
    }
    buf.asTypedList(bytes.length).setAll(0, bytes);
    var off = 0;
    while (off < bytes.length) {
      if (stop.value != 0) {
        finish();
        return;
      }
      final r = lib.bulkTransfer(
        h,
        ep,
        buf + off,
        bytes.length - off,
        sent,
        1000,
      );
      off += sent.value;
      if (r == 0 || r == _errTimeout) continue;
      main.send(['werr', lib.err(r)]);
      finish();
      return;
    }
    main.send(['wrote']);
  });
}
