import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'system_api.dart';
import 'upload_api.dart';

/// 139 personal_new control requests run on the phone. Payload PUTs use a
/// separate client so neither system cookies nor cloud account auth leak to EOS.
class Cloud139 {
  Cloud139(this.authorization, {this.apiHost = ''});
  String authorization;
  String apiHost;
  final control = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 40),
    ),
  );
  final payload = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 20),
      receiveTimeout: const Duration(minutes: 3),
      sendTimeout: const Duration(minutes: 10),
    ),
  );
  static Future<Cloud139> restore({String? expectedAccount}) => credentialLock(
    () async {
      final raw = await storedMap('transfer_cloud');
      if ('${raw['authorization'] ?? ''}'.isEmpty) throw StateError('请先登录移动云盘');
      final client = Cloud139(
        '${raw['authorization']}',
        apiHost: '${raw['apiHost'] ?? ''}',
      );
      try {
        if (expectedAccount != null && client.account != expectedAccount) {
          throw StateError('请登录此任务所属的移动云盘账号');
        }
        if (await client.refreshAuthorization()) {
          raw['authorization'] = client.authorization;
          // Save rotated credentials before any further network request.
          await TransferApi.storage.write(
            key: 'transfer_cloud',
            value: jsonEncode(raw),
          );
        }
        await client.initialize();
        raw['apiHost'] = client.apiHost;
        raw['account'] = client.account;
        await TransferApi.storage.write(
          key: 'transfer_cloud',
          value: jsonEncode(raw),
        );
        return client;
      } catch (_) {
        client.close();
        rethrow;
      }
    },
  );

  String get account => accountFromAuthorization(authorization);
  static String accountFromAuthorization(String authorization) {
    final raw = authorization.trim().replaceFirst(
      RegExp(r'^Basic\s+', caseSensitive: false),
      '',
    );
    final parts = utf8.decode(base64Decode(raw)).split(':');
    if (parts.length < 3 || parts[1].trim().isEmpty)
      throw StateError('移动云盘授权格式无效');
    return parts[1].trim();
  }

  Future<bool> refreshAuthorization() async {
    final pieces = utf8.decode(base64Decode(authorization)).split(':');
    if (pieces.length < 3) throw StateError('移动云盘授权无效');
    final token = pieces.sublist(2).join(':');
    final fields = token.split('|');
    final expiry = fields.length >= 4 ? int.tryParse(fields[3]) : null;
    if (expiry == null ||
        expiry - DateTime.now().millisecondsSinceEpoch >
            const Duration(days: 15).inMilliseconds)
      return false;
    if (expiry <= DateTime.now().millisecondsSinceEpoch)
      throw StateError('移动云盘授权已过期，请重新登录');
    String xml(String value) => value
        .replaceAll('&', '&amp;')
        .replaceAll('<', '&lt;')
        .replaceAll('>', '&gt;');
    final response = await control.post<String>(
      'https://aas.caiyun.feixin.10086.cn/tellin/authTokenRefresh.do',
      data:
          '<root><token>${xml(token)}</token><account>${xml(account)}</account><clienttype>656</clienttype></root>',
      options: Options(
        contentType: 'application/xml',
        responseType: ResponseType.plain,
        followRedirects: false,
      ),
    );
    final content = response.data ?? '';
    final code = RegExp(
      r'<return>(.*?)</return>',
      dotAll: true,
    ).firstMatch(content)?.group(1);
    final next = RegExp(
      r'<token>(.*?)</token>',
      dotAll: true,
    ).firstMatch(content)?.group(1);
    if (code != '0' || next == null || next.isEmpty)
      throw StateError('移动云盘授权续期失败，请重新登录');
    authorization = base64Encode(utf8.encode('${pieces[0]}:$account:$next'));
    return true;
  }

  static String signature(String body, String time, String random) {
    final chars = Uri.encodeComponent(body).split('')..sort();
    final sorted = base64Encode(utf8.encode(chars.join()));
    String hash(String s) => md5.convert(utf8.encode(s)).toString();
    return hash(hash(sorted) + hash('$time:$random')).toUpperCase();
  }

  static String timestamp() {
    final t = DateTime.now().toUtc().add(const Duration(hours: 8));
    String n(int x) => '$x'.padLeft(2, '0');
    return '${t.year}-${n(t.month)}-${n(t.day)} ${n(t.hour)}:${n(t.minute)}:${n(t.second)}';
  }

  static bool providerHost(Uri u) =>
      u.scheme == 'https' &&
      (u.host == 'yun.139.com' ||
          u.host.endsWith('.yun.139.com') ||
          u.host.endsWith('.10086.cn'));
  Future<Map<String, dynamic>> _post(
    String url,
    Map<String, dynamic> data,
  ) async {
    if (!providerHost(Uri.parse(url))) throw StateError('移动云盘返回了无效服务地址');
    final body = jsonEncode(data),
        ts = timestamp(),
        random = taskId().substring(0, 16);
    final response = await control.post(
      url,
      data: body,
      options: Options(
        followRedirects: false,
        headers: {
          'Content-Type': 'application/json',
          'Authorization': 'Basic $authorization',
          'Caller': 'web',
          'Cms-Device': 'default',
          'Mcloud-Channel': '1000101',
          'Mcloud-Client': '10701',
          'Mcloud-Route': '001',
          'Mcloud-Sign': '$ts,$random,${signature(body, ts, random)}',
          'Mcloud-Version': '7.14.0',
          'Origin': 'https://yun.139.com',
          'Referer': 'https://yun.139.com/w/',
          'x-DeviceInfo': '||9|7.14.0|chrome|120.0.0.0|||windows 10||zh-CN|||',
          'x-huawei-channelSrc': '10000034',
          'x-inner-ntwk': '2',
          'x-m4c-caller': 'PC',
          'x-m4c-src': '10002',
          'x-SvcType': '1',
          'X-Yun-Api-Version': 'v1',
          'X-Yun-App-Channel': '10000034',
          'X-Yun-Channel-Source': '10000034',
          'X-Yun-Client-Info':
              '||13|7.14.0|chrome|120.0.0.0|||windows 10||zh-CN|||dW5kZWZpbmVk||',
          'X-Yun-Module-Type': '100',
          'X-Yun-Svc-Type': '1',
          'Inner-Hcy-Router-Https': '1',
        },
      ),
    );
    final raw = response.data is String
        ? jsonDecode(response.data as String)
        : response.data;
    final result = Map<String, dynamic>.from(raw as Map);
    if (result['success'] != true)
      throw StateError('移动云盘：${result['message'] ?? '请求未成功，请稍后重试'}');
    return Map<String, dynamic>.from(result['data'] as Map? ?? {});
  }

  Future<void> initialize() async {
    if (apiHost.isNotEmpty) return;
    final data = await _post(
      'https://user-njs.yun.139.com/user/route/qryRoutePolicy',
      {
        'userInfo': {'userType': 1, 'accountType': 1, 'accountName': account},
        'modAddrType': 1,
      },
    );
    for (final item in data['routePolicyList'] as List? ?? []) {
      if (item['modName'] == 'personal')
        apiHost = '${item['httpsUrl']}'.replaceFirst(RegExp(r'/+$'), '');
    }
    if (apiHost.isEmpty) throw StateError('没有取得移动云盘个人盘服务地址');
    if (!providerHost(Uri.parse(apiHost))) throw StateError('个人盘服务地址无效');
  }

  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> body,
  ) async {
    await initialize();
    return _post('$apiHost$path', body);
  }

  Future<List<Map<String, dynamic>>> list(String parent) async {
    final result = <Map<String, dynamic>>[];
    String cursor = '';
    final seen = <String>{};
    do {
      final response = await post('/file/list', {
        'parentFileId': parent,
        'orderBy': 'updated_at',
        'orderDirection': 'DESC',
        'pageInfo': {'pageCursor': cursor, 'pageSize': 100},
      });
      result.addAll(
        (response['items'] as List? ?? []).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
      cursor = '${response['nextPageCursor'] ?? ''}';
      if (cursor.isNotEmpty && !seen.add(cursor))
        throw StateError('网盘返回了重复分页游标');
    } while (cursor.isNotEmpty);
    return result;
  }

  Future<Map<String, dynamic>?> child(String parent, String name) async {
    for (final item in await list(parent)) {
      if (item['name'] == name) return item;
    }
    return null;
  }

  Future<String> directory(
    String parent,
    String path, {
    bool create = false,
  }) async {
    var current = parent;
    for (final name in path.split('/').where((e) => e.isNotEmpty)) {
      if (name == '.' || name == '..') throw StateError('目录无效');
      var item = await child(current, name);
      if (item == null && create)
        item = await post('/file/create', {
          'parentFileId': current,
          'name': name,
          'type': 'folder',
          'description': '',
          'fileRenameMode': 'force_rename',
        });
      if (item == null ||
          (item['type'] != null && item['type'] != 'folder') ||
          (item['name'] != null && item['name'] != name))
        throw StateError('网盘目录不可用：$name');
      current = '${item['fileId']}';
      if (current == 'null') throw StateError('网盘没有返回目录 ID');
    }
    return current;
  }

  Future<String> downloadUrl(String id) async {
    final data = await post('/file/getDownloadUrl', {'fileId': id});
    final url =
        data['cdnSwitch'] == true && '${data['cdnUrl'] ?? ''}'.isNotEmpty
        ? '${data['cdnUrl']}'
        : '${data['url']}';
    if (Uri.tryParse(url)?.scheme != 'https') throw StateError('网盘没有返回安全直链');
    return url;
  }

  Future<void> trash(String id) async {
    await post('/recyclebin/batchTrash', {
      'fileIds': [id],
    });
  }

  /// A successful batchMove response can precede provider visibility.
  /// Never remove the staging folder until this exact object is at its target.
  Future<void> confirmMove(
    String parent,
    String name,
    String id,
    int size, {
    UploadCancellationToken? token,
    Future<void> Function(Duration)? wait,
    int attempts = 6,
  }) async {
    final delay = wait ?? Future<void>.delayed;
    for (var attempt = 0; attempt < attempts; attempt++) {
      if (token?.isCancelled == true) throw const UploadPaused();
      final item = await child(parent, name);
      final actualSize = int.tryParse('${item?['size']}');
      if (item != null && '${item['fileId']}' == id && actualSize == size)
        return;
      if (item != null && '${item['fileId']}' != id) {
        throw StateError('目标文件已被其他文件占用，已保留上传暂存文件');
      }
      if (attempt + 1 < attempts)
        await delay(Duration(seconds: min(16, 1 << attempt)));
    }
    throw StateError('文件已上传，等待云盘完成移动；请重试登记');
  }

  Future<void> move(String id, String parent) async {
    await post('/file/batchMove', {
      'fileIds': [id],
      'toParentFileId': parent,
    });
  }

  Future<Map<String, dynamic>> upload(
    File file,
    String parent,
    String name,
    String sha,
    Map<String, dynamic> session, {
    required UploadCancellationToken token,
    required Future<void> Function() checkpoint,
    required void Function(int, int) progress,
    void Function(int)? onPayloadBytes,
  }) async {
    final size = await file.length();
    final partSize = size > 30 * 1024 * 1024 * 1024
        ? 512 * 1024 * 1024
        : 100 * 1024 * 1024;
    final count = (size + partSize - 1) ~/ partSize;
    Map<String, dynamic> part(int i) => {
      'partNumber': i + 1,
      'partSize': min(partSize, size - i * partSize),
      'parallelHashCtx': {'partOffset': i * partSize},
    };
    if (session['fileId'] == null) {
      final data = await post('/file/create', {
        'contentHash': sha,
        'contentHashAlgorithm': 'SHA256',
        'contentType': 'application/octet-stream',
        'parallelUpload': false,
        'partInfos': [for (var i = 0; i < min(100, count); i++) part(i)],
        'size': size,
        'parentFileId': parent,
        'name': name,
        'type': 'file',
        'fileRenameMode': 'auto_rename',
      });
      if (data['fileName'] != null && data['fileName'] != name)
        throw StateError('网盘发生同名冲突，请重新选择目标');
      session.addAll({
        'fileId': data['fileId'],
        'uploadId': data['uploadId'],
        'parts': <int>[],
        'rapid': data['rapidUpload'] == true || data['exist'] == true,
        'complete':
            data['exist'] == true ||
            (data['rapidUpload'] == true && data['partInfos'] == null),
      });
      if (session['fileId'] == null) throw StateError('网盘没有返回文件 ID');
      await checkpoint();
    }
    final completed = (session['parts'] as List? ?? [])
        .map((e) => (e as num).toInt())
        .toSet();
    if (session['complete'] != true) {
      for (var batch = 0; batch < count; batch += 100) {
        final pending = [
          for (var i = batch; i < min(count, batch + 100); i++)
            if (!completed.contains(i + 1)) part(i),
        ];
        if (pending.isEmpty) continue;
        final urls = await post('/file/getUploadUrl', {
          'fileId': session['fileId'],
          'uploadId': session['uploadId'],
          'partInfos': pending,
          'commonAccountInfo': {'account': account, 'accountType': 1},
        });
        final links = <int, String>{
          for (final p in urls['partInfos'] as List? ?? [])
            (p['partNumber'] as num).toInt(): '${p['uploadUrl']}',
        };
        for (final p in pending) {
          final number = p['partNumber'] as int,
              length = p['partSize'] as int,
              offset = (number - 1) * partSize;
          if (token.isCancelled) throw const UploadPaused();
          var url = links[number];
          if (url == null || Uri.tryParse(url)?.scheme != 'https')
            throw StateError('缺少安全的分片上传地址');
          for (var attempt = 0; ; attempt++) {
            final cancel = CancelToken();
            token.onCancel(() => cancel.cancel());
            try {
              await payload.put(
                url!,
                data: file.openRead(offset, offset + length),
                cancelToken: cancel,
                options: Options(
                  followRedirects: false,
                  headers: {
                    'Content-Type': 'application/octet-stream',
                    'Content-Length': length,
                    'Origin': 'https://yun.139.com',
                    'Referer': 'https://yun.139.com/',
                  },
                ),
                onSendProgress: (n, _) => progress(
                  completed.fold<int>(
                        0,
                        (sum, i) =>
                            sum + min(partSize, size - (i - 1) * partSize),
                      ) +
                      n,
                  size,
                ),
              );
              break;
            } on DioException catch (error) {
              if (token.isCancelled) throw const UploadPaused();
              if (attempt >= 3 ||
                  (error.response?.statusCode != null &&
                      !{
                        401,
                        403,
                        408,
                        429,
                        500,
                        502,
                        503,
                        504,
                      }.contains(error.response?.statusCode)))
                rethrow;
              await Future<void>.delayed(Duration(seconds: 1 << attempt));
              final fresh = await post('/file/getUploadUrl', {
                'fileId': session['fileId'],
                'uploadId': session['uploadId'],
                'partInfos': [p],
                'commonAccountInfo': {'account': account, 'accountType': 1},
              });
              final raw = (fresh['partInfos'] as List).first;
              url = '${raw['uploadUrl']}';
              if (Uri.tryParse(url)?.scheme != 'https')
                throw StateError('分片刷新地址无效');
            }
          }
          onPayloadBytes?.call(length);
          completed.add(number);
          session['parts'] = completed.toList();
          await checkpoint();
        }
      }
      if (token.isCancelled) throw const UploadPaused();
      await post('/file/complete', {
        'contentHash': sha,
        'contentHashAlgorithm': 'SHA256',
        'fileId': session['fileId'],
        'uploadId': session['uploadId'],
      });
      session['complete'] = true;
      await checkpoint();
    }
    progress(size, size);
    return session;
  }

  void close() {
    control.close(force: true);
    payload.close(force: true);
  }
}
