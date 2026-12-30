import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' show max;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:mai_an_core/catalogue.dart' show GrowingCopy, OpusMp4;

import '../sync/p2p_link.dart' show P2pLib;
import '../sync/rpc.dart';

/// A song on its way to Opus: its length in samples at 48 kHz, then its
/// packets, a second or so at a time, until none are left.
abstract interface class OpusPackets {
  int get samples;

  /// The next whole packets; empty after the last. Not kept: the next call
  /// writes over them.
  Uint8List next();
  void close();
}

/// Opens a lossless file; throws a [StateError] with why it can't.
/// It runs in an isolate of its own, so it is a top-level or static
/// function.
typedef OpusOpener = OpusPackets Function(String path);

/// The phone's Optimised copies for the computer's player (5.3): Opus 192
/// in an MP4 whose size is known before a packet is made ([OpusMp4]), so a
/// song goes out while it is still being converted. Lossless files only: no
/// other says its length to the sample. The last [keep] stay for the parts
/// that follow.
///
/// Making one takes seconds, so it isn't stopped when the computer goes on
/// to another song, unless [atOnce] are being made already.
class OpusCopies {
  OpusCopies({
    required this.dir,
    this.opener = NativeOpus.open,
    this.keep = 4,
    this.atOnce = 2,
  });

  /// Its own: what else is in there from an earlier run is removed.
  final Directory dir;
  final OpusOpener opener;
  final int keep, atOnce;

  final _making = <String, _Making>{};
  int _jobs = 0;

  /// The finished ones, the one used longest ago first.
  final _made = <String>[];
  bool _clean = false;

  /// The copy of the song at [path], growing or whole, and a handle on it
  /// the caller closes. Throws [RpcException] when it can't be made.
  Future<({GrowingCopy copy, RandomAccessFile file})> open(String path) async {
    if (!_clean) _tidy();
    final st = File(path).statSync();
    final name = sha1
        .convert(
          utf8.encode('$path|${st.size}|${st.modified.toIso8601String()}'),
        )
        .toString()
        .substring(0, 20);
    final whole = File('${dir.path}/$name.mp4');
    if (whole.existsSync()) {
      _made
        ..remove(whole.path)
        ..add(whole.path);
      return (copy: GrowingCopy.whole(whole), file: whole.openSync());
    }
    var m = _making[name];
    if (m == null) {
      final idle = _making.entries.where((x) => !x.value.wanted).toList();
      for (final x in idle.take(max(0, _making.length - atOnce + 1))) {
        _making.remove(x.key);
        x.value.stop();
      }
      // Its own name: one stopped may still be tidying up.
      m = _making[name] = _Making(File('${dir.path}/$name.${++_jobs}.part'));
      unawaited(_make(name, path, whole, m));
    } else {
      // Asked for again: the last to be stopped.
      _making
        ..remove(name)
        ..[name] = m;
    }
    m.asks++;
    try {
      final copy = await m.started.future;
      // Finished meanwhile, its file has the other name.
      final file = whole.existsSync() ? whole : copy.file;
      return (copy: copy, file: file.openSync());
    } on RpcException {
      rethrow;
    } catch (e) {
      throw RpcException(RpcException.unavailable, '$e');
    } finally {
      m.asks--;
    }
  }

  Future<void> _make(String name, String path, File whole, _Making m) async {
    try {
      await m.run(opener, path);
      m.part.renameSync(whole.path);
      _made.add(whole.path);
      while (_made.length > keep) {
        _delete(File(_made.removeAt(0)));
      }
      m.copy!.finish();
    } catch (e) {
      _delete(m.part);
      final why = RpcException(
        RpcException.unavailable,
        e is StateError ? e.message : 'The phone couldn\'t convert it: $e',
      );
      m.copy?.fail(why);
      if (!m.started.isCompleted) m.started.completeError(why);
    } finally {
      if (identical(_making[name], m)) _making.remove(name);
    }
  }

  void _tidy() {
    _clean = true;
    dir.createSync(recursive: true);
    for (final e in dir.listSync()) {
      if (e is File) _delete(e);
    }
  }

  static void _delete(File f) {
    try {
      f.deleteSync();
    } catch (_) {}
  }
}

/// One conversion, in its own isolate.
class _Making {
  _Making(this.part) {
    started.future.ignore();
  }

  final File part;
  final started = Completer<GrowingCopy>();
  GrowingCopy? copy;

  /// Who waits for it to start.
  int asks = 0;
  bool get wanted => asks > 0 || (copy?.wanted ?? false);

  Isolate? _worker;
  final _said = ReceivePort();
  bool _stopped = false;

