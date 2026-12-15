import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_focusable.dart';

/// Full-screen playback controlled by the TV remote.
class TvPlayerScreen extends StatefulWidget {
  const TvPlayerScreen._() : playback = null, videoSurface = null;

  @visibleForTesting
  const TvPlayerScreen.test({
    super.key,
    required this.playback,
    required this.videoSurface,
  });

  final PlaybackController? playback;
  final Widget? videoSurface;

  static final _openPlayers = <NavigatorState>{};

  /// Shows the active playback session and closes it when leaving the player.
  static Future<void> open(BuildContext context) async {
    final navigator = Navigator.of(context, rootNavigator: true);
    if (!_openPlayers.add(navigator)) return;
    try {
      final route = MaterialPageRoute<void>(
        builder: (_) => const TvPlayerScreen._(),
      );
      await navigator.push(route);
    } finally {
      _openPlayers.remove(navigator);
    }
  }

  @override
  State<TvPlayerScreen> createState() => _TvPlayerScreenState();
}

enum _Panel { subtitles, audio, quality, speed, episodes }

typedef _Choice = ({
  String label,
  bool selected,
  Future<void> Function() select,
});

class _TvPlayerScreenState extends State<TvPlayerScreen>
    with WidgetsBindingObserver {
  static const _upNextWindow = Duration(seconds: 15);
  static const _controlsTimeout = Duration(seconds: 5);
  static const _seekInterval = Duration(milliseconds: 200);
  final _library = LibraryStore.instance;
  late final _playback = widget.playback ?? PlaybackController.instance;
  late final _player = _playback.player;
  late final _video = widget.videoSurface ?? _TvVideo(playback: _playback);
  final _surface = FocusNode(debugLabel: 'TV video');
  final _play = FocusNode(debugLabel: 'Play or pause');
  final _scrubber = FocusNode(debugLabel: 'Scrubber');
  final _skip = FocusNode(debugLabel: 'Skip');
  final _retry = FocusNode(debugLabel: 'Retry');
  final _controlsFocus = FocusNode(debugLabel: 'Playback controls');
  final _subscriptions = <StreamSubscription<dynamic>>[];
  // A non-null direction identifies a key press that started a seek.
  final _handledKeys = <PhysicalKeyboardKey, int?>{};
  bool _controls = false;
  bool _backgrounded = false;
  bool _restoreControls = false;
  Timer? _controlsTimer;
  _Panel? _panel;
  FocusNode? _panelReturnFocus;
  String? _episodeId;
  String? _lastError;
  bool _wasLoading = false;
  SkipInterval? _activeSkip;
  Duration? _seekTarget;
  Duration? _pendingSeek;
  Timer? _seekDispatchTimer;
  Timer? _seekPreviewTimer;
  int _seekRepeats = 0;
  int? _positionSecond;

  PlayerState get _state => _player.state;
  bool get _ready =>
      _playback.isActive && !_playback.isLoading && _playback.error == null;

  @override
  void initState() {
    super.initState();
    _episodeId = _playback.episode?.url;
    _lastError = _playback.error;
    _wasLoading = _playback.isLoading;
    _activeSkip = _playback.skipAt(_state.position);
    _playback.addListener(_onPlaybackChanged);
    _library.addListener(_onPlaybackChanged);
    _subscriptions.add(_player.stream.position.listen(_onPosition));
    for (final stream in <Stream<dynamic>>[
      _player.stream.duration,
      _player.stream.playing,
      _player.stream.buffering,
    ]) {
      _subscriptions.add(stream.listen((_) => _onPlaybackChanged()));
    }
    if (_lastError != null) _focusAfterBuild(_retry);
    final binding = WidgetsBinding.instance;
    binding.addObserver(this);
    final lifecycle = binding.lifecycleState;
    if (lifecycle != null) didChangeAppLifecycleState(lifecycle);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_backgrounded) unawaited(_playback.setAppBackgrounded(false));
    _playback.removeListener(_onPlaybackChanged);
    _library.removeListener(_onPlaybackChanged);
    for (final subscription in _subscriptions) {
      unawaited(subscription.cancel());
    }
    _controlsTimer?.cancel();
    _clearSeek();
    for (final node in [
      _surface,
      _play,
      _scrubber,
      _skip,
      _retry,
      _controlsFocus,
    ]) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      if (_backgrounded) return;
      _backgrounded = true;
      _updateControlsTimer();
      unawaited(_playback.setAppBackgrounded(true));
    } else if (state == AppLifecycleState.resumed && _backgrounded) {
      _backgrounded = false;
      unawaited(_playback.setAppBackgrounded(false));
      _restoreControls = true;
      _onPlaybackChanged();
    }
  }

  void _focusAfterBuild(FocusNode node, {bool Function()? when}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && node.context != null && (when?.call() ?? true)) {
        node.requestFocus();
      }
    });
  }

  void _onPosition(Duration position) {
    // Position events can come faster than the time labels change. Skip
    // boundaries still need to update focus as soon as playback reaches them.
    final second = position.inSeconds;
    if (second == _positionSecond &&
        (!_ready || _playback.skipAt(position) == _activeSkip)) {
      return;
    }
    _positionSecond = second;
    _onPlaybackChanged();
  }

  void _onPlaybackChanged() {
    final episodeId = _playback.episode?.url;
    final error = _playback.error;
    final loading = _playback.isLoading;
    final skip = _ready ? _playback.skipAt(_state.position) : null;
    if (episodeId != _episodeId || error != _lastError) {
      _controls = false;
      _panel = null;
      _panelReturnFocus = null;
      _clearSeek();
      _focusAfterBuild(error == null ? _surface : _retry);
    } else if (loading && !_wasLoading) {
      _clearSeek();
      _focusAfterBuild(_surface);
    } else if (_controls && _panel == null && _ready) {
      if (skip != null && skip != _activeSkip && _canFocusSkip) {
        _focusAfterBuild(_skip, when: () => _panel == null && _canFocusSkip);
      } else if (_wasLoading || (skip == null && _skip.hasFocus)) {
        _focusAfterBuild(_play);
      }
    }
    if (_restoreControls && !_backgrounded && _ready) {
      _controls = true;
      _panel = null;
      _panelReturnFocus = null;
      _restoreControls = false;
      _focusAfterBuild(_play);
    } else if (error != null) {
      _restoreControls = false;
    }
    setState(() {
      _episodeId = episodeId;
      _lastError = error;
      _wasLoading = loading;
      _activeSkip = skip;
    });
    _updateControlsTimer();
  }

  bool get _canFocusSkip => _play.hasFocus || !_controlsFocus.hasFocus;

  bool get _canAutoHide =>
      _controls &&
      _panel == null &&
      !_backgrounded &&
      _ready &&
      _state.playing &&
      !_state.buffering;

  void _updateControlsTimer({bool reset = false}) {
    final canAutoHide = _canAutoHide;
    if (reset || !canAutoHide) {
      _controlsTimer?.cancel();
      _controlsTimer = null;
    }
    if (canAutoHide) {
      _controlsTimer ??= Timer(_controlsTimeout, () {
        _controlsTimer = null;
        if (mounted && _canAutoHide) _hideControls();
      });
    }
  }

  void _showControls() {
    if (!_ready) return;
    setState(() => _controls = true);
    _focusAfterBuild(_activeSkip == null ? _play : _skip);
    _updateControlsTimer();
  }

  void _hideControls() {
    setState(() => _controls = false);
    _surface.requestFocus();
    _updateControlsTimer();
  }

  void _openPanel(_Panel panel) {
    _panelReturnFocus = FocusManager.instance.primaryFocus;
    setState(() => _panel = panel);
    _updateControlsTimer();
  }

  void _closePanel() {
    setState(() => _panel = null);
    _focusAfterBuild(_panelReturnFocus ?? _play);
    _panelReturnFocus = null;
    _updateControlsTimer();
  }

  void _back() {
    if (_panel != null) {
      _closePanel();
    } else if (_controls) {
      _hideControls();
    } else {
      Navigator.of(context).pop();
    }
  }

  void _seek(int direction, {required bool repeat}) {
    if (!_ready || _state.duration <= Duration.zero) return;
    _seekRepeats = repeat ? _seekRepeats + 1 : 0;
    final multiplier = 1 + (_seekRepeats ~/ 4).clamp(0, 3);
    final from = _seekTarget ?? _state.position;
    final delta = Duration(
      seconds: direction * _library.seekSeconds * multiplier,
    );
    final millis = (from + delta).inMilliseconds.clamp(
      0,
      _state.duration.inMilliseconds,
    );
    final target = Duration(milliseconds: millis);
    _seekPreviewTimer?.cancel();
    setState(() => _seekTarget = target);
    _pendingSeek = target;
    if (_seekDispatchTimer == null) _flushSeek();
    _seekPreviewTimer = Timer(const Duration(milliseconds: 900), () {
      if (!mounted) return;
      _flushSeek();
      setState(() => _seekTarget = null);
    });
  }

  void _flushSeek() {
    final target = _pendingSeek;
    if (target == null || !_ready) return;
    _pendingSeek = null;
    _seekDispatchTimer?.cancel();
    _seekDispatchTimer = Timer(_seekInterval, () {
      _seekDispatchTimer = null;
      if (mounted) _flushSeek();
    });
    unawaited(_player.seek(target));
  }

  void _clearSeek() {
    _seekDispatchTimer?.cancel();
    _seekDispatchTimer = null;
    _seekPreviewTimer?.cancel();
    _pendingSeek = null;
    _seekTarget = null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    _updateControlsTimer(reset: true);
    final key = event.logicalKey;
    final physicalKey = event.physicalKey;
    if (event is KeyUpEvent || event is KeyRepeatEvent) {
      if (!_handledKeys.containsKey(physicalKey)) return KeyEventResult.ignored;
      final direction = _handledKeys[physicalKey];
      if (event is KeyUpEvent) {
        _handledKeys.remove(physicalKey);
        if (direction != null) _flushSeek();
        // Keep the route focused through key-up so Android cannot redispatch it.
        if (_isBackKey(key) && !event.synthesized) _back();
      } else if (direction != null) {
        _seek(direction, repeat: true);
      }
      return KeyEventResult.handled;
    }

    final canSeekWithArrows =
        _panel == null && (!_controls || _scrubber.hasFocus);
    final direction = switch (key) {
      LogicalKeyboardKey.mediaFastForward => 1,
      LogicalKeyboardKey.mediaRewind => -1,
      LogicalKeyboardKey.arrowRight when canSeekWithArrows => 1,
      LogicalKeyboardKey.arrowLeft when canSeekWithArrows => -1,
      _ => null,
    };
    if (direction != null) {
      _seek(direction, repeat: false);
    } else if (!_handleKeyDown(key)) {
      return KeyEventResult.ignored;
    }
    _handledKeys[physicalKey] = direction;
    return KeyEventResult.handled;
  }

  bool _isBackKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.escape ||
      key == LogicalKeyboardKey.goBack ||
      key == LogicalKeyboardKey.gameButtonB;

  bool _handleKeyDown(LogicalKeyboardKey key) {
    if (_isBackKey(key)) return true;
    switch (key) {
      case LogicalKeyboardKey.mediaPlayPause:
      case LogicalKeyboardKey.mediaPlay:
      case LogicalKeyboardKey.mediaPause:
      case LogicalKeyboardKey.mediaTrackNext:
      case LogicalKeyboardKey.mediaTrackPrevious:
        if (_ready) {
          unawaited(switch (key) {
            LogicalKeyboardKey.mediaPlay => _player.play(),
            LogicalKeyboardKey.mediaPause => _player.pause(),
            LogicalKeyboardKey.mediaTrackNext => _playback.playNext(),
            LogicalKeyboardKey.mediaTrackPrevious => _playback.playPrevious(),
            _ => _player.playOrPause(),
          });
        }
        return true;
      case LogicalKeyboardKey.arrowUp:
      case LogicalKeyboardKey.arrowDown:
      case LogicalKeyboardKey.select:
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.gameButtonA:
      case LogicalKeyboardKey.contextMenu:
      case LogicalKeyboardKey.info:
        if (_ready && !_controls) {
          _showControls();
          return true;
        }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final error = _playback.error;
    final showControls = _controls && _ready;
    final next = _playback.nextEpisode;
    final remaining = _state.duration - _state.position;
    final showUpNext =
        _ready &&
        next != null &&
        _state.duration > Duration.zero &&
        remaining >= Duration.zero &&
        remaining <= _upNextWindow;
    return PopScope<void>(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) {
          unawaited(_playback.close());
        } else {
          _back();
        }
      },
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: _onKey,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Stack(
            fit: StackFit.expand,
            children: [
              Focus(
                autofocus: true,
                focusNode: _surface,
                skipTraversal: true,
                child: _video,
              ),
              if (showControls)
                const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.center,
                      end: Alignment.bottomCenter,
                      colors: [Colors.transparent, crust],
                    ),
                  ),
                ),
              if (error != null)
                _buildError(error)
              else if (_playback.isLoading || (_ready && _state.buffering))
                const Center(child: CircularProgressIndicator()),
              TvSafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(
                      alignment: Alignment.topRight,
                      child: showUpNext && _panel == null
                          ? _buildUpNext(next.number, remaining)
                          : null,
                    ),
                    const Spacer(),
                    if (showControls)
                      ExcludeFocus(
                        excluding: _panel != null,
                        child: Focus(
                          focusNode: _controlsFocus,
                          canRequestFocus: false,
                          child: _buildControls(),
                        ),
                      )
                    else if (_seekTarget case final target?)
                      Align(
                        alignment: Alignment.bottomCenter,
                        child: _SeekPreview(
                          position: target,
                          duration: _state.duration,
                        ),
                      ),
                  ],
                ),
              ),
              if (_panel case final panel?)
                _PlayerSidePanel(
                  key: ValueKey(panel),
                  heading: switch (panel) {
                    _Panel.subtitles => 'Subtitles',
                    _Panel.audio => 'Audio',
                    _Panel.quality => 'Quality',
                    _Panel.speed => 'Playback speed',
                    _Panel.episodes => 'Episodes',
                  },
                  choices: _choices(panel),
                  onSelect: _selectChoice,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildError(String error) => ColoredBox(
    color: crust,
    child: TvSafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 530),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Could not play this episode',
                style: Theme.of(context).textTheme.headlineMedium,
              ),
              const SizedBox(height: 12),
              Text(error, textAlign: TextAlign.center, style: TvStyle.detail),
              const SizedBox(height: 20),
              _PlayerButton(
                label: 'Retry',
                icon: Icons.refresh_rounded,
                focusNode: _retry,
                onSelect: () => unawaited(_playback.retry()),
              ),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _buildUpNext(String episode, Duration remaining) {
    // PlaybackController advances at EOF. The display follows media time so
    // pausing, seeking and changing speed do not leave a stale countdown.
    final seconds = (remaining.inMilliseconds / (1000 * _playback.rate)).ceil();
    return DecoratedBox(
      decoration: const BoxDecoration(color: mantle, borderRadius: cardRadius),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Up next · Episode $episode', style: TvStyle.label),
            if (_library.autoplay)
              Text('Autoplay in $seconds s', style: TvStyle.detail),
          ],
        ),
      ),
    );
  }

  Widget _buildControls() {
    final position = _seekTarget ?? _state.position;
    final duration = _state.duration;
    final progress = duration <= Duration.zero
        ? 0.0
        : (position.inMilliseconds / duration.inMilliseconds).clamp(0.0, 1.0);
    final skip = _activeSkip;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${_playback.title?.title ?? ''} · Episode ${_playback.episode?.number ?? ''}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        TvFocusable(
          focusNode: _scrubber,
          scale: 1.01,
          onSelect: _play.requestFocus,
          child: Semantics(
            label: 'Seek',
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  Text(_timestamp(position), style: TvStyle.detail),
                  const SizedBox(width: 12),
                  Expanded(
                    child: LinearProgressIndicator(
                      value: progress,
                      minHeight: 7,
                      borderRadius: cardRadius,
                      backgroundColor: panel,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Text(_timestamp(duration), style: TvStyle.detail),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 12),
        _controlRow([
          if (_playback.previousEpisode != null)
            _PlayerButton(
              label: 'Previous',
              icon: Icons.skip_previous_rounded,
              onSelect: () => unawaited(_playback.playPrevious()),
            ),
          _PlayerButton(
            label: _state.playing ? 'Pause' : 'Play',
            icon: _state.playing
                ? Icons.pause_rounded
                : Icons.play_arrow_rounded,
            focusNode: _play,
            onSelect: () => unawaited(_player.playOrPause()),
          ),
          if (_playback.nextEpisode != null)
            _PlayerButton(
              label: 'Next',
              icon: Icons.skip_next_rounded,
              onSelect: () => unawaited(_playback.playNext()),
            ),
          if (skip != null)
            _PlayerButton(
              label: skip.type == 'op' ? 'Skip intro' : 'Skip outro',
              icon: Icons.fast_forward_rounded,
              focusNode: _skip,
              onSelect: () {
                setState(_clearSeek);
                unawaited(_player.seek(skip.end));
              },
            ),
        ]),
        const SizedBox(height: 12),
        _controlRow([
          _PlayerButton(
            label: 'Subtitles',
            onSelect: () => _openPanel(_Panel.subtitles),
          ),
          _PlayerButton(
            label: 'Audio',
            onSelect: () => _openPanel(_Panel.audio),
          ),
          _PlayerButton(
            label: 'Quality',
            onSelect: () => _openPanel(_Panel.quality),
          ),
          _PlayerButton(
            label: 'Speed',
            onSelect: () => _openPanel(_Panel.speed),
          ),
          _PlayerButton(
            label: 'Episodes',
            onSelect: () => _openPanel(_Panel.episodes),
          ),
        ]),
      ],
    );
  }

  Widget _controlRow(List<Widget> controls) => FocusTraversalGroup(
    child: Wrap(spacing: 12, runSpacing: 12, children: controls),
  );

  List<_Choice> _choices(_Panel panel) {
    switch (panel) {
      case _Panel.subtitles:
        return [
          for (final option in <SubtitleOption?>[null, ..._playback.subtitles])
            (
              label: option?.label ?? 'Off',
              selected: option == _playback.subtitle,
              select: () => _playback.setSubtitle(option),
            ),
        ];
      case _Panel.audio:
        return [
          for (final audio in _playback.availableAudio)
            (
              label: audio == 'dub' ? 'Dub' : 'Sub',
              selected: audio == _playback.audio,
              select: () => _playback.setAudioPreference(audio),
            ),
        ];
      case _Panel.quality:
        return [
          for (final track in [VideoTrack.auto(), ..._playback.videoTracks])
            (
              label: track.id == 'auto' ? 'Auto' : '${track.h}p',
              selected: track.id == _state.track.video.id,
              select: () => _playback.setVideoTrack(track),
            ),
        ];
      case _Panel.speed:
        return [
          for (final rate in [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0])
            (
              label: '$rate×',
              selected: rate == _playback.rate,
              select: () => _playback.setRate(rate),
            ),
        ];
      case _Panel.episodes:
        return [
          for (final episode in _playback.episodes)
            (
              label: 'Episode ${episode.number}',
              selected: episode.url == _playback.episode?.url,
              select: () => _playback.playEpisode(episode),
            ),
        ];
    }
  }

  Future<void> _selectChoice(_Choice choice) async {
    _closePanel();
    try {
      await choice.select();
    } catch (error) {
      debugPrint('could not select ${choice.label}: $error');
    }
  }
}

