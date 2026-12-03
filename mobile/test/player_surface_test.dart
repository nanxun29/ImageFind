import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:mocktail/mocktail.dart';
import 'package:imagefind_mobile/src/player_surface.dart';

class FakePlayer extends Mock implements Player {}

class FakeStreams extends Mock implements PlayerStream {}

class FakeVideoController extends Mock implements VideoController {}

void main() {
  setUpAll(() => registerFallbackValue(Duration.zero));
  testWidgets(
    'pinch transforms the picture and reset follows toolbar visibility',
    (tester) async {
      final player = FakePlayer(),
          streams = FakeStreams(),
          controller = FakeVideoController();
      when(
        () => player.state,
      ).thenReturn(const PlayerState(duration: Duration(minutes: 1)));
      when(() => player.stream).thenReturn(streams);
      when(() => streams.position).thenAnswer((_) => const Stream.empty());
      when(() => streams.playing).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffering).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffer).thenAnswer((_) => const Stream.empty());
      when(() => streams.rate).thenAnswer((_) => const Stream.empty());
      var seeks = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 400,
              child: PlayerSurface(
                player: player,
                controller: controller,
                title: '视频',
                loading: false,
                fullscreen: false,
                onBack: () {},
                onFullscreen: () {},
                onRecovery: () {},
                onSeek: (value) async {
                  seeks++;
                },
                frameBuilder: (_) => const ColoredBox(
                  key: Key('pinch-frame'),
                  color: Colors.black,
                ),
              ),
            ),
          ),
        ),
      );
      final center = tester.getCenter(
        find.byKey(const Key('player-picture-gestures')),
      );
      final left = await tester.startGesture(
        center - const Offset(40, 0),
        pointer: 1,
      );
      final right = await tester.startGesture(
        center + const Offset(40, 0),
        pointer: 2,
      );
      await tester.pump();
      await left.moveTo(center - const Offset(90, 0));
      await right.moveTo(center + const Offset(90, 0));
      await tester.pump();
      await left.up();
      await right.up();
      await tester.pump();
      final transforms = find.ancestor(
        of: find.byKey(const Key('pinch-frame')),
        matching: find.byType(Transform),
      );
      expect(
        tester.widget<Transform>(transforms.first).transform.storage[0],
        greaterThan(1),
      );
      expect(seeks, 0);
      expect(find.byTooltip('还原画面').hitTestable(), findsOneWidget);
      await tester.tap(find.byTooltip('还原画面'));
      await tester.pump();
      expect(
        tester.widget<Transform>(transforms.first).transform.storage[0],
        1,
      );
      expect(find.byTooltip('还原画面'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 500));
    },
  );
  testWidgets(
    'buffering seek keeps the requested point instead of an old decoder position',
    (tester) async {
      final player = FakePlayer(),
          streams = FakeStreams(),
          controller = FakeVideoController();
      when(() => player.state).thenReturn(
        const PlayerState(
          position: Duration(seconds: 5),
          duration: Duration(minutes: 1),
          buffering: true,
        ),
      );
      when(() => player.stream).thenReturn(streams);
      when(
        () => streams.position,
      ).thenAnswer((_) => Stream.value(const Duration(seconds: 6)));
      when(() => streams.playing).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffering).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffer).thenAnswer((_) => const Stream.empty());
      when(() => streams.rate).thenAnswer((_) => const Stream.empty());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 400,
              child: PlayerSurface(
                player: player,
                controller: controller,
                title: '视频',
                loading: false,
                fullscreen: false,
                pendingSeek: const Duration(seconds: 20),
                seeking: true,
                onBack: () {},
                onFullscreen: () {},
                onRecovery: () {},
                frameBuilder: (_) => const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.widget<Slider>(find.byType(Slider)).value, 20000);
      expect(find.text('0:20 / 1:00'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets('fullscreen quick marker follows controls and respects lock', (
    tester,
  ) async {
    final player = FakePlayer(),
        streams = FakeStreams(),
        controller = FakeVideoController();
    when(() => player.state).thenReturn(
      const PlayerState(playing: true, duration: Duration(minutes: 2)),
    );
    when(() => player.stream).thenReturn(streams);
    when(() => streams.position).thenAnswer((_) => const Stream.empty());
    when(() => streams.playing).thenAnswer((_) => const Stream.empty());
    when(() => streams.buffering).thenAnswer((_) => const Stream.empty());
    when(() => streams.buffer).thenAnswer((_) => const Stream.empty());
    when(() => streams.rate).thenAnswer((_) => const Stream.empty());
    var marked = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            height: 390,
            child: PlayerSurface(
              player: player,
              controller: controller,
              title: '视频',
              loading: false,
              fullscreen: true,
              onBack: () {},
              onFullscreen: () {},
              onRecovery: () {},
              onQuickMarker: () => marked++,
              frameBuilder: (_) => const ColoredBox(
                key: Key('marker-frame'),
                color: Colors.black,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byTooltip('快速标记当前时间'), findsOneWidget);
    await tester.tap(find.byTooltip('快速标记当前时间'));
    expect(marked, 1);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.byTooltip('快速标记当前时间'), findsNothing);
    await tester.tap(find.byKey(const Key('marker-frame')));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('锁定播放器'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('快速标记当前时间'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'lock blocks playback gestures and buffering hides center controls',
    (tester) async {
      final player = FakePlayer(),
          streams = FakeStreams(),
          controller = FakeVideoController();
      final buffering = StreamController<bool>.broadcast();
      addTearDown(buffering.close);
      var state = const PlayerState(
        playing: true,
        duration: Duration(minutes: 2),
      );
      when(() => player.state).thenAnswer((_) => state);
      when(() => player.stream).thenReturn(streams);
      when(() => streams.position).thenAnswer((_) => const Stream.empty());
      when(() => streams.playing).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffering).thenAnswer((_) => buffering.stream);
      when(() => streams.buffer).thenAnswer((_) => const Stream.empty());
      when(() => streams.rate).thenAnswer((_) => const Stream.empty());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 390,
              height: 300,
              child: PlayerSurface(
                player: player,
                controller: controller,
                title: '测试视频',
                loading: false,
                fullscreen: false,
                onFullscreen: () {},
                onBack: () {},
                onRecovery: () {},
                frameBuilder: (_) => const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.tap(find.byTooltip('锁定播放器'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(180, 150));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tapAt(const Offset(180, 150));
      await tester.pump();
      verifyNever(() => player.playOrPause());
      verifyNever(() => player.seek(any()));
      await tester.tap(find.byTooltip('解锁播放器'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('锁定播放器'), findsOneWidget);
      state = const PlayerState(
        playing: true,
        buffering: true,
        duration: Duration(minutes: 2),
      );
      buffering.add(true);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.text('正在缓冲'), findsNothing);
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.text('正在缓冲'), findsOneWidget);
      expect(find.byTooltip('后退 10 秒'), findsNothing);
      expect(find.byTooltip('快进 10 秒'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'short portrait surface keeps transport and settings inside bounds',
    (tester) async {
      final player = FakePlayer(),
          streams = FakeStreams(),
          controller = FakeVideoController();
      when(() => player.state).thenReturn(
        const PlayerState(
          playing: false,
          duration: Duration(hours: 6),
          position: Duration(hours: 1),
        ),
      );
      when(() => player.stream).thenReturn(streams);
      when(() => streams.position).thenAnswer((_) => const Stream.empty());
      when(() => streams.playing).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffering).thenAnswer((_) => const Stream.empty());
      var full = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 280,
              height: 180,
              child: PlayerSurface(
                player: player,
                controller: controller,
                title: '竖屏视频',
                loading: false,
                fullscreen: false,
                onBack: () {},
                onFullscreen: () => full = true,
                onRecovery: () {},
                frameBuilder: (_) => const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      final bounds = tester.getRect(find.byType(PlayerSurface));
      final fullscreen = tester.getRect(find.byTooltip('全屏'));
      expect(bounds.contains(fullscreen.center), isTrue);
      final play = tester.getRect(find.byTooltip('播放'));
      final slider = tester.getRect(find.byType(Slider));
      expect(play.top, greaterThanOrEqualTo(slider.bottom));
      expect(bounds.contains(play.center), isTrue);
      await tester.tap(find.byTooltip('全屏'));
      expect(full, isTrue);
      await tester.tap(find.byTooltip('更多播放设置'));
      await tester.pumpAndSettle();
      expect(find.text('画面设置'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'hidden controls detach position updates and reconnect when shown',
    (tester) async {
      var listeners = 0;
      final positions = StreamController<Duration>.broadcast(
        onListen: () => listeners++,
        onCancel: () => listeners--,
      );
      final player = FakePlayer(),
          streams = FakeStreams(),
          controller = FakeVideoController();
      when(() => player.state).thenReturn(
        const PlayerState(playing: true, duration: Duration(hours: 1)),
      );
      when(() => player.stream).thenReturn(streams);
      when(() => streams.position).thenAnswer((_) => positions.stream);
      when(() => streams.playing).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffering).thenAnswer((_) => const Stream.empty());
      when(() => streams.rate).thenAnswer((_) => const Stream.empty());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 300,
              child: PlayerSurface(
                player: player,
                controller: controller,
                title: 'long',
                loading: false,
                fullscreen: false,
                onBack: () {},
                onFullscreen: () {},
                onRecovery: () {},
                frameBuilder: (_) => const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(listeners, 1);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(listeners, 0);
      await tester.tapAt(const Offset(400, 150));
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pump();
      expect(listeners, 1);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(listeners, 0);
      unawaited(positions.close());
      await tester.pump();
    },
  );

  testWidgets(
    'buffer feedback avoids estimated percentages and information stays in player',
    (tester) async {
      final player = FakePlayer(),
          streams = FakeStreams(),
          controller = FakeVideoController();
      when(() => player.state).thenReturn(
        const PlayerState(
          playing: true,
          buffering: true,
          position: Duration(seconds: 5),
          buffer: Duration(seconds: 13),
          duration: Duration(hours: 1),
        ),
      );
      when(() => player.stream).thenReturn(streams);
      when(() => streams.position).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffer).thenAnswer((_) => const Stream.empty());
      when(() => streams.playing).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffering).thenAnswer((_) => const Stream.empty());
      when(() => streams.rate).thenAnswer((_) => const Stream.empty());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 390,
              height: 240,
              child: PlayerSurface(
                player: player,
                controller: controller,
                title: '长视频',
                loading: false,
                fullscreen: false,
                onBack: () {},
                onFullscreen: () {},
                onRecovery: () {},
                information: () => {
                  '播放方式': '直链',
                  '当前播放地址': 'https://media.example.test/long.mp4',
                },
                frameBuilder: (_) => const ColoredBox(color: Colors.black),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
      expect(find.text('正在缓冲'), findsOneWidget);
      expect(find.text('缓冲 99%'), findsNothing);
      await tester.tap(find.byTooltip('更多播放设置'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      await tester.tap(find.text('播放信息'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text('视频与播放信息'), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pump();
      expect(find.text('视频与播放信息'), findsNothing);
      expect(find.byType(PlayerSurface), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final scale in [1.0, 2.0])
    testWidgets('collection, quality and timeline fit text scale $scale', (
      tester,
    ) async {
      tester.view.physicalSize = Size(scale == 1 ? 320 : 430, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final player = FakePlayer(),
          streams = FakeStreams(),
          controller = FakeVideoController();
      when(() => player.state).thenReturn(
        const PlayerState(
          playing: false,
          duration: Duration(seconds: 120),
          position: Duration(seconds: 30),
        ),
      );
      when(() => player.stream).thenReturn(streams);
      when(() => streams.playing).thenAnswer((_) => const Stream.empty());
      when(() => streams.position).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffering).thenAnswer((_) => const Stream.empty());
      when(() => streams.rate).thenAnswer((_) => const Stream.empty());
      String? route, quality;
      Duration? seek;
      var next = 0;
      var fit = BoxFit.contain;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: child!,
          ),
          home: Scaffold(
            body: SizedBox(
              height: 260,
              child: PlayerSurface(
                player: player,
                controller: controller,
                title: '合集视频',
                loading: false,
                fullscreen: false,
                onBack: () {},
                onRecovery: () {},
                onFullscreen: () {},
                collectionPlayback: true,
                onNext: () => next++,
                qualityOptions: const ['original', '720p', '480p'],
                onQuality: (value) => quality = value,
                positionOffsetMs: 60000,
                knownDurationMs: 120000,
                onSeek: (value) async {
                  seek = value;
                },
                routeLabel: '直连',
                onRoute: (value) => route = value,
                frameBuilder: (value) {
                  fit = value;
                  return const ColoredBox(color: Colors.blueGrey);
                },
              ),
            ),
          ),
        ),
      );
      expect(find.byTooltip('上一集'), findsOneWidget);
      final playRect = tester.getRect(find.byTooltip('播放'));
      final nextRect = tester.getRect(find.byTooltip('下一集'));
      expect(nextRect.left, greaterThanOrEqualTo(playRect.right));
      expect(nextRect.center.dy, playRect.center.dy);
      await tester.tap(find.byTooltip('下一集'));
      expect(next, 1);
      await tester.tap(find.byTooltip('播放线路：直连'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('服务端中转'));
      await tester.pumpAndSettle();
      expect(route, 'proxy');
      expect(find.text('1:30 / 2:00'), findsOneWidget);
      await tester.tap(find.byTooltip('更多播放设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('画质'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('720P'));
      await tester.pumpAndSettle();
      expect(quality, '720p');
      tester.widget<Slider>(find.byType(Slider).first).onChangeEnd!(110000);
      await tester.pump();
      expect(seek, const Duration(seconds: 110));
      await tester.tap(find.byTooltip('更多播放设置'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('画面设置'));
      await tester.tap(find.text('画面设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('顺时针旋转 90° · 当前 0°'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns,
        1,
      );
      await tester.tap(find.text('拉伸'));
      await tester.pumpAndSettle();
      expect(fit, BoxFit.fill);
      await tester.tap(find.text('铺满'));
      await tester.pumpAndSettle();
      expect(fit, BoxFit.cover);
      expect(
        tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns,
        1,
      );
      await tester.ensureVisible(find.text('重置画面'));
      await tester.tap(find.text('重置画面'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns,
        0,
      );
      expect(fit, BoxFit.contain);
      await tester.ensureVisible(find.text('自定义'));
      await tester.tap(find.text('自定义'));
      await tester.pumpAndSettle();
      expect(fit, BoxFit.contain);
      expect(find.text('缩放 100%'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

  test('seeking clamps to the media endpoints', () {
    expect(
      boundedSeek(
        const Duration(seconds: 4),
        const Duration(seconds: -10),
        const Duration(seconds: 90),
      ),
      Duration.zero,
    );
    expect(
      boundedSeek(
        const Duration(seconds: 88),
        const Duration(seconds: 10),
        const Duration(seconds: 90),
      ),
      const Duration(seconds: 90),
    );
  });
  testWidgets(
    'player controls support seeking, speed, hold speed and fullscreen without layout overflow',
    (tester) async {
      final player = FakePlayer();
      final streams = FakeStreams();
      final controller = FakeVideoController();
      final seeks = <Duration>[];
      final rates = <double>[];
      final levels = <double>[];
      final displayCalls = <MethodCall>[];
      const display = MethodChannel('imagefind/display');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(display, (
        call,
      ) async {
        displayCalls.add(call);
        return call.method == 'brightness' ? .5 : null;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          display,
          null,
        ),
      );
      when(() => player.setVolume(any())).thenAnswer((call) async {
        levels.add(call.positionalArguments.first as double);
      });
      when(() => player.state).thenReturn(
        const PlayerState(
          playing: true,
          duration: Duration(seconds: 120),
          position: Duration(seconds: 30),
          rate: 1.5,
        ),
      );
      when(() => player.stream).thenReturn(streams);
      when(() => streams.playing).thenAnswer((_) => const Stream.empty());
      when(() => streams.position).thenAnswer((_) => const Stream.empty());
      when(() => streams.buffering).thenAnswer((_) => const Stream.empty());
      when(() => streams.rate).thenAnswer((_) => const Stream.empty());
      registerFallbackValue(Duration.zero);
      when(() => player.seek(any())).thenAnswer((call) async {
        seeks.add(call.positionalArguments.first as Duration);
      });
      when(() => player.setRate(any())).thenAnswer((call) async {
        rates.add(call.positionalArguments.first as double);
      });
      var fullscreen = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 260,
              child: PlayerSurface(
                player: player,
                controller: controller,
                title: '长视频标题'.padRight(120, '长'),
                loading: false,
                fullscreen: false,
                onBack: () {},
                onRecovery: () {},
                onFullscreen: () => fullscreen++,
                frameBuilder: (_) =>
                    const ColoredBox(key: Key('frame'), color: Colors.blueGrey),
              ),
            ),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(find.byTooltip('快进 10 秒'), findsNothing);
      expect(find.byTooltip('后退 10 秒'), findsNothing);
      final swipe = await tester.startGesture(const Offset(180, 105));
      await swipe.moveBy(const Offset(30, 0));
      await tester.pump();
      await swipe.moveBy(const Offset(80, 0));
      await tester.pump();
      expect(seeks, isEmpty, reason: 'Only seek when the gesture ends');
      await swipe.up();
      await tester.pump();
      expect(seeks.single, greaterThan(const Duration(seconds: 30)));
      await tester.tap(find.byTooltip('全屏'));
      expect(fullscreen, 1);
      final slider = tester.widget<Slider>(find.byType(Slider));
      slider.onChangeStart!(40000);
      slider.onChanged!(50000);
      slider.onChanged!(60000);
      expect(
        seeks.length,
        1,
        reason: 'Scrubbing must not flood the decoder with seeks',
      );
      slider.onChangeEnd!(60000);
      await tester.pump();
      expect(seeks.last, const Duration(seconds: 60));
      // The picture remains interactive between the top and bottom controls.
      final gesture = await tester.startGesture(const Offset(80, 105));
      await tester.pump(const Duration(milliseconds: 650));
      expect(rates.last, 2);
      await gesture.up();
      await tester.pump();
      expect(rates.last, 1.5);
      final seekCount = seeks.length;
      final volume = await tester.startGesture(const Offset(650, 140));
      await volume.moveBy(const Offset(0, 25));
      await tester.pump();
      await volume.moveBy(const Offset(0, 35));
      await volume.up();
      await tester.pump(const Duration(milliseconds: 60));
      expect(levels, isNotEmpty);
      expect(levels.last, inInclusiveRange(0, 100));
      final brightness = await tester.startGesture(const Offset(180, 140));
      await brightness.moveBy(const Offset(0, -25));
      await tester.pump();
      await brightness.moveBy(const Offset(0, -35));
      await brightness.up();
      await tester.pump(const Duration(milliseconds: 60));
      expect(
        displayCalls.where((c) => c.method == 'setBrightness'),
        isNotEmpty,
      );
      expect(
        seeks.length,
        seekCount,
        reason: 'Vertical gestures must never seek',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      expect(displayCalls.last.method, 'restoreBrightness');
    },
  );
}
