// dart:io for the web demo. Everything of dart:io is re-exported (its types
// compile on the web and throw if used), except File, Directory and
// Platform: files live in memory, and the app believes it runs on Android.
import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

export 'dart:io' hide File, Directory, Platform, FileStat;

/// The in-memory disk: file bytes and modification times, and directories.
class MemDisk {
  static final files = <String, Uint8List>{};
  static final mtimes = <String, DateTime>{};
  static final dirs = <String>{'/'};

  static String norm(String p) {
    if (p.isEmpty) return '/';
    final abs = p.startsWith('/') ? p : '/demo/$p';
    final out = <String>[];
    for (final s in abs.split('/')) {
      if (s.isEmpty || s == '.') continue;
      if (s == '..') {
        if (out.isNotEmpty) out.removeLast();
      } else {
        out.add(s);
      }
    }
    return '/${out.join('/')}';
  }

  static String parentOf(String p) {
    final n = norm(p);
    final i = n.lastIndexOf('/');
    return i <= 0 ? '/' : n.substring(0, i);
  }

  static void mkdirs(String p) {
    var n = norm(p);
    while (true) {
      dirs.add(n);
      if (n == '/') break;
      n = parentOf(n);
    }
  }

  static void put(String p, List<int> bytes) {
    final n = norm(p);
    mkdirs(parentOf(n));
    files[n] = Uint8List.fromList(bytes);
    mtimes[n] = DateTime.now();
  }
}

io.FileSystemException _missing(String op, String path) =>
    io.FileSystemException('$op failed', path, const io.OSError('No such file or directory', 2));

abstract final class Platform {
  static const bool isAndroid = true;
  static const bool isIOS = false;
  static const bool isMacOS = false;
  static const bool isLinux = false;
  static const bool isWindows = false;
  static const bool isFuchsia = false;
  static const String pathSeparator = '/';
  static const String operatingSystem = 'android';
  static const String operatingSystemVersion = '14';
  static const String lineTerminator = '\n';
  static const String localeName = 'en_GB';
  static const String localHostname = 'phone';
  static const int numberOfProcessors = 8;
  static const String version = '3.11.1';
  static const String executable = 'mai_an';
  static const String resolvedExecutable = '/demo/mai_an';
  static const List<String> executableArguments = [];
  static final Uri script = Uri.parse('file:///demo/main.dart');
  static const Map<String, String> environment = {};
}

class _MemSink implements io.IOSink {
  _MemSink(this._path, bool append) {
    if (append) _buf.add(MemDisk.files[_path] ?? Uint8List(0));
  }
  final String _path;
  final _buf = BytesBuilder();
  @override
  Encoding encoding = utf8;
  @override
  void add(List<int> data) => _buf.add(data);
  @override
  void write(Object? o) => _buf.add(encoding.encode('$o'));
  @override
  void writeln([Object? o = '']) => write('$o\n');
  @override
  void writeAll(Iterable objects, [String sep = '']) => write(objects.join(sep));
  @override
  void writeCharCode(int c) => write(String.fromCharCode(c));
  @override
  void addError(Object e, [StackTrace? s]) {}
  @override
  Future addStream(Stream<List<int>> s) => s.forEach(add);
  @override
  Future flush() async => MemDisk.put(_path, _buf.toBytes());
  @override
  Future close() async => MemDisk.put(_path, _buf.toBytes());
  @override
  Future get done => Future.value();
}

class File implements io.File {
  File(String path) : path = path;
  File.fromUri(Uri uri) : path = uri.toFilePath();
  @override
  final String path;
  String get _n => MemDisk.norm(path);

  @override
  bool existsSync() => MemDisk.files.containsKey(_n);
  @override
  Future<bool> exists() async => existsSync();
  @override
  void createSync({bool recursive = false, bool exclusive = false}) {
    if (!existsSync()) MemDisk.put(_n, const []);
  }

  @override
  Future<File> create({bool recursive = false, bool exclusive = false}) async {
    createSync();
    return this;
  }

  Uint8List _bytes() => MemDisk.files[_n] ?? (throw _missing('Cannot open file', path));
  @override
  Uint8List readAsBytesSync() => _bytes();
  @override
  Future<Uint8List> readAsBytes() async => _bytes();
  @override
  String readAsStringSync({Encoding encoding = utf8}) => encoding.decode(_bytes());
  @override
  Future<String> readAsString({Encoding encoding = utf8}) async => readAsStringSync(encoding: encoding);
  @override
  List<String> readAsLinesSync({Encoding encoding = utf8}) => const LineSplitter().convert(readAsStringSync(encoding: encoding));
  @override
  Future<List<String>> readAsLines({Encoding encoding = utf8}) async => readAsLinesSync(encoding: encoding);

