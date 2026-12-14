import 'dart:async';
import 'package:anigen/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/screens/genre_anime_screen.dart';
import 'package:anigen/screens/schedule_screen.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/widgets/hero_artwork.dart';
import 'package:anigen/widgets/title_cards.dart';

/// Home tab: featured titles up top, then rows of shows.
class BrowseScreen extends StatefulWidget {
  final ValueChanged<AniListHomeFeed>? onFeed;
  const BrowseScreen({super.key, this.onFeed});

  @override
  State<BrowseScreen> createState() => _BrowseScreenState();
}

class _BrowseScreenState extends State<BrowseScreen> {
  final _anilist = AniListProvider();
  final _scroll = ScrollController();
  final _barOpacity = ValueNotifier<double>(0);

  List<AniListMedia> _season = [];
  List<AniListMedia> _top = [];
  List<AniListMedia> _airing = [];
  List<AniListMedia> _popular = [];
  List<AniListMedia> _movies = [];
  List<AniListMedia> _upcoming = [];
  List<String> _genres = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(() {
      final remaining = featureHeight(context) - _scroll.offset;
      final barHeight = MediaQuery.paddingOf(context).top + kToolbarHeight;
      _barOpacity.value = ((barHeight + 100 - remaining) / 100).clamp(0.0, 1.0);
    });
    _loadData();
  }

  @override
  void dispose() {
    _scroll.dispose();
    _barOpacity.dispose();
    super.dispose();
  }

  /// Every row comes from a single AniList request, so the whole page
  /// arrives at once instead of trickling in one call at a time.
  Future<void> _loadData({bool refresh = false}) async {
    setState(() {
      _isLoading = true;
      _error = null;
    });
    try {
      final feed = await _anilist.getHomeFeed(
        refresh: refresh,
        // An hour-old feed shows at once; the fresh one swaps in here,
        // leaving the scroll position alone
        onUpdate: _showFeed,
      );
      _showFeed(feed);
    } catch (e) {
      debugPrint('browse: $e');
      if (!mounted) return;
      setState(() {
        _error = e.toString().replaceFirst('Exception: ', '');
        _isLoading = false;
      });
    }
  }

  void _showFeed(AniListHomeFeed feed) {
    if (!mounted) return;
    widget.onFeed?.call(feed);
    setState(() {
      _season = feed.season;
      _top = feed.top;
      _airing = feed.airing;
      _popular = feed.popular;
      _movies = feed.movies;
      _upcoming = feed.upcoming;
      _genres = feed.genres;
      _isLoading = false;
      _error = null;
    });
  }

  List<AniListMedia> get _featured {
    final candidates = (_season.isNotEmpty ? _season : _top)
        .where((a) => a.description != null && (a.score ?? 0) > 0)
        .take(8)
        .toList();
    if (candidates.isEmpty) return candidates;
    // A different one first each day
    final start = DateTime.now().day % candidates.length;
    return [...candidates.skip(start), ...candidates.take(start)];
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= mediumWidth;
    final phone =
        MediaQueryData.fromView(View.of(context)).size.width < mediumWidth;
    final padding = pageGutter(width);
    final columns = (width / 170).round().clamp(4, 12);
    final posterWidth = wide
        ? (width - 2 * padding - (columns - 1) * 10) / columns
        : 112.0;
    final posterRowHeight =
        posterWidth * 1.5 +
        8 +
        MediaQuery.textScalerOf(context).scale(13) * 2.7;
    final featured = _featured;
    final toolbarInset = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final nothingLoaded =
        !_isLoading &&
        _error != null &&
        _season.isEmpty &&
        _top.isEmpty &&
        _popular.isEmpty;

    return Scaffold(
      body: Stack(
        children: [
          if (nothingLoaded)
            _ErrorState(error: _error!, onRetry: _loadData)
          else
            RefreshIndicator(
              onRefresh: () => _loadData(refresh: true),
              edgeOffset: toolbarInset,
              // Only the parts that show library state listen to it: playback
              // saves progress every few seconds, which used to rebuild every
              // row on the page (and re-run every poster's layout) mid-scroll.
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  if (featured.isNotEmpty)
                    SliverToBoxAdapter(
                      // Its own layer: the auto-advancing slides repaint
                      // without repainting the rows, and vice versa.
                      child: RepaintBoundary(
                        child: _HeroCarousel(items: featured, wide: wide),
                      ),
                    ),
                  SliverToBoxAdapter(
                    child: ListenableBuilder(
                      listenable: LibraryStore.instance,
                      builder: (context, _) {
                        final entries = LibraryStore.instance.continueWatching;
                        final needsTopInset =
                            phone &&
                            featured.isEmpty &&
                            (!_isLoading || entries.isNotEmpty);
                        return Padding(
                          padding: EdgeInsets.only(
                            top: needsTopInset ? toolbarInset : 0,
                          ),
                          child: _continueWatchingRow(entries, padding, width),
                        );
                      },
                    ),
                  ),
                  if (_isLoading && featured.isEmpty)
                    SliverToBoxAdapter(
                      child: _LoadingFeed(
                        padding: padding,
                        posterWidth: posterWidth,
                      ),
                    ),
                  SliverList.list(
                    children: [
                      if (_top.isNotEmpty)
                        CardRow(
                          title: 'Top 10 anime',
                          padding: padding,
                          height: posterWidth * 3 / 2,
                          itemCount: _top.length.clamp(0, 10),
                          itemBuilder: (context, i) => RankedCard(
                            rank: i + 1,
                            title: _top[i].title,
                            image: _top[i].image,
                            posterWidth: posterWidth,
                            onTap: () =>
                                openTitle(context, titleFromAnilist(_top[i])),
                          ),
                        ),
                      _mediaRow(
                        'Airing now',
                        _airing,
                        padding,
                        posterWidth,
                        posterRowHeight,
                        trailing: TextButton.icon(
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute<void>(
                              builder: (context) => const ScheduleScreen(),
                            ),
                          ),
                          icon: const Icon(Icons.calendar_today_outlined),
                          label: const Text('Schedule'),
                        ),
                      ),
                      _mediaRow(
                        'New this season',
                        _season,
                        padding,
                        posterWidth,
                        posterRowHeight,
                      ),
                      _mediaRow(
                        'Most popular',
                        _popular,
                        padding,
                        posterWidth,
                        posterRowHeight,
                      ),
                      _mediaRow(
                        'Top movies',
                        _movies,
                        padding,
                        posterWidth,
                        posterRowHeight,
                      ),
                      _mediaRow(
                        'Coming soon',
                        _upcoming,
                        padding,
                        posterWidth,
                        posterRowHeight,
                      ),
                      if (_genres.isNotEmpty) ...[
                        SectionHeader('Categories', padding: padding),
                        Padding(
                          padding: EdgeInsets.symmetric(horizontal: padding),
                          child: Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final genre in _genres)
                                ActionChip(
                                  label: Text(genre),
                                  onPressed: () => Navigator.of(context).push(
                                    MaterialPageRoute(
                                      builder: (context) => GenreAnimeScreen(
                                        genre: genre,
                                        genreName: genre,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ],
                      if (_isLoading && featured.isNotEmpty)
                        const Padding(
                          padding: EdgeInsets.all(24),
                          child: Center(child: CircularProgressIndicator()),
                        ),
                      SizedBox(height: bottomInset(context) + 24),
                    ],
                  ),
                ],
              ),
            ),
          // Top bar fades in as the page scrolls past the hero
          if (phone)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              child: ValueListenableBuilder<double>(
                valueListenable: _barOpacity,
                builder: (context, opacity, child) => DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [
                        mantle.withValues(alpha: opacity),
                        mantle.withValues(alpha: opacity * 0.93),
                        mantle.withValues(alpha: 0),
                      ],
                      stops: const [0, 0.73, 1],
                    ),
                  ),
                  child: child!,
                ),
                child: AnnotatedRegion<SystemUiOverlayStyle>(
                  value: const SystemUiOverlayStyle(
                    statusBarColor: Colors.transparent,
                    statusBarIconBrightness: Brightness.light,
                    systemStatusBarContrastEnforced: false,
                  ),
                  child: SafeArea(
                    bottom: false,
                    child: SizedBox(
                      height: kToolbarHeight + 20,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(padding, 0, padding, 20),
                        child: Row(
                          children: [const AnigenLogo(size: 26, shadow: true)],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _continueWatchingRow(
    List<HistoryEntry> entries,
    double padding,
    double width,
  ) {
    final columns = width >= wideWidth ? 4 : 3;
    final cardWidth = width < mediumWidth
        ? 194.0
        : ((width - padding * 2 - (columns - 1) * 10) / columns).clamp(
            180.0,
            340.0,
          );
    final library = LibraryStore.instance;
    return CardRow(
      title: 'Continue watching',
      padding: padding,
      height: ContinueCard.heightFor(context, cardWidth),
      itemCount: entries.length,
      itemBuilder: (context, i) {
        final entry = entries[i];
        return ContinueCard(
          entry: entry,
          width: cardWidth,
          onTap: () => openTitle(context, entry.title, autoplay: true),
          onInfo: () => openTitle(context, entry.title),
          onRemove: () {
            final animeId = entry.title.animeId;
            if (animeId != null) library.removeFromHistory(animeId);
          },
        );
      },
    );
  }

  Widget _mediaRow(
    String title,
    List<AniListMedia> items,
    double padding,
    double posterWidth,
    double height, {
    Widget? trailing,
  }) {
    return CardRow(
      title: title,
      padding: padding,
      height: height,
      trailing: trailing,
      itemCount: items.length.clamp(0, 20),
      itemBuilder: (context, i) => PosterCard(
        title: items[i].title,
        image: items[i].image,
        score: items[i].scoreOutOfTen,
        width: posterWidth,
        onTap: () => openTitle(context, titleFromAnilist(items[i])),
      ),
    );
  }
}

/// The featured titles at the top of home: swipe through them, and they
/// move on by themselves until you do.
class _HeroCarousel extends StatefulWidget {
  final List<AniListMedia> items;
  final bool wide;

  const _HeroCarousel({required this.items, required this.wide});

  @override
  State<_HeroCarousel> createState() => _HeroCarouselState();
}

class _HeroCarouselState extends State<_HeroCarousel> {
  static const _interval = Duration(seconds: 8);
  final _controller = PageController();
  Timer? _timer;
  int _page = 0;
  bool _hovering = false;

  @override
  void initState() {
    super.initState();
    _restartTimer();
  }

  @override
  void didUpdateWidget(covariant _HeroCarousel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_page >= widget.items.length && widget.items.isNotEmpty) {
      _page = widget.items.length - 1;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    _controller.dispose();
    super.dispose();
  }

  void _restartTimer() {
    _timer?.cancel();
    _timer = Timer.periodic(_interval, (_) {
      // Not while another tab or the player covers home.
      if (!mounted ||
          _hovering ||
          MediaQuery.disableAnimationsOf(context) ||
          !TickerMode.getValuesNotifier(context).value.enabled) {
        return;
      }
      if (!_controller.hasClients || widget.items.length < 2) return;
      // Nor while it's scrolled out of view: the slide animation would
      // still lay out and rebuild the backdrop every frame under the rows.
      final page = Scrollable.maybeOf(context)?.position;
      if (page != null &&
          (page.isScrollingNotifier.value ||
              page.pixels > featureHeight(context) * 0.6)) {
        return;
      }
      final next = (_page + 1) % widget.items.length;
      _controller.animateToPage(
        next,
        duration: const Duration(milliseconds: 600),
        curve: Curves.easeInOutCubic,
      );
    });
  }

  /// Steps by hand from the arrows, wrapping around at the ends.
  void _step(int direction) {
    final count = widget.items.length;
    _controller.animateToPage(
      (_page + direction + count) % count,
      duration: const Duration(milliseconds: 500),
      curve: Curves.easeInOutCubic,
    );
    _restartTimer();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.items;
    final topPadding = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final width = MediaQuery.sizeOf(context).width;
    const dotsHeight = 28.0;
    final height = featureHeight(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            // One backdrop behind all the cards that cross-fades as you swipe,
            // so there's no seam between them.
            Positioned.fill(
              child: AnimatedBuilder(
                animation: _controller,
                builder: (context, _) {
                  final position =
                      _controller.hasClients &&
                          _controller.position.haveDimensions
                      ? _controller.page!
                      : _page.toDouble();
                  final index = position.floor().clamp(0, items.length - 1);
                  final t = (position - index).clamp(0.0, 1.0);
                  return Stack(
                    fit: StackFit.expand,
                    children: [
                      HeroArtwork(
                        key: ValueKey(items[index].id),
                        banner: items[index].banner,
                        cover: items[index].image,
                        wide: width >= wideWidth,
                      ),
                      if (t > 0 && index + 1 < items.length)
                        Opacity(
                          key: ValueKey(items[index + 1].id),
                          opacity: t,
                          child: HeroArtwork(
                            banner: items[index + 1].banner,
                            cover: items[index + 1].image,
                            wide: width >= wideWidth,
                          ),
                        ),
                    ],
                  );
                },
              ),
            ),
            NotificationListener<ScrollNotification>(
              onNotification: (notification) {
                // Swiping by hand resets the countdown.
                if (notification is ScrollStartNotification &&
                    notification.dragDetails != null) {
                  _restartTimer();
                }
                return false;
              },
              child: PageView.builder(
                controller: _controller,
                itemCount: items.length,
                onPageChanged: (page) => setState(() => _page = page),
                itemBuilder: (context, i) => Padding(
                  padding: EdgeInsets.only(bottom: dotsHeight),
                  child: _Hero(media: items[i], wide: widget.wide),
                ),
              ),
            ),
            if (items.length > 1)
              Positioned(
                left: 0,
                right: 0,
                bottom: 6,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (var i = 0; i < items.length; i++)
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 250),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        width: i == _page ? 18 : 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: i == _page
                              ? Theme.of(context).colorScheme.primary
                              : Colors.white.withValues(alpha: 0.35),
                          borderRadius: BorderRadius.circular(3),
                        ),
                      ),
                  ],
                ),
              ),
            if (widget.wide && _hovering && items.length > 1) ...[
              Positioned(
                left: 0,
                top: topPadding,
                bottom: 0,
                child: ScrollArrow(
                  forward: false,
                  width: 40,
                  showScrim: false,
                  onTap: () => _step(-1),
                ),
              ),
              Positioned(
                right: 0,
                top: topPadding,
                bottom: 0,
                child: ScrollArrow(
                  forward: true,
                  width: 40,
                  showScrim: false,
                  onTap: () => _step(1),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

double featureHeight(BuildContext context) {
  final size = MediaQuery.sizeOf(context);
  final base = size.width >= wideWidth
      ? (size.width * 0.33).clamp(365.0, 545.0)
      : size.width >= mediumWidth
      ? 490.0
      : (size.height * 0.46).clamp(330.0, 420.0);
  return base +
      MediaQuery.paddingOf(context).top +
      (MediaQuery.textScalerOf(context).scale(16) - 16).clamp(0, 40) * 12;
}

class _LoadingFeed extends StatelessWidget {
  final double padding;
  final double posterWidth;
  const _LoadingFeed({required this.padding, required this.posterWidth});

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Loading shows',
    child: Column(
      children: [
        Container(
          height: featureHeight(context),
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [panel, crust],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: padding),
          child: Align(
            alignment: Alignment.centerLeft,
            child: Container(
              width: 146,
              height: 20,
              decoration: const BoxDecoration(
                color: panel,
                borderRadius: cardRadius,
              ),
            ),
          ),
        ),
        const SizedBox(height: 16),
        SizedBox(
          height: posterWidth * 1.5,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: EdgeInsets.symmetric(horizontal: padding),
            itemCount: 12,
            separatorBuilder: (_, _) => const SizedBox(width: 10),
            itemBuilder: (_, _) => Container(
              width: posterWidth,
              decoration: const BoxDecoration(
                color: panel,
                borderRadius: cardRadius,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

class _Hero extends StatelessWidget {
  final AniListMedia media;
  final bool wide;
  const _Hero({required this.media, required this.wide});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: LibraryStore.instance,
    builder: (context, _) => _content(context),
  );

  Widget _content(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final library = LibraryStore.instance;
    final title = titleFromAnilist(media);
    final history = library.historyForMal(media.malId);
    final favourite = library.isFavourite(title);
    final play = history == null
        ? 'Play'
        : history.lastProgress?.isWatched == true
        ? 'Continue'
        : wide
        ? 'Resume episode ${history.lastEpisode}'
        : 'Resume';
    final meta = [
      if (media.seasonYear != null) '${media.seasonYear}',
      if (media.episodes != null) '${media.episodes} eps',
      ...media.genres.take(1),
    ].join('  ·  ');
    void details() => openTitle(context, title);
    final save = IconButton.filledTonal(
      tooltip: favourite ? 'Remove from favourites' : 'Add to favourites',
      onPressed: () => library.toggleFavourite(title),
      style: IconButton.styleFrom(
        shape: const RoundedRectangleBorder(borderRadius: cardRadius),
        backgroundColor: Colors.white12,
      ),
      icon: Icon(
        favourite ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        color: favourite ? accent : Colors.white,
      ),
    );
    return GestureDetector(
      onTap: details,
      behavior: HitTestBehavior.opaque,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          pageGutter(width),
          MediaQuery.paddingOf(context).top + 12,
          pageGutter(width),
          8,
        ),
        child: Align(
          alignment: wide ? Alignment.bottomLeft : Alignment.bottomCenter,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: wide ? width.clamp(590, 1250) * 0.49 : 520,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: wide
                  ? CrossAxisAlignment.start
                  : CrossAxisAlignment.center,
              children: [
                Text(
                  media.title,
                  textAlign: wide ? TextAlign.start : TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontFamily: 'BebasNeue',
                    fontWeight: FontWeight.w400,
                    fontSize: width < mediumWidth
                        ? 40
                        : media.title.length > 26
                        ? (wide ? 42 : 32)
                        : (wide ? 60 : 44),
                    color: Colors.white,
                    letterSpacing: 0,
                    height: 1,
                    shadows: const [Shadow(blurRadius: 8, color: Colors.black)],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (media.scoreOutOfTen != null) ...[
                      ScoreLabel(media.scoreOutOfTen!),
                      const SizedBox(width: 12),
                    ],
                    Flexible(
                      child: Text(
                        meta,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: wide ? 15 : 13,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                if (width >= wideWidth && media.description != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    media.description!.replaceAll(RegExp(r'\s+'), ' '),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Color(0xFFD3D3DC),
                      fontSize: 15,
                      height: 1.5,
                    ),
                  ),
                ],
                const SizedBox(height: 18),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (!wide) ...[save, const SizedBox(width: 10)],
                    Flexible(
                      child: FilledButton.icon(
                        onPressed: () =>
                            openTitle(context, title, autoplay: true),
                        icon: const Icon(Icons.play_arrow_rounded),
                        label: Text(
                          play,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        style: FilledButton.styleFrom(
                          minimumSize: const Size(150, 48),
                          padding: const EdgeInsets.symmetric(horizontal: 16),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    if (width >= wideWidth)
                      FilledButton.tonalIcon(
                        onPressed: details,
                        icon: const Icon(Icons.info_outline),
                        label: const Text('Details'),
                      )
                    else
                      IconButton.filledTonal(
                        tooltip: 'Details',
                        onPressed: details,
                        icon: const Icon(Icons.info_outline),
                        style: IconButton.styleFrom(
                          shape: const RoundedRectangleBorder(
                            borderRadius: cardRadius,
                          ),
                          backgroundColor: Colors.white12,
                        ),
                      ),
                    if (wide) ...[const SizedBox(width: 10), save],
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _ErrorState extends StatelessWidget {
  final String error;
  final VoidCallback onRetry;

  const _ErrorState({required this.error, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.cloud_off,
              size: 64,
              color: Theme.of(context).colorScheme.error,
            ),
            const SizedBox(height: 16),
            Text(
              "couldn't reach anilist",
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              error,
              textAlign: TextAlign.center,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 16),
            ElevatedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('retry'),
            ),
          ],
        ),
      ),
    );
  }
}
