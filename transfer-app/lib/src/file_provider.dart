import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:xml/xml.dart';
import 'media_types.dart';
import 'system_api.dart';
import 'saf_documents.dart';

String cleanRemotePath(String path) {
  final parts = path
      .replaceAll('\\', '/')
      .split('/')
      .where((p) => p.isNotEmpty && p != '.')
      .toList();
  if (parts.any((p) => p == '..' || p.contains('\u0000')))
    throw const FormatException('路径不能包含上级跳转或空字符');
  return '/${parts.join('/')}';
}

String childPath(String parent, String name) {
  if (name.isEmpty ||
      name == '.' ||
      name == '..' ||
      name.contains(RegExp(r'[/\\\x00]')))
    throw const FormatException('无效文件名');
  return cleanRemotePath('$parent/$name');
}

String parentPath(String path) {
  final parts = cleanRemotePath(path).split('/')..removeLast();
  return parts.join('/').isEmpty ? '/' : parts.join('/');
}

String fileKind(String name) {
  if (imageExtensions.contains(name.split('.').last.toLowerCase()))
    return 'image';
  if ({
    'mp4',
    'mkv',
    'mov',
    'avi',
    'webm',
    'm4v',
    'ts',
    'mpeg',
    'mpg',
    '3gp',
    'wmv',
    'flv',
    'mts',
    'm2ts',
  }.contains(name.split('.').last.toLowerCase()))
    return 'video';
  if ({'zip', '7z', 'rar'}.contains(name.split('.').last.toLowerCase()))
    return 'archive';
  return 'file';
}

int fileModified(Map<String, dynamic> row) {
  final value = row['modified'] ?? row['updated_at'];
  if (value is num) return value.toInt();
  return int.tryParse('$value') ??
      DateTime.tryParse('$value')?.millisecondsSinceEpoch ??
      0;
}

class FileConnection {
  FileConnection(this.data);
  final Map<String, dynamic> data;
  String get id => '${data['id']}';
  String get type => '${data['type']}';
  String get name => '${data['name']}';
  Uri get url => Uri.parse('${data['url']}');
  String get identity => sha256
      .convert(
        utf8.encode(
          jsonEncode([
            type,
            url.toString(),
            data['username'] ?? '',
            data['domain'] ?? '',
          ]),
        ),
      )
      .toString();
  String get initialPath => type == 'webdav'
      ? '/'
      : type == 'smb'
      ? cleanRemotePath('/${url.pathSegments.skip(1).join('/')}')
      : cleanRemotePath(url.path);
  static Future<List<FileConnection>> all() async {
    final raw = await TransferApi.storage.read(key: 'file_connections_v1');
    return raw == null
        ? []
        : (jsonDecode(raw) as List)
              .map((v) => FileConnection(Map<String, dynamic>.from(v as Map)))
              .toList();
  }

  Future<Map<String, dynamic>> credentials() async => Map<String, dynamic>.from(
    jsonDecode(
          await TransferApi.storage.read(key: 'file_credentials:$id') ?? '{}',
        )
        as Map,
  );
  Future<void> save(Map<String, dynamic> secrets) async {
    final list = await all();
    list.removeWhere((c) => c.id == id);
    list.add(this);
    await TransferApi.storage.write(
      key: 'file_credentials:$id',
      value: jsonEncode(secrets),
    );
    await TransferApi.storage.write(
      key: 'file_connections_v1',
      value: jsonEncode(list.map((c) => c.data).toList()),
    );
  }
}

class HostKeyRequired implements Exception {
  HostKeyRequired(this.fingerprint, this.changed);
  final String fingerprint;
  final bool changed;
  @override
  String toString() => changed ? '服务器主机指纹已改变，请在连接设置中核对' : '请在连接设置中确认服务器主机指纹';
}

