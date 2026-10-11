import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:mocktail/mocktail.dart';
import 'package:imagefind_mobile/src/player_surface.dart';

class FakePlayer extends Mock implements Player {}

class FakeStreams extends Mock implements PlayerStream {}

class FakeVideoController extends Mock implements VideoController {}

void main() {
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
      await tester.tap(find.byTooltip('快进 10 秒'));
      await tester.pump();
      expect(seeks.last, const Duration(seconds: 40));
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
      await tester.pumpWidget(const SizedBox());
    },
  );
}
