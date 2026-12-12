import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';

class _AudioPlayer extends Fake implements NativePlayer {
  final _events = _PlayerEvents();
  final commands = <List<String>>[];

  @override
  PlayerStream get stream => _events.stream;

  @override
  PlayerState state = const PlayerState();

  void setPlaying(bool playing, {bool completed = false}) {
    state = state.copyWith(playing: playing, completed: completed);
    _events.emit(playing, completed);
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

void main() {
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
}
