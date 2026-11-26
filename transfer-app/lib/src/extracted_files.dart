import 'dart:io';
import 'file_provider.dart';

/// Read-only virtual tree over files returned by the native archive engine.
/// Paths cannot name arbitrary files on the phone.
class ExtractedFiles implements FileProvider {
  ExtractedFiles(List<dynamic> entries) {
    for (final raw in entries) {
      final entry = Map<String, dynamic>.from(raw as Map);
      final path = cleanRemotePath('${entry['archive_path']}');
      rows[path] = {...entry, 'path': path};
      var parent = parentPath(path);
      while (parent != '/') {
        rows.putIfAbsent(
          parent,
          () => {
            'path': parent,
            'name': parent.split('/').last,
            'kind': 'folder',
            'size': 0,
          },
        );
        parent = parentPath(parent);
      }
    }
  }
  final rows = <String, Map<String, dynamic>>{};
  @override
  Future<List<Map<String, dynamic>>> list(String path) async => rows.entries
      .where((e) => parentPath(e.key) == path)
      .map((e) => e.value)
      .toList();
  @override
  Future<Map<String, dynamic>?> stat(String path) async => rows[path];
  @override
  Stream<List<int>> read(String path) {
    final row = rows[path];
    if (row == null || row['kind'] == 'folder' || row['uri'] == null)
      throw StateError('解压文件已丢失，请重新读取压缩包');
    return File('${row['uri']}').openRead();
  }

  @override
  Future<void> write(String path, Stream<List<int>> bytes, int size) async =>
      throw UnsupportedError('归档只读');
  @override
  Future<void> mkdir(String path) async => throw UnsupportedError('归档只读');
  @override
  Future<void> rename(String from, String to) async =>
      throw UnsupportedError('归档只读');
  @override
  Future<void> delete(String path, bool directory) async =>
      throw UnsupportedError('使用归档提交阶段删除');
  @override
  void close() {}
}
