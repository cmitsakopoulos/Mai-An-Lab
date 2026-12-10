import 'dart:convert';
import 'dart:io';

/// Written only after tool/prepare_flet_reference.py finishes all its exports.
final Map<String, dynamic>? _prepared = () {
  final file = File('.dart_tool/flet_reference/current.json');
  return file.existsSync()
      ? jsonDecode(file.readAsStringSync()) as Map<String, dynamic>
      : null;
}();

String? preparedFletPath(String key) => _prepared?[key] as String?;

/// A specific export can still be selected, and existing private exports
/// under tools/state_backups work without regenerating them.
File? fletGolden(String name, {String? override}) {
  final path = override == null ? null : Platform.environment[override];
  if (path != null) return File(path);
  final prepared = preparedFletPath('goldens');
  if (prepared != null) return File('$prepared/$name');
  final dir = Directory('../tools/state_backups/goldens');
  if (!dir.existsSync()) return null;
  final found = [
    for (final d in dir.listSync().whereType<Directory>())
      if (File('${d.path}/$name').existsSync()) File('${d.path}/$name'),
  ]..sort((a, b) => b.path.compareTo(a.path));
  return found.firstOrNull;
}
