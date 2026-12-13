// Stand-ins for dart:ffi and package:ffi in the web demo: the types exist so
// the link code compiles; opening a native library always fails, so the app
// sees "no link library", as on a device without one.
import 'dart:typed_data';

class NativeType { const NativeType(); }
class Void extends NativeType {}
class Int32 extends NativeType {}
class Int64 extends NativeType {}
class Uint8 extends NativeType {}
class Utf8 extends NativeType {}
class NativeFunction<T> extends NativeType {}

class Pointer<T> {
  const Pointer._();
  int get address => 0;
}

extension PointerUtf8 on Pointer<Utf8> {
  String toDartString({int? length}) => throw UnsupportedError('ffi on web');
}
extension PointerUint8 on Pointer<Uint8> {
  Uint8List asTypedList(int length) => throw UnsupportedError('ffi on web');
}
extension StringUtf8 on String {
  Pointer<Utf8> toNativeUtf8() => throw UnsupportedError('ffi on web');
}

class DynamicLibrary {
  DynamicLibrary._();
  factory DynamicLibrary.open(String path) =>
      throw UnsupportedError('no native libraries on web');
  factory DynamicLibrary.process() =>
      throw UnsupportedError('no native libraries on web');
  F lookupFunction<T, F>(String name) => throw UnsupportedError('ffi on web');
}

class _Alloc {
  const _Alloc();
  Pointer<T> call<T>([int count = 1]) => throw UnsupportedError('ffi on web');
  void free(Pointer p) {}
}
const malloc = _Alloc();
const calloc = _Alloc();
