import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:anigen/tv/player/tv_player_screen.dart';
import 'package:anigen/tv/tv_theme.dart';

class _Player extends PlatformPlayer {
  _Player() : super(configuration: const PlayerConfiguration()) {
    state = const PlayerState(
      duration: Duration(minutes: 2),
      position: Duration(seconds: 40),
    );
  }

  final seeks = <Duration>[];
  bool reportSeekPosition = true;
  int stops = 0;

  @override
  Future<void> seek(Duration duration) async {
    seeks.add(duration);
    if (reportSeekPosition) setPosition(duration);
  }

  void setPosition(Duration position) {
    state = state.copyWith(position: position);
    positionController.add(position);
  }

  @override
  Future<void> playOrPause() async => setPlaying(!state.playing);

  @override
  Future<void> pause({bool synchronized = true}) async => setPlaying(false);

  void setPlaying(bool playing) {
    state = state.copyWith(playing: playing);
    playingController.add(playing);
  }

  @override
  Future<void> stop() async {
    stops++;
  }
}

class _RouteObserver extends NavigatorObserver {
  int pushes = 0;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) => pushes++;
}

void main() {
  const select = LogicalKeyboardKey.select;
  const left = LogicalKeyboardKey.arrowLeft;
  const right = LogicalKeyboardKey.arrowRight;
  final episode = Episode(number: '1', url: 'first');
  late _Player player;
  late PlaybackController playback;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'settings_seek_seconds': 10});
    await LibraryStore.instance.load();
    player = _Player();
    playback = PlaybackController.withPlayer(Player(platformPlayer: player))
      ..title = const LibraryTitle(title: 'Test title', animeId: 'tv-test')
      ..episode = episode
      ..episodes = [episode, Episode(number: '2', url: 'second')];
  });

  Future<void> openPlayer(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(960, 540));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        theme: tvTheme(),
        home: const Scaffold(body: Text('Home')),
      ),
    );
    navigator.currentState!.push<void>(
      MaterialPageRoute(
        builder: (_) => TvPlayerScreen.test(
          playback: playback,
          videoSurface: const ColoredBox(color: Colors.black),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'hidden controls allow seeking with a preview and repeat acceleration',
    (tester) async {
      await openPlayer(tester);
      expect(find.text('Play'), findsNothing);

      await tester.sendKeyEvent(left);
      await tester.pump();
      expect(player.seeks.last, const Duration(seconds: 30));
      expect(find.text('0:30 / 2:00'), findsOneWidget);

      await tester.sendKeyDownEvent(right);
      for (var repeat = 0; repeat < 4; repeat++) {
        expect(await tester.sendKeyRepeatEvent(right), isTrue);
      }
      expect(player.seeks, [const Duration(seconds: 30)]);
      expect(await tester.sendKeyUpEvent(right), isTrue);
      await tester.pump();
      expect(player.seeks, [
        const Duration(seconds: 30),
        const Duration(seconds: 90),
      ]);
      expect(find.text('1:30 / 2:00'), findsOneWidget);
      expect(find.text('Play'), findsNothing);

      await tester.pump(const Duration(seconds: 1));
      expect(find.text('1:30 / 2:00'), findsNothing);
    },
  );

  testWidgets('seek taps accumulate before the player reports a new position', (
    tester,
  ) async {
    player.reportSeekPosition = false;
    await openPlayer(tester);

    for (var tap = 0; tap < 3; tap++) {
      await tester.sendKeyEvent(right);
    }
    await tester.pump();
    expect(player.seeks.last, const Duration(seconds: 70));
    expect(find.text('1:10 / 2:00'), findsOneWidget);

    await tester.sendKeyDownEvent(right);
    await tester.sendKeyRepeatEvent(right);
    await tester.pump(const Duration(milliseconds: 200));
    expect(player.seeks.last, const Duration(seconds: 90));
    await tester.sendKeyUpEvent(right);
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'Select reveals controls and then activates the focused play button',
    (tester) async {
      await openPlayer(tester);

      await tester.sendKeyEvent(select);
      await tester.pumpAndSettle();
      expect(find.text('Play'), findsOneWidget);
      expect(player.state.playing, isFalse);

      await tester.sendKeyEvent(select);
      await tester.pumpAndSettle();
      expect(find.text('Pause'), findsOneWidget);
      expect(player.state.playing, isTrue);
    },
  );

  testWidgets('Back closes the panel, hides controls and then stops playback', (
    tester,
  ) async {
    await openPlayer(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsNothing);
    expect(find.text('Play'), findsOneWidget);
    expect(player.stops, 0);

    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);
    Future<void> pressAndroidBack() async {
      const back = LogicalKeyboardKey.goBack;
      const physicalBack = PhysicalKeyboardKey.escape;
      expect(
        await tester.sendKeyDownEvent(back, physicalKey: physicalBack),
        isTrue,
      );
      expect(
        await tester.sendKeyRepeatEvent(back, physicalKey: physicalBack),
        isTrue,
      );
      await tester.pump();
      final handled = await tester.sendKeyUpEvent(
        back,
        physicalKey: physicalBack,
      );
      if (!handled) {
        await tester.binding.handlePopRoute();
      }
      await tester.pumpAndSettle();
      expect(handled, isTrue);
    }

    await pressAndroidBack();
    expect(find.text('Off'), findsNothing);
    expect(find.text('Play'), findsOneWidget);

    await pressAndroidBack();
    expect(find.text('Play'), findsNothing);
    expect(find.byType(TvPlayerScreen), findsOneWidget);
    expect(player.stops, 0);

    await pressAndroidBack();
    expect(find.text('Home'), findsOneWidget);
    expect(player.stops, 1);
    expect(playback.isActive, isFalse);
  });

  testWidgets('backgrounding pauses and returning focuses Play', (
    tester,
  ) async {
    player.setPlaying(true);
    playback.skips = const [
      SkipInterval('op', Duration(seconds: 35), Duration(seconds: 48)),
    ];
    await openPlayer(tester);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(player.state.playing, isFalse);

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(player.state.playing, isFalse);
    expect(find.text('Play'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Play or pause');
  });

  testWidgets('controls hide after idle playback and return focus to video', (
    tester,
  ) async {
    await openPlayer(tester);
    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('Play'), findsOneWidget);

    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 4));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('Pause'), findsOneWidget);

    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 6));
    expect(find.text('Off'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Pause'), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'TV video');
  });

  testWidgets('an active skip takes focus and the scrubber accepts arrows', (
    tester,
  ) async {
    playback.skips = const [
      SkipInterval('op', Duration(seconds: 35), Duration(seconds: 48)),
    ];
    await openPlayer(tester);

    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    expect(find.text('Skip intro'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Skip');

    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    expect(player.seeks.last, const Duration(seconds: 48));
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Play or pause');

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Scrubber');

    await tester.sendKeyEvent(right);
    await tester.pump();
    expect(player.seeks.last, const Duration(seconds: 58));
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('entering a skip interval leaves focus on the scrubber', (
    tester,
  ) async {
    playback.skips = const [
      SkipInterval('op', Duration(seconds: 45), Duration(seconds: 55)),
    ];
    await openPlayer(tester);
    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();

    player.setPosition(const Duration(seconds: 45));
    await tester.pumpAndSettle();
    expect(find.text('Skip intro'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'Scrubber');
  });

  testWidgets('open pushes only one TV player route per navigator', (
    tester,
  ) async {
    final navigator = GlobalKey<NavigatorState>();
    final observer = _RouteObserver();
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [observer],
        home: const SizedBox.shrink(),
      ),
    );
    final context = navigator.currentContext!;

    final first = TvPlayerScreen.open(context);
    final duplicate = TvPlayerScreen.open(context);
    expect(observer.pushes, 2);
    await duplicate;

    final cover = navigator.currentState!.push<void>(
      MaterialPageRoute(builder: (_) => const SizedBox.shrink()),
    );
    final coveredDuplicate = TvPlayerScreen.open(context);
    expect(observer.pushes, 3);
    await coveredDuplicate;
    navigator.currentState!.pop();
    await cover;
    navigator.currentState!.pop();
    await first;

    final next = TvPlayerScreen.open(context);
    expect(observer.pushes, 4);
    navigator.currentState!.pop();
    await next;
  });

  testWidgets('the episodes panel starts near the current episode', (
    tester,
  ) async {
    playback.episodes = [
      for (var i = 1; i <= 200; i++) Episode(number: '$i', url: 'ep-$i'),
    ];
    playback.episode = playback.episodes[197];
    await openPlayer(tester);

    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    for (var i = 0; i < 5; i++) {
      await tester.sendKeyEvent(right);
      await tester.pumpAndSettle();
    }
    await tester.sendKeyEvent(select);
    await tester.pumpAndSettle();
    expect(find.text('Episode 198').hitTestable(), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'Current panel choice',
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      isNot('Current panel choice'),
    );
    expect(find.text('Episode 199').hitTestable(), findsOneWidget);
  });

  testWidgets('up-next countdown respects autoplay and the playback position', (
    tester,
  ) async {
    await openPlayer(tester);
    expect(find.text('Up next · Episode 2'), findsNothing);

    player.setPosition(const Duration(seconds: 111));
    await tester.pumpAndSettle();
    expect(find.text('Up next · Episode 2'), findsOneWidget);
    expect(find.text('Autoplay in 9 s'), findsOneWidget);

    LibraryStore.instance.setAutoplay(false);
    await tester.pumpAndSettle();
    expect(find.text('Up next · Episode 2'), findsOneWidget);
    expect(find.textContaining('Autoplay in'), findsNothing);
  });
}
