// package:sqlite3 for the web demo: the WASM build with an in-memory file
// system, under the ffi names the app uses (Database, PreparedStatement,
// sqlite3.open).
import 'package:sqlite3/wasm.dart' as w;
export 'package:sqlite3/common.dart' hide CommonDatabase, CommonPreparedStatement;

typedef Database = w.CommonDatabase;
typedef PreparedStatement = w.CommonPreparedStatement;

late w.WasmSqlite3 _wasm;

Future<void> initWebSqlite(Uri wasm) async {
  _wasm = await w.WasmSqlite3.loadFromUrl(wasm);
  _wasm.registerVirtualFileSystem(w.InMemoryFileSystem(), makeDefault: true);
}

class _Sqlite3 {
  const _Sqlite3();
  Database open(String path, {String? vfs, w.OpenMode mode = w.OpenMode.readWriteCreate,
          bool uri = false, bool? mutex}) =>
      _wasm.open(path, vfs: vfs, mode: mode, uri: uri);
  Database openInMemory() => _wasm.openInMemory();
  w.Version get version => _wasm.version;
}

const sqlite3 = _Sqlite3();

extension WebBackup on w.CommonDatabase {
  Stream<double> backup(w.CommonDatabase to, {int nPage = 5}) =>
      Stream.error(UnsupportedError('no state export in the web demo'));
}
