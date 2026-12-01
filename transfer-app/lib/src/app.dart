import 'file_connections_screen.dart';
import 'media_types.dart';
import 'worker.dart' show clearableTransferHistory, resumeBlockLabels;
import 'dual_pane.dart';
import 'task_order.dart';
import 'transfer_awake.dart';
import 'shared_video_inbox.dart';
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'cloud139.dart';
import 'directory_binding.dart';
import 'saf_documents.dart';
import 'system_api.dart';
import 'theme.dart';
import 'transfer_progress.dart';

// Operate: native directory rows, ImageFind blue, three stable destinations.
// The current folder owns upload; task rows distinguish transfer from parsing.
class TransferApp extends StatelessWidget {
  const TransferApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'ImageFind 传输',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(Brightness.light, TargetPlatform.android),
    darkTheme: buildTheme(Brightness.dark, TargetPlatform.android),
    home: const TransferHome(),
  );
}

String bytes(num size) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var value = size.toDouble(), unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit++;
  }
  return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
}

const statusLabels = {
  'enumerating': '读取所选目录',
  'partial_failed': '部分文件失败，可重试失败项',
  'waiting_space': '等待暂存空间',
  'file_waiting': '等待媒体入库与校验',
  'committing': '提交目标文件',
  'deleting_source': '删除已校验来源',
  'archive_extracting': '解压所选内容',
  'archive_waiting': '等待包内文件上传和校验',
  'archive_rebuilding': '重建并校验压缩包',
  'queued': '等待开始',
  'copying': '复制本机文件',
  'organizing': '整理合集归属',
  'exporting': '保存到目标目录',
  'preparing': '准备本机文件',
  'hashing': '计算原视频校验值',
  'encrypting': '手机加密中',
  'uploading': '直传移动云盘',
  'registering': '已上传，等待系统登记',
  'registered': '上传已完成',
  'completed': '下载已完成',
  'deduplicated': '库内已有，已跳过',
  'waiting_duplicate': '等待相同内容的任务完成',
  'waiting_system': '等待系统调度',
  'waiting_wifi': '等待 Wi-Fi',
  'offline': '等待联网',
  'login_required': '请登录任务所属账号',
  'downloading': '下载并解密',
  'retrying': '等待自动重试',
  'paused': '已暂停',
  'cancelled': '已取消',
  'failed': '传输失败',
  'deleting': '正在清理任务',
};

class TransferHome extends StatefulWidget {
  const TransferHome({super.key});
  @override
  State<TransferHome> createState() => _TransferHomeState();
}

class _TransferHomeState extends State<TransferHome> {
  static const host = MethodChannel('imagefind/transfers');
  final api = TransferApi(), documents = PlatformDocumentStager();
  final paneKey = GlobalKey<DualPaneBrowserState>();
  final server = TextEditingController(),
      password = TextEditingController(),
      authorization = TextEditingController();
  Map<String, dynamic> binding = {};
  List<Map<String, dynamic>> libraries = [], files = [], tasks = [];
  String? collectionId, parentId;
  final directoryStack = <Map<String, dynamic>>[];
  final selectedTasks = <String>{};
  Set<String>? deletionBatch;
  bool selectingTasks = false, moreFiles = false;
  String taskFilter = 'all';
  int nextOffset = 0;
  String searchQuery = '';
  Timer? searchTimer;
  String path = '',
      selectedSource = '',
      cloudRoot = '/',
      cloudRootName = '尚未选择目录';
  int tab = 0, parallelFiles = 2;
  Map<String, dynamic> totalProgress = {};
  bool busy = false, loadingFiles = false, cellular = false;
  String? notice, fileError;
  String cloudAccount = '';
  String systemConnection = '尚未登录', cloudConnection = '尚未登录';
  bool validating = false;
  bool pendingBinding = false;
  String get librarySetupMessage => api.session.isEmpty
      ? '请先登录 ImageFind 系统'
      : libraries.isEmpty
      ? '没有兼容的直传媒体库，请在系统中配置可写的 OpenList/AList 来源'
      : '尚未绑定媒体库，请在设置中验证目标目录';
  bool get canChooseCloudDirectory =>
      api.session.isNotEmpty &&
      libraries.isNotEmpty &&
      cloudAccount.isNotEmpty &&
      libraries.any((item) => item['source_id'] == selectedSource);
  bool get canBindLibrary =>
      canChooseCloudDirectory && cloudRootName != '尚未选择目录';
  Timer? polling;
  @override
  void initState() {
    super.initState();
    host.setMethodCallHandler((call) async {
      if (!mounted) return;
      if (call.method == 'progress') {
        final snap = Map<String, dynamic>.from(call.arguments as Map);
        totalProgress = Map<String, dynamic>.from(
          snap['totalProgress'] as Map? ?? {},
        );
        parallelFiles =
            (snap['parallelFiles'] as num?)?.toInt() ?? parallelFiles;
        setState(
          () => tasks = (snap['tasks'] as List? ?? [])
              .map((e) => Map<String, dynamic>.from(e as Map))
              .toList(),
        );
        paneKey.currentState?.reconcileClipboard(tasks);
        final batch = deletionBatch;
        if (batch != null) {
          final remaining = tasks
              .where((t) => batch.contains('${t['id']}'))
              .toList();
          final failed = remaining
              .where((t) => t['status'] == 'deleting' && t['error'] != null)
              .length;
          setState(
            () => notice = remaining.isEmpty
                ? '已删除 ${batch.length} 个任务'
                : '已删除 ${batch.length - remaining.length} 个，待清理 ${remaining.length} 个${failed > 0 ? '（$failed 个等待重试）' : ''}',
          );
          if (remaining.isEmpty) deletionBatch = null;
        }
      } else if (call.method == 'openTransfers')
        setState(() => tab = 1);
    });
    unawaited(restore());
    polling = Timer.periodic(const Duration(seconds: 15), (_) {
      if (binding.isNotEmpty) unawaited(command('refresh'));
    });
  }

  @override
  void dispose() {
    polling?.cancel();
    searchTimer?.cancel();
    host.setMethodCallHandler(null);
    server.dispose();
    password.dispose();
    authorization.dispose();
    super.dispose();
  }

  Future<void> restore() async {
    // Each local record restores independently, before any network operation.
    try {
      final restored = await api.restore();
      systemConnection = restored
          ? '已恢复'
          : (await TransferApi.storage.read(key: 'transfer_system') == null
                ? '尚未登录'
                : '恢复失败，请重试');
    } catch (e) {
      systemConnection = '恢复失败，请重试';
    }
    Future<Map<String, dynamic>> read(String key) async {
      try {
        return await storedMap(key);
      } catch (e) {
        notice = '部分本地设置恢复失败，可重试';
        return {};
      }
    }

    binding = await read('transfer_binding');
    final login = await read('transfer_login');
    final draft = await read('transfer_selection');
    final cloudSaved = await read('transfer_cloud');
    cloudAccount = '${cloudSaved['account'] ?? ''}';
    authorization.text = '${cloudSaved['authorization'] ?? ''}';
    cloudConnection = authorization.text.isEmpty ? '尚未登录' : '已恢复';
    server.text = api.root.isNotEmpty ? api.root : '${login['root'] ?? ''}';
    if (login['root'] == server.text)
      password.text = '${login['password'] ?? ''}';
    pendingBinding = (await read('transfer_pending_binding')).isNotEmpty;
    final selection = draft.isNotEmpty ? draft : binding;
    selectedSource = '${selection['source_id'] ?? ''}';
    cloudRoot = '${selection['cloud_root_id'] ?? '/'}';
    cloudRootName = '${selection['cloud_root_name'] ?? '尚未选择目录'}';
    try {
      final settings = await host.invokeMapMethod<String, dynamic>('settings');
      cellular = settings?['cellular'] == true;
    } catch (e) {
      notice = '传输设置恢复失败，可重试';
    }
    try {
      final snapshot = await host.invokeMapMethod<String, dynamic>('snapshot');
      totalProgress = Map<String, dynamic>.from(
        snapshot?['totalProgress'] as Map? ?? {},
      );
      parallelFiles = (snapshot?['parallelFiles'] as num?)?.toInt() ?? 2;
      tasks = (snapshot?['tasks'] as List? ?? [])
          .map((e) => Map<String, dynamic>.from(e as Map))
          .toList();
    } catch (e) {
      notice = '任务恢复失败，可重试';
    }
    if (!mounted) return;
    // Local and network file management are available without a system login.
    setState(() {});
    await host.invokeMethod<void>('bind', {});
    await host.invokeMethod<void>('schedule');
    if (api.root.isNotEmpty) unawaited(validateConnections());
  }

