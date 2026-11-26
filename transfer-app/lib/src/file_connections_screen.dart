import 'package:flutter/material.dart';
import 'file_provider.dart';
import 'system_api.dart';

class FileConnectionsScreen extends StatefulWidget {
  const FileConnectionsScreen({super.key});
  @override
  State<FileConnectionsScreen> createState() => _FileConnectionsScreenState();
}

class _FileConnectionsScreenState extends State<FileConnectionsScreen> {
  late Future<List<FileConnection>> connections = FileConnection.all();
  Future<void> edit([FileConnection? connection]) async {
    final result = await Navigator.push<FileConnection>(
      context,
      MaterialPageRoute(
        builder: (_) => FileConnectionEditor(initial: connection),
      ),
    );
    if (mounted && result != null)
      setState(() => connections = FileConnection.all());
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: const Text('网络连接'),
      actions: [
        IconButton(
          tooltip: '新增连接',
          onPressed: edit,
          icon: const Icon(Icons.add),
        ),
      ],
    ),
    body: FutureBuilder<List<FileConnection>>(
      future: connections,
      builder: (context, state) {
        if (state.hasError)
          return Center(
            child: TextButton(
              onPressed: () =>
                  setState(() => connections = FileConnection.all()),
              child: const Text('连接加载失败，重试'),
            ),
          );
        if (!state.hasData)
          return const Center(child: CircularProgressIndicator());
        final rows = state.data!;
        if (rows.isEmpty)
          return Center(
            child: FilledButton.icon(
              onPressed: edit,
              icon: const Icon(Icons.add_link),
              label: const Text('添加 WebDAV / SMB / SFTP'),
            ),
          );
        return ListView.builder(
          itemCount: rows.length,
          itemBuilder: (_, i) => ListTile(
            leading: const Icon(Icons.dns_outlined),
            title: Text(rows[i].name),
            subtitle: Text(
              '${rows[i].type.toUpperCase()} · ${rows[i].url.host}',
            ),
            trailing: IconButton(
              tooltip: '编辑连接',
              icon: const Icon(Icons.edit_outlined),
              onPressed: () => edit(rows[i]),
            ),
            onTap: () => Navigator.pop(context, rows[i]),
          ),
        );
      },
    ),
  );
}

class FileConnectionEditor extends StatefulWidget {
  const FileConnectionEditor({super.key, this.initial});
  final FileConnection? initial;
  @override
  State<FileConnectionEditor> createState() => _FileConnectionEditorState();
}