String _timestamp(Duration duration) {
  final hours = duration.inHours;
  final minutes = duration.inMinutes.remainder(60);
  final seconds = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
  return hours == 0
      ? '$minutes:$seconds'
      : '$hours:${minutes.toString().padLeft(2, '0')}:$seconds';
}

class _SeekPreview extends StatelessWidget {
  const _SeekPreview({required this.position, required this.duration});

  final Duration position;
  final Duration duration;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
    decoration: const BoxDecoration(color: mantle, borderRadius: cardRadius),
    child: Text(
      '${_timestamp(position)} / ${_timestamp(duration)}',
      style: TvStyle.label,
    ),
  );
}

class _TvVideo extends StatelessWidget {
  const _TvVideo({required this.playback});

  final PlaybackController playback;

  @override
  Widget build(BuildContext context) {
    final library = LibraryStore.instance;
    return ListenableBuilder(
      listenable: library,
      builder: (context, _) => Video(
        controller: playback.video,
        controls: NoVideoControls,
        // Video enables its built-in wakelock only while the player is playing.
        subtitleViewConfiguration: SubtitleViewConfiguration(
          padding: const EdgeInsets.fromLTRB(48, 0, 48, 37),
          style: TextStyle(
            height: 1.4,
            fontSize: LibraryStore.subtitleSizes[library.subtitleSize] ?? 32,
            color: Colors.white,
            backgroundColor: library.subtitleBox
                ? const Color(0xAA000000)
                : null,
            shadows: library.subtitleBox
                ? null
                : const [
                    Shadow(color: Colors.black, blurRadius: 3),
                    Shadow(color: Colors.black, blurRadius: 6),
                  ],
          ),
        ),
      ),
    );
  }
}