  String connectionError(Object error) {
    if (error is DioException &&
        {401, 403}.contains(error.response?.statusCode))
      return '认证失效，请重新登录';
    if (error is StateError &&
        RegExp(
          '授权.*(过期|无效|续期失败)|登录已失效|请重新登录',
        ).hasMatch(error.message.toString()))
      return '认证失效，请重新登录';
    return '连接失败，点击重试';
  }

  Future<void> validateConnections() async {
    if (validating) return;
    validating = true;
    await Future.wait([
      () async {
        if (api.session.isEmpty) return;
        try {
          await loadLibraries();
          if (mounted) setState(() => systemConnection = '已连接');
        } catch (e) {
          if (mounted) setState(() => systemConnection = connectionError(e));
        }
      }(),
      () async {
        if (authorization.text.isEmpty) return;
        Cloud139? client;
        try {
          client = await cloud();
          await client.list('/');
          if (mounted)
            setState(() {
              cloudAccount = client!.account;
              cloudConnection = '已连接';
            });
        } catch (e) {
          if (mounted) setState(() => cloudConnection = connectionError(e));
        } finally {
          client?.close();
        }
      }(),
    ]);
    validating = false;
    if (mounted && binding.isNotEmpty) {
      try {
        await command('refresh');
      } catch (e) {
        if (mounted) setState(() => notice = errorMessage(e));
      }
      if (mounted) await loadFiles();
    }
  }

  Future<void> loadLibraries() async {
    final data = await api.map('direct-transfers/libraries');
    libraries = (data['items'] as List)
        .map((e) => Map<String, dynamic>.from(e as Map))
        .toList();
    if (!libraries.any((e) => e['source_id'] == selectedSource))
      selectedSource = libraries.isEmpty
          ? ''
          : libraries.first['source_id'] as String;
  }

