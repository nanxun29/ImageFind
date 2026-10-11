import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/api.dart';
import 'package:imagefind_mobile/src/app.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/state.dart';

/// Boots without a stored session, so the app must land on the connect screen.
class _NoSessionApi extends ImageFindApi {
  _NoSessionApi() : super(const FlutterSecureStorage());

  @override
  Future<bool> restore() async => false;
}

void main() {
  // The app root keeps the upload engine (and therefore the queue database)
  // alive, so share one in-memory database across this file's tests.
  final database = OfflineDatabase(NativeDatabase.memory());
  tearDownAll(() => database.close());

  testWidgets('cold start renders a visible screen instead of a blank frame', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiProvider.overrideWithValue(_NoSessionApi()),
          offlineDatabaseProvider.overrideWithValue(database),
        ],
        child: const ImageFindApp(),
      ),
    );
    await tester.pump();

    // Regression guard for the white-screen bug: the first frame must contain
    // the splash UI (never an empty surface).
    expect(tester.takeException(), isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('ImageFind'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('连接你的媒体库'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a failing session restore still leaves a usable screen', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          apiProvider.overrideWithValue(_FailingApi()),
          offlineDatabaseProvider.overrideWithValue(database),
        ],
        child: const ImageFindApp(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('连接你的媒体库'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// `restore()` blowing up must not leave the app stuck on the splash screen.
class _FailingApi extends ImageFindApi {
  _FailingApi() : super(const FlutterSecureStorage());

  @override
  Future<bool> restore() async => throw const ApiException('boom');
}