abstract class FileProvider {
  Future<List<Map<String, dynamic>>> list(String path);
  Future<Map<String, dynamic>?> stat(String path);
  Stream<List<int>> read(String path);
  Future<void> write(String path, Stream<List<int>> bytes, int size);
  Future<void> mkdir(String path);
  Future<void> rename(String from, String to);
  Future<void> delete(String path, bool directory);
  void close();
  static Future<FileProvider> connect(String id, {String? identity}) async {
    final connection = (await FileConnection.all())
        .where((c) => c.id == id)
        .firstOrNull;
    if (connection == null) throw StateError('连接已删除，请重新选择位置');
    if (identity != null && identity != connection.identity)
      throw StateError('连接地址或账号已改变，请重新选择位置并创建任务；来源已保留');
    final secrets = await connection.credentials();
    return switch (connection.type) {
      'webdav' => WebDavProvider(connection, secrets),
      'sftp' => await SftpProvider.connect(connection, secrets),
      'smb' => SmbProvider(connection, secrets),
      _ => throw StateError('未知连接类型'),
    };
  }
}

Future<FileProvider> providerForLocation(Map<String, dynamic> location) async {
  if (location['connection_id'] != null)
    return FileProvider.connect(
      '${location['connection_id']}',
      identity: location['connection_identity'] as String?,
    );
  if (location['local'] == true) return LocalDocumentProvider();
  final api = TransferApi();
  await api.restore();
  if (location['server'] != null && location['server'] != api.root)
    throw StateError('请连接任务所属系统媒体库后继续');
  return LibraryFileProvider(api, location);
}

String libraryReference(
  Map<String, dynamic> row,
  Map<String, dynamic> location,
) {
  final cid =
      '${row['collection_id'] ?? (row['kind'] == 'collection' ? row['id'] : location['collection_id']) ?? '_'}';
  if ({'collection', 'group', 'folder'}.contains(row['kind'])) {
    final parent = row['kind'] == 'collection'
        ? ''
        : '${row['parent_id'] ?? row['item_id'] ?? row['id']}';
    return 'library://$cid/$parent';
  }
  return 'library-media://$cid/${row['video_id'] ?? row['id']}';
}

class LibraryFileProvider implements FileProvider {
  LibraryFileProvider(this.api, this.location);
  final TransferApi api;
  final Map<String, dynamic> location;
  final dio = Dio();
  final cancel = CancelToken();
  @override
  Future<List<Map<String, dynamic>>> list(String path) async {
    final uri = Uri.parse(path);
    final cid = uri.host;
    final parent = uri.pathSegments.where((s) => s.isNotEmpty).firstOrNull;
    final result = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final query = Uri(
        queryParameters: {
          'source_id': '${location['source_id'] ?? ''}',
          'media_type': 'all',
          'collection_id': cid,
          'parent_id': ?parent,
          'offset': '$offset',
          'limit': '100',
        },
      ).query;
      final page = await api.map('direct-transfers/catalog/directory?$query');
      for (final raw in page['items'] as List) {
        final row = Map<String, dynamic>.from(raw as Map);
        result.add({
          ...row,
          'path': libraryReference(row, {'collection_id': cid}),
          if ({'group', 'collection'}.contains(row['kind'])) 'kind': 'folder',
        });
      }
      if (page['more'] != true) break;
      offset = (page['next_offset'] as num).toInt();
    }
    return result;
  }

  @override
  Future<Map<String, dynamic>?> stat(String path) async {
    final uri = Uri.parse(path);
    if (uri.scheme == 'library') {
      final value = await api.map('collections/${uri.host}?summary_only=true');
      return {
        ...value,
        'kind': 'folder',
        'size': 0,
        'modified': value['updated_at'],
      };
    }
    final value = await api.map('media/${uri.pathSegments.last}');
    return {
      ...value,
      'kind': value['media_type'] == 'image' ? 'image' : 'video',
      'size': value['size_bytes'],
      'modified': value['updated_at'],
      'validator': '${value['size_bytes']}:${value['updated_at']}',
    };
  }

  @override
  Stream<List<int>> read(String path) async* {
    final id = Uri.parse(path).pathSegments.last;
    final result = await dio.get<ResponseBody>(
      '${api.root}/api/v1/media/$id/download',
      cancelToken: cancel,
      options: Options(responseType: ResponseType.stream, headers: api.headers),
    );
    yield* result.data!.stream;
  }

  @override
  Future<void> delete(String path, bool directory) async {
    final uri = Uri.parse(path);
    if (uri.host == '_') throw StateError('未归属媒体没有可移出的合集引用');
    final id = uri.pathSegments.where((p) => p.isNotEmpty).firstOrNull;
    await api.map(
      directory
          ? (id == null
                ? 'collections/${uri.host}'
                : 'collections/${uri.host}/groups/$id')
          : 'collections/${uri.host}/videos/$id',
      method: 'DELETE',
    );
  }

  @override
  Future<void> write(String path, Stream<List<int>> bytes, int size) =>
      throw UnsupportedError('请使用导入媒体库');
  @override
  Future<void> mkdir(String path) => throw UnsupportedError('请使用合集分组管理');
  @override
  Future<void> rename(String from, String to) =>
      throw UnsupportedError('请使用媒体库重命名操作');
  @override
  void close() {
    cancel.cancel();
    dio.close(force: true);
  }
}