  Future<void> command(
    String action, {
    Map<String, dynamic> extra = const {},
  }) => host.invokeMethod<void>('command', {'action': action, ...extra});
  Future<void> perform(Future<void> Function() work, {String? success}) async {
    if (busy) return;
    setState(() {
      busy = true;
      notice = null;
    });
    try {
      await work();
      if (mounted && success != null) setState(() => notice = success);
    } catch (e) {
      if (mounted) setState(() => notice = errorMessage(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<Cloud139> cloud() => Cloud139.restore();

  Future<void> saveSelection() => TransferApi.storage.write(
    key: 'transfer_selection',
    value: jsonEncode({
      'source_id': selectedSource,
      'cloud_root_id': cloudRoot,
      'cloud_root_name': cloudRootName,
    }),
  );

  Future<void> clearBinding() async {
    await command('sessionLost');
    for (final key in [
      'transfer_binding',
      'transfer_pending_binding',
      'transfer_selection',
    ]) {
      await TransferApi.storage.delete(key: key);
    }
    binding = {};
    pendingBinding = false;
    cloudRoot = '/';
    cloudRootName = '尚未选择目录';
    files = [];
    path = '';
  }

  Future<void> loginCloud(String raw) async {
    final client = Cloud139(
      raw.trim().replaceFirst(RegExp(r'^Basic\s+', caseSensitive: false), ''),
    );
    try {
      await client.initialize();
      await client.list('/');
      final previous = await storedMap('transfer_cloud');
      if (previous.isNotEmpty && previous['account'] != client.account)
        await clearBinding();
      await credentialLock(() async {
        await TransferApi.storage.write(
          key: 'transfer_cloud',
          value: jsonEncode({
            'authorization': client.authorization,
            'apiHost': client.apiHost,
            'account': client.account,
          }),
        );
      });
      cloudAccount = client.account;
      cloudConnection = '已连接';
      authorization.text = client.authorization;
      await command('refresh');
    } finally {
      client.close();
    }
  }

  Future<void> loadFiles({bool append = false}) async {
    if (binding.isEmpty || loadingFiles) return;
    setState(() {
      loadingFiles = true;
      fileError = null;
    });
    try {
      final params = <String, String>{
        'source_id': '${binding['source_id']}',
        'collection_id': ?collectionId,
        'parent_id': ?parentId,
        'q': searchQuery,
        'offset': '${append ? nextOffset : 0}',
        'media_type': 'all',
      };
      final result = await api.map(
        'direct-transfers/catalog/directory?${Uri(queryParameters: params).query}',
      );
      if (!mounted) return;
      setState(() {
        final rows = (result['items'] as List)
            .map((e) => Map<String, dynamic>.from(e as Map))
            .toList();
        files = append ? [...files, ...rows] : rows;
        moreFiles = result['more'] == true;
        nextOffset = (result['next_offset'] as num).toInt();
      });
    } catch (e) {
      if (mounted) setState(() => fileError = '$e');
    } finally {
      if (mounted) setState(() => loadingFiles = false);
    }
  }

  void openDirectory(Map<String, dynamic> node) {
    directoryStack.add({
      'collection_id': collectionId,
      'parent_id': parentId,
      'path': path,
    });
    setState(() {
      collectionId = node['collection_id'] as String?;
      parentId = node['parent_id'] as String?;
      path = [path, '${node['name']}'].where((e) => e.isNotEmpty).join(' / ');
      files = [];
      searchQuery = '';
    });
    unawaited(loadFiles());
  }

  void upDirectory() {
    if (directoryStack.isEmpty) return;
    final previous = directoryStack.removeLast();
    setState(() {
      collectionId = previous['collection_id'];
      parentId = previous['parent_id'];
      path = previous['path'];
      files = [];
      searchQuery = '';
    });
    unawaited(loadFiles());
  }

  Future<void> pickCloudDirectory() async {
    final client = await cloud();
    try {
      if (!mounted) return;
      final result = await Navigator.of(context).push<Map<String, String>>(
        MaterialPageRoute(builder: (_) => CloudDirectoryPicker(client: client)),
      );
      if (result != null) {
        setState(() {
          cloudRoot = result['id']!;
          cloudRootName = result['name']!;
        });
        await saveSelection();
      }
    } finally {
      client.close();
    }
  }

  Future<void> bindLibrary() async {
    if (selectedSource.isEmpty) throw StateError('请选择媒体库');
    if (cloudRootName == '尚未选择目录') throw StateError('请选择与媒体库对应的网盘目录');
    final client = await cloud();
    try {
      await saveSelection();
      try {
        binding =
            await DirectoryBinding(
              api,
              client,
              await getTemporaryDirectory(),
            ).bind(
              source: selectedSource,
              root: cloudRoot,
              rootName: cloudRootName,
              libraryName:
                  '${libraries.firstWhere((e) => e['source_id'] == selectedSource)['name']}',
              status: (value) {
                if (mounted) setState(() => notice = value);
              },
            );
      } finally {
        pendingBinding = (await storedMap(
          'transfer_pending_binding',
        )).isNotEmpty;
      }
      await host.invokeMethod<void>('bind', {});
      path = '';
      collectionId = null;
      parentId = null;
      directoryStack.clear();
      await loadFiles();
    } finally {
      client.close();
    }
  }

  Future<void> addUploads(
    bool folder, {
    bool fromFiles = true,
    bool compatible = false,
    List<FolderVideo>? supplied,
    int skippedCount = 0,
    Map<String, dynamic>? destination,
  }) async {
    destination ??= paneKey.currentState?.uploadDestination;
    final collectionId = destination == null
        ? this.collectionId
        : destination['collection_id'] as String?;
    final parentId = destination == null
        ? this.parentId
        : destination['parent_id'] as String?;
    final path = destination == null
        ? this.path
        : '${destination['label'] ?? ''}';
    final sourceId = binding['source_id'];
    final server = api.root;
    await documents.resolveSupport();
    List<FolderVideo>? videos;
    String folderName = '';
    if (supplied != null) {
      videos = supplied;
    } else if (folder) {
      final tree = await documents.pickDirectory();
      if (tree == null) return;
      folderName =
          await const MethodChannel(
            'imagefind/saf',
          ).invokeMethod<String>('directoryName', {'treeUri': tree}) ??
          '导入视频';
      videos = await documents.listVideos(tree);
    } else
      videos = await documents.pickVideos(
        fromFiles: fromFiles,
        compatible: compatible,
      );
    if (videos == null) return;
    if (videos.isEmpty) throw StateError('没有可读取的图片或视频，请尝试相册兼容选择或重新授权目录');
    await const MethodChannel(
      'imagefind/transfer_permissions',
    ).invokeMethod<void>('notifications');
    final paths = {
      for (final video in videos)
        [
          if (folder) folderName,
          video.relativePath,
        ].where((e) => e.isNotEmpty).join('/'),
    };
    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('确认上传位置'),
        content: Text(
          '${videos!.length} 个媒体 · ${bytes(videos.fold<int>(0, (n, v) => n + v.sizeBytes))} 将加入${path.isEmpty ? (folder ? '以文件夹命名的合集' : '根目录（不指定合集）') : path}${folder ? '，并保留文件夹分组层级' : ''}。${skippedCount > 0 ? '\n跳过 $skippedCount 个非媒体文件，原件保留。' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('开始上传'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final resolved = await api.map(
      'direct-transfers/catalog/directories',
      method: 'POST',
      data: {
        'source_id': sourceId,
        'collection_id': collectionId,
        'parent_id': parentId,
        'paths': paths.toList(),
      },
    );
    if (!mounted) return;
    if (api.root != server || binding['source_id'] != sourceId) {
      throw StateError('媒体库已切换，请重新选择上传位置');
    }
    final directories = resolved['directories'] as Map?;
    String relative(FolderVideo video) => [
      if (folder) folderName,
      video.relativePath,
    ].where((part) => part.isNotEmpty).join('/');
    String labelFor(FolderVideo video) {
      final parts = [
        path,
        ...relative(video).split('/'),
      ].where((part) => part.isNotEmpty);
      return parts.isEmpty ? '根目录' : parts.join(' / ');
    }

    for (final relativePath in paths) {
      final target = directories?[relativePath];
      if (target is! Map ||
          ((collectionId != null || relativePath.isNotEmpty) &&
              target['collection_id'] is! String)) {
        throw StateError('无法确认合集或分组，请重新选择上传位置');
      }
    }
    await command(
      'add',
      extra: {
        'tasks': [
          for (final video in videos)
            {
              'id': taskId(),
              'kind': 'upload',
              'uri': video.uri,
              'name': video.name,
              'size': video.sizeBytes,
              'collection_id': directories![relative(video)]['collection_id'],
              'collection_parent_id': directories[relative(video)]['parent_id'],
              'destination_label': labelFor(video),
              'cellular': cellular,
            },
        ],
      },
    );
    await host.invokeMethod<void>('schedule');
    if (mounted) setState(() => tab = 1);
  }

  Future<void> paneTransfer(
    List<Map<String, dynamic>> rows,
    Map<String, dynamic> destination,
    bool move,
  ) async {
    if (destination['archive_source'] is Map) {
      await addArchiveTask(rows, destination, move);
      return;
    }
    if (destination['source_local'] == true && destination['local'] != true) {
      final eligible = rows.where(isMediaRow).toList();
      if (eligible.isEmpty) throw StateError('所选内容没有可上传的图片或视频');
      await addUploads(
        false,
        skippedCount: rows.length - eligible.length,
        supplied: eligible
            .map(
              (r) => FolderVideo(
                uri: '${r['uri']}',
                name: '${r['name']}',
                sizeBytes: (r['size'] as num?)?.toInt() ?? 0,
                relativePath: '${r['relativePath'] ?? ''}',
              ),
            )
            .toList(),
        destination: destination,
      );
      return;
    }
    final local = destination['source_local'] == true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(local ? (move ? '移动本机文件' : '复制本机文件') : '下载到本机'),
        content: Text(
          '${rows.length} 个文件 · ${bytes(rows.fold<num>(0, (n, r) => n + (r['size_bytes'] as num? ?? r['size'] as num? ?? 0)))} → ${destination['label']}\n${move ? '校验副本成功后删除所选源文件。' : '同名文件会自动改名。'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('加入任务'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await command(
      'add',
      extra: {
        'tasks': [
          for (final row in rows)
            {
              'id': taskId(),
              'kind': local ? 'local' : 'download',
              'name': row['name'],
              'size': row['size_bytes'] ?? row['size'] ?? 0,
              if (local) 'uri': row['uri'],
              if (!local) 'video_id': row['video_id'],
              'target_uri': destination['uri'],
              'relative_path': row['relativePath'] ?? '',
              'move': move,
              'cellular': cellular,
            },
        ],
      },
    );
    await host.invokeMethod<void>('schedule');
    if (mounted) setState(() => tab = 1);
  }

  Future<void> addArchiveTask(
    List<Map<String, dynamic>> rows,
    Map<String, dynamic> destination,
    bool move,
  ) async {
    final source = Map<String, dynamic>.from(
      destination['archive_source'] as Map,
    );
    final summary = await const MethodChannel('imagefind/saf')
        .invokeMapMethod<String, dynamic>('archiveInspect', {
          'archive_id': source['archive_id'],
          'paths': rows.map((r) => r['archive_path']).toList(),
          'password': await TransferApi.storage.read(
            key: 'archive_password:${source['archive_id']}',
          ),
        });
    if (!mounted) return;
    String conflict = 'rename';
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text(move ? '剪切压缩包内容' : '解压复制'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('${rows.length} 项 → ${destination['label']}'),
              Text(
                '${summary?['files'] ?? 0} 个文件 · ${bytes((summary?['size'] as num?) ?? 0)}',
              ),
              if (destination['local'] != true &&
                  destination['connection_id'] == null)
                Text(
                  '导入 ${summary?['media'] ?? 0} 个媒体，跳过 ${summary?['skipped'] ?? 0} 个其他文件',
                ),
              if (destination['local'] != true &&
                  destination['connection_id'] == null &&
                  (summary?['skipped'] as num? ?? 0) > 0)
                ExpansionTile(
                  title: const Text('查看跳过项'),
                  children: [
                    for (final name
                        in (summary?['skipped_names'] as List? ?? []))
                      Text('$name'),
                  ],
                ),
              Text(
                (destination['local'] == true ||
                        destination['connection_id'] != null)
                    ? '保留所有普通文件和空目录。'
                    : '仅导入图片和视频；其他文件保留在原包。',
              ),
              if (move) const Text('目标校验成功后修改原包。失败或跳过项保留，原包备份保留在同目录。'),
              DropdownButtonFormField<String>(
                initialValue: conflict,
                decoration: const InputDecoration(labelText: '本机同名文件'),
                items: const [
                  DropdownMenuItem(value: 'rename', child: Text('自动重命名')),
                  DropdownMenuItem(value: 'skip', child: Text('跳过')),
                ],
                onChanged: (value) =>
                    update(() => conflict = value ?? 'rename'),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('加入任务'),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true) return;
    await command(
      'add',
      extra: {
        'tasks': [
          {
            'id': taskId(),
            'kind': 'archive',
            'name': '${source['archive_name']} · ${rows.length} 项',
            'size': 0,
            'archive_id': source['archive_id'],
            'archive_paths': rows.map((r) => r['archive_path']).toList(),
            'target_local': destination['local'] == true,
            if (destination['connection_id'] != null)
              'file_target': destination,
            'target_uri': destination['uri'],
            'collection_id': destination['collection_id'],
            'collection_parent_id': destination['parent_id'],
            'destination_label': destination['label'],
            'move': move,
            'conflict': conflict,
            'cellular': cellular,
          },
        ],
      },
    );
    await host.invokeMethod<void>('schedule');
    if (mounted) setState(() => tab = 1);
  }

  Future<void> addDownload(Map<String, dynamic> file) async {
    await const MethodChannel(
      'imagefind/transfer_permissions',
    ).invokeMethod<void>('notifications');
    await command(
      'add',
      extra: {
        'tasks': [
          {
            'id': taskId(),
            'kind': 'download',
            'video_id': file['video_id'],
            'name': file['name'],
            'size': file['size_bytes'],
            'cellular': cellular,
          },
        ],
      },
    );
    await host.invokeMethod<void>('schedule');
    if (mounted) setState(() => tab = 1);
  }

  Future<void> export(Map<String, dynamic> task) async {
    final temp = await getTemporaryDirectory(),
        source = File(task['download_path'] as String);
    final copy = await source.copy('${temp.path}/${task['name']}');
    try {
      await const MethodChannel(
        'imagefind/saf',
      ).invokeMethod<dynamic>('saveDocument', {
        'path': copy.path,
        'filename': task['name'],
        'mime': fileMime('${task['name']}'),
      });
    } finally {
      if (await copy.exists()) await copy.delete();
    }
  }

  Future<void> newDirectory() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        titlePadding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
        title: const Text('新建文件夹'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration: const InputDecoration(labelText: '文件夹名称'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const Text('创建'),
          ),
        ],
      ),
    );
    controller.dispose();
    if (name == null || name.isEmpty) return;
    if (name.contains('/') || name.contains('\\') || {'.', '..'}.contains(name))
      throw StateError('请输入单个文件夹名称');
    await api.map(
      'direct-transfers/catalog/directories',
      method: 'POST',
      data: {
        'source_id': binding['source_id'],
        'collection_id': collectionId,
        'parent_id': parentId,
        'paths': [name],
      },
    );
    await paneKey.currentState?.refresh();
  }

  Future<void> chooseUpload() async {
    final type = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.video_file_outlined),
              title: const Text('从文件选择'),
              onTap: () => Navigator.pop(context, 'files'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('从相册选择'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_outlined),
              title: const Text('相册兼容选择'),
              subtitle: const Text('隐私相册未显示时尝试'),
              onTap: () => Navigator.pop(context, 'compatible'),
            ),
            ListTile(
              leading: const Icon(Icons.folder_outlined),
              title: const Text('上传整个文件夹'),
              subtitle: const Text('保留视频所在的目录结构'),
              onTap: () => Navigator.pop(context, 'folder'),
            ),
          ],
        ),
      ),
    );
    if (type != null)
      await perform(
        () => addUploads(
          type == 'folder',
          fromFiles: type == 'files',
          compatible: type == 'compatible',
        ),
      );
  }

  Future<void> queueAction(String action, {List<String>? keys}) async {
    final result = await host.invokeMapMethod<String, dynamic>('command', {
      'action': action,
      'keys': ?keys,
    });
    await host.invokeMethod<void>('schedule');
    if (mounted && (result?['skipped'] as num? ?? 0) > 0) {
      final reasons = Map<String, dynamic>.from(
        result?['blocked_reasons'] as Map? ?? {},
      );
      final detail = reasons.entries
          .map(
            (entry) =>
                '${resumeBlockLabels[entry.key] ?? '恢复受阻'} ${entry.value} 个',
          )
          .join('；');
      setState(
        () => notice =
            '已恢复 ${result?['resumed'] ?? 0} 个，${result?['skipped']} 个待处理${detail.isEmpty ? '，请查看任务详情' : '：$detail'}',
      );
    } else if (mounted && action == 'resumeAll') {
      setState(
        () => notice = (result?['resumed'] as num? ?? 0) > 0
            ? '已恢复 ${result!['resumed']} 个任务'
            : '没有可恢复的暂停任务',
      );
    }
  }

  bool get hasHomeBack =>
      tab != 0 ||
      selectingTasks ||
      (paneKey.currentState?.canHandleBack ?? true);

  Future<void> homeBack() async {
    if (busy) return;
    if (selectingTasks) {
      setState(() {
        selectingTasks = false;
        selectedTasks.clear();
      });
    } else if (tab != 0) {
      setState(() => tab = 0);
    } else {
      await paneKey.currentState?.handleBack();
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !hasHomeBack,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(homeBack());
    },
    child: Scaffold(
      appBar: AppBar(
        title: Text(['文件', '传输', '设置'][tab]),
        actions: [
          if (tab == 0 && binding.isNotEmpty)
            IconButton(
              tooltip: '上传媒体',
              icon: const Icon(Icons.upload_outlined),
              onPressed: busy ? null : chooseUpload,
            ),
          if (tab == 0)
            PopupMenuButton<String>(
              tooltip: '文件操作',
              onSelected: (value) => perform(
                value == 'retained' ? retainedDownloads : newDirectory,
              ),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'retained', child: Text('保留的本地文件')),
                if (binding.isNotEmpty)
                  const PopupMenuItem(
                    value: 'directory',
                    child: Text('新建云端分组'),
                  ),
              ],
            ),
          if (tab != 2)
            IconButton(
              onPressed: busy
                  ? null
                  : () => perform(() async {
                      await command('refresh');
                      if (tab == 0) await paneKey.currentState?.refresh();
                    }),
              tooltip: '刷新',
              icon: const Icon(Icons.refresh),
            ),
        ],
      ),
      body: SharedVideoInbox(
        onImport: (rows) async {
          if (binding.isEmpty) {
            setState(() => tab = 2);
            throw StateError('请先设置连接，再重新分享视频');
          }
          await addUploads(
            false,
            supplied: rows
                .map(
                  (r) => FolderVideo(
                    uri: '${r['uri']}',
                    name: '${r['name']}',
                    sizeBytes: (r['size'] as num?)?.toInt() ?? 0,
                    relativePath: '',
                  ),
                )
                .toList(),
          );
        },
        child: Column(
          children: [
            if (busy) const LinearProgressIndicator(),
            if (notice != null)
              MaterialBanner(
                content: Text(notice!),
                actions: [
                  TextButton(
                    onPressed: () => setState(() => notice = null),
                    child: const Text('关闭'),
                  ),
                ],
              ),
            Expanded(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: tab == 0 ? double.infinity : 680,
                  ),
                  child: IndexedStack(
                    index: tab,
                    children: [
                      DualPaneBrowser(
                        key: paneKey,
                        api: api,
                        sourceId: '${binding['source_id'] ?? ''}',
                        setupMessage: librarySetupMessage,
                        onSetup: () => setState(() => tab = 2),
                        onBackStateChanged: () {
                          if (mounted) setState(() {});
                        },
                        onDestinationChanged: (location) {
                          collectionId = location['collection_id'] as String?;
                          parentId = location['parent_id'] as String?;
                          path = '${location['label'] ?? ''}';
                        },
                        onCollectionOperation: (operation) async {
                          await command(
                            'add',
                            extra: {
                              'tasks': [
                                {
                                  'id': taskId(),
                                  'kind': 'collection',
                                  'name':
                                      '${operation['action'] == 'move' ? '移动' : '复制'} ${(operation['item_ids'] as List).length} 项合集内容',
                                  'size': 0,
                                  'operation': operation,
                                  'cellular': cellular,
                                },
                              ],
                            },
                          );
                          await host.invokeMethod<void>('schedule');
                          if (mounted) setState(() => tab = 1);
                        },
                        onFileOperation: (operation) async {
                          final id = taskId();
                          await command(
                            'add',
                            extra: {
                              'tasks': [
                                {
                                  'id': id,
                                  'kind': 'file',
                                  'name':
                                      '${(operation['file_entries'] as List).length} 项文件',
                                  'size': 0,
                                  'cellular': cellular,
                                  ...operation,
                                },
                              ],
                            },
                          );
                          await host.invokeMethod<void>('schedule');
                          if (mounted) setState(() => tab = 1);
                          return id;
                        },
                        onTransfer: paneTransfer,
                      ),
                      taskPage(),
                      settingsPage(),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: tab,
        onDestinationSelected: (i) => setState(() => tab = i),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.folder_outlined),
            selectedIcon: Icon(Icons.folder),
            label: '文件',
          ),
          NavigationDestination(icon: Icon(Icons.swap_vert), label: '传输'),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            label: '设置',
          ),
        ],
      ),
    ),
  );
  Widget filePage() {
    if (binding.isEmpty)
      return empty(
        Icons.cloud_outlined,
        '连接你的媒体库',
        '请先设置连接',
        action: FilledButton(
          onPressed: () => setState(() => tab = 2),
          child: const Text('设置连接'),
        ),
      );
    return Column(
      children: [
        ListTile(
          leading: const Icon(Icons.cloud_done_outlined),
          title: Text('${binding['name']}'),
          subtitle: Text(path.isEmpty ? '根目录 · 合集与未归类视频' : path),
          trailing: path.isEmpty
              ? null
              : IconButton(
                  tooltip: '上一级',
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: upDirectory,
                ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: TextField(
            key: ValueKey('search:$collectionId:$parentId'),
            decoration: const InputDecoration(
              prefixIcon: Icon(Icons.search),
              hintText: '搜索当前媒体库媒体',
            ),
            onChanged: (value) {
              searchTimer?.cancel();
              searchTimer = Timer(const Duration(milliseconds: 300), () {
                searchQuery = value;
                unawaited(loadFiles());
              });
            },
          ),
        ),
        TextButton.icon(
          onPressed: () => perform(() async {
            await api.map(
              'direct-transfers/catalog/scan',
              method: 'POST',
              data: {'source_id': binding['source_id'], 'paths': []},
            );
            setState(() => notice = '已请求扫描，完成后刷新列表');
          }),
          icon: const Icon(Icons.sync),
          label: const Text('扫描尚未入库的视频'),
        ),
        const Divider(height: 1),
        Expanded(
          child: fileError != null
              ? empty(
                  Icons.cloud_off_outlined,
                  '暂时无法读取目录',
                  fileError!,
                  action: TextButton(
                    onPressed: loadFiles,
                    child: const Text('重试'),
                  ),
                )
              : loadingFiles && files.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : files.isEmpty
              ? empty(Icons.folder_open_outlined, '文件夹为空', '暂无文件')
              : RefreshIndicator(
                  onRefresh: loadFiles,
                  child: ListView.separated(
                    padding: const EdgeInsets.only(bottom: 96),
                    itemCount: files.length + (moreFiles ? 1 : 0),
                    separatorBuilder: (_, _) =>
                        const Divider(height: 1, indent: 64),
                    itemBuilder: (_, i) {
                      if (i == files.length)
                        return TextButton(
                          onPressed: () => loadFiles(append: true),
                          child: const Text('加载更多'),
                        );
                      final file = files[i],
                          directory = file['kind'] != 'video';
                      return ListTile(
                        minVerticalPadding: 16,
                        leading: !directory && file['thumbnail_url'] != null
                            ? ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.network(
                                  Uri.parse(
                                    '${api.root}${file['thumbnail_url']}',
                                  ).toString(),
                                  width: 80,
                                  height: 48,
                                  fit: BoxFit.cover,
                                  headers: api.headers,
                                  errorBuilder: (_, _, _) =>
                                      const Icon(Icons.video_file_outlined),
                                ),
                              )
                            : Icon(
                                directory
                                    ? Icons.folder_outlined
                                    : Icons.video_file_outlined,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                        title: Text('${file['name']}'),
                        subtitle: Text(
                          directory
                              ? (file['kind'] == 'collection'
                                    ? '合集 · ${file['video_count'] ?? 0} 个视频'
                                    : '分组')
                              : '${bytes(file['size_bytes'] as num? ?? 0)} · ${((file['duration_ms'] as num? ?? 0) / 60000).floor()} 分钟${file['location'] == null ? '' : ' · ${file['location']}'}',
                        ),
                        trailing: directory
                            ? const Icon(Icons.chevron_right)
                            : IconButton(
                                tooltip: '下载并解密',
                                icon: const Icon(Icons.download_outlined),
                                onPressed: busy
                                    ? null
                                    : () => perform(() => addDownload(file)),
                              ),
                        onTap: directory ? () => openDirectory(file) : null,
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Future<void> chooseTaskDestination(Map<String, dynamic> task) async {
    String? cid, pid;
    String label = '根目录';
    final stack = <Map<String, dynamic>>[];
    while (mounted) {
      final params = {
        'source_id': '${task['source_id']}',
        'collection_id': ?cid,
        'parent_id': ?pid,
      };
      final nodes = <Map<String, dynamic>>[];
      int offset = 0;
      while (true) {
        final page = await api.map(
          'direct-transfers/catalog/directory?${Uri(queryParameters: {...params, 'offset': '$offset'}).query}',
        );
        nodes.addAll(
          (page['items'] as List)
              .map((e) => Map<String, dynamic>.from(e as Map))
              .where(isDirectoryRow),
        );
        if (page['more'] != true ||
            (page['items'] as List).any(
              (e) => isMediaRow(Map<String, dynamic>.from(e as Map)),
            ))
          break;
        offset = (page['next_offset'] as num).toInt();
      }
      if (!mounted) return;
      final selected = await showDialog<Map<String, dynamic>>(
        context: context,
        builder: (context) => SimpleDialog(
          title: Text('选择归属 · $label'),
          children: [
            SimpleDialogOption(
              onPressed: () => Navigator.pop(context, {'choose': true}),
              child: Text(cid == null ? '放在根目录（移除全部合集关联）' : '放在此处'),
            ),
            if (stack.isNotEmpty)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, {'up': true}),
                child: const Text('返回上一级'),
              ),
            for (final node in nodes)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(context, node),
                child: Text('${node['name']}'),
              ),
          ],
        ),
      );
      if (selected == null) return;
      if (selected['choose'] == true) {
        await api.map(
          'direct-transfers/${task['registration_id']}/destination',
          method: 'PATCH',
          data: {'collection_id': cid, 'parent_id': pid},
        );
        await command(
          'destinationLabel',
          extra: {
            'key': task['id'],
            'label': label,
            'collection_id': cid,
            'parent_id': pid,
          },
        );
        if (mounted) setState(() => notice = '已保存归属；文件入库后自动整理');
        return;
      }
      if (selected['up'] == true) {
        final old = stack.removeLast();
        cid = old['cid'];
        pid = old['pid'];
        label = old['label'];
      } else {
        stack.add({'cid': cid, 'pid': pid, 'label': label});
        cid = selected['collection_id'];
        pid = selected['parent_id'];
        label = '${selected['name']}';
      }
    }
  }

  Future<void> retainedDownloads() async {
    final base = await getApplicationSupportDirectory();
    final folder = Directory('${base.path}/downloads');
    final saved = await folder.exists()
        ? await folder.list().where((e) => e is File).cast<File>().toList()
        : <File>[];
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (context) => SimpleDialog(
        title: const Text('保留的本地文件'),
        children: [
          if (saved.isEmpty)
            const Padding(padding: EdgeInsets.all(24), child: Text('暂无保留的文件')),
          for (final file in saved)
            ListTile(
              title: Text(
                file.uri.pathSegments.last.replaceFirst(
                  RegExp(r'^[a-f0-9]{48}-'),
                  '',
                ),
              ),
              trailing: IconButton(
                tooltip: '保存到手机目录',
                icon: const Icon(Icons.save_alt),
                onPressed: () => perform(
                  () => export({
                    'download_path': file.path,
                    'name': file.uri.pathSegments.last.replaceFirst(
                      RegExp(r'^[a-f0-9]{48}-'),
                      '',
                    ),
                  }),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> deleteTasks(List<String> ids) async {
    bool deleteLocal = false;
    final hasLocal = tasks.any(
      (t) => ids.contains(t['id']) && t['download_path'] != null,
    );
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) => AlertDialog(
          title: Text('删除 ${ids.length} 个任务'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text('运行中的任务会停止，临时文件会清理。云盘原件保留。'),
              if (hasLocal)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('同时删除已下载的本地文件'),
                  subtitle: const Text('不勾选可从“保留的本地视频”导出'),
                  value: deleteLocal,
                  onChanged: (v) => update(() => deleteLocal = v == true),
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('删除'),
            ),
          ],
        ),
      ),
    );
    if (confirm != true) return;
    setState(() {
      deletionBatch = ids.toSet();
      notice = '正在清理 ${ids.length} 个任务';
    });
    await command(
      'deleteTasks',
      extra: {'keys': ids, 'delete_local': deleteLocal},
    );
    await host.invokeMethod<void>('schedule');
    if (mounted)
      setState(() {
        selectedTasks.clear();
        selectingTasks = false;
      });
  }

  Future<void> clearHistory(List<String> keys) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('清空 ${keys.length} 条传输历史'),
        content: const Text('保留仍需处理的任务、下载好的本地文件和云盘视频。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('清空历史'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    final result = await host.invokeMapMethod<String, dynamic>('command', {
      'action': 'clearHistory',
      'keys': keys,
    });
    await host.invokeMethod<void>('schedule');
    if (mounted)
      setState(() {
        notice =
            '已清除 ${result?['cleared'] ?? 0} 条，后台待清理 ${result?['pending'] ?? 0} 条';
      });
  }

  final expandedTaskDetails = <String>{};
  final expandedTaskGroups = <String>{};
  bool matchesTask(Map<String, dynamic> task, String filter) {
    final done = {
      'completed',
      'registered',
      'deduplicated',
      'cancelled',
    }.contains(task['status']);
    final attention =
        {
          'failed',
          'partial_failed',
          'paused',
          'login_required',
          'waiting_wifi',
          'offline',
        }.contains(task['status']) ||
        task['organization_error'] != null ||
        task['status'] == 'partial_failed';
    return filter == 'all' ||
        filter == 'done' && done && !attention ||
        filter == 'attention' && attention ||
        filter == 'active' && !done && !attention;
  }

  String? parentTask(Map<String, dynamic> t) =>
      (t['archive_parent'] ?? t['file_parent']) as String?;
  Widget taskPage() {
    final all = orderedTasks(tasks);
    final ids = all.map((t) => t['id']).toSet();
    final roots = all.where((t) => !ids.contains(parentTask(t))).toList();
    List<Map<String, dynamic>> children(Map<String, dynamic> t) =>
        all.where((c) => parentTask(c) == t['id']).toList();
    bool visible(Map<String, dynamic> t, String filter) =>
        matchesTask(t, filter) ||
        children(t).any((c) => matchesTask(c, filter));
    final filtered = roots.where((t) => visible(t, taskFilter)).toList();
    final history = all
        .where(clearableTransferHistory)
        .map((t) => '${t['id']}')
        .toList();
    final paused = all.any((t) => t['status'] == 'paused');
    final pausable = all.any(
      (t) => !{
        'paused',
        'failed',
        'completed',
        'registered',
        'deduplicated',
        'cancelled',
        'deleting',
      }.contains(t['status']),
    );
    final visibleRows = <Map<String, dynamic>>[];
    for (final root in filtered) {
      visibleRows.add(root);
      if (expandedTaskGroups.contains(root['id']))
        visibleRows.addAll(children(root));
    }
    return Column(
      children: [
        if ((totalProgress['count'] as num? ?? 0) > 0)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '本轮传输 · ${totalProgress['completed'] ?? 0}/${totalProgress['count']} 个文件 · ${totalProgress['failed'] ?? 0} 个失败',
                ),
                const SizedBox(height: 8),
                LinearProgressIndicator(
                  value: totalProgress['indeterminate'] == true
                      ? null
                      : (totalProgress['percent'] as num? ?? 0) / 100,
                ),
                const SizedBox(height: 6),
                Text(
                  transferByteLabel(
                    totalProgress['doneBytes'] as num? ?? 0,
                    totalProgress['indeterminate'] == true
                        ? null
                        : totalProgress['totalBytes'] as num?,
                  ),
                ),
                Text(
                  transferSpeedLabel(totalProgress['bytesPerSecond'] as num?),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  selectingTasks
                      ? '已选 ${selectedTasks.length} 项'
                      : '${filtered.length} 项任务',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (selectingTasks) ...[
                IconButton(
                  tooltip: '全选',
                  icon: const Icon(Icons.select_all),
                  onPressed: () => setState(
                    () => selectedTasks.addAll(
                      visibleRows
                          .where((t) => t['status'] != 'deleting')
                          .map((t) => '${t['id']}'),
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: '批量操作',
                  onSelected: (action) => perform(() async {
                    if (action == 'delete') {
                      await deleteTasks(selectedTasks.toList());
                    } else {
                      await queueAction(action, keys: selectedTasks.toList());
                    }
                  }),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: 'pauseAll',
                      enabled: selectedTasks.isNotEmpty,
                      child: const Text('暂停所选'),
                    ),
                    PopupMenuItem(
                      value: 'resumeAll',
                      enabled: selectedTasks.isNotEmpty,
                      child: const Text('恢复所选'),
                    ),
                    PopupMenuItem(
                      value: 'delete',
                      enabled: selectedTasks.isNotEmpty,
                      child: const Text('删除所选'),
                    ),
                  ],
                ),
                IconButton(
                  tooltip: '退出选择',
                  icon: const Icon(Icons.close),
                  onPressed: () => setState(() {
                    selectingTasks = false;
                    selectedTasks.clear();
                  }),
                ),
              ] else ...[
                TextButton.icon(
                  onPressed: busy || !(paused || pausable)
                      ? null
                      : () => perform(
                          () => queueAction(paused ? 'resumeAll' : 'pauseAll'),
                        ),
                  icon: Icon(paused ? Icons.play_arrow : Icons.pause),
                  label: Text(paused ? '全部恢复' : '全部暂停'),
                ),
                PopupMenuButton<String>(
                  tooltip: '传输操作',
                  onSelected: (action) {
                    if (action == 'select') {
                      setState(() => selectingTasks = true);
                    } else if (action == 'clear') {
                      perform(() => clearHistory(history));
                    } else {
                      perform(() => queueAction('pauseAll'));
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'select', child: Text('选择任务')),
                    if (paused && pausable)
                      const PopupMenuItem(value: 'pause', child: Text('全部暂停')),
                    if (history.isNotEmpty)
                      const PopupMenuItem(value: 'clear', child: Text('清空历史')),
                  ],
                ),
              ],
            ],
          ),
        ),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Row(
            children: [
              for (final entry in const {
                'all': '全部',
                'active': '进行中',
                'attention': '待处理',
                'done': '已完成',
              }.entries)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(
                      '${entry.value} ${roots.where((t) => visible(t, entry.key)).length}',
                    ),
                    selected: taskFilter == entry.key,
                    onSelected: (_) => setState(() {
                      taskFilter = entry.key;
                      selectedTasks.clear();
                    }),
                  ),
                ),
            ],
          ),
        ),
        Expanded(
          child: visibleRows.isEmpty
              ? Center(child: Text(tasks.isEmpty ? '还没有传输任务' : '没有符合条件的任务'))
              : ListView.separated(
                  itemCount: visibleRows.length,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    final task = visibleRows[i],
                        nested = ids.contains(parentTask(visibleRows[i]));
                    final childRows = children(task);
                    return Padding(
                      padding: EdgeInsets.only(left: nested ? 20 : 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          taskRow(task),
                          if (childRows.isNotEmpty)
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                icon: Icon(
                                  expandedTaskGroups.contains(task['id'])
                                      ? Icons.expand_less
                                      : Icons.expand_more,
                                ),
                                label: Text('${childRows.length} 个子任务'),
                                onPressed: () => setState(() {
                                  if (!expandedTaskGroups.add('${task['id']}'))
                                    expandedTaskGroups.remove('${task['id']}');
                                }),
                              ),
                            ),
                        ],
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  Widget taskRow(Map<String, dynamic> task) {
    final status = '${task['status']}';
    final size = task['size'] as num? ?? 0, done = task['done'] as num? ?? 0;
    final finished = {
      'registered',
      'completed',
      'deduplicated',
      'cancelled',
      'deleting',
    }.contains(status);
    return Padding(
      key: ValueKey(task['id']),
      padding: const EdgeInsets.fromLTRB(16, 16, 8, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (task['result_message'] != null) Text('${task['result_message']}'),
          Row(
            children: [
              if (selectingTasks)
                Checkbox(
                  value: selectedTasks.contains('${task['id']}'),
                  onChanged: status == 'deleting'
                      ? null
                      : (checked) => setState(() {
                          if (checked == true) {
                            selectedTasks.add('${task['id']}');
                          } else {
                            selectedTasks.remove('${task['id']}');
                          }
                        }),
                ),
              Icon(
                task['kind'] == 'local'
                    ? Icons.copy
                    : task['kind'] == 'upload'
                    ? Icons.upload
                    : Icons.download,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '${task['name']}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (task['result_message'] != null) const SizedBox(width: 4),
              if (!finished)
                IconButton(
                  tooltip: status == 'failed'
                      ? '重试'
                      : status == 'paused'
                      ? '恢复'
                      : '暂停',
                  icon: Icon(
                    {'paused', 'failed'}.contains(status)
                        ? Icons.play_arrow
                        : Icons.pause,
                  ),
                  onPressed: busy
                      ? null
                      : () => perform(() async {
                          await command(
                            {'paused', 'failed'}.contains(status)
                                ? 'resume'
                                : 'pause',
                            extra: {'key': task['id']},
                          );
                          await host.invokeMethod<void>('schedule');
                        }),
                ),
              if (status != 'deleting')
                PopupMenuButton<String>(
                  tooltip: '任务操作',
                  onSelected: (action) => perform(() async {
                    if (action == 'archivePassword') {
                      final controller = TextEditingController();
                      final password = await showDialog<String>(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: const Text('修改解压密码'),
                          content: TextField(
                            controller: controller,
                            obscureText: true,
                            enableSuggestions: false,
                            autocorrect: false,
                          ),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: const Text('取消'),
                            ),
                            FilledButton(
                              onPressed: () =>
                                  Navigator.pop(context, controller.text),
                              child: const Text('保存并重试'),
                            ),
                          ],
                        ),
                      );
                      controller.dispose();
                      if (password != null) {
                        await TransferApi.storage.write(
                          key: 'archive_password:${task['archive_id']}',
                          value: password,
                        );
                        await command('resume', extra: {'key': task['id']});
                        await host.invokeMethod<void>('schedule');
                      }
                      return;
                    }
                    if (action == 'target') {
                      await documents.resolveSupport();
                      final uri = await documents.pickDirectory();
                      if (uri != null)
                        await command(
                          'target',
                          extra: {'key': task['id'], 'target': uri},
                        );
                      await host.invokeMethod<void>('schedule');
                      return;
                    }
                    if (action == 'organize') {
                      await chooseTaskDestination(task);
                      return;
                    }
                    if (action == 'delete') {
                      await deleteTasks(['${task['id']}']);
                      return;
                    }
                    if (action == 'export') {
                      await export(task);
                      return;
                    }
                    await command(
                      action,
                      extra: {
                        'key': task['id'],
                        if (action == 'cellular')
                          'allowed': task['cellular'] != true,
                      },
                    );
                    if (action == 'resume' ||
                        action == 'cellular' ||
                        action == 'retryFailed')
                      await host.invokeMethod<void>('schedule');
                  }),
                  itemBuilder: (_) => [
                    if ((task['failed_children'] as num? ?? 0) > 0)
                      const PopupMenuItem(
                        value: 'retryFailed',
                        child: Text('重试失败项'),
                      ),

                    if (task['kind'] == 'archive' &&
                        {'failed', 'paused'}.contains(status))
                      const PopupMenuItem(
                        value: 'archivePassword',
                        child: Text('修改解压密码'),
                      ),
                    if (task['target_uri'] != null &&
                        {'failed', 'paused'}.contains(status))
                      const PopupMenuItem(
                        value: 'target',
                        child: Text('重新选择目标目录'),
                      ),
                    if (task['registration_id'] != null &&
                        task['kind'] == 'upload')
                      const PopupMenuItem(
                        value: 'organize',
                        child: Text('重新选择合集归属'),
                      ),
                    const PopupMenuItem(value: 'delete', child: Text('删除任务')),
                    if (!finished)
                      PopupMenuItem(
                        value: {'paused', 'failed'}.contains(status)
                            ? 'resume'
                            : 'pause',
                        child: Text(
                          {'paused', 'failed'}.contains(status)
                              ? '继续 / 重试'
                              : '暂停',
                        ),
                      ),
                    if (!finished)
                      PopupMenuItem(
                        value: 'cellular',
                        child: Text(
                          task['cellular'] == true ? '仅 Wi-Fi' : '允许移动数据',
                        ),
                      ),
                    if (!finished && task['promoted'] != true)
                      const PopupMenuItem(value: 'cancel', child: Text('取消')),
                    if (status == 'completed' && task['kind'] == 'download')
                      const PopupMenuItem(
                        value: 'export',
                        child: Text('保存到手机目录'),
                      ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            status == 'completed' && task['kind'] == 'local'
                ? '本机操作已完成'
                : status == 'completed' && task['kind'] == 'collection'
                ? '合集整理已完成'
                : status == 'login_required' &&
                      task['resume_block_reason'] != null
                ? '${task['resume_block_reason']}'
                : statusLabels[status] ?? status,
          ),
          if (!finished)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: LinearProgressIndicator(
                value: {'copying', 'exporting', 'organizing'}.contains(status)
                    ? null
                    : status == 'encrypting'
                    ? (task['preparation_progress'] as num?)?.toDouble()
                    : size > 0
                    ? (done / size).clamp(0, 1).toDouble()
                    : {
                        'paused',
                        'failed',
                        'login_required',
                        'waiting_wifi',
                        'offline',
                        'queued',
                        'retrying',
                        'waiting_system',
                      }.contains(status)
                    ? 0.0
                    : null,
              ),
            ),
          if (task['kind'] != 'collection')
            Text(
              '${bytes(done)} / ${bytes(size)}${{'uploading', 'downloading'}.contains(status) && (task['speed'] as num? ?? 0) > 0 && DateTime.now().millisecondsSinceEpoch - (task['speed_sample_at'] as num? ?? 0) < 3000 ? ' · ${transferSpeedLabel(task['speed'] as num, done, size)}' : ''}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (task['kind'] == 'collection' && task['operation_result'] is Map)
            Text(
              '已完成 ${(task['operation_result']['completed'] as List).length} 项 · 跳过 ${(task['operation_result']['skipped'] as List).length} 项',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          if (task['error'] != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                '${task['failure_stage'] == null ? '' : '${statusLabels[task['failure_stage']] ?? task['failure_stage']}：'}${task['error']}',
                maxLines: expandedTaskDetails.contains(task['id']) ? null : 2,
                overflow: expandedTaskDetails.contains(task['id'])
                    ? null
                    : TextOverflow.ellipsis,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () => setState(() {
                if (!expandedTaskDetails.add('${task['id']}'))
                  expandedTaskDetails.remove('${task['id']}');
              }),
              icon: Icon(
                expandedTaskDetails.contains(task['id'])
                    ? Icons.expand_less
                    : Icons.expand_more,
                size: 18,
              ),
              label: const Text('详情'),
            ),
          ),
          if (expandedTaskDetails.contains(task['id'])) ...[
            if (task['resume_block_reason'] != null)
              Text('恢复受阻：${task['resume_block_reason']}'),
            if (status == 'registered')
              Text(
                '系统解析：${task['media_status'] ?? '等待扫描'}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            if (task['destination_label'] != null)
              Text('所属目录：${task['destination_label']}'),
            if (task['organization_status'] == 'completed' &&
                task['collection_id'] != null)
              const Text('已归入合集'),
            if (task['organization_status'] == 'pending' &&
                task['kind'] == 'upload')
              const Text('等待入库或归属确认'),
            if (task['organization_error'] != null)
              Text('${task['organization_error']}'),
            if (task['existing_path'] != null)
              Text('已有位置：${task['existing_path']}'),
          ],
        ],
      ),
    );
  }

  Widget settingsPage() => ListView(
    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
    children: [
      ListTile(
        leading: const Icon(Icons.dns_outlined),
        title: const Text('网络连接'),
        subtitle: const Text('WebDAV、SMB、SFTP'),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const FileConnectionsScreen()),
        ),
      ),
      const TransferAwakeTile(),
      ExpansionTile(
        key: const PageStorageKey('system-connection'),
        initiallyExpanded: api.session.isEmpty,
        title: const Text('系统连接'),
        subtitle: Text(systemConnection),
        tilePadding: EdgeInsets.zero,
        children: [
          if (api.session.isNotEmpty)
            TextButton(
              onPressed: validating ? null : validateConnections,
              child: const Text('重试连接'),
            ),
          const SizedBox(height: 8),
          const SizedBox(height: 16),
          TextField(
            key: const PageStorageKey('system-server-input'),
            controller: server,
            keyboardType: TextInputType.url,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: '系统地址',
              hintText: 'https://nas.example.com',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const PageStorageKey('system-password-input'),
            controller: password,
            obscureText: true,
            enableSuggestions: false,
            autocorrect: false,
            decoration: const InputDecoration(
              labelText: '系统密码',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          FilledButton(
            onPressed: busy
                ? null
                : () => perform(() async {
                    await api.login(
                      server.text,
                      password.text,
                      beforeServerChange: clearBinding,
                    );
                    server.text = api.root;
                    systemConnection = '已连接';
                    await loadLibraries();
                    await command('refresh');
                  }, success: '系统已登录'),
            child: const Text('登录系统'),
          ),
          if (password.text.isNotEmpty)
            TextButton(
              onPressed: busy
                  ? null
                  : () => perform(() async {
                      await TransferApi.storage.delete(key: 'transfer_login');
                      password.clear();
                    }, success: '已忘记保存的密码，当前登录仍有效'),
              child: const Text('忘记保存的密码'),
            ),
          if (api.session.isNotEmpty)
            TextButton(
              onPressed: busy
                  ? null
                  : () => perform(() async {
                      await clearBinding();
                      await api.logout();
                      password.clear();
                      systemConnection = '尚未登录';
                      libraries = [];
                      selectedSource = '';
                    }, success: '已退出系统，传输进度保留'),
              child: const Text('退出系统'),
            ),
          const SizedBox(height: 28),
        ],
      ),
      ExpansionTile(
        key: const PageStorageKey('cloud-connection'),
        initiallyExpanded: api.session.isNotEmpty && cloudAccount.isEmpty,
        title: const Text('中国移动云盘'),
        subtitle: Text(
          '$cloudConnection${cloudAccount.isEmpty ? '' : ' · $cloudAccount'}',
        ),
        tilePadding: EdgeInsets.zero,
        children: [
          const SizedBox(height: 8),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: busy
                ? null
                : () => perform(() async {
                    final auth = await const MethodChannel(
                      'imagefind/cloud_login',
                    ).invokeMethod<String>('login139');
                    if (auth != null) await loginCloud(auth);
                  }, success: '移动云盘登录流程已结束'),
            icon: const Icon(Icons.login),
            label: const Text('打开移动云盘登录'),
          ),
          ExpansionTile(
            key: const PageStorageKey('cloud-existing-authorization'),
            title: const Text('使用已有授权'),
            tilePadding: EdgeInsets.zero,
            children: [
              TextField(
                key: const PageStorageKey('cloud-authorization-input'),
                controller: authorization,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                decoration: const InputDecoration(
                  labelText: '网页请求中的 Basic 授权',

                  border: OutlineInputBorder(),
                ),
              ),
              TextButton(
                onPressed: busy
                    ? null
                    : () => perform(
                        () => loginCloud(authorization.text),
                        success: '网盘授权已验证',
                      ),
                child: const Text('验证授权'),
              ),
            ],
          ),
          const SizedBox(height: 20),
        ],
      ),
      ExpansionTile(
        key: const PageStorageKey('library-connection'),
        initiallyExpanded: binding.isEmpty && api.session.isNotEmpty,
        title: const Text('绑定媒体库目录'),
        subtitle: Text(
          binding.isEmpty ? librarySetupMessage : '${binding['name']}',
        ),
        tilePadding: EdgeInsets.zero,
        children: [
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
            key: ValueKey(selectedSource),
            initialValue:
                libraries.any((item) => item['source_id'] == selectedSource)
                ? selectedSource
                : null,
            decoration: const InputDecoration(
              labelText: '系统媒体库',
              border: OutlineInputBorder(),
            ),
            items: libraries
                .map(
                  (e) => DropdownMenuItem(
                    value: e['source_id'] as String,
                    child: Text('${e['name']}'),
                  ),
                )
                .toList(),
            onChanged: busy || api.session.isEmpty || libraries.isEmpty
                ? null
                : (v) async {
                    setState(() => selectedSource = v ?? '');
                    await saveSelection();
                  },
          ),
          const SizedBox(height: 12),
          OutlinedButton.icon(
            onPressed: busy || !canChooseCloudDirectory
                ? null
                : () => perform(pickCloudDirectory),
            icon: const Icon(Icons.folder_open),
            label: Text('网盘目录：$cloudRootName'),
          ),
          if (cloudAccount.isNotEmpty) Text('验证账号：$cloudAccount'),
          if (selectedSource.isNotEmpty &&
              libraries.any((e) => e['source_id'] == selectedSource))
            Text(
              '服务端目标：/${libraries.firstWhere((e) => e['source_id'] == selectedSource)['physical_root']}',
            ),
          FilledButton(
            onPressed: busy || !canBindLibrary
                ? null
                : () => perform(bindLibrary, success: '目录绑定成功，可以开始传输'),
            child: Text(pendingBinding ? '继续验证目录' : '验证并绑定目录'),
          ),
          if (binding.isNotEmpty)
            Text('当前绑定：${binding['name']} → ${binding['cloud_root_name']}'),
          const SizedBox(height: 20),
        ],
      ),
      DropdownButtonFormField<int>(
        initialValue: parallelFiles,
        decoration: const InputDecoration(
          labelText: '同时传输文件数',
          helperText: '上传和下载共享；文件夹父任务不占名额',
        ),
        items: [
          for (var n = 1; n <= 6; n++)
            DropdownMenuItem(value: n, child: Text('$n 个文件')),
        ],
        onChanged: (value) async {
          if (value == null) return;
          await command('setParallelFiles', extra: {'value': value});
          if (mounted) setState(() => parallelFiles = value);
        },
      ),
      const SizedBox(height: 16),
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: const Text('新任务允许移动数据'),
        subtitle: const Text('新任务默认使用 Wi-Fi'),
        value: cellular,
        onChanged: (value) async {
          await host.invokeMethod<void>('setDefaultCellular', value);
          if (mounted) setState(() => cellular = value);
        },
      ),
      ListTile(
        leading: const Icon(Icons.info_outline),
        title: const Text('开源许可'),
        onTap: () => showLicensePage(context: context),
      ),
      TextButton.icon(
        onPressed: busy
            ? null
            : () => perform(() async {
                final keep = tasks
                    .where(
                      (t) =>
                          t['archive_id'] != null &&
                          !{'completed', 'cancelled'}.contains(t['status']) &&
                          t['archive_group_completed'] != true,
                    )
                    .map((t) => t['archive_id'])
                    .toSet()
                    .toList();
                final removed = await const MethodChannel(
                  'imagefind/saf',
                ).invokeListMethod<String>('archiveClearCache', {'keep': keep});
                for (final id in removed ?? <String>[]) {
                  await TransferApi.storage.delete(key: 'archive_password:$id');
                }
              }, success: '已清理压缩包预览及已完成任务缓存，待处理任务保留'),
        icon: const Icon(Icons.cleaning_services_outlined),
        label: const Text('清理压缩包缓存'),
      ),
      const Divider(),
      TextButton(
        onPressed: busy
            ? null
            : () => perform(() async {
                await clearBinding();
                await credentialLock(
                  () => TransferApi.storage.delete(key: 'transfer_cloud'),
                );
                cloudAccount = '';
                cloudConnection = '尚未登录';
                authorization.clear();
              }, success: '已退出网盘，传输进度保留'),
        child: const Text('退出网盘'),
      ),
    ],
  );
  Widget empty(IconData icon, String title, String text, {Widget? action}) =>
      Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 48,
                color: Theme.of(context).colorScheme.primary,
              ),
              const SizedBox(height: 20),
              Text(
                title,
                style: Theme.of(context).textTheme.titleLarge,
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 10),
              Text(text, textAlign: TextAlign.center),
              if (action != null) ...[const SizedBox(height: 20), action],
            ],
          ),
        ),
      );
}