  @override
  void writeAsBytesSync(List<int> bytes, {io.FileMode mode = io.FileMode.write, bool flush = false}) {
    final append = mode == io.FileMode.append || mode == io.FileMode.writeOnlyAppend;
    MemDisk.put(_n, append ? [...(MemDisk.files[_n] ?? const []), ...bytes] : bytes);
  }

  @override
  Future<File> writeAsBytes(List<int> bytes, {io.FileMode mode = io.FileMode.write, bool flush = false}) async {
    writeAsBytesSync(bytes, mode: mode);
    return this;
  }

  @override
  void writeAsStringSync(String contents, {io.FileMode mode = io.FileMode.write, Encoding encoding = utf8, bool flush = false}) =>
      writeAsBytesSync(encoding.encode(contents), mode: mode);
  @override
  Future<File> writeAsString(String contents, {io.FileMode mode = io.FileMode.write, Encoding encoding = utf8, bool flush = false}) async {
    writeAsStringSync(contents, mode: mode, encoding: encoding);
    return this;
  }

  @override
  io.IOSink openWrite({io.FileMode mode = io.FileMode.write, Encoding encoding = utf8}) =>
      _MemSink(_n, mode == io.FileMode.append || mode == io.FileMode.writeOnlyAppend)..encoding = encoding;
  @override
  Stream<List<int>> openRead([int? start, int? end]) async* {
    final b = _bytes();
    yield b.sublist(start ?? 0, end ?? b.length);
  }

  @override
  int lengthSync() => _bytes().length;
  @override
  Future<int> length() async => lengthSync();
  @override
  DateTime lastModifiedSync() => MemDisk.mtimes[_n] ?? (throw _missing('Cannot stat', path));
  @override
  Future<DateTime> lastModified() async => lastModifiedSync();
  @override
  void setLastModifiedSync(DateTime t) => MemDisk.mtimes[_n] = t;
  @override
  Future setLastModified(DateTime t) async => setLastModifiedSync(t);

  @override
  void deleteSync({bool recursive = false}) {
    if (MemDisk.files.remove(_n) == null) throw _missing('Cannot delete file', path);
  }

  @override
  Future<io.FileSystemEntity> delete({bool recursive = false}) async {
    deleteSync();
    return this;
  }

  @override
  File renameSync(String to) {
    MemDisk.put(to, _bytes());
    MemDisk.files.remove(_n);
    return File(to);
  }

  @override
  Future<File> rename(String to) async => renameSync(to);
  @override
  File copySync(String to) {
    MemDisk.put(to, _bytes());
    return File(to);
  }

  @override
  Future<File> copy(String to) async => copySync(to);
  @override
  Directory get parent => Directory(MemDisk.parentOf(path));
  @override
  File get absolute => File(_n);
  @override
  bool get isAbsolute => path.startsWith('/');
  @override
  Uri get uri => Uri.file(_n);
  @override
  FileStat statSync() => FileStat.statSync(path);
  @override
  Future<FileStat> stat() async => statSync();
  @override
  io.RandomAccessFile openSync({io.FileMode mode = io.FileMode.read}) => _MemRaf(path, _bytes());
  @override
  Future<io.RandomAccessFile> open({io.FileMode mode = io.FileMode.read}) async => openSync(mode: mode);
  @override
  String toString() => "File: '$path'";

  @override
  dynamic noSuchMethod(Invocation i) => throw UnsupportedError('File.${i.memberName} in the web demo');
}

class Directory implements io.Directory {
  Directory(String path) : path = path;
  Directory.fromUri(Uri uri) : path = uri.toFilePath();
  static Directory get systemTemp => Directory('/tmp')..createSync(recursive: true);
  static Directory get current => Directory('/demo');
  static set current(dynamic _) {}

  @override
  final String path;
  String get _n => MemDisk.norm(path);

  @override
  bool existsSync() => MemDisk.dirs.contains(_n);
  @override
  Future<bool> exists() async => existsSync();
  @override
  void createSync({bool recursive = false}) => MemDisk.mkdirs(_n);
  @override
  Future<Directory> create({bool recursive = false}) async {
    createSync();
    return this;
  }

  @override
  Directory createTempSync([String? prefix]) {
    final d = Directory('$_n/${prefix ?? 'tmp'}${DateTime.now().microsecondsSinceEpoch}')..createSync();
    return d;
  }