class LocalDocumentProvider implements FileProvider {
  static const channel = MethodChannel('imagefind/saf');
  final active = <String>{};
  @override
  Future<List<Map<String, dynamic>>> list(String path) async =>
      (await channel.invokeListMethod<dynamic>('browseDirectory', {
                'uri': path,
              }) ??
              [])
          .map((r) => Map<String, dynamic>.from(r as Map))
          .toList();
  @override
  Future<Map<String, dynamic>?> stat(String path) =>
      channel.invokeMapMethod<String, dynamic>('documentStat', {'uri': path});
  Future<String> create(String parent, String name, bool folder) async =>
      (await channel.invokeMethod<String>('documentCreate', {
        'uri': parent,
        'name': name,
        'folder': folder,
      }))!;
  Future<String> renameDocument(String path, String name) async =>
      (await channel.invokeMethod<String>('documentRename', {
        'uri': path,
        'name': name,
      }))!;
  @override
  Stream<List<int>> read(String path) async* {
    final key = 'read_${taskId()}';
    active.add(key);
    String? staged;
    try {
      staged = await PlatformDocumentStager().stage(
        key: key,
        uri: path,
        filename: 'payload',
      );
      yield* File(staged).openRead();
    } finally {
      active.remove(key);
      if (staged != null) {
        final f = File(staged);
        if (await f.exists()) await f.delete();
      }
    }
  }

