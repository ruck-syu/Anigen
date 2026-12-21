import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/services/anilist_account.dart';
import 'package:anigen/screens/browse_screen.dart';
import 'package:anigen/screens/search_screen.dart';
import 'package:anigen/screens/profile_screen.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:anigen/widgets/player_overlay.dart';
import 'package:anigen/widgets/title_cards.dart';
import 'package:anigen/widgets/update_dialog.dart';

/// App shell. Each tab keeps its own navigation stack (so the bottom bar
/// stays put, like YouTube) and the player floats above everything, so it
/// keeps playing while the user browses.
class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen>
    with SingleTickerProviderStateMixin {
  final _feed = ValueNotifier<AniListHomeFeed?>(null);
  final _scrolling = ValueNotifier(false);
  late final Timer _updateTimer;
  final _playback = PlaybackController.instance;
  final _navigatorKeys = List.generate(3, (_) => GlobalKey<NavigatorState>());
  final _searchKey = GlobalKey<SearchScreenState>();
  late final AnimationController _sheet;
  int _index = 0;
  bool _wasActive = false;
  bool _wasExpanded = false;

  @override
  void initState() {
    super.initState();
    _sheet = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    );
    _playback.addListener(_onPlaybackChanged);
    // After the intro (1950ms), once the home feed has had a moment to load
    _updateTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) UpdateNotice.check(context);
    });
  }

  @override
  void dispose() {
    _updateTimer.cancel();
    _playback.removeListener(_onPlaybackChanged);
    _feed.dispose();
    _scrolling.dispose();
    _sheet.dispose();
    super.dispose();
  }

  void _onPlaybackChanged() {
    if (_playback.isActive != _wasActive) {
      _wasActive = _playback.isActive;
      if (!_playback.isActive) {
        _sheet.value = 0;
        _wasExpanded = false;
      }
      setState(() {});
    }
    if (!_playback.isActive) return;
    // Only react when expanded/minimized actually changes: playback notifies
    // for plenty else, and mid-swipe that would yank the sheet away.
    if (_playback.isExpanded == _wasExpanded) return;
    setState(() => _wasExpanded = _playback.isExpanded);
    final target = _wasExpanded ? 1.0 : 0.0;
    if (_sheet.value != target) {
      _sheet.animateTo(target, curve: Curves.easeOutCubic);
    }
  }

  void _selectTab(int index, {bool popToRoot = false}) {
    if (_playback.isExpanded) _playback.minimize();
    if (index == _index || popToRoot) {
      // Tapping the current tab goes back to its start
      _navigatorKeys[index].currentState?.popUntil((route) => route.isFirst);
    }
    if (index != _index) {
      _scrolling.value = false;
      setState(() => _index = index);
    }
  }

  void _focusSearch() {
    _selectTab(1, popToRoot: true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _index == 1) _searchKey.currentState?.focusSearch();
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _handleBack() {
    if (_playback.isActive && _playback.isExpanded) {
      _playback.minimize();
      return;
    }
    final navigator = _navigatorKeys[_index].currentState;
    if (navigator != null && navigator.canPop()) {
      navigator.pop();
      return;
    }
    if (_index != 0) {
      setState(() => _index = 0);
      return;
    }
    SystemNavigator.pop();
  }

  void _openTitle(LibraryTitle title) {
    _playback.minimize();
    final context = _navigatorKeys[_index].currentContext;
    if (context != null) openTitle(context, title);
  }

  Widget _buildTab(int index, Widget root) {
    return ExcludeFocus(
      excluding: index != _index,
      child: TickerMode(
        enabled: index == _index && !_playback.isExpanded,
        child: Navigator(
          key: _navigatorKeys[index],
          onGenerateRoute: (settings) =>
              MaterialPageRoute(settings: settings, builder: (context) => root),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tabs = IndexedStack(
      index: _index,
      children: [
        _buildTab(0, BrowseScreen(onFeed: (feed) => _feed.value = feed)),
        _buildTab(1, SearchScreen(key: _searchKey, feed: _feed)),
        _buildTab(2, const ProfileScreen()),
      ],
    );

    final isMac = Theme.of(context).platform == TargetPlatform.macOS;
    SingleActivator shortcut(LogicalKeyboardKey key) => SingleActivator(
      key,
      meta: isMac,
      control: !isMac,
      includeRepeats: false,
    );

    return CallbackShortcuts(
      bindings: {
        shortcut(LogicalKeyboardKey.keyK): _focusSearch,
        shortcut(LogicalKeyboardKey.digit1): () => _selectTab(0),
        shortcut(LogicalKeyboardKey.digit2): () => _selectTab(1),
        shortcut(LogicalKeyboardKey.digit3): () => _selectTab(2),
      },
      child: FocusScope(
        autofocus: true,
        skipTraversal: true,
        child: PopScope(
          canPop: false,
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop) _handleBack();
          },
          child: LayoutBuilder(
            builder: (context, constraints) =>
                constraints.maxWidth >= mediumWidth
                ? _buildWide(context, tabs, constraints.maxWidth >= wideWidth)
                : _buildNarrow(context, tabs),
          ),
        ),
      ),
    );
  }

  /// Gives the tab pages enough bottom padding to scroll clear of the
  /// floating bar and mini player, and [size] when they don't get the whole
  /// window, so their breakpoints go by the space they really have.
  Widget _withBottomInset(
    BuildContext context,
    Widget child,
    double inset, {
    Size? size,
  }) {
    final media = MediaQuery.of(context);
    return MediaQuery(
      data: media.copyWith(
        size: size,
        padding: media.padding.copyWith(bottom: inset),
        viewPadding: media.viewPadding.copyWith(bottom: inset),
      ),
      child: child,
    );
  }

  Widget _buildNarrow(BuildContext context, Widget tabs) {
    final safeArea = MediaQuery.paddingOf(context);
    final bottomGap = math.max(12.0, safeArea.bottom) - 2;
    final navTotal = _Navigation.phoneHeight + bottomGap;
    final active = _playback.isActive;

    return Scaffold(
      // The tab pages resize for the keyboard themselves; resizing here
      // too would shrink them twice and leave a black gap
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          Positioned.fill(
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                if (notification.metrics.axis != Axis.vertical) return false;
                if (notification is ScrollStartNotification) {
                  _scrolling.value = true;
                } else if (notification is ScrollEndNotification) {
                  _scrolling.value = false;
                }
                return false;
              },
              child: _withBottomInset(
                context,
                tabs,
                navTotal + (active ? miniPlayerHeight + 16 : 0),
              ),
            ),
          ),
          AnimatedBuilder(
            animation: _sheet,
            builder: (context, child) => Positioned(
              left: safeArea.left + 16,
              right: safeArea.right + 16,
              bottom: bottomGap - navTotal * _sheet.value,
              child: child!,
            ),
            child: FractionallySizedBox(
              widthFactor: _Navigation.phoneScale,
              child: Center(
                child: ValueListenableBuilder<bool>(
                  valueListenable: _scrolling,
                  builder: (context, scrolling, _) => _Navigation(
                    index: _index,
                    onSelect: _selectTab,
                    layout: _Layout.bottom,
                    scrolling: scrolling,
                  ),
                ),
              ),
            ),
          ),
          if (active)
            Positioned.fill(
              child: PlayerOverlay(
                sheet: _sheet,
                miniBottom: navTotal,
                wide: false,
                onOpenTitle: _openTitle,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildWide(BuildContext context, Widget tabs, bool wide) {
    final active = _playback.isActive;
    final platform = Theme.of(context).platform;
    final desktop =
        wide &&
        switch (platform) {
          TargetPlatform.linux ||
          TargetPlatform.macOS ||
          TargetPlatform.windows => true,
          _ => false,
        };
    final useTopBar = desktop && platform != TargetPlatform.macOS;
    final navigation = _Navigation(
      index: _index,
      onSelect: _selectTab,
      layout: switch (platform) {
        TargetPlatform.android ||
        TargetPlatform.iOS ||
        TargetPlatform.macOS => _Layout.floatingRail,
        _ => useTopBar ? _Layout.top : _Layout.rail,
      },
    );
    return Scaffold(
      resizeToAvoidBottomInset: false,
      body: Stack(
        children: [
          SafeArea(
            child: Flex(
              direction: useTopBar ? Axis.vertical : Axis.horizontal,
              children: [
                navigation,
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) => _withBottomInset(
                      context,
                      tabs,
                      active ? miniPlayerHeight + 24 : 0,
                      size: constraints.biggest,
                    ),
                  ),
                ),
              ],
            ),
          ),
          if (active)
            Positioned.fill(
              child: PlayerOverlay(
                sheet: _sheet,
                miniBottom: 8,
                wide:
                    desktop &&
                    MediaQuery.orientationOf(context) == Orientation.landscape,
                onOpenTitle: _openTitle,
              ),
            ),
        ],
      ),
    );
  }
}