class _PlayerSidePanel extends StatefulWidget {
  const _PlayerSidePanel({
    super.key,
    required this.heading,
    required this.choices,
    required this.onSelect,
  });

  final String heading;
  final List<_Choice> choices;
  final ValueChanged<_Choice> onSelect;

  @override
  State<_PlayerSidePanel> createState() => _PlayerSidePanelState();
}

class _PlayerSidePanelState extends State<_PlayerSidePanel> {
  static const _itemHeight = 56.0;
  final _initialFocus = FocusNode(debugLabel: 'Current panel choice');
  late final _initialIndex = widget.choices
      .indexWhere((choice) => choice.selected)
      .clamp(0, widget.choices.length);
  late final _scroll = ScrollController(
    initialScrollOffset: _initialIndex * _itemHeight,
  );

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _initialFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _initialFocus.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black54,
    child: TvSafeArea(
      child: Align(
        alignment: Alignment.centerRight,
        child: SizedBox(
          width: 328,
          child: Material(
            color: mantle,
            borderRadius: cardRadius,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    widget.heading,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  const SizedBox(height: 12),
                  Expanded(
                    child: FocusTraversalGroup(
                      child: ListView.builder(
                        controller: _scroll,
                        itemExtent: _itemHeight,
                        itemCount: widget.choices.length,
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        itemBuilder: (context, index) {
                          final choice = widget.choices[index];
                          return Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: _PlayerButton(
                              focusNode: index == _initialIndex
                                  ? _initialFocus
                                  : null,
                              label: choice.label,
                              icon: choice.selected
                                  ? Icons.check_rounded
                                  : null,
                              onSelect: () => widget.onSelect(choice),
                            ),
                          );
                        },
                      ),
                    ),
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

class _PlayerButton extends StatelessWidget {
  const _PlayerButton({
    required this.label,
    required this.onSelect,
    this.icon,
    this.focusNode,
  });

  final String label;
  final VoidCallback onSelect;
  final IconData? icon;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) => TvFocusable(
    focusNode: focusNode,
    onSelect: onSelect,
    child: Container(
      constraints: const BoxConstraints(minHeight: 46),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: const BoxDecoration(color: panel, borderRadius: cardRadius),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon case final icon?) ...[
            Icon(icon, size: 23),
            const SizedBox(width: 8),
          ],
          Flexible(child: Text(label, style: TvStyle.label)),
        ],
      ),
    ),
  );
}