  @override
  Future<void> write(String path, Stream<List<int>> bytes, int size) async {
    final key = taskId();
    active.add(key);
    final directory = await Directory(
      '${(await getTemporaryDirectory()).path}/write_$key',
    ).create();
    final file = File('${directory.path}/payload');
    try {
      final sink = file.openWrite();
      try {
        await sink.addStream(bytes);
      } finally {
        await sink.close();
      }
      await channel.invokeMethod('documentWrite', {
        'uri': path,
        'source': file.path,
        'key': key,
      });
    } finally {
      active.remove(key);
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  }

  @override
  Future<void> mkdir(String path) => throw UnsupportedError('本机目录需使用授权的父目录创建');
  @override
  Future<void> rename(String from, String to) async {
    await renameDocument(from, to);
  }

  @override
  Future<void> delete(String path, bool directory) =>
      channel.invokeMethod<void>('documentDelete', {'uri': path});
  @override
  void close() {
    for (final key in active) {
      unawaited(channel.invokeMethod('cancelStage', {'key': key}));
    }
  }
}

String entryPath(Map<String, dynamic> row) =>
    '${row['path'] ?? row['uri'] ?? row['id']}';

Future<Map<String, dynamic>?> childNamed(
  FileProvider provider,
  String parent,
  String name,
) async =>
    (await provider.list(parent)).where((e) => e['name'] == name).firstOrNull;

Future<String> createFileTarget(
  FileProvider provider,
  String parent,
  String name,
  bool folder,
) async {
  if (provider is LocalDocumentProvider)
    return provider.create(parent, name, folder);
  final path = childPath(parent, name);
  if (folder) await provider.mkdir(path);
  return path;
}

Future<String> commitFileTarget(
  FileProvider provider,
  String temporary,
  String parent,
  String name,
) async {
  if (provider is LocalDocumentProvider)
    return provider.renameDocument(temporary, name);
  final path = childPath(parent, name);
  await provider.rename(temporary, path);
  return path;
}

Map<String, dynamic> remoteEntry(
  String path,
  String name,
  bool folder,
  int size,
  int modified, {
  String? validator,
}) => {
  'id': path,
  'path': path,
  'name': name,
  'kind': folder ? 'folder' : fileKind(name),
  'size': size,
  'modified': modified,
  'validator': validator ?? '$size:$modified',
};

class WebDavProvider implements FileProvider {
  WebDavProvider(this.connection, Map<String, dynamic> secrets)
    : dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(minutes: 2),
          followRedirects: false,
          headers: {
            if ('${connection.data['username'] ?? ''}'.isNotEmpty)
              'Authorization':
                  'Basic ${base64Encode(utf8.encode('${connection.data['username']}:${secrets['password'] ?? ''}'))}',
          },
        ),
      );
  final FileConnection connection;
  final Dio dio;
  final cancel = CancelToken();
  Uri uri(String path) => connection.url.replace(
    path:
        '${connection.url.path.replaceFirst(RegExp(r'/$'), '')}${cleanRemotePath(path)}',
  );
  Future<Response<dynamic>> request(
    String method,
    String path, {
    Map<String, dynamic>? headers,
    Object? data,
    ResponseType? responseType,
  }) => dio.requestUri(
    uri(path),
    data: data,
    cancelToken: cancel,
    options: Options(
      method: method,
      headers: headers,
      responseType: responseType,
    ),
  );
  @override
  Future<List<Map<String, dynamic>>> list(String path) async {
    final result = await request(
      'PROPFIND',
      path,
      headers: {'Depth': '1', 'Content-Type': 'application/xml'},
      data:
          '<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:allprop/></d:propfind>',
    );
    final doc = XmlDocument.parse('${result.data}');
    final rows = <Map<String, dynamic>>[];
    final root = connection.url.path.replaceFirst(RegExp(r'/$'), '');
    for (final item in doc.descendants.whereType<XmlElement>().where(
      (e) => e.name.local == 'response',
    )) {
      String text(String name) =>
          item.descendants
              .whereType<XmlElement>()
              .where((e) => e.name.local == name)
              .firstOrNull
              ?.innerText ??
          '';
      final href = connection.url.resolve(text('href'));
      if (href.origin != connection.url.origin ||
          !href.path.startsWith('$root/'))
        continue;
      final relative = cleanRemotePath(
        Uri.decodeComponent(href.path.substring(root.length)),
      );
      if (relative == cleanRemotePath(path) ||
          parentPath(relative) != cleanRemotePath(path))
        continue;
      final folder = item.descendants.whereType<XmlElement>().any(
        (e) => e.name.local == 'collection',
      );
      final modified = serverDate(text('getlastmodified'));
      rows.add(
        remoteEntry(
          relative,
          relative.split('/').last,
          folder,
          int.tryParse(text('getcontentlength')) ?? 0,
          modified?.millisecondsSinceEpoch ?? 0,
          validator: text('getetag'),
        ),
      );
    }
    return rows;
  }

  @override
  Future<Map<String, dynamic>?> stat(String path) async {
    if (cleanRemotePath(path) == '/') return remoteEntry('/', '', true, 0, 0);
    return (await list(
      parentPath(path),
    )).where((r) => r['path'] == cleanRemotePath(path)).firstOrNull;
  }

  @override
  Stream<List<int>> read(String path) async* {
    final response = await request(
      'GET',
      path,
      responseType: ResponseType.stream,
    );
    yield* (response.data as ResponseBody).stream;
  }

  @override
  Future<void> write(String path, Stream<List<int>> bytes, int size) async {
    await request(
      'PUT',
      path,
      headers: {
        if (size >= 0) 'Content-Length': size,
        'Content-Type': 'application/octet-stream',
      },
      data: bytes,
    );
  }

  @override
  Future<void> mkdir(String path) async {
    await request('MKCOL', path);
  }

  @override
  Future<void> rename(String from, String to) async {
    await request(
      'MOVE',
      from,
      headers: {'Destination': uri(to).toString(), 'Overwrite': 'F'},
    );
  }

  @override
  Future<void> delete(String path, bool directory) async {
    await request('DELETE', path);
  }

  @override
  void close() {
    cancel.cancel();
    dio.close(force: true);
  }
}

