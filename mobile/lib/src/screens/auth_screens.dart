import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state.dart';
import '../theme.dart';

class SplashScreen extends StatelessWidget {
  const SplashScreen({super.key});
  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _AppMark(size: 58),
            const SizedBox(height: 18),
            Text('ImageFind', style: context.text.titleLarge),
            const SizedBox(height: 18),
            TextButton.icon(
              onPressed: () => context.push('/offline'),
              icon: const Icon(Icons.offline_pin_outlined),
              label: const Text('查看本机离线内容'),
            ),
            const SizedBox(
              width: 22,
              height: 22,
              child: CircularProgressIndicator(strokeWidth: 2.4),
            ),
          ],
        ),
      ),
    ),
  );
}

class ConnectScreen extends ConsumerStatefulWidget {
  const ConnectScreen({super.key});
  @override
  ConsumerState<ConnectScreen> createState() => _ConnectScreenState();
}

class _ConnectScreenState extends ConsumerState<ConnectScreen> {
  late final _controller = TextEditingController(
    text: ref.read(apiProvider).serverRoot ?? 'http://imagefind.local:8765',
  );
  bool _sameServer = false;
  final _formKey = GlobalKey<FormState>();
  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Align(
                      alignment: Alignment.centerLeft,
                      child: _AppMark(size: 52),
                    ),
                    const SizedBox(height: 32),
                    Text('连接你的媒体库', style: context.text.headlineMedium),
                    const SizedBox(height: 28),
                    TextFormField(
                      controller: _controller,
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.done,
                      autocorrect: false,
                      decoration: const InputDecoration(
                        labelText: '服务器地址',
                        hintText: 'http://192.168.1.10:8765',
                        prefixIcon: Icon(Icons.dns_outlined),
                      ),
                      validator: (value) =>
                          value == null || value.trim().isEmpty
                          ? '请输入服务器地址'
                          : null,
                      onFieldSubmitted: (_) => _connect(),
                    ),
                    if (session.error != null) ...[
                      const SizedBox(height: 12),
                      _InlineError(message: session.error!),
                    ],
                    const SizedBox(height: 18),
                    if (ref.read(apiProvider).serverRoot != null)
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('这是同一 NAS 的其他地址'),
                        value: _sameServer,
                        onChanged: session.busy
                            ? null
                            : (v) => setState(() => _sameServer = v),
                      ),
                    FilledButton(
                      onPressed: session.busy ? null : _connect,
                      child: session.busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text('检查并继续'),
                    ),
                    TextButton.icon(
                      onPressed: () => context.push('/offline'),
                      icon: const Icon(Icons.offline_pin_outlined),
                      label: const Text('查看本机离线内容'),
                    ),
                    const SizedBox(height: 22),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.shield_outlined,
                          size: 20,
                          color: context.colors.primary,
                        ),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Text(
                            '公网连接需使用 HTTPS',
                            style: context.text.bodySmall?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _connect() async {
    if (!_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    await ref
        .read(sessionProvider.notifier)
        .connect(_controller.text, sameServer: _sameServer);
  }
}

class LoginScreen extends ConsumerStatefulWidget {
  const LoginScreen({super.key});
  @override
  ConsumerState<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends ConsumerState<LoginScreen> {
  final _password = TextEditingController();
  final _confirm = TextEditingController();
  final _formKey = GlobalKey<FormState>();
  bool _remember = true;
  bool _obscure = true;
  bool _savePassword = false;
  String? _oidcName;
  bool _oidcBusy = false;
  @override
  void initState() {
    super.initState();
    _loadLoginOptions();
  }

  Future<void> _loadLoginOptions() async {
    final api = ref.read(apiProvider);
    try {
      final password = await api.savedPassword();
      if (!mounted) return;
      if (password != null)
        setState(() {
          _password.text = password;
          _savePassword = true;
        });
      final methods = await api.loginMethods();
      if (mounted && (methods['oidc'] as Map?)?['enabled'] == true)
        setState(
          () => _oidcName = '${(methods['oidc'] as Map)['name'] ?? '统一登录'}',
        );
    } catch (_) {
      /* Password login remains available when discovery fails. */
    }
  }

  @override
  void dispose() {
    _password.dispose();
    _confirm.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final setup = session.stage == SessionStage.setup;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 28),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Form(
                key: _formKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        IconButton(
                          onPressed: () => context.go('/connect'),
                          tooltip: '返回服务器设置',
                          icon: const Icon(Icons.arrow_back_ios_new_rounded),
                        ),
                        const Spacer(),
                        if (session.status?.version.isNotEmpty == true)
                          Text(
                            'ImageFind ${session.status!.version}',
                            style: context.text.bodySmall?.copyWith(
                              color: context.colors.onSurfaceVariant,
                            ),
                          ),
                      ],
                    ),
                    const SizedBox(height: 46),
                    Text(
                      setup ? '创建管理员密码' : '欢迎回来',
                      style: context.text.headlineMedium,
                    ),
                    const SizedBox(height: 9),
                    Text(
                      setup
                          ? '首次连接需要设置至少 10 个字符的管理员密码。'
                          : '使用 ImageFind 管理员密码继续。',
                      style: context.text.bodyMedium?.copyWith(
                        color: context.colors.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 26),
                    TextFormField(
                      controller: _password,
                      obscureText: _obscure,
                      autofocus: true,
                      textInputAction: setup
                          ? TextInputAction.next
                          : TextInputAction.done,
                      decoration: InputDecoration(
                        labelText: '管理员密码',
                        prefixIcon: const Icon(Icons.lock_outline_rounded),
                        suffixIcon: IconButton(
                          onPressed: () => setState(() => _obscure = !_obscure),
                          tooltip: _obscure ? '显示密码' : '隐藏密码',
                          icon: Icon(
                            _obscure
                                ? Icons.visibility_outlined
                                : Icons.visibility_off_outlined,
                          ),
                        ),
                      ),
                      validator: (value) => value == null || value.isEmpty
                          ? '请输入密码'
                          : setup && value.length < 10
                          ? '密码至少需要 10 个字符'
                          : null,
                      onFieldSubmitted: setup ? null : (_) => _authenticate(),
                    ),
                    if (setup) ...[
                      const SizedBox(height: 12),
                      TextFormField(
                        controller: _confirm,
                        obscureText: _obscure,
                        textInputAction: TextInputAction.done,
                        decoration: const InputDecoration(
                          labelText: '再次输入密码',
                          prefixIcon: Icon(Icons.verified_user_outlined),
                        ),
                        validator: (value) =>
                            value != _password.text ? '两次输入的密码不一致' : null,
                        onFieldSubmitted: (_) => _authenticate(),
                      ),
                    ],
                    const SizedBox(height: 10),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('记住此设备'),
                      subtitle: const Text('保存登录凭证并自动续期'),
                      value: _remember,
                      onChanged: (value) => setState(() => _remember = value),
                    ),
                    if (!setup) ...[
                      SwitchListTile.adaptive(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('记住密码'),

                        value: _savePassword,
                        onChanged: session.busy
                            ? null
                            : (value) => setState(() => _savePassword = value),
                      ),
                      if (_savePassword)
                        TextButton(
                          onPressed: session.busy
                              ? null
                              : () async {
                                  await ref
                                      .read(apiProvider)
                                      .rememberPassword(null);
                                  if (mounted)
                                    setState(() {
                                      _savePassword = false;
                                      _password.clear();
                                    });
                                },
                          child: const Text('忘记已保存密码'),
                        ),
                    ],
                    if (session.error != null)
                      _InlineError(message: session.error!),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: session.busy ? null : _authenticate,
                      child: session.busy
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : Text(setup ? '创建并进入' : '安全登录'),
                    ),
                    if (!setup && _oidcName != null) ...[
                      const SizedBox(height: 12),
                      OutlinedButton.icon(
                        onPressed: session.busy
                            ? null
                            : () async {
                                setState(() => _oidcBusy = true);
                                await ref
                                    .read(sessionProvider.notifier)
                                    .authenticateOidc();
                                if (mounted) setState(() => _oidcBusy = false);
                              },
                        icon: const Icon(Icons.login),
                        label: Text(_oidcName!),
                      ),
                      if (_oidcBusy)
                        TextButton(
                          onPressed: () async {
                            await ref
                                .read(sessionProvider.notifier)
                                .cancelOidc();
                            if (mounted) setState(() => _oidcBusy = false);
                          },
                          child: const Text('取消统一登录'),
                        ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _authenticate() async {
    if (!_formKey.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    final ok = await ref
        .read(sessionProvider.notifier)
        .authenticate(_password.text, remember: _remember);
    if (ok && mounted)
      await ref
          .read(apiProvider)
          .rememberPassword(_savePassword ? _password.text : null);
  }
}

class _InlineError extends StatelessWidget {
  const _InlineError({required this.message});
  final String message;
  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: context.colors.errorContainer,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.error_outline_rounded,
          size: 20,
          color: context.colors.onErrorContainer,
        ),
        const SizedBox(width: 9),
        Expanded(
          child: Text(
            message,
            style: context.text.bodySmall?.copyWith(
              color: context.colors.onErrorContainer,
            ),
          ),
        ),
      ],
    ),
  );
}

class _AppMark extends StatelessWidget {
  const _AppMark({required this.size});
  final double size;
  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      color: context.colors.primary,
      borderRadius: BorderRadius.circular(size * .28),
    ),
    alignment: Alignment.center,
    child: Text(
      'IF',
      style: TextStyle(
        color: Colors.white,
        fontWeight: FontWeight.w800,
        fontSize: size * .28,
        letterSpacing: -.4,
      ),
    ),
  );
}