class CloudDirectoryPicker extends StatefulWidget {
  const CloudDirectoryPicker({super.key, required this.client});
  final Cloud139 client;
  @override
  State<CloudDirectoryPicker> createState() => _CloudDirectoryPickerState();
}

class _CloudDirectoryPickerState extends State<CloudDirectoryPicker> {
  final stack = <Map<String, String>>[
    {'id': '/', 'name': '网盘根目录'},
  ];
  List<Map<String, dynamic>> items = [];
  bool loading = true;
  String? error;
  @override
  void initState() {
    super.initState();
    unawaited(load());
  }

  Future<void> load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      final result = await widget.client.list(stack.last['id']!);
      if (mounted)
        setState(
          () => items = result.where((e) => e['type'] == 'folder').toList(),
        );
    } catch (e) {
      if (mounted) setState(() => error = errorMessage(e));
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('选择网盘目录')),
    body: Column(
      children: [
        ListTile(
          title: Text(stack.last['name']!),
          subtitle: const Text('数据源对应目录'),
          leading: stack.length > 1
              ? IconButton(
                  tooltip: '上一级',
                  icon: const Icon(Icons.arrow_upward),
                  onPressed: () {
                    stack.removeLast();
                    unawaited(load());
                  },
                )
              : const Icon(Icons.cloud_outlined),
        ),
        Expanded(
          child: loading
              ? const Center(child: CircularProgressIndicator())
              : error != null
              ? Center(
                  child: TextButton(
                    onPressed: load,
                    child: Text('$error · 重试'),
                  ),
                )
              : ListView.builder(
                  itemCount: items.length,
                  itemBuilder: (_, i) => ListTile(
                    leading: const Icon(Icons.folder_outlined),
                    title: Text('${items[i]['name']}'),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () {
                      stack.add({
                        'id': '${items[i]['fileId']}',
                        'name': '${items[i]['name']}',
                      });
                      unawaited(load());
                    },
                  ),
                ),
        ),
        SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: loading
                    ? null
                    : () => Navigator.pop(context, stack.last),
                child: const Text('使用此目录'),
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
