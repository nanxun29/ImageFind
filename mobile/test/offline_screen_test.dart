import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:imagefind_mobile/src/offline_database.dart';
import 'package:imagefind_mobile/src/screens/offline_screen.dart';
import 'package:imagefind_mobile/src/state.dart';

void main() {
  testWidgets('offline library reads local entries without calling an API', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          offlineEntriesProvider.overrideWith(
            (ref) => Stream.value([
              OfflineEntry(
                videoId: 'ready',
                title: '已下载视频',
                localPath: '/missing.mp4',
                bytesDownloaded: 100,
                status: 'completed',
                updatedAt: DateTime(2026),
              ),
              OfflineEntry(
                videoId: 'partial',
                title: '未完成视频',
                localPath: '/partial.mp4',
                bytesDownloaded: 10,
                status: 'downloading',
                updatedAt: DateTime(2026),
              ),
            ]),
          ),
          apiProvider.overrideWith(
            (ref) => throw StateError('Offline must not access the server'),
          ),
        ],
        child: const MaterialApp(home: OfflineScreen()),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('已下载视频'), findsOneWidget);
    expect(find.text('未完成视频'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
}
