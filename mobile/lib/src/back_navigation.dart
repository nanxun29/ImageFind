import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

String fallbackLocation(Uri uri) {
  final p = uri.path;
  if (p.startsWith('/offline/player/')) return '/offline/catalog';
  if (p.startsWith('/offline/catalog/')) return '/offline/catalog';
  if (p == '/offline/catalog') return '/offline';
  if (p.startsWith('/collection/') || p.startsWith('/person/'))
    return '/library';
  if (p.startsWith('/player/')) {
    final collection = uri.queryParameters['collection'];
    if (collection != null && collection.isNotEmpty) {
      return Uri(
        path: '/collection/$collection',
        queryParameters: {
          if (uri.queryParameters['parent']?.isNotEmpty == true)
            'parent': uri.queryParameters['parent']!,
        },
      ).toString();
    }
  }
  if (p.startsWith('/manage/') || p == '/favorites' || p == '/workbench')
    return '/profile';
  return '/home';
}

/// A logical parent for restored/deep-linked pages with no physical back stack.
/// Nested routes still pop normally, and fullscreen gets first refusal.
class AppBackScope extends StatefulWidget {
  const AppBackScope({
    super.key,
    required this.child,
    required this.fallback,
    this.allowExit = false,
  });
  final Widget child;
  final String fallback;
  final bool allowExit;
  static AppBackScopeState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_BackContext>()?.state;
  @override
  State<AppBackScope> createState() => AppBackScopeState();
}

class AppBackScopeState extends State<AppBackScope> {
  Future<bool> Function()? beforeBack;
  String? parentLocation;
  bool handling = false;
  Future<void> handleBack() async {
    if (handling || !mounted) return;
    handling = true;
    try {
      if (await beforeBack?.call() == true || !mounted) return;
      final router = GoRouter.of(context);
      if (!router.canPop() && !widget.allowExit) {
        router.go(parentLocation ?? widget.fallback);
      }
    } finally {
      handling = false;
    }
  }

  @override
  Widget build(BuildContext context) => _BackContext(
    state: this,
    child: PopScope(
      canPop: widget.allowExit || GoRouter.of(context).canPop(),
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(handleBack());
      },
      child: widget.child,
    ),
  );
}

class _BackContext extends InheritedWidget {
  const _BackContext({required this.state, required super.child});
  final AppBackScopeState state;
  @override
  bool updateShouldNotify(_BackContext oldWidget) => state != oldWidget.state;
}