enum _Layout { bottom, rail, floatingRail, top }

class _Navigation extends StatelessWidget {
  static const phoneScale = 0.95;
  static const phoneHeight = 68.0 * phoneScale;
  static const _pill = BorderRadius.all(Radius.circular(40));
  static final _frost = ImageFilter.blur(sigmaX: 10, sigmaY: 10);

  final int index;
  final ValueChanged<int> onSelect;
  final _Layout layout;
  final bool scrolling;

  const _Navigation({
    required this.index,
    required this.onSelect,
    required this.layout,
    this.scrolling = false,
  });

  static const items = [
    (Icons.home_outlined, Icons.home_rounded, 'Home'),
    (Icons.search_rounded, Icons.search_rounded, 'Search'),
    (Icons.bookmark_border_rounded, Icons.bookmark_rounded, 'My list'),
  ];

  @override
  Widget build(BuildContext context) {
    final rail = layout == _Layout.rail;
    final top = layout == _Layout.top;
    final phone = layout == _Layout.bottom;
    final floatingRail = layout == _Layout.floatingRail;
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 200);

    Widget destination(int position, {bool compact = false}) {
      final selected = index == position;
      final item = items[position];
      final color = selected ? Colors.white : const Color(0xFFCBCBD3);
      final radius = rail ? const BorderRadius.all(Radius.circular(20)) : _pill;
      final label = Text(
        item.$3,
        maxLines: 1,
        style: TextStyle(
          fontSize: phone ? 12 * phoneScale : (top ? 15 : 12),
          height: 1.2,
          color: color,
          fontWeight: FontWeight.w700,
        ),
      );
      return Semantics(
        selected: selected,
        button: true,
        child: AnimatedContainer(
          key: ValueKey(layout),
          duration: duration,
          height: phone
              ? null
              : top
              ? 48
              : compact
              ? 60
              : 72,
          width: rail ? 72 : null,
          decoration: BoxDecoration(
            color: selected && !phone && !floatingRail
                ? accent.withValues(alpha: 0.14)
                : Colors.transparent,
            borderRadius: radius,
          ),
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => onSelect(position),
              borderRadius: radius,
              child: Padding(
                padding: EdgeInsets.symmetric(
                  horizontal: top ? 20 : 4,
                  vertical: 4,
                ),
                child: Flex(
                  direction: top ? Axis.horizontal : Axis.vertical,
                  mainAxisSize: top ? MainAxisSize.min : MainAxisSize.max,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      selected ? item.$2 : item.$1,
                      color: selected ? accent : color,
                      size: phone ? 25 * phoneScale : (top ? 21 : 25),
                    ),
                    SizedBox(width: top ? 8 : 0, height: top ? 0 : 3),
                    if (top)
                      FittedBox(fit: BoxFit.scaleDown, child: label)
                    else
                      Flexible(
                        child: FittedBox(fit: BoxFit.scaleDown, child: label),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    Widget glassBar() {
      final offset = index * 2 / (items.length - 1) - 1;
      return SizedBox(
        width: floatingRail ? 68 : 360 * phoneScale,
        height: floatingRail ? 220 : phoneHeight,
        child: DecoratedBox(
          decoration: const BoxDecoration(
            borderRadius: _pill,
            boxShadow: [
              BoxShadow(
                color: Colors.black54,
                blurRadius: 18,
                offset: Offset(0, 6),
              ),
            ],
          ),
          child: ClipRRect(
            borderRadius: _pill,
            child: BackdropFilter(
              enabled: !scrolling,
              filter: _frost,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  borderRadius: _pill,
                  border: Border.all(color: Colors.white24),
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: scrolling
                        ? const [Color(0xF22A2A33), Color(0xFA0C0C12)]
                        : const [Color(0xC52A2A33), Color(0xE30C0C12)],
                  ),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    AnimatedAlign(
                      duration: duration,
                      curve: Curves.easeOutCubic,
                      alignment: floatingRail
                          ? Alignment(0, offset)
                          : AlignmentDirectional(offset, 0),
                      child: FractionallySizedBox(
                        widthFactor: floatingRail ? 1 : 1 / items.length,
                        heightFactor: floatingRail ? 1 / items.length : 1,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            borderRadius: _pill,
                            border: Border.all(color: Colors.white12),
                            gradient: const LinearGradient(
                              begin: Alignment.topLeft,
                              end: Alignment.bottomRight,
                              colors: [Color(0x35FFFFFF), Color(0x14FFFFFF)],
                            ),
                          ),
                        ),
                      ),
                    ),
                    Flex(
                      direction: floatingRail ? Axis.vertical : Axis.horizontal,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (
                          var position = 0;
                          position < items.length;
                          position++
                        )
                          Expanded(child: destination(position)),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }

    if (phone) return glassBar();
    return Material(
      color: floatingRail
          ? Colors.transparent
          : top
          ? crust
          : mantle,
      child: SizedBox(
        width: top ? null : 88,
        height: top ? 68 : null,
        child: LayoutBuilder(
          builder: (context, bounds) {
            final compact = floatingRail
                ? bounds.maxHeight < 360
                : rail && bounds.maxHeight < 460;
            final children = <Widget>[
              IconButton(
                tooltip: 'Home',
                onPressed: () => onSelect(0),
                icon: AnigenLogo(size: 29, shadow: floatingRail),
              ),
              if (top || (floatingRail && !compact))
                const Spacer()
              else
                SizedBox(height: compact ? 4 : 32),
              if (floatingRail)
                glassBar()
              else
                for (var position = 0; position < items.length; position++) ...[
                  if (position > 0) SizedBox(width: 6, height: compact ? 2 : 8),
                  destination(position, compact: compact),
                ],
              if (!compact) const Spacer() else const SizedBox(height: 4),
              ListenableBuilder(
                listenable: AniListAccount.instance,
                builder: (context, _) {
                  final avatar = AniListAccount.instance.avatar;
                  return IconButton(
                    tooltip: 'My list',
                    onPressed: () => onSelect(2),
                    icon: avatar == null
                        ? const Icon(Icons.account_circle_outlined, size: 30)
                        : ClipOval(
                            child: SizedBox.square(
                              dimension: 32,
                              child: NetImage(avatar),
                            ),
                          ),
                  );
                },
              ),
            ];
            final bar = Padding(
              padding: EdgeInsets.symmetric(
                horizontal: top ? pageGutter(bounds.maxWidth) - 8 : 0,
                vertical: compact
                    ? 6
                    : !top
                    ? 18
                    : 0,
              ),
              child: Flex(
                direction: top ? Axis.horizontal : Axis.vertical,
                mainAxisSize: compact ? MainAxisSize.min : MainAxisSize.max,
                children: children,
              ),
            );
            return compact ? SingleChildScrollView(child: bar) : bar;
          },
        ),
      ),
    );
  }
}