DateTime? serverDate(String value) {
  try {
    return HttpDate.parse(value);
  } catch (_) {
    return null;
  }
}

class SftpProvider implements FileProvider {
  SftpProvider(this.client, this.sftp);
  final SSHClient client;
  final SftpClient sftp;
  static Future<SftpProvider> connect(
    FileConnection connection,
    Map<String, dynamic> secrets,
  ) async {
    HostKeyRequired? rejected;
    final socket = await SSHSocket.connect(
      connection.url.host,
      connection.url.hasPort ? connection.url.port : 22,
      timeout: const Duration(seconds: 20),
    );
    final privateKey = '${secrets['private_key'] ?? ''}';
    final client = SSHClient(
      socket,
      username: '${connection.data['username'] ?? ''}',
      onPasswordRequest: () => '${secrets['password'] ?? ''}',
      identities: privateKey.isEmpty
          ? null
          : SSHKeyPair.fromPem(privateKey, '${secrets['passphrase'] ?? ''}'),
      onVerifyHostKey: (type, bytes) {
        final fingerprint =
            'SHA256:${base64Encode(sha256.convert(bytes).bytes).replaceAll('=', '')}';
        if (secrets['host_key'] != fingerprint) {
          rejected = HostKeyRequired(fingerprint, secrets['host_key'] != null);
          return false;
        }
        return true;
      },
    );
    try {
      await client.authenticated;
      return SftpProvider(client, await client.sftp());
    } catch (e) {
      client.close();
      throw rejected ?? e;
    }
  }

  @override
  Future<List<Map<String, dynamic>>> list(String path) async => [
    for (final entry in await sftp.listdir(cleanRemotePath(path)))
      if (entry.filename != '.' &&
          entry.filename != '..' &&
          (entry.attr.isDirectory || entry.attr.isFile))
        remoteEntry(
          childPath(path, entry.filename),
          entry.filename,
          entry.attr.isDirectory,
          entry.attr.size ?? 0,
          (entry.attr.modifyTime ?? 0) * 1000,
        ),
  ];
  @override
  Future<Map<String, dynamic>?> stat(String path) async {
    try {
      final attr = await sftp.stat(cleanRemotePath(path), followLink: false);
      if (!attr.isFile && !attr.isDirectory) throw StateError('不处理符号链接或特殊文件');
      return remoteEntry(
        cleanRemotePath(path),
        path.split('/').last,
        attr.isDirectory,
        attr.size ?? 0,
        (attr.modifyTime ?? 0) * 1000,
      );
    } on SftpStatusError catch (e) {
      if (e.code == 2) return null;
      rethrow;
    }
  }

  @override
  Stream<List<int>> read(String path) async* {
    final file = await sftp.open(cleanRemotePath(path));
    try {
      yield* file.read();
    } finally {
      await file.close();
    }
  }

  @override
  Future<void> write(String path, Stream<List<int>> bytes, int size) async {
    final file = await sftp.open(
      cleanRemotePath(path),
      mode:
          SftpFileOpenMode.create |
          SftpFileOpenMode.write |
          SftpFileOpenMode.truncate,
    );
    try {
      await file.write(bytes.map((b) => Uint8List.fromList(b)));
    } finally {
      await file.close();
    }
  }

