import 'dart:async';

import 'package:anigen/models/anime.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:anigen/widgets/player_overlay.dart';
import 'package:anigen/widgets/player_swipe.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _AudioPlayer extends Fake implements NativePlayer {
  final _events = _PlayerEvents();
  final commands = <List<String>>[];
  final opened = <Media>[];
  final selectedAudio = <AudioTrack>[];
  final selectedSubtitles = <SubtitleTrack>[];

  @override
  PlayerStream get stream => _events.stream;

  @override
  PlayerConfiguration get configuration => _events.configuration;

  @override
  PlayerState state = const PlayerState();

  void setPlaying(bool playing, {bool completed = false}) {
    state = state.copyWith(playing: playing, completed: completed);
    _events.emit(playing, completed);
  }

  void setPosition(Duration position) {
    state = state.copyWith(position: position);
    _events.positionController.add(position);
  }

  void setTracks(Tracks tracks) {
    state = state.copyWith(tracks: tracks);
    _events.tracksController.add(tracks);
  }

  @override
  Future<void> open(
    Playable playable, {
    bool play = true,
    bool synchronized = true,
  }) async {
    final media = playable as Media;
    opened.add(media);
    state = PlayerState(
      duration: const Duration(minutes: 5),
      position: media.start ?? Duration.zero,
      playing: play,
    );
  }

  @override
  Future<void> play({bool synchronized = true}) async => setPlaying(true);

  @override
  Future<void> playOrPause({
    bool notify = true,
    bool synchronized = true,
  }) async => setPlaying(!state.playing);

  @override
  Future<void> setRate(double rate, {bool synchronized = true}) async {
    state = state.copyWith(rate: rate);
  }

  @override
  Future<void> setAudioTrack(
    AudioTrack track, {
    bool synchronized = true,
  }) async {
    selectedAudio.add(track);
    state = state.copyWith(track: state.track.copyWith(audio: track));
  }

  @override
  Future<void> setSubtitleTrack(
    SubtitleTrack track, {
    bool synchronized = true,
  }) async {
    selectedSubtitles.add(track);
  }

  @override
  Future<void> setVideoTrack(
    VideoTrack track, {
    bool synchronized = true,
  }) async {
    state = state.copyWith(track: state.track.copyWith(video: track));
  }

  @override
  Future<void> command(
    List<String> command, {
    bool waitForInitialization = true,
  }) async {
    commands.add(command);
  }

  @override
  Future<void> stop({
    bool open = false,
    bool notify = true,
    bool synchronized = true,
  }) async {
    setPlaying(false);
  }

  @override
  Future<void> dispose({bool synchronized = true}) => _events.dispose();
}

class _PlayerEvents extends PlatformPlayer {
  _PlayerEvents() : super(configuration: const PlayerConfiguration());

  void emit(bool playing, bool completed) {
    playingController.add(playing);
    completedController.add(completed);
  }
}

class _VideoController extends Fake implements VideoController {
  _VideoController(this.player);

  @override
  final Player player;

  @override
  final notifier = ValueNotifier<PlatformVideoController?>(null);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _AudioPlayer native;
  late PlaybackController playback;

  const releaseIdleAudio = TargetPlatformVariant({
    TargetPlatform.macOS,
    TargetPlatform.android,
  });

  void start() {
    native = _AudioPlayer();
    playback = PlaybackController.withPlayer(Player(platformPlayer: native))
      ..title = const LibraryTitle(title: 'Test');
    native.setPlaying(true);
  }

