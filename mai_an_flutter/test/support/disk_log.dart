import 'dart:io';

/// Records every path the code under test asks the disk about.
final class DiskLog extends IOOverrides {
  final asked = <String>[];

  @override
  File createFile(String path) {
    asked.add(path);
    return super.createFile(path);
  }

  @override
  Directory createDirectory(String path) {
    asked.add(path);
    return super.createDirectory(path);
  }

  @override
  Link createLink(String path) {
    asked.add(path);
    return super.createLink(path);
  }

  @override
  FileSystemEntityType fseGetTypeSync(String path, bool followLinks) {
    asked.add(path);
    return super.fseGetTypeSync(path, followLinks);
  }
}