class _FileConnectionEditorState extends State<FileConnectionEditor> {
  final name = TextEditingController(),
      url = TextEditingController(),
      user = TextEditingController(),
      password = TextEditingController(),
      domain = TextEditingController(),
      privateKey = TextEditingController(),
      passphrase = TextEditingController();
  String type = 'webdav';
  bool busy = false, encrypt = false;
  String? error;
  Map<String, dynamic> savedSecrets = {};
  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    if (initial != null) {
      name.text = initial.name;
      url.text = initial.url.toString();
      user.text = '${initial.data['username'] ?? ''}';
      domain.text = '${initial.data['domain'] ?? ''}';
      type = initial.type;
      encrypt = initial.data['encrypt'] == true;
      initial.credentials().then((secrets) {
        if (mounted)
          setState(() {
            savedSecrets = secrets;
            password.text = '${secrets['password'] ?? ''}';
            privateKey.text = '${secrets['private_key'] ?? ''}';
            passphrase.text = '${secrets['passphrase'] ?? ''}';
          });
      });
    }
  }

  @override
  void dispose() {
    for (final c in [
      name,
      url,
      user,
      password,
      domain,
      privateKey,
      passphrase,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> save() async {
    setState(() {
      busy = true;
      error = null;
    });
    FileProvider? provider;
    try {
      final address = Uri.parse(url.text.trim());
      if (!address.hasAuthority ||
          address.userInfo.isNotEmpty ||
          address.hasQuery ||
          address.hasFragment)
        throw const FormatException('请输入完整地址，账号和密码请填写在独立字段中');
      if (type == 'webdav' && !{'http', 'https'}.contains(address.scheme) ||
          type != 'webdav' && address.scheme != type)
        throw FormatException('地址协议应为 ${type == 'webdav' ? 'https' : type}://');
      if (type == 'smb' &&
          address.pathSegments.where((p) => p.isNotEmpty).isEmpty)
        throw const FormatException('SMB 地址需要包含共享名，例如 smb://主机/共享');
      final connection = FileConnection({
        'id': widget.initial?.id ?? taskId(),
        'type': type,
        'url': address.toString(),
        'name': name.text.trim().isEmpty ? address.host : name.text.trim(),
        'username': user.text.trim(),
        'domain': domain.text.trim(),
        'encrypt': encrypt,
      });
      final secrets = {
        ...savedSecrets,
        'password': password.text,
        'private_key': privateKey.text,
        'passphrase': passphrase.text,
      };
      if (widget.initial?.url.host != address.host ||
          widget.initial?.url.port != address.port)
        secrets.remove('host_key');
      Future<FileProvider> connect() async => type == 'sftp'
          ? SftpProvider.connect(connection, secrets)
          : type == 'smb'
          ? SmbProvider(connection, secrets)
          : WebDavProvider(connection, secrets);
      try {
        provider = await connect();
      } on HostKeyRequired catch (e) {
        if (!mounted) return;
        final trusted = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: Text(e.changed ? '主机指纹已改变' : '确认 SFTP 主机指纹'),
            content: SelectableText(
              '${address.host}\n${e.fingerprint}\n请与服务器提供的指纹核对。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('信任此主机'),
              ),
            ],
          ),
        );
        if (trusted != true) return;
        secrets['host_key'] = e.fingerprint;
        provider = await connect();
      }
      await provider.list(connection.initialPath);
      await connection.save(secrets);
      if (mounted) Navigator.pop(context, connection);
    } catch (e) {
      if (mounted) setState(() => error = '连接失败：$e');
    } finally {
      provider?.close();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('连接设置')),
    bottomNavigationBar: SafeArea(
      minimum: const EdgeInsets.all(16),
      child: FilledButton(
        onPressed: busy ? null : save,
        child: const Text('测试连接并保存'),
      ),
    ),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        DropdownButtonFormField<String>(
          initialValue: type,
          decoration: const InputDecoration(labelText: '连接类型'),
          items: [
            for (final t in ['webdav', 'smb', 'sftp'])
              DropdownMenuItem(value: t, child: Text(t.toUpperCase())),
          ],
          onChanged: busy ? null : (v) => setState(() => type = v!),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: name,
          decoration: const InputDecoration(labelText: '连接名称'),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: url,
          autocorrect: false,
          decoration: InputDecoration(
            labelText: '地址',
            hintText: type == 'smb'
                ? 'smb://主机/共享'
                : type == 'sftp'
                ? 'sftp://主机/目录'
                : 'https://主机/dav/',
          ),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: user,
          autocorrect: false,
          decoration: const InputDecoration(labelText: '用户名'),
        ),
        const SizedBox(height: 16),
        TextField(
          controller: password,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: '密码'),
        ),
        if (type == 'smb') ...[
          const SizedBox(height: 16),
          TextField(
            controller: domain,
            decoration: const InputDecoration(labelText: '域（可选）'),
          ),
          SwitchListTile(
            title: const Text('要求 SMB3 加密'),
            value: encrypt,
            onChanged: busy ? null : (v) => setState(() => encrypt = v),
          ),
        ],
        if (type == 'sftp') ...[
          const SizedBox(height: 16),
          TextField(
            controller: privateKey,
            maxLines: 5,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: '私钥 PEM / OpenSSH（可选）',
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: passphrase,
            obscureText: true,
            decoration: const InputDecoration(labelText: '私钥口令（可选）'),
          ),
        ],
        if (busy) const LinearProgressIndicator(),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    ),
  );
}
