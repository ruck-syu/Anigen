import 'dart:async' show Timer, unawaited;
import 'dart:io' show Platform;
import 'dart:ui' show lerpDouble;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart' show VideoTrack;
import 'package:media_kit_video/media_kit_video.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/screens/title_screen.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:anigen/widgets/title_cards.dart';
import 'package:anigen/widgets/player_swipe.dart';

const double miniPlayerHeight = 64;

bool get _isDesktop =>
    Platform.isMacOS || Platform.isWindows || Platform.isLinux;

/// The app-wide player. [sheet] is 0 when docked as a mini player and 1 when
/// it fills the screen; the video moves smoothly between the two.
class PlayerOverlay extends StatefulWidget {
  final AnimationController sheet;

  /// Distance between the bottom of the screen and the mini player.
  final double miniBottom;

  /// Wide layouts dock the mini player in the bottom-right corner.
  final bool wide;

  final void Function(LibraryTitle title) onOpenTitle;

  const PlayerOverlay({
    super.key,
    required this.sheet,
    required this.miniBottom,
    required this.wide,
    required this.onOpenTitle,
  });

  @override
  State<PlayerOverlay> createState() => _PlayerOverlayState();
}

class _PlayerOverlayState extends State<PlayerOverlay> {
  final _playback = PlaybackController.instance;
  final _videoKey = GlobalKey<_PlayerVideoState>();
  final _playerFocus = FocusNode(debugLabel: 'Player shortcuts');
  _PlayerVideo? _video;
  double _dragExtent = 1;
  bool _panelOpen = true;
  bool _shortcutsActive = false;

  @override
  void dispose() {
    _playerFocus.dispose();
    super.dispose();
  }

  void _togglePanel() => setState(() => _panelOpen = !_panelOpen);

  void _onDragStart() {
    widget.sheet.stop();
    _dragExtent =
        ((context.size?.height ?? 600) -
                miniPlayerHeight -
                widget.miniBottom -
                8)
            .clamp(1.0, double.infinity);
  }

  void _onDragUpdate(double delta) {
    widget.sheet.value -= delta / _dragExtent;
  }

  void _settle(bool? expand, double velocity) {
    final target = expand ?? _playback.isExpanded;
    if (target != _playback.isExpanded) {
      target ? _playback.expand() : _playback.minimize();
    }
    final speed = (velocity.abs() / _dragExtent).clamp(1.5, 6.0);
    widget.sheet.fling(velocity: target ? speed : -speed);
  }