  for (final completed in [false, true]) {
    testWidgets(
      'releases idle output once after ${completed ? 'EOF' : 'pause'}',
      (tester) async {
        start();
        native.setPlaying(false, completed: completed);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(native.commands, isEmpty);
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 5));
        expect(native.commands, [
          ['ao-reload'],
        ]);
      },
      variant: completed
          ? releaseIdleAudio
          : TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  }

  testWidgets(
    'Android does not reopen a stopped track during ordinary pause',
    (tester) async {
      start();
      native.setPlaying(false);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(native.commands, isEmpty);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('replay and close cancel a pending reload', (tester) async {
    start();
    native.setPlaying(false, completed: true);
    await tester.pump();
    native.setPlaying(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    native.setPlaying(false, completed: true);
    await tester.pump();
    await playback.close();
    await tester.pump(const Duration(seconds: 3));
    expect(native.commands, isEmpty);
  }, variant: releaseIdleAudio);

  testWidgets('loading leaves output alone', (tester) async {
    start();
    playback.isLoading = true;
    native.setPlaying(false, completed: true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    expect(native.commands, isEmpty);
  }, variant: releaseIdleAudio);

  testWidgets(
    'other platforms leave output alone',
    (tester) async {
      start();
      native.setPlaying(false, completed: true);
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(native.commands, isEmpty);
    },
    variant: TargetPlatformVariant.all(excluding: releaseIdleAudio.values),
  );

  for (final playing in [true, false]) {
    testWidgets('desktop minimize and expand preserve playing=$playing', (
      tester,
    ) async {
      final native = _AudioPlayer();
      final player = Player(platformPlayer: native);
      final playback = PlaybackController.withPlayer(player)..expand();
      final video = _VideoController(player);
      native.setPlaying(playing);
      final theme = MaterialDesktopVideoControlsThemeData(
        visibleOnMount: true,
        playAndPauseOnTap: true,
        topButtonBar: [
          MaterialCustomButton(
            icon: const Icon(Icons.keyboard_arrow_down),
            onPressed: playback.minimize,
          ),
        ],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MaterialDesktopVideoControlsTheme(
              normal: theme,
              fullscreen: theme,
              child: ListenableBuilder(
                listenable: playback,
                builder: (context, _) => PlayerSwipe(
                  onSettle: (expand, _) {
                    if (expand == false) playback.minimize();
                  },
                  child: Video(
                    controller: video,
                    wakelock: false,
                    onEnterFullscreen: () async {},
                    controls: playback.isExpanded
                        ? (state) => DesktopPlayerControls(video: state)
                        : (state) => GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: playback.expand,
                          ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final minimize = find.byIcon(Icons.keyboard_arrow_down);
      final press = await tester.startGesture(
        tester.getCenter(minimize),
        kind: PointerDeviceKind.mouse,
      );
      // The tap-down deadline elapses while the button and surface compete.
      await tester.pump(kPressTimeout + const Duration(milliseconds: 1));
      expect(native.state.playing, playing);
      expect(playback.isExpanded, isTrue);
      await press.up();
      await press.removePointer();
      await tester.pumpAndSettle();
      expect(playback.isExpanded, isFalse);
      expect(native.state.playing, playing);

      await tester.tap(find.byType(Video));
      await tester.pumpAndSettle();
      expect(playback.isExpanded, isTrue);
      expect(native.state.playing, playing);

      await tester.tap(find.byType(Video));
      await tester.pump();
      expect(native.state.playing, !playing);
      await tester.tap(find.byType(Video));
      await tester.pumpAndSettle();
      final controls = tester.element(find.byType(DesktopPlayerControls));
      expect(isFullscreen(controls), isTrue);
      expect(native.state.playing, playing);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(theme.controlsHoverDuration);
      playback.dispose();
      video.notifier.dispose();
      await player.dispose();
    });
  }

  group('episode playback', () {
    const title = LibraryTitle(title: 'Test', animeId: 'test-1', malId: 42);
    final first = Episode(number: '1', url: 'ep-1');
    final second = Episode(number: '2', url: 'ep-2');
    final library = LibraryStore.instance;
    final requests = <(String, String?, String?)>[];
    final skipRequests = <(int, int)>[];
    late DateTime now;
    late Future<Map<String, String>?> Function(String, String?) streamFor;
    late Future<List<SkipInterval>> Function(int, int) skipsFor;

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      await library.load();
      library.clearHistory();
      requests.clear();
      skipRequests.clear();
      now = DateTime.utc(2026);
      streamFor = (number, audio) async => {
        'url': 'https://cdn.test/$number-$audio.m3u8',
        'availableAudio': '["sub","dub"]',
      };
      skipsFor = (_, _) async => const [];
      native = _AudioPlayer();
      playback = PlaybackController.withPlayer(
        Player(platformPlayer: native),
        clock: () => now,
        streamFetcher: (animeId, number, {episodeId, audio}) {
          requests.add((animeId, episodeId, audio));
          return streamFor(number, audio);
        },
        skipFetcher: (malId, number) {
          skipRequests.add((malId, number));
          return skipsFor(malId, number);
        },
      );
    });

    tearDown(() async {
      await playback.close();
      await native.dispose();
      playback.dispose();
    });

    Future<void> play({LibraryTitle show = title, Episode? episode}) =>
        playback.play(
          title: show,
          episodes: [first, second],
          episode: episode ?? first,
        );

    Future<void> moveTo(int seconds) async {
      native.setPosition(Duration(seconds: seconds));
      await Future<void>.delayed(Duration.zero);
    }

    test(
      'an episode loading when TV leaves remains paused on return',
      () async {
        final stream = Completer<Map<String, String>>();
        final original = streamFor;
        streamFor = (number, audio) =>
            number == '1' ? stream.future : original(number, audio);

        final loading = play();
        await playback.setAppBackgrounded(true);
        await playback.setAppBackgrounded(false);
        stream.complete({'url': 'https://cdn.test/paused.m3u8'});
        await loading;

        expect(playback.isLoading, isFalse);
        expect(native.state.playing, isFalse);
        await playback.playNext();
        expect(native.state.playing, isTrue);
      },
    );

    test(
      'warms skips at 75 seconds and reuses an in-flight prefetch',
      () async {
        final pending = Completer<Map<String, String>>();
        final original = streamFor;
        streamFor = (number, audio) =>
            number == '2' ? pending.future : original(number, audio);

        await play();
        await moveTo(224);
        expect(requests, [('test-1', 'ep-1', 'sub')]);
        expect(skipRequests, [(42, 1)]);
        await moveTo(225);
        await moveTo(226);
        expect(skipRequests, [(42, 1), (42, 2)]);
        expect(requests, [
          ('test-1', 'ep-1', 'sub'),
          ('test-1', 'ep-2', 'sub'),
        ]);

        final next = playback.playNext();
        await Future<void>.delayed(Duration.zero);
        expect(native.opened, hasLength(1));
        pending.complete({'url': 'https://cdn.test/prefetched.m3u8'});
        await next;
        expect(native.opened.last.uri, 'https://cdn.test/prefetched.m3u8');
        expect(requests, hasLength(2));
      },
    );

    test(
      'fetches a fresh stream when the prefetch is ten minutes old',
      () async {
        await play();
        await moveTo(240);
        now = now.add(const Duration(minutes: 10));
        streamFor = (_, _) async => {'url': 'https://cdn.test/fresh.m3u8'};
        await playback.playNext();
        expect(requests, [
          ('test-1', 'ep-1', 'sub'),
          ('test-1', 'ep-2', 'sub'),
          ('test-1', 'ep-2', 'sub'),
        ]);
        expect(native.opened.last.uri, 'https://cdn.test/fresh.m3u8');
      },
    );

    test(
      'a failed prefetch is retried only when the episode is requested',
      () async {
        final original = streamFor;
        streamFor = (number, audio) async {
          if (number == '2' && requests.length == 2) {
            throw StateError('offline');
          }
          return original(number, audio);
        };
        await play();
        await moveTo(240);
        await moveTo(250);
        expect(requests, hasLength(2));
        await playback.playNext();
        expect(requests, hasLength(3));
        expect(playback.error, isNull);
        expect(native.opened.last.uri, 'https://cdn.test/2-sub.m3u8');
      },
    );

    for (final action in ['retry', 'close', 'show change']) {
      test('$action discards the prefetched stream', () async {
        await play();
        await moveTo(240);
        switch (action) {
          case 'retry':
            await playback.retry();
          case 'close':
            await playback.close();
          case 'show change':
            await play(
              show: const LibraryTitle(title: 'Other', animeId: 'other'),
            );
        }
        streamFor = (_, _) async => {
          'url': 'https://cdn.test/after-invalidation.m3u8',
        };
        await play(episode: second);
        expect(
          native.opened.last.uri,
          'https://cdn.test/after-invalidation.m3u8',
        );
      });
    }

    test(
      'switching Sub and Dub discards prefetch and keeps paused position',
      () async {
        library.setResume(false);
        await play();
        expect(playback.availableAudio, ['sub', 'dub']);
        await moveTo(240);
        await moveTo(8);
        native.state = native.state.copyWith(playing: false);
        await playback.setAudioPreference('dub');
        await library.load();
        expect(library.preferredAudio, 'dub');
        expect(playback.audio, 'dub');
        expect(native.state.playing, isFalse);
        expect(native.opened.last.start, const Duration(seconds: 8));
        await playback.setAudioPreference('sub');
        await playback.playNext();
        expect(requests, [
          ('test-1', 'ep-1', 'sub'),
          ('test-1', 'ep-2', 'sub'),
          ('test-1', 'ep-1', 'dub'),
          ('test-1', 'ep-1', 'sub'),
          ('test-1', 'ep-2', 'sub'),
        ]);
      },
    );

    test('applies stored speed, subtitles off, and audio on load', () async {
      library.setPlaybackRate(1.5);
      library.setPreferredSubtitle(null);
      library.setPreferredAudio('dub');
      await library.load();
      streamFor = (_, _) async => {
        'url': 'https://cdn.test/video.m3u8',
        'subtitle': 'https://cdn.test/en.vtt',
      };
      await play();
      await Future<void>.delayed(Duration.zero);
      expect(requests.single, ('test-1', 'ep-1', 'dub'));
      expect(native.state.rate, 1.5);
      expect(playback.subtitle, isNull);
      expect(native.selectedSubtitles, [SubtitleTrack.no()]);
      await playback.setRate(1.75);
      await playback.playNext();
      expect(native.state.rate, 1.75);
      await library.load();
      expect(library.playbackRate, 1.75);
    });

    test('offers unique video resolutions and supports switching', () async {
      await play();
      const hd = VideoTrack('1', null, null, h: 720);
      const fullHd = VideoTrack('2', null, null, h: 1080);
      native.setTracks(
        Tracks(
          video: [
            VideoTrack.auto(),
            hd,
            fullHd,
            const VideoTrack('3', null, null, h: 720),
            const VideoTrack('4', null, null),
          ],
        ),
      );
      expect(playback.videoTracks, [fullHd, hd]);
      await playback.setVideoTrack(hd);
      expect(native.state.track.video, hd);
      await playback.setVideoTrack(VideoTrack.auto());
      expect(native.state.track.video, VideoTrack.auto());
    });

    for (final audio in ['sub', 'dub']) {
      test(
        'keeps the stream’s embedded audio default in $audio mode',
        () async {
          library.setPreferredAudio(audio);
          streamFor = (_, _) async => {
            'url': 'https://cdn.test/$audio.m3u8',
            'defaultAudio': 'jpn',
          };
          const japanese = AudioTrack('1', null, 'jpn');
          const english = AudioTrack('2', null, 'en-US');
          const streamDefault = AudioTrack('3', null, null);
          await play();
          native.state = native.state.copyWith(
            track: native.state.track.copyWith(audio: streamDefault),
          );
          native.setTracks(
            const Tracks(audio: [japanese, english, streamDefault]),
          );
          await Future<void>.delayed(Duration.zero);
          expect(native.state.track.audio, streamDefault);
          expect(native.selectedAudio, isEmpty);
        },
      );
    }

    for (final caseName in ['empty', 'throws', 'no MAL ID']) {
      test('uses embedded skip times when AniSkip is $caseName', () async {
        if (caseName == 'throws') {
          skipsFor = (_, _) async => throw StateError('offline');
        }
        streamFor = (_, _) async => {
          'url': 'https://cdn.test/video.m3u8',
          'skips':
              '[{"type":"op","start":2.5,"end":90},'
              '{"type":"ed","start":240,"end":285}]',
        };
        await play(
          show: caseName == 'no MAL ID'
              ? const LibraryTitle(title: 'Test', animeId: 'test-1')
              : title,
        );
        await Future<void>.delayed(Duration.zero);
        expect(playback.skips.map((skip) => skip.type), ['op', 'ed']);
        expect(playback.skips.first.start, const Duration(milliseconds: 2500));
        expect(
          playback.skipAt(const Duration(seconds: 5))?.end,
          const Duration(seconds: 90),
        );
      });
    }

    test('reflects resolved audio when dub falls back to sub', () async {
      LibraryStore.instance.setPreferredAudio('dub');
      streamFor = (_, _) async => {
        'url': 'https://cdn.test/video.m3u8',
        'audio': 'sub',
        'availableAudio': '["sub"]',
      };
      await play();
      expect(playback.audio, 'sub');
    });

    test('merges embedded outro when AniSkip only provides intro', () async {
      skipsFor = (_, _) async => const [
        SkipInterval('op', Duration(seconds: 10), Duration(seconds: 95)),
      ];
      streamFor = (_, _) async => {
        'url': 'https://cdn.test/video.m3u8',
        'skips':
            '[{"type":"op","start":5,"end":80},'
            '{"type":"ed","start":240,"end":285},'
            '{"type":"ed","start":1200000,"end":1290000}]',
      };
      await play();
      await Future<void>.delayed(Duration.zero);
      expect(playback.skips.map((skip) => skip.type), ['op', 'ed']);
      // AniSkip wins for op; valid embedded ed fills in; out-of-range ms entry dropped.
      expect(playback.skips.first.start, const Duration(seconds: 10));
      expect(playback.skips.last.start, const Duration(seconds: 240));
    });
  });
}