  /// The worker sees it between two seconds of the song.
  void stop() {
    _stopped = true;
    _stopper?.send(null);
  }

  SendPort? _stopper;

  Future<void> run(OpusOpener opener, String path) async {
    try {
      _worker = await Isolate.spawn(
        _work,
        (opener, path, part.path, _said.sendPort),
        onExit: _said.sendPort,
        debugName: 'opus copy',
      );
      await for (final x in _said) {
        switch (x) {
          case SendPort():
            _stopper = x;
            if (_stopped) x.send(null);
          case (int size, int here):
            final c = copy ??= GrowingCopy(part, size);
            c.reached(here);
            if (!started.isCompleted) started.complete(c);
          case true:
            return;
          case String why:
            throw StateError(why);
          case _:
            throw StateError('The conversion stopped');
        }
      }
    } finally {
      _said.close();
      _worker?.kill();
    }
  }

  static Future<void> _work((OpusOpener, String, String, SendPort) job) async {
    final (opener, path, part, say) = job;
    final stop = ReceivePort();
    var stopped = false;
    stop.listen((_) => stopped = true);
    say.send(stop.sendPort);
    OpusPackets? from;
    RandomAccessFile? to;
    try {
      from = opener(path);
      if (from.samples < OpusMp4.shortest || from.samples > OpusMp4.longest) {
        throw StateError('It is too short or too long to convert');
      }
      final m = OpusMp4(from.samples);
      to = File(part).openSync(mode: FileMode.write)..writeFromSync(m.header);
      var here = m.header.length;
      while (true) {
        final bytes = from.next();
        if (bytes.isEmpty) break;
        to.writeFromSync(bytes);
        here += bytes.length;
        say.send((m.size, here));
        // Lets a stop in.
        await Future<void>.delayed(Duration.zero);
        if (stopped) throw StateError('Another song is converted now');
      }
      if (here != m.size) {
        throw StateError('It made $here of ${m.size} bytes');
      }
      to.closeSync();
      to = null;
      say.send(true);
    } on StateError catch (e) {
      say.send(e.message);
    } catch (e) {
      say.send('$e');
    } finally {
      from?.close();
      to?.closeSync();
      stop.close();
    }
  }
}

/// libopus, in the app's Rust library (`maian_p2p/opus_copy`).
class NativeOpus implements OpusPackets {
  NativeOpus._(this._lib, this._handle, this.samples);

  /// A second of packets, as the library makes them: `OpusMp4.packetBytes`
  /// at 192 kbit/s.
  static const _second = 50 * 480;

  final DynamicLibrary _lib;
  final int _handle;
  final Pointer<Uint8> _to = malloc(_second);
  late final _next = _lib
      .lookupFunction<
        Int32 Function(Int64, Pointer<Uint8>, Int32),
        int Function(int, Pointer<Uint8>, int)
      >('maian_opus_next');

  @override
  final int samples;

  /// Whether this build of the library makes Opus.
  static bool get there {
    try {
      return DynamicLibrary.open(
        P2pLib.androidName,
      ).providesSymbol('maian_opus_open');
    } catch (_) {
      return false;
    }
  }

  static OpusPackets open(String path) =>
      openWith(DynamicLibrary.open(P2pLib.androidName), path);

  static OpusPackets openWith(DynamicLibrary lib, String path) {
    final open = lib
        .lookupFunction<
          Pointer<Utf8> Function(Pointer<Utf8>),
          Pointer<Utf8> Function(Pointer<Utf8>)
        >('maian_opus_open');
    final free = lib
        .lookupFunction<
          Void Function(Pointer<Utf8>),
          void Function(Pointer<Utf8>)
        >('maian_p2p_free');
    final at = path.toNativeUtf8();
    final answer = open(at);
    malloc.free(at);
    final Object? said;
    try {
      said = jsonDecode(answer.toDartString());
    } finally {
      free(answer);
    }
    return switch (said) {
      {'handle': int handle, 'samples': int samples} => NativeOpus._(
        lib,
        handle,
        samples,
      ),
      {'error': String why} => throw StateError(why),
      _ => throw StateError('The phone couldn\'t convert it'),
    };
  }

  @override
  Uint8List next() {
    final n = _next(_handle, _to, _second);
    if (n < 0) throw StateError('The file couldn\'t be read to its end');
    return _to.asTypedList(n);
  }

  @override
  void close() {
    _lib.lookupFunction<Void Function(Int64), void Function(int)>(
      'maian_opus_close',
    )(_handle);
    malloc.free(_to);
  }
}