  @override
  Future<void> mkdir(String path) => sftp.mkdir(cleanRemotePath(path));
  @override
  Future<void> rename(String from, String to) =>
      sftp.rename(cleanRemotePath(from), cleanRemotePath(to));
  @override
  Future<void> delete(String path, bool directory) => directory
      ? sftp.rmdir(cleanRemotePath(path))
      : sftp.remove(cleanRemotePath(path));
  @override
  void close() {
    client.close();
  }
}

class SmbProvider implements FileProvider {
  SmbProvider(this.connection, this.secrets);
  final FileConnection connection;
  final Map<String, dynamic> secrets;
  static const channel = MethodChannel('imagefind/saf');
  final active = <String>{};
  bool closed = false;
  Future<Map<String, dynamic>> operation(
    String operation,
    String path, {
    String? destination,
    String? local,
  }) async {
    if (closed) throw StateError('连接已关闭');
    final key = taskId();
    active.add(key);
    try {
      final raw = await channel.invokeMethod<String>('smb', {
        'host':
            '${connection.url.host}${connection.url.hasPort ? ':${connection.url.port}' : ''}',
        'share': connection.url.pathSegments.first,
        'username': connection.data['username'] ?? '',
        'domain': connection.data['domain'] ?? '',
        'password': secrets['password'] ?? '',
        'encrypt': connection.data['encrypt'] == true,
        'path': cleanRemotePath(path).substring(1),
        'destination': destination == null
            ? ''
            : operation == 'range'
            ? destination
            : cleanRemotePath(destination).substring(1),
        'operation': operation,
        'local': local ?? '',
        'key': key,
      });
      final value = Map<String, dynamic>.from(jsonDecode(raw!) as Map);
      if (value['error'] != null)
        throw FileSystemException(
          'SMB ${value['error']}',
          path,
          OSError('', (value['code'] as num?)?.toInt() ?? -1),
        );
      return value;
    } finally {
      active.remove(key);
    }
  }

  @override
  Future<List<Map<String, dynamic>>> list(String path) async => [
    for (final row in (await operation('list', path))['items'] as List)
      if (row['kind'] != 'special')
        remoteEntry(
          childPath(path, '${row['name']}'),
          '${row['name']}',
          row['kind'] == 'folder',
          (row['size'] as num).toInt(),
          (row['modified'] as num).toInt() * 1000,
        ),
  ];
  @override
  Future<Map<String, dynamic>?> stat(String path) async {
    try {
      final r = await operation('stat', path);
      if (r['kind'] == 'special') throw StateError('不处理特殊文件');
      return remoteEntry(
        cleanRemotePath(path),
        path.split('/').last,
        r['kind'] == 'folder',
        (r['size'] as num).toInt(),
        (r['modified'] as num).toInt() * 1000,
      );
    } on FileSystemException catch (e) {
      if (e.osError?.errorCode == -2) return null;
      rethrow;
    }
  }

  @override
  Stream<List<int>> read(String path) async* {
    final directory = await Directory(
      '${(await getTemporaryDirectory()).path}/smb_${taskId()}',
    ).create();
    final file = File('${directory.path}/payload');
    try {
      await operation('read', path, local: file.path);
      yield* file.openRead();
    } finally {
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  }

  @override
  Future<void> write(String path, Stream<List<int>> bytes, int size) async {
    final directory = await Directory(
      '${(await getTemporaryDirectory()).path}/smb_${taskId()}',
    ).create();
    final file = File('${directory.path}/payload');
    try {
      final sink = file.openWrite();
      try {
        await sink.addStream(bytes);
      } finally {
        await sink.close();
      }
      await operation('write', path, local: file.path);
    } finally {
      if (await directory.exists()) await directory.delete(recursive: true);
    }
  }

  @override
  Future<void> mkdir(String path) async {
    await operation('mkdir', path);
  }

  @override
  Future<void> rename(String from, String to) async {
    await operation('rename', from, destination: to);
  }

  @override
  Future<void> delete(String path, bool directory) async {
    await operation('delete', path);
  }

  @override
  void close() {
    closed = true;
    for (final key in active) {
      unawaited(channel.invokeMethod('smbCancel', {'key': key}));
    }
  }
}