  Widget _swipe(Widget child) => PlayerSwipe(
    onStart: _onDragStart,
    onUpdate: _onDragUpdate,
    onSettle: _settle,
    child: child,
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) => AnimatedBuilder(
        animation: Listenable.merge([widget.sheet, _playback]),
        builder: (context, _) => _build(context, constraints.biggest),
      ),
    );
  }

  _PlayerVideo _videoFor(bool edgeToEdge, bool expanded) {
    final video = _video;
    if (video != null &&
        video.expanded == expanded &&
        video.edgeToEdge == edgeToEdge) {
      return video;
    }
    return _video = _PlayerVideo(
      key: _videoKey,
      expanded: expanded,
      edgeToEdge: edgeToEdge,
    );
  }

  Widget _build(BuildContext context, Size size) {
    final t = widget.sheet.value;
    final padding = MediaQuery.paddingOf(context);
    final theme = Theme.of(context);

    final miniWidth = widget.wide ? 420.0 : size.width - 16;
    final miniRect = Rect.fromLTWH(
      widget.wide ? size.width - miniWidth - 16 : 8,
      size.height - widget.miniBottom - miniPlayerHeight - 8,
      miniWidth,
      miniPlayerHeight,
    );
    final rect = Rect.lerp(miniRect, Offset.zero & size, t)!;

    // Where the video sits once expanded, relative to the overlay
    final edgeToEdge = !widget.wide && size.width > size.height;
    final sidePanel = widget.wide && _panelOpen
        ? (size.width * 0.30).clamp(320.0, 400.0)
        : 0.0;
    Rect fullVideo;
    if (edgeToEdge) {
      fullVideo = Offset.zero & size;
    } else {
      final width = size.width - sidePanel;
      final height = (width * 9 / 16).clamp(0.0, size.height * 0.7);
      fullVideo = Rect.fromLTWH(0, padding.top, width, height);
    }
    const miniVideo = Rect.fromLTWH(
      0,
      0,
      miniPlayerHeight * 16 / 9,
      miniPlayerHeight,
    );
    final video = Rect.lerp(miniVideo, fullVideo, t)!;
    final expanded = t == 1;
    final miniOpacity = (1 - t * 4).clamp(0.0, 1.0);
    final detailsOpacity = ((t - 0.5) * 2).clamp(0.0, 1.0);

    final overlay = Stack(
      children: [
        // Dim the page behind while dragging
        if (t > 0)
          Positioned.fill(
            child: IgnorePointer(
              child: ColoredBox(color: Colors.black.withValues(alpha: 0.6 * t)),
            ),
          ),
        Positioned.fromRect(
          key: const ValueKey('player'),
          rect: rect,
          child: Material(
            color: Color.lerp(
              theme.colorScheme.surfaceContainerHighest,
              theme.scaffoldBackgroundColor,
              t,
            ),
            elevation: 8 * (1 - t),
            borderRadius: BorderRadius.circular(lerpDouble(16, 0, t)!),
            clipBehavior: Clip.antiAlias,
            child: Stack(
              children: [
                if (expanded && !edgeToEdge)
                  // Status bar area above the video
                  Positioned(
                    left: 0,
                    top: 0,
                    width: fullVideo.width,
                    height: padding.top,
                    child: const ColoredBox(color: Colors.black),
                  ),
                Positioned.fromRect(
                  key: const ValueKey('video'),
                  rect: video,
                  child: _swipe(
                    GestureDetector(
                      onTap: expanded ? null : _playback.expand,
                      child: ColoredBox(
                        color: Colors.black,
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            RepaintBoundary(
                              child: _videoFor(edgeToEdge, expanded),
                            ),
                            if (_playback.isLoading || _playback.error != null)
                              _LoadingOrError(compact: !expanded),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                if (miniOpacity > 0 || !_playback.isExpanded)
                  Positioned(
                    key: const ValueKey('miniControls'),
                    left: miniVideo.width,
                    top: 0,
                    right: 0,
                    height: miniPlayerHeight,
                    child: IgnorePointer(
                      ignoring: miniOpacity == 0,
                      child: Opacity(
                        opacity: miniOpacity,
                        child: _swipe(
                          GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: _playback.expand,
                            child: const _MiniControls(),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (miniOpacity > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: miniPlayerHeight - 2,
                    height: 2,
                    child: Opacity(
                      opacity: miniOpacity,
                      child: const _MiniProgress(),
                    ),
                  ),
                if ((detailsOpacity > 0 || _playback.isExpanded) && !edgeToEdge)
                  Positioned(
                    key: const ValueKey('details'),
                    left: 0,
                    top: fullVideo.bottom,
                    width: fullVideo.width,
                    height: size.height - fullVideo.bottom,
                    child: IgnorePointer(
                      ignoring: !expanded,
                      child: Opacity(
                        opacity: detailsOpacity,
                        child: _Details(
                          showEpisodes: !widget.wide,
                          showPanel: _panelOpen ? null : _togglePanel,
                          wrapSwipe: _swipe,
                          onOpenTitle: widget.onOpenTitle,
                        ),
                      ),
                    ),
                  ),
                if (detailsOpacity > 0 && sidePanel > 0)
                  Positioned(
                    left: fullVideo.right,
                    top: padding.top,
                    width: sidePanel,
                    height: size.height - padding.top,
                    child: IgnorePointer(
                      ignoring: !expanded,
                      child: Opacity(
                        opacity: detailsOpacity,
                        child: _EpisodePanel(onClose: _togglePanel),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
    if (!_isDesktop) return overlay;
    if (expanded && !_shortcutsActive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _shortcutsActive) _playerFocus.requestFocus();
      });
    }
    _shortcutsActive = expanded;
    return Focus(
      focusNode: _playerFocus,
      autofocus: expanded,
      canRequestFocus: expanded,
      onKeyEvent: expanded
          ? (_, event) =>
                _videoKey.currentState?._handleKeyEvent(event) ??
                KeyEventResult.ignored
          : null,
      child: overlay,
    );
  }
}

class _PlayerVideo extends StatefulWidget {
  final bool expanded;

  /// The video fills the screen, so controls keep clear of the edges where
  /// Android's back and home swipes live.
  final bool edgeToEdge;

  const _PlayerVideo({
    super.key,
    required this.expanded,
    required this.edgeToEdge,
  });

  @override
  State<_PlayerVideo> createState() => _PlayerVideoState();
}

class _PlayerVideoState extends State<_PlayerVideo> {
  final _library = LibraryStore.instance;
  final _videoKey = GlobalKey<VideoState>();
  double _volumeBeforeMute = 100;
  (String, bool)? _subtitleSettings;
  late SubtitleViewConfiguration _subtitleConfiguration;

  SubtitleViewConfiguration get _subtitles {
    final settings = (_library.subtitleSize, _library.subtitleBox);
    if (settings != _subtitleSettings) {
      final (size, box) = settings;
      _subtitleConfiguration = SubtitleViewConfiguration(
        style: TextStyle(
          height: 1.4,
          fontSize: LibraryStore.subtitleSizes[size] ?? 32,
          color: Colors.white,
          backgroundColor: box ? const Color(0xaa000000) : null,
          // Without the box, an outline keeps them readable
          shadows: box
              ? null
              : const [
                  Shadow(color: Colors.black, blurRadius: 3),
                  Shadow(color: Colors.black, blurRadius: 6),
                ],
        ),
      );
      _subtitleSettings = settings;
    }
    return _subtitleConfiguration;
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: _library,
    builder: (context, _) => _buildVideo(context),
  );

  KeyEventResult _handleKeyEvent(
    KeyEvent event, {
    BuildContext? fullscreenContext,
  }) {
    final keyboard = HardwareKeyboard.instance;
    final focused = FocusManager.instance.primaryFocus?.context;
    if ((event is! KeyDownEvent && event is! KeyRepeatEvent) ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed ||
        focused?.widget is EditableText ||
        focused?.findAncestorWidgetOfExactType<EditableText>() != null) {
      return KeyEventResult.ignored;
    }

    final playback = PlaybackController.instance;
    final player = playback.player;
    final state = player.state;
    final pressed = event is KeyDownEvent;
    void seekBy(int seconds) {
      final ms = (state.position.inMilliseconds + seconds * 1000).clamp(
        0,
        state.duration.inMilliseconds,
      );
      player.seek(Duration(milliseconds: ms));
    }

    switch (event.logicalKey) {
      case LogicalKeyboardKey.space:
      case LogicalKeyboardKey.keyK:
      case LogicalKeyboardKey.mediaPlayPause:
        if (pressed) player.playOrPause();
      case LogicalKeyboardKey.mediaPlay:
        if (pressed) player.play();
      case LogicalKeyboardKey.mediaPause:
        if (pressed) player.pause();
      case LogicalKeyboardKey.arrowLeft:
        seekBy(-_library.seekSeconds);
      case LogicalKeyboardKey.arrowRight:
        seekBy(_library.seekSeconds);
      case LogicalKeyboardKey.keyJ:
        seekBy(-10);
      case LogicalKeyboardKey.keyL:
        seekBy(10);
      case LogicalKeyboardKey.arrowUp:
        player.setVolume((state.volume + 5).clamp(0.0, 100.0));
      case LogicalKeyboardKey.arrowDown:
        player.setVolume((state.volume - 5).clamp(0.0, 100.0));
      case LogicalKeyboardKey.keyM:
        if (pressed) {
          if (state.volume > 0) {
            _volumeBeforeMute = state.volume.clamp(0.0, 100.0);
            player.setVolume(0);
          } else {
            player.setVolume(_volumeBeforeMute);
          }
        }
      case LogicalKeyboardKey.keyF:
        if (pressed) {
          if (fullscreenContext != null) {
            toggleFullscreen(fullscreenContext);
          } else {
            _videoKey.currentState?.toggleFullscreen();
          }
        }
      case LogicalKeyboardKey.escape:
        if (pressed) {
          if (fullscreenContext != null) {
            exitFullscreen(fullscreenContext);
          } else {
            playback.minimize();
          }
        }
      case LogicalKeyboardKey.keyN:
      case LogicalKeyboardKey.mediaTrackNext:
        if (pressed) playback.playNext();
      case LogicalKeyboardKey.keyP:
      case LogicalKeyboardKey.mediaTrackPrevious:
        if (pressed) playback.playPrevious();
      case LogicalKeyboardKey.keyS:
        final skip = playback.skipAt(state.position);
        if (pressed && skip != null) player.seek(skip.end);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget _buildVideo(BuildContext context) {
    final playback = PlaybackController.instance;
    final seek = Duration(seconds: _library.seekSeconds);
    final minimize = MaterialCustomButton(
      icon: const Icon(Icons.keyboard_arrow_down),
      onPressed: playback.minimize,
    );
    final actions = [
      MaterialCustomButton(
        icon: const Icon(Icons.playlist_play_rounded),
        onPressed: () => showDialog<void>(
          context: context,
          builder: (dialogContext) => SafeArea(
            child: Align(
              alignment: Alignment.centerRight,
              child: SizedBox(
                width: 360,
                child: _EpisodePanel(
                  dismissOnPlay: true,
                  onClose: () => Navigator.pop(dialogContext),
                ),
              ),
            ),
          ),
        ),
      ),
      MaterialCustomButton(
        icon: const Icon(Icons.subtitles_outlined),
        onPressed: () => showSubtitleSheet(context),
      ),
      MaterialCustomButton(
        icon: const Icon(Icons.speed),
        onPressed: () => showSpeedSheet(context),
      ),
    ];

    Widget trackButton({required bool quality, bool desktop = false}) =>
        ListenableBuilder(
          listenable: playback,
          builder: (context, _) {
            final available = quality
                ? playback.videoTracks.length > 1
                : _hasAudioChoices(playback);
            if (!available) return const SizedBox.shrink();
            final label = quality ? 'Quality' : 'Audio';
            final icon = Icon(
              quality
                  ? Icons.high_quality_outlined
                  : Icons.record_voice_over_outlined,
              semanticLabel: label,
            );
            void showPicker() =>
                quality ? showQualitySheet(context) : showAudioSheet(context);
            return Tooltip(
              message: label,
              excludeFromSemantics: true,
              child: desktop
                  ? MaterialDesktopCustomButton(
                      icon: icon,
                      onPressed: showPicker,
                    )
                  : MaterialCustomButton(icon: icon, onPressed: showPicker),
            );
          },
        );
    final mobileTrackButtons = [
      trackButton(quality: true),
      trackButton(quality: false),
    ];
    List<Widget> fullscreenTopBar({required bool desktop}) => [
      Expanded(
        child: ListenableBuilder(
          listenable: playback,
          builder: (context, _) => Text(
            '${playback.title?.title ?? ''} · E${playback.episode?.number ?? ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      ...actions,
      if (!desktop) ...mobileTrackButtons,
    ];
    final primary = [
      const Spacer(flex: 2),
      MaterialCustomButton(
        iconSize: 36,
        icon: const Icon(Icons.skip_previous),
        onPressed: playback.playPrevious,
      ),
      const Spacer(),
      const MaterialPlayOrPauseButton(iconSize: 56),
      const Spacer(),
      MaterialCustomButton(
        iconSize: 36,
        icon: const Icon(Icons.skip_next),
        onPressed: playback.playNext,
      ),
      const Spacer(flex: 2),
    ];
    final bottomBar = [
      const MaterialPositionIndicator(),
      const Spacer(),
      const MaterialFullscreenButton(),
    ];
    MaterialVideoControlsThemeData controlsTheme(
      List<Widget> topButtonBar, {
      required bool edgeSafe,
    }) => MaterialVideoControlsThemeData(
      seekOnDoubleTap: true,
      seekOnDoubleTapForwardDuration: seek,
      seekOnDoubleTapBackwardDuration: seek,
      volumeGesture: false,
      brightnessGesture: false,
      speedUpOnLongPress: true,
      seekBarPositionColor: Theme.of(context).colorScheme.primary,
      seekBarThumbColor: Theme.of(context).colorScheme.primary,
      topButtonBar: topButtonBar,
      primaryButtonBar: primary,
      bottomButtonBar: bottomBar,
      // Edge to edge, keep clear of Android's back and home swipe areas and
      // give the seek bar a taller touch target.
      padding: edgeSafe ? const EdgeInsets.fromLTRB(24, 12, 24, 20) : null,
      topButtonBarMargin: EdgeInsets.symmetric(horizontal: edgeSafe ? 8 : 16),
      seekBarMargin: edgeSafe
          ? const EdgeInsets.symmetric(horizontal: 8)
          : EdgeInsets.zero,
      seekBarContainerHeight: edgeSafe ? 48 : 36,
      bottomButtonBarMargin: edgeSafe
          ? const EdgeInsets.symmetric(horizontal: 8)
          : const EdgeInsets.only(left: 16, right: 8),
    );
    List<Widget> desktopBottomBar({required bool fullscreen}) => [
      MaterialDesktopCustomButton(
        icon: const Icon(Icons.skip_previous),
        onPressed: playback.playPrevious,
      ),
      const MaterialDesktopPlayOrPauseButton(),
      MaterialDesktopCustomButton(
        icon: const Icon(Icons.skip_next),
        onPressed: playback.playNext,
      ),
      const MaterialDesktopVolumeButton(),
      const MaterialDesktopPositionIndicator(),
      const Spacer(),
      if (!fullscreen)
        MaterialDesktopCustomButton(
          icon: const Icon(Icons.subtitles_outlined),
          onPressed: () => showSubtitleSheet(context),
        ),
      trackButton(quality: true, desktop: true),
      trackButton(quality: false, desktop: true),
      const MaterialDesktopFullscreenButton(),
    ];
    final desktopTheme = MaterialDesktopVideoControlsThemeData(
      keyboardShortcuts: const {},
      seekBarPositionColor: Theme.of(context).colorScheme.primary,
      seekBarThumbColor: Theme.of(context).colorScheme.primary,
      topButtonBar: [
        minimize,
        if (widget.edgeToEdge) ...[const Spacer(), ...actions],
      ],
      bottomButtonBar: desktopBottomBar(fullscreen: false),
    );

    return MaterialVideoControlsTheme(
      normal: controlsTheme([
        minimize,
        const Spacer(),
        if (widget.edgeToEdge) ...actions,
        ...mobileTrackButtons,
      ], edgeSafe: widget.edgeToEdge),
      fullscreen: controlsTheme(
        fullscreenTopBar(desktop: false),
        edgeSafe: true,
      ),
      child: MaterialDesktopVideoControlsTheme(
        normal: desktopTheme,
        fullscreen: desktopTheme.copyWith(
          topButtonBar: fullscreenTopBar(desktop: true),
          bottomButtonBar: desktopBottomBar(fullscreen: true),
        ),
        child: Video(
          key: _videoKey,
          controller: playback.video,
          controls: _controls,
          subtitleViewConfiguration: _subtitles,
          // media_kit's Windows fullscreen keeps the title bar on a maximized
          // window; the runner's own handles that
          onEnterFullscreen: Platform.isWindows
              ? () => _setWindowsFullscreen(true)
              : defaultEnterNativeFullscreen,
          onExitFullscreen: Platform.isWindows
              ? () => _setWindowsFullscreen(false)
              : defaultExitNativeFullscreen,
        ),
      ),
    );
  }

  static const _window = MethodChannel('anigen/window');

  static Future<void> _setWindowsFullscreen(bool fullscreen) async {
    try {
      await _window.invokeMethod('setFullscreen', fullscreen);
    } catch (e) {
      debugPrint('fullscreen failed: $e');
    }
  }

  Widget _controls(VideoState state) {
    if (!mounted || !widget.expanded) return const SizedBox.shrink();
    return Builder(
      builder: (context) {
        final platform = Theme.of(context).platform;
        final controls = Stack(
          children: [
            if (platform == TargetPlatform.macOS ||
                platform == TargetPlatform.windows)
              DesktopPlayerControls(video: state)
            else
              AdaptiveVideoControls(state),
            const _SkipButtons(),
          ],
        );
        if (!isFullscreen(context)) return controls;
        final fullscreenControls = PlayerSwipe(
          onSettle: (expand, velocity) async {
            if (expand != false) return;
            await exitFullscreen(context);
            PlaybackController.instance.minimize();
          },
          child: controls,
        );
        if (!_isDesktop) return fullscreenControls;
        return Focus(
          autofocus: true,
          onKeyEvent: (_, event) =>
              _handleKeyEvent(event, fullscreenContext: context),
          child: fullscreenControls,
        );
      },
    );
  }
}

@visibleForTesting
class DesktopPlayerControls extends StatefulWidget {
  const DesktopPlayerControls({super.key, required this.video});

  final VideoState video;

  @override
  State<DesktopPlayerControls> createState() => _DesktopPlayerControlsState();
}

class _DesktopPlayerControlsState extends State<DesktopPlayerControls> {
  Timer? _doublePressWindow;

  @override
  void dispose() {
    _doublePressWindow?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = MaterialDesktopVideoControlsTheme.of(context);
    final fullscreen = isFullscreen(context);
    final data = fullscreen ? theme.fullscreen : theme.normal;
    final padding =
        data.padding ??
        (fullscreen ? MediaQuery.paddingOf(context) : EdgeInsets.zero);
    // The seek bar handles raw pointer events, so protect its area explicitly.
    final seekBarArea =
        padding.bottom +
        data.bottomButtonBarMargin.vertical +
        (data.bottomButtonBar.isEmpty ? 0.0 : data.buttonBarHeight) +
        (data.displaySeekBar ? data.seekBarContainerHeight : 0.0);

    // media_kit's onTapDown can fire before a button wins the gesture.
    // Handle completed surface taps here, including double-click fullscreen.
    return MaterialDesktopVideoControlsTheme(
      normal: theme.normal.copyWith(
        playAndPauseOnTap: false,
        toggleFullscreenOnDoublePress: false,
      ),
      fullscreen: theme.fullscreen.copyWith(
        playAndPauseOnTap: false,
        toggleFullscreenOnDoublePress: false,
      ),
      child: GestureDetector(
        excludeFromSemantics: true,
        onTapUp: (details) {
          if (details.localPosition.dy >= context.size!.height - seekBarArea) {
            return;
          }
          unawaited(widget.video.widget.controller.player.playOrPause());
          if (_doublePressWindow != null) {
            _doublePressWindow!.cancel();
            _doublePressWindow = null;
            unawaited(toggleFullscreen(context));
          } else {
            _doublePressWindow = Timer(const Duration(milliseconds: 400), () {
              _doublePressWindow = null;
            });
          }
        },
        child: MaterialDesktopVideoControls(widget.video),
      ),
    );
  }
}

/// Netflix-style "skip intro" / "next episode" buttons over the video.
class _SkipButtons extends StatelessWidget {
  const _SkipButtons();

  @override
  Widget build(BuildContext context) {
    final playback = PlaybackController.instance;
    return ListenableBuilder(
      listenable: playback,
      builder: (context, _) => StreamBuilder<Duration>(
        stream: playback.player.stream.position,
        builder: (context, snapshot) {
          if (playback.isLoading) return const SizedBox.shrink();
          final position = snapshot.data ?? playback.player.state.position;
          final duration = playback.player.state.duration;
          final skip = playback.skipAt(position);
          final next = playback.nextEpisode;
          final hasEnding = playback.skips.any((s) => s.type == 'ed');
          final nearEnd =
              duration > Duration.zero &&
              duration - position < const Duration(seconds: 90);

          Widget? button;
          if (skip?.type == 'op' && !LibraryStore.instance.autoSkipIntro) {
            button = _OverlayButton(
              icon: Icons.fast_forward,
              label: 'skip intro',
              onPressed: () => playback.player.seek(skip!.end),
            );
          } else if (next != null &&
              (skip?.type == 'ed' || (!hasEnding && nearEnd))) {
            button = _OverlayButton(
              icon: Icons.skip_next,
              label: 'next episode',
              onPressed: playback.playNext,
            );
          } else if (skip?.type == 'ed') {
            button = _OverlayButton(
              icon: Icons.fast_forward,
              label: 'skip credits',
              onPressed: () => playback.player.seek(skip!.end),
            );
          }

          return Align(
            alignment: Alignment.bottomRight,
            child: Padding(
              padding: const EdgeInsets.only(right: 16, bottom: 64),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 200),
                child: button ?? const SizedBox.shrink(),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _OverlayButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  const _OverlayButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      key: ValueKey(label),
      onPressed: onPressed,
      style: OutlinedButton.styleFrom(
        backgroundColor: Colors.black.withValues(alpha: 0.6),
        foregroundColor: Colors.white,
        side: const BorderSide(color: Colors.white70),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(4)),
      ),
      icon: Icon(icon, size: 18),
      label: Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
    );
  }
}

class _LoadingOrError extends StatelessWidget {
  final bool compact;

  const _LoadingOrError({required this.compact});

  @override
  Widget build(BuildContext context) {
    final playback = PlaybackController.instance;
    final error = playback.error;
    return Stack(
      fit: StackFit.expand,
      children: [
        Opacity(
          opacity: 0.35,
          child: NetImage(
            playback.title?.image,
            alignment: const Alignment(0, -0.4),
          ),
        ),
        Center(
          child: error == null
              ? SizedBox(
                  width: compact ? 20 : 36,
                  height: compact ? 20 : 36,
                  child: const CircularProgressIndicator(strokeWidth: 3),
                )
              : compact
              ? Icon(
                  Icons.error_outline,
                  color: Theme.of(context).colorScheme.error,
                )
              : Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        error,
                        textAlign: TextAlign.center,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 8),
                      FilledButton.icon(
                        onPressed: playback.retry,
                        icon: const Icon(Icons.refresh),
                        label: const Text('retry'),
                      ),
                    ],
                  ),
                ),
        ),
        if (!compact)
          Positioned(
            left: 4,
            top: 4,
            child: IconButton(
              icon: const Icon(Icons.keyboard_arrow_down, color: Colors.white),
              onPressed: playback.minimize,
            ),
          ),
      ],
    );
  }
}

class _MiniControls extends StatelessWidget {
  const _MiniControls();

  @override
  Widget build(BuildContext context) {
    final playback = PlaybackController.instance;
    final theme = Theme.of(context);
    return Row(
      children: [
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                playback.title?.title ?? '',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                playback.error != null
                    ? 'playback failed'
                    : 'episode ${playback.episode?.number ?? ''}',
                maxLines: 1,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        StreamBuilder<bool>(
          stream: playback.player.stream.playing,
          initialData: playback.player.state.playing,
          builder: (context, snapshot) => IconButton(
            icon: Icon(snapshot.data! ? Icons.pause : Icons.play_arrow),
            color: theme.colorScheme.onSurface,
            onPressed: playback.isLoading ? null : playback.player.playOrPause,
          ),
        ),
        IconButton(
          icon: const Icon(Icons.close),
          color: theme.colorScheme.onSurface,
          onPressed: playback.close,
        ),
        const SizedBox(width: 4),
      ],
    );
  }
}

class _MiniProgress extends StatelessWidget {
  const _MiniProgress();

  @override
  Widget build(BuildContext context) {
    final player = PlaybackController.instance.player;
    return StreamBuilder<Duration>(
      stream: player.stream.position,
      builder: (context, snapshot) {
        final duration = player.state.duration.inMilliseconds;
        final position =
            (snapshot.data ?? player.state.position).inMilliseconds;
        return LinearProgressIndicator(
          value: duration > 0 ? (position / duration).clamp(0.0, 1.0) : 0,
          backgroundColor: Colors.transparent,
          color: Theme.of(context).colorScheme.primary,
        );
      },
    );
  }
}

/// Title, actions and (on phones) the episode list under the video.
class _Details extends StatelessWidget {
  final bool showEpisodes;
  final VoidCallback? showPanel;
  final Widget Function(Widget) wrapSwipe;
  final void Function(LibraryTitle title) onOpenTitle;

  const _Details({
    required this.showEpisodes,
    required this.showPanel,
    required this.wrapSwipe,
    required this.onOpenTitle,
  });

  @override
  Widget build(BuildContext context) {
    final playback = PlaybackController.instance;
    final library = LibraryStore.instance;
    final theme = Theme.of(context);
    final title = playback.title;
    if (title == null) return const SizedBox.shrink();

    final header = wrapSwipe(
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => onOpenTitle(title),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title.title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  const Icon(Icons.chevron_right),
                ],
              ),
            ),
            const SizedBox(height: 2),
            Text(
              'Episode ${playback.episode?.number} of ${playback.episodes.length}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            ListenableBuilder(
              listenable: library,
              builder: (context, _) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    if (!showEpisodes && showPanel != null)
                      _Pill(
                        icon: Icons.playlist_play_rounded,
                        label: 'Episodes',
                        onTap: showPanel,
                      ),
                    _Pill(
                      icon: Icons.skip_previous,
                      label: 'Previous',
                      onTap: playback.previousEpisode == null
                          ? null
                          : playback.playPrevious,
                    ),
                    _Pill(
                      icon: Icons.skip_next,
                      label: 'Next',
                      onTap: playback.nextEpisode == null
                          ? null
                          : playback.playNext,
                    ),
                    _Pill(
                      icon: playback.subtitle == null
                          ? Icons.subtitles_off_outlined
                          : Icons.subtitles_outlined,
                      label: playback.subtitle == null
                          ? 'Subtitles off'
                          : playback.subtitles.length > 1
                          ? playback.subtitle!.label.toLowerCase()
                          : 'Subtitles',
                      onTap: () => showSubtitleSheet(context),
                    ),
                    _Pill(
                      icon: Icons.speed,
                      label: '${playback.rate}x',
                      onTap: () => showSpeedSheet(context),
                    ),
                    if (playback.videoTracks.length > 1)
                      _Pill(
                        icon: Icons.high_quality_outlined,
                        label: 'Quality',
                        onTap: () => showQualitySheet(context),
                      ),
                    if (_hasAudioChoices(playback))
                      _Pill(
                        icon: Icons.record_voice_over_outlined,
                        label: 'Audio',
                        onTap: () => showAudioSheet(context),
                      ),
                    _Pill(
                      icon: library.autoplay
                          ? Icons.toggle_on
                          : Icons.toggle_off,
                      label: 'Autoplay',
                      onTap: () => library.setAutoplay(!library.autoplay),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );

    if (!showEpisodes) return SingleChildScrollView(child: header);
    return Column(
      children: [
        header,
        const Divider(height: 16),
        const Expanded(child: _EpisodeList()),
      ],
    );
  }
}

class _EpisodePanel extends StatelessWidget {
  final VoidCallback onClose;
  final bool dismissOnPlay;

  const _EpisodePanel({required this.onClose, this.dismissOnPlay = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: theme.colorScheme.surfaceContainer,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(18, 12, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text('Episodes', style: theme.textTheme.titleMedium),
                ),
                IconButton(
                  tooltip: 'Close episodes',
                  onPressed: onClose,
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: _EpisodeList(onSelected: dismissOnPlay ? onClose : null),
          ),
        ],
      ),
    );
  }
}

class _EpisodeList extends StatefulWidget {
  final VoidCallback? onSelected;

  const _EpisodeList({this.onSelected});

  @override
  State<_EpisodeList> createState() => _EpisodeListState();
}

class _EpisodeListState extends State<_EpisodeList> {
  late final ScrollController _controller;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    final playback = PlaybackController.instance;
    final index = playback.episodes.indexWhere(
      (e) => e.url == playback.episode?.url,
    );
    _controller = ScrollController(
      initialScrollOffset: index > 1
          ? (index - 1) * EpisodeTile.extent(context)
          : 0,
    );
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final playback = PlaybackController.instance;
    return ListenableBuilder(
      listenable: LibraryStore.instance,
      builder: (context, _) {
        final history = LibraryStore.instance.historyFor(
          playback.title?.animeId,
        );
        final List<Episode> episodes = playback.episodes;
        return ListView.builder(
          controller: _controller,
          itemExtent: EpisodeTile.extent(context),
          padding: EdgeInsets.only(
            bottom: MediaQuery.paddingOf(context).bottom,
          ),
          itemCount: episodes.length,
          itemBuilder: (context, index) {
            final episode = episodes[index];
            return EpisodeTile(
              episode: episode,
              image: playback.title?.image,
              progress: history?.episodes[episode.number],
              isPlaying: episode.url == playback.episode?.url,
              onTap: () {
                widget.onSelected?.call();
                playback.playEpisode(episode);
              },
            );
          },
        );
      },
    );
  }
}

class _Pill extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback? onTap;

  const _Pill({required this.icon, required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ActionChip(
        avatar: Icon(icon, size: 18),
        label: Text(label),
        onPressed: onTap,
        backgroundColor: theme.colorScheme.surfaceContainerHighest,
        side: BorderSide.none,
        shape: const StadiumBorder(),
      ),
    );
  }
}

bool _hasAudioChoices(PlaybackController playback) =>
    playback.availableAudio.length > 1;

void showQualitySheet(BuildContext context) {
  _showTrackSheet(context, (context, playback) {
    final active = playback.player.state.track.video;
    return [
      const ListTile(title: Text('Quality')),
      for (final track in [VideoTrack.auto(), ...playback.videoTracks])
        _trackChoice(
          context,
          track.id == 'auto' ? 'Auto' : '${track.h}p',
          selected: active == track,
          onSelected: () => unawaited(
            playback.setVideoTrack(track).catchError((Object e) {
              debugPrint('could not change video track: $e');
            }),
          ),
        ),
    ];
  });
}

void showAudioSheet(BuildContext context) {
  _showTrackSheet(
    context,
    (context, playback) => [
      const ListTile(title: Text('Audio')),
      for (final choice in playback.availableAudio)
        _trackChoice(
          context,
          choice == 'dub' ? 'Dub' : 'Sub',
          selected: choice == playback.audio,
          onSelected: () => unawaited(
            playback.setAudioPreference(choice).catchError((Object e) {
              debugPrint('could not change audio preference: $e');
            }),
          ),
        ),
    ],
  );
}

void _showTrackSheet(
  BuildContext context,
  List<Widget> Function(BuildContext, PlaybackController) choices,
) {
  final playback = PlaybackController.instance;
  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    builder: (context) => SafeArea(
      child: ListenableBuilder(
        listenable: playback,
        builder: (context, _) =>
            ListView(shrinkWrap: true, children: choices(context, playback)),
      ),
    ),
  );
}

Widget _trackChoice(
  BuildContext context,
  String label, {
  required bool selected,
  required VoidCallback onSelected,
}) => ListTile(
  title: Text(label),
  selected: selected,
  trailing: selected ? const Icon(Icons.check) : null,
  onTap: () {
    Navigator.pop(context);
    onSelected();
  },
);

void showSpeedSheet(BuildContext context) {
  final playback = PlaybackController.instance;
  const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    builder: (context) => SafeArea(
      child: ListView(
        shrinkWrap: true,
        children: [
          const ListTile(
            tileColor: Colors.transparent,
            title: Text('playback speed'),
          ),
          for (final speed in speeds)
            ListTile(
              tileColor: Colors.transparent,
              leading: Icon(
                speed == playback.rate ? Icons.check : null,
                color: Theme.of(context).colorScheme.primary,
              ),
              title: Text('${speed}x'),
              onTap: () {
                playback.setRate(speed);
                Navigator.pop(context);
              },
            ),
        ],
      ),
    ),
  );
}

/// Which subtitles show, and how they look. The look is the same setting as
/// in settings, so it sticks.
void showSubtitleSheet(BuildContext context) {
  final playback = PlaybackController.instance;
  final library = LibraryStore.instance;
  showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => SafeArea(
      child: ListenableBuilder(
        listenable: Listenable.merge([playback, library]),
        builder: (context, _) {
          final theme = Theme.of(context);
          Widget choice(SubtitleOption? option, String label) => ListTile(
            tileColor: Colors.transparent,
            leading: Icon(
              playback.subtitle == option ? Icons.check : null,
              color: theme.colorScheme.primary,
            ),
            title: Text(label),
            onTap: () => playback.setSubtitle(option),
          );
          return ConstrainedBox(
            constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.7,
            ),
            child: ListView(
              shrinkWrap: true,
              children: [
                const ListTile(
                  tileColor: Colors.transparent,
                  title: Text('Subtitles'),
                ),
                if (playback.subtitles.isEmpty)
                  ListTile(
                    tileColor: Colors.transparent,
                    leading: const Icon(Icons.subtitles_off_outlined),
                    title: Text(
                      playback.isLoading
                          ? 'loading...'
                          : 'none for this episode',
                    ),
                  )
                else ...[
                  choice(null, 'off'),
                  for (final option in playback.subtitles)
                    choice(option, option.label.toLowerCase()),
                ],
                const Divider(),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final size in LibraryStore.subtitleSizes.keys)
                        ChoiceChip(
                          label: Text(size),
                          selected: library.subtitleSize == size,
                          onSelected: (_) => library.setSubtitleSize(size),
                        ),
                    ],
                  ),
                ),
                SwitchListTile(
                  tileColor: Colors.transparent,
                  title: const Text('background box'),
                  subtitle: library.subtitleBox
                      ? null
                      : const Text('outlined text instead'),
                  value: library.subtitleBox,
                  onChanged: library.setSubtitleBox,
                ),
              ],
            ),
          );
        },
      ),
    ),
  );
}