  @override
  Future<Directory> createTemp([String? prefix]) async => createTempSync(prefix);

  @override
  List<io.FileSystemEntity> listSync({bool recursive = false, bool followLinks = true}) {
    final base = _n == '/' ? '' : _n;
    bool under(String p) => p.startsWith('$base/') && (recursive || !p.substring(base.length + 1).contains('/'));
    return [
      for (final d in MemDisk.dirs) if (d != _n && under(d)) Directory(d),
      for (final f in MemDisk.files.keys) if (under(f)) File(f),
    ];
  }

  @override
  Stream<io.FileSystemEntity> list({bool recursive = false, bool followLinks = true}) =>
      Stream.fromIterable(listSync(recursive: recursive));

  @override
  void deleteSync({bool recursive = false}) {
    final base = _n;
    MemDisk.files.removeWhere((k, _) => k.startsWith('$base/'));
    MemDisk.dirs.removeWhere((d) => d == base || d.startsWith('$base/'));
  }

  @override
  Future<io.FileSystemEntity> delete({bool recursive = false}) async {
    deleteSync(recursive: recursive);
    return this;
  }

  @override
  Directory renameSync(String to) {
    final from = _n, dst = MemDisk.norm(to);
    for (final k in MemDisk.files.keys.where((k) => k.startsWith('$from/')).toList()) {
      MemDisk.put(dst + k.substring(from.length), MemDisk.files.remove(k)!);
    }
    MemDisk.mkdirs(dst);
    return Directory(dst);
  }

  @override
  Future<Directory> rename(String to) async => renameSync(to);
  @override
  Directory get parent => Directory(MemDisk.parentOf(path));
  @override
  Directory get absolute => Directory(_n);
  @override
  bool get isAbsolute => path.startsWith('/');
  @override
  Uri get uri => Uri.directory(_n);
  @override
  String toString() => "Directory: '$path'";

  @override
  dynamic noSuchMethod(Invocation i) => throw UnsupportedError('Directory.${i.memberName} in the web demo');
}


class FileStat implements io.FileStat {
  FileStat._(this.type, this.modified, this.size);
  static FileStat statSync(String path) {
    final n = MemDisk.norm(path);
    final f = MemDisk.files[n];
    if (f != null) return FileStat._(io.FileSystemEntityType.file, MemDisk.mtimes[n] ?? DateTime.now(), f.length);
    if (MemDisk.dirs.contains(n)) return FileStat._(io.FileSystemEntityType.directory, DateTime.now(), 0);
    return FileStat._(io.FileSystemEntityType.notFound, DateTime.fromMillisecondsSinceEpoch(0), -1);
  }

  static Future<FileStat> stat(String path) async => statSync(path);
  @override
  final io.FileSystemEntityType type;
  @override
  final DateTime modified;
  @override
  DateTime get changed => modified;
  @override
  DateTime get accessed => modified;
  @override
  final int size;
  @override
  int get mode => 0x1a4;
  @override
  String modeString() => 'rw-r--r--';
}

/// A read-only handle on a file held in memory (what TinyTag reads through).
class _MemRaf implements io.RandomAccessFile {
  _MemRaf(this.path, this._b);
  @override
  final String path;
  final Uint8List _b;
  int _pos = 0;
  @override
  Uint8List readSync(int n) {
    final end = (_pos + n).clamp(0, _b.length);
    final out = Uint8List.sublistView(_b, _pos.clamp(0, _b.length), end);
    _pos = end;
    return Uint8List.fromList(out);
  }

  @override
  Future<Uint8List> read(int n) async => readSync(n);
  @override
  int readByteSync() => _pos < _b.length ? _b[_pos++] : -1;
  @override
  int readIntoSync(List<int> buffer, [int start = 0, int? end]) {
    final want = (end ?? buffer.length) - start;
    final got = readSync(want);
    buffer.setRange(start, start + got.length, got);
    return got.length;
  }

  @override
  io.RandomAccessFile setPositionSync(int p) {
    _pos = p;
    return this;
  }

  @override
  Future<io.RandomAccessFile> setPosition(int p) async => setPositionSync(p);
  @override
  int positionSync() => _pos;
  @override
  Future<int> position() async => _pos;
  @override
  int lengthSync() => _b.length;
  @override
  Future<int> length() async => _b.length;
  @override
  void closeSync() {}
  @override
  Future<void> close() async {}
  @override
  dynamic noSuchMethod(Invocation i) => throw UnsupportedError('RandomAccessFile.${i.memberName} in the web demo');
}
