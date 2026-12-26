import 'dart:async';

import 'package:flutter/material.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/services/anilist_account.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:anigen/services/title_session.dart';
import 'package:anigen/widgets/hero_artwork.dart';
import 'package:anigen/widgets/title_cards.dart';

/// Details page for a show. Works from an AniList or MyAnimeList id
/// (metadata from AniList, video source found by searching hianime) or from
/// a hianime id.
class TitleScreen extends StatefulWidget {
  final LibraryTitle title;

  /// Start playing (or resume) as soon as the episodes are known.
  final bool autoplay;

  const TitleScreen({super.key, required this.title, this.autoplay = false});

  @override
  State<TitleScreen> createState() => _TitleScreenState();
}

class _TitleScreenState extends State<TitleScreen> {
  final _playback = PlaybackController.instance;
  late final _session = TitleSession(title: widget.title);
  List<Episode>? _lastEpisodes;
  bool _descriptionExpanded = false;
  int _selectedRange = 0;
  _Tab _tab = _Tab.episodes;

  LibraryTitle get _title => _session.title;
  int? get _anilistId => _title.anilistId;
  AniListMedia? get _info => _session.info;
  List<AniListMedia> get _seasons => _session.seasons;
  List<AniListMedia> get _recommendations => _session.recommendations;
  LibraryTitle? get _source => _session.currentSource;
  List<Episode>? get _episodes => _session.episodes;
  String? get _sourceError => _session.sourceError;
  Episode? get _resumeEpisode => _session.resumeEpisode;

  @override
  void initState() {
    super.initState();
    _session.addListener(_resetEpisodeRange);
    unawaited(_session.load(autoplay: widget.autoplay));
  }

  void _resetEpisodeRange() {
    if (identical(_lastEpisodes, _episodes)) return;
    _lastEpisodes = _episodes;
    if (_episodes != null) _selectedRange = _session.resumeRangeIndex;
  }

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  Future<void> _changeSource() async {
    final picked = await showModalBottomSheet<Anime>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      builder: (context) => _SourcePicker(session: _session),
    );
    if (picked == null || !mounted) return;
    await _session.setSource(picked);
  }

  void _toggleFavourite() {
    final added = _session.toggleFavourite();
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          added ? 'added to favourites' : 'removed from favourites',
        ),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  /// AniList status, progress, score and dates, for signed-in users.
  void _openTracking() {
    final account = AniListAccount.instance;
    if (!account.isSignedIn || _anilistId == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            account.isSignedIn
                ? 'this show isn\'t on anilist'
                : 'sign in to anilist in my list to track shows',
          ),
          duration: const Duration(seconds: 2),
        ),
      );
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useRootNavigator: true,
      backgroundColor: Theme.of(context).colorScheme.surfaceContainerHigh,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      showDragHandle: true,
      builder: (context) => _TrackingSheet(
        title: _title,
        entry: account.entryFor(_anilistId),
        totalEpisodes: _info?.episodes,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final wide = width >= wideWidth;
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        leading: Center(
          child: IconButton.filledTonal(
            tooltip: 'Back',
            style: IconButton.styleFrom(backgroundColor: Colors.black54),
            icon: const Icon(Icons.arrow_back_rounded),
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
        actions: [
          Padding(
            padding: const EdgeInsetsDirectional.only(end: 8),
            child: IconButton.filledTonal(
              tooltip: 'Change source',
              style: IconButton.styleFrom(backgroundColor: Colors.black54),
              icon: const Icon(Icons.swap_horiz),
              onPressed: _changeSource,
            ),
          ),
        ],
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
      ),
      body: ListenableBuilder(
        listenable: Listenable.merge([_session, _playback]),
        builder: (context, _) => CustomScrollView(
          slivers: [
            SliverToBoxAdapter(child: _buildHeader(width, wide)),
            SliverToBoxAdapter(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: _maxWidth),
                  child: Padding(
                    padding: EdgeInsets.symmetric(horizontal: wide ? 32 : 16),
                    child: _buildTabs(),
                  ),
                ),
              ),
            ),
            ...switch (_tab) {
              _Tab.episodes => _buildEpisodes(width, wide),
              _Tab.seasons => [_buildSeasons()],
              _Tab.moreLikeThis => [_buildMoreLikeThis(width)],
            },
            SliverToBoxAdapter(
              child: SizedBox(height: bottomInset(context) + 24),
            ),
          ],
        ),
      ),
    );
  }

  /// How wide the page's content gets on big screens.
  static const _maxWidth = 1100.0;

  Widget _buildHeader(double width, bool wide) {
    final top = MediaQuery.paddingOf(context).top + kToolbarHeight;
    final gutter = pageGutter(width);
    if (width < mediumWidth) {
      final posterTop = top + 12;
      final banner = _info?.banner;
      return Stack(
        children: [
          if (banner != null && banner.isNotEmpty)
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: posterTop + width * 0.16,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  NetImage(
                    banner,
                    alignment: const Alignment(0.44, 0),
                    fallback: const ColoredBox(color: panel),
                  ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Colors.black54, Colors.transparent, crust],
                        stops: [0, 0.48, 1],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, posterTop, gutter, 16),
            child: _buildDetails(
              wide: false,
              posterWidth: (width * 0.275).clamp(82.0, 132.0),
            ),
          ),
        ],
      );
    }
    return Stack(
      children: [
        Positioned(
          left: 0,
          top: 0,
          right: 0,
          bottom: wide ? 0 : null,
          height: wide ? null : top + (width * 0.60).clamp(180.0, 340.0),
          child: HeroArtwork(
            banner: _info?.banner,
            cover: _title.image,
            wide: wide,
          ),
        ),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxWidth),
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                gutter,
                top + (wide ? 12 : (width * 0.43).clamp(130.0, 245.0)),
                gutter,
                16,
              ),
              child: Align(
                alignment: Alignment.centerLeft,
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: wide ? 570 : double.infinity,
                  ),
                  child: _buildDetails(wide: wide),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDetails({required bool wide, double? posterWidth}) {
    final theme = Theme.of(context);
    final info = _info;
    final history = _session.history;
    final resume = _resumeEpisode;
    final isPlayingThis =
        _playback.title?.animeId != null &&
        _playback.title?.animeId == _source?.animeId;

    final meta = <Widget>[
      if (info?.scoreOutOfTen != null) ScoreLabel(info!.scoreOutOfTen!),
      if (info?.seasonYear != null) Text('${info!.seasonYear}'),
      if (info?.format != null) _Badge(info!.format!.toLowerCase()),
      if (info?.episodes != null)
        Text('${info!.episodes} eps')
      else if (_episodes != null)
        Text('${_episodes!.length} eps'),
      if (info?.duration != null) Text('${info!.duration} min'),
      if (info?.isAiring ?? false)
        _Badge(info!.nextAiringCountdown() ?? 'airing'),
    ];

    String playLabel = 'Play';
    if (isPlayingThis) {
      playLabel = 'Now playing · E${_playback.episode?.number}';
    } else if (history != null && resume != null) {
      playLabel = resume.number == history.lastEpisode
          ? 'Resume episode ${resume.number}'
          : 'Play episode ${resume.number}';
    }
    final resumeProgress = resume == null
        ? null
        : history?.episodes[resume.number];

    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _title.title,
          style:
              (wide
                      ? theme.textTheme.headlineMedium
                      : theme.textTheme.headlineSmall)
                  ?.copyWith(
                    fontWeight: FontWeight.w800,
                    fontSize: posterWidth == null ? null : 22,
                    height: posterWidth == null ? null : 1.2,
                  ),
        ),
        if (info != null &&
            info.titleRomaji != null &&
            info.titleRomaji != info.title)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              info.titleRomaji!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
    final cover = _title.image;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (posterWidth != null && cover != null && cover.isNotEmpty)
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              SizedBox(
                width: posterWidth,
                height: posterWidth * 1.5,
                child: ClipRRect(
                  borderRadius: cardRadius,
                  child: NetImage(cover),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 32, bottom: 4),
                  child: heading,
                ),
              ),
            ],
          )
        else
          heading,
        SizedBox(height: posterWidth == null ? 10 : 18),
        DefaultTextStyle.merge(
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
          child: Wrap(
            alignment: WrapAlignment.start,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 10,
            runSpacing: 6,
            children: meta,
          ),
        ),
        const SizedBox(height: 16),
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: wide ? 410 : double.infinity),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                    ),
                    onPressed: _episodes == null || _episodes!.isEmpty
                        ? null
                        : isPlayingThis
                        ? _playback.expand
                        : () => _session.play(),
                    icon: _episodes == null && _sourceError == null
                        ? const SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : Icon(
                            isPlayingThis
                                ? Icons.open_in_full
                                : Icons.play_arrow_rounded,
                          ),
                    label: Text(
                      _episodes == null && _sourceError == null
                          ? 'Finding episodes'
                          : playLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: _session.isFavourite
                      ? 'Remove from favourites'
                      : 'Add to favourites',
                  onPressed: _toggleFavourite,
                  style: IconButton.styleFrom(
                    shape: const RoundedRectangleBorder(
                      borderRadius: cardRadius,
                    ),
                    fixedSize: const Size.square(48),
                  ),
                  icon: _session.isFavourite
                      ? const Icon(Icons.favorite_rounded, color: accent)
                      : const Icon(Icons.favorite_border_rounded),
                ),
                const SizedBox(width: 4),
                ListenableBuilder(
                  listenable: AniListAccount.instance,
                  builder: (context, _) {
                    final tracked =
                        AniListAccount.instance.entryFor(_anilistId) != null;
                    return IconButton(
                      tooltip: 'AniList tracking',
                      onPressed: _openTracking,
                      icon: Icon(
                        tracked ? Icons.playlist_add_check : Icons.playlist_add,
                        color: tracked ? accent : Colors.white,
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        if (resumeProgress != null &&
            !isPlayingThis &&
            !resumeProgress.isWatched &&
            resumeProgress.durationMs > 0) ...[
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 410),
              child: Row(
                children: [
                  Expanded(child: WatchProgressBar(resumeProgress.fraction)),
                  const SizedBox(width: 8),
                  Text(
                    '${((resumeProgress.durationMs - resumeProgress.positionMs) / 60000).ceil()} min left',
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontFamily: mono,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (_sourceError != null) ...[
          const SizedBox(height: 12),
          Text(
            _sourceError!,
            textAlign: TextAlign.start,
            style: TextStyle(color: theme.colorScheme.error),
          ),
          Wrap(
            alignment: wide ? WrapAlignment.start : WrapAlignment.center,
            children: [
              TextButton.icon(
                onPressed: () =>
                    _session.retrySource(autoplay: widget.autoplay),
                icon: const Icon(Icons.refresh),
                label: const Text('Retry'),
              ),
              TextButton.icon(
                onPressed: _changeSource,
                icon: const Icon(Icons.swap_horiz),
                label: const Text('Pick source'),
              ),
            ],
          ),
        ],
        if (info?.description != null) ...[
          const SizedBox(height: 14),
          InkWell(
            onTap: () =>
                setState(() => _descriptionExpanded = !_descriptionExpanded),
            child: AnimatedSize(
              duration: const Duration(milliseconds: 200),
              alignment: Alignment.topLeft,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    info!.description!,
                    maxLines: _descriptionExpanded ? null : 3,
                    overflow: _descriptionExpanded
                        ? null
                        : TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: const Color(0xFFD3D3DC),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Text(
                      _descriptionExpanded ? 'Show less' : 'More',
                      style: const TextStyle(fontWeight: FontWeight.w700),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
        if (info != null &&
            (_descriptionExpanded || info.description == null)) ...[
          if (info.genres.isNotEmpty)
            _LabeledLine('Genres', info.genres.join(', ')),
          if (info.studios.isNotEmpty)
            _LabeledLine('Studio', info.studios.join(', ')),
        ],
      ],
    );
  }

  Widget _buildTabs() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              _TabLabel(
                label: 'Episodes',
                selected: _tab == _Tab.episodes,
                onTap: () => setState(() => _tab = _Tab.episodes),
              ),
              // Only worth a tab when there is more than this one title
              if (_seasons.length > 1)
                _TabLabel(
                  label: 'Seasons',
                  selected: _tab == _Tab.seasons,
                  onTap: () => setState(() => _tab = _Tab.seasons),
                ),
              if (_anilistId != null || _title.malId != null)
                _TabLabel(
                  label: 'More like this',
                  selected: _tab == _Tab.moreLikeThis,
                  onTap: () => setState(() => _tab = _Tab.moreLikeThis),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildEpisodeRanges(List<Episode> episodes, int rangeSize, bool wide) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxWidth),
        child: Padding(
          padding: EdgeInsets.fromLTRB(wide ? 32 : 16, 8, wide ? 32 : 16, 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  for (
                    var start = 0;
                    start < episodes.length;
                    start += rangeSize
                  )
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 8),
                      child: ChoiceChip(
                        label: Text(
                          '${episodes[start].number}–'
                          '${episodes[(start + rangeSize - 1).clamp(0, episodes.length - 1)].number}',
                        ),
                        selected: start ~/ rangeSize == _selectedRange,
                        onSelected: (selected) {
                          if (selected) {
                            setState(() => _selectedRange = start ~/ rangeSize);
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showEpisodeActions(List<Episode> episodes, int index) {
    final episode = episodes[index];
    final number = episode.number;
    final isWatched = _session.progressFor(episode)?.isWatched ?? false;
    final canMarkPrefix =
        index > 0 &&
        _session
            .episodesThrough(episode)
            .any((item) => !(_session.progressFor(item)?.isWatched ?? false));

    showModalBottomSheet<void>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Icon(isWatched ? Icons.remove_done : Icons.check),
              title: Text(isWatched ? 'Mark as unwatched' : 'Mark as watched'),
              onTap: () {
                _session.setWatched(episode, watched: !isWatched);
                Navigator.pop(context);
              },
            ),
            if (canMarkPrefix)
              ListTile(
                leading: const Icon(Icons.done_all),
                title: Text('Mark up to episode $number watched'),
                onTap: () {
                  _session.markWatchedThrough(episode);
                  Navigator.pop(context);
                },
              ),
          ],
        ),
      ),
    );
  }

  List<Widget> _buildEpisodes(double width, bool wide) {
    final episodes = _episodes;
    if (episodes == null) {
      return [
        if (_sourceError == null)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
      ];
    }
    if (episodes.isEmpty) {
      return [
        const SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.all(32),
            child: Center(child: Text('No episodes available')),
          ),
        ),
      ];
    }
    final history = _session.history;
    final resume = _resumeEpisode;
    final playing = _playback.title?.animeId == _source?.animeId
        ? _playback.episode?.url
        : null;
    final rangeSize = _session.episodeRangeSize;
    final start = _selectedRange * rangeSize;
    final end = (start + rangeSize).clamp(start, episodes.length);
    final itemCount = end - start;
    Widget tile(int index) {
      final sourceIndex = start + index;
      final episode = episodes[sourceIndex];
      return EpisodeTile(
        episode: episode,
        image: _title.image,
        progress: _session.progressFor(episode),
        isPlaying: episode.url == playing,
        isResume: playing == null && history != null && episode == resume,
        onTap: () => _session.play(episode),
        // Avoid overwriting progress for the episode currently playing, which
        // periodic progress saves would immediately undo.
        onLongPress: episode.url == playing
            ? null
            : () => _showEpisodeActions(episodes, sourceIndex),
      );
    }

    return [
      if (episodes.length > rangeSize)
        SliverToBoxAdapter(
          child: _buildEpisodeRanges(episodes, rangeSize, wide),
        ),
      if (wide)
        SliverPadding(
          padding: EdgeInsets.symmetric(
            horizontal: width > _maxWidth ? (width - _maxWidth) / 2 + 16 : 16,
            vertical: 8,
          ),
          sliver: SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2,
              crossAxisSpacing: 8,
              mainAxisExtent: EpisodeTile.extent(context),
            ),
            itemCount: itemCount,
            itemBuilder: (context, index) => tile(index),
          ),
        )
      else
        SliverList.builder(
          itemCount: itemCount,
          itemBuilder: (context, index) => Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: _maxWidth),
              child: tile(index),
            ),
          ),
        ),
    ];
  }

  Widget _buildSeasons() {
    return SliverList.builder(
      itemCount: _seasons.length,
      itemBuilder: (context, index) {
        final media = _seasons[index];
        final isCurrent = media.id == _anilistId;
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxWidth),
            child: _SeasonTile(
              media: media,
              isCurrent: isCurrent,
              onTap: isCurrent
                  ? null
                  : () => openTitle(context, titleFromAnilist(media)),
            ),
          ),
        );
      },
    );
  }

  Widget _buildMoreLikeThis(double width) {
    if (_recommendations.isEmpty) {
      return const SliverToBoxAdapter(
        child: Padding(
          padding: EdgeInsets.all(32),
          child: Center(child: Text('nothing to recommend yet')),
        ),
      );
    }
    final columns = (width.clamp(0, _maxWidth) / 140).floor().clamp(3, 8);
    return SliverPadding(
      padding: EdgeInsets.symmetric(
        horizontal: width > _maxWidth ? (width - _maxWidth) / 2 + 16 : 16,
        vertical: 12,
      ),
      sliver: SliverGrid.builder(
        gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: columns,
          crossAxisSpacing: 10,
          mainAxisSpacing: 10,
          childAspectRatio: 2 / 3,
        ),
        itemCount: _recommendations.length,
        itemBuilder: (context, index) {
          final media = _recommendations[index];
          return PosterCard(
            title: media.title,
            image: media.image,
            score: media.scoreOutOfTen,
            width: double.infinity,
            showTitle: false,
            onTap: () => openTitle(context, titleFromAnilist(media)),
          );
        },
      ),
    );
  }
}

class EpisodeTile extends StatelessWidget {
  static const baseExtent = 82.0;
  static double extent(BuildContext context) =>
      baseExtent +
      (MediaQuery.textScalerOf(context).scale(16) - 16).clamp(
            0.0,
            double.infinity,
          ) *
          3;

  final Episode episode;
  final String? image;
  final EpisodeProgress? progress;
  final bool isPlaying;
  final bool isResume;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;

  const EpisodeTile({
    super.key,
    required this.episode,
    required this.image,
    required this.progress,
    required this.isPlaying,
    this.isResume = false,
    required this.onTap,
    this.onLongPress,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final progress = this.progress;
    String status = '';
    if (isPlaying) {
      status = 'Now playing';
    } else if (progress != null) {
      status = progress.isWatched
          ? 'Watched'
          : '${((progress.durationMs - progress.positionMs) / 60000).ceil()}m left';
    }
    final highlighted = isPlaying || isResume;
    return InkWell(
      onTap: onTap,
      onLongPress: onLongPress,
      onSecondaryTap: onLongPress,
      borderRadius: cardRadius,
      child: Container(
        height: extent(context) - 6,
        margin: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: highlighted ? accent.withValues(alpha: 0.09) : null,
          borderRadius: cardRadius,
          border: highlighted
              ? Border.all(color: accent.withValues(alpha: 0.32))
              : null,
        ),
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: MediaQuery.sizeOf(context).width < 360 ? 80 : 108,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Opacity(
                      opacity: progress?.isWatched ?? false ? 0.4 : 0.8,
                      child: NetImage(
                        image,
                        alignment: const Alignment(0, -0.4),
                      ),
                    ),
                    Center(
                      child: Icon(
                        isPlaying ? Icons.equalizer : Icons.play_circle_outline,
                        color: Colors.white,
                        size: 28,
                      ),
                    ),
                    if (progress != null)
                      Positioned(
                        left: 0,
                        right: 0,
                        bottom: 0,
                        child: WatchProgressBar(progress.fraction),
                      ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Episode ${episode.number}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: isPlaying ? theme.colorScheme.primary : null,
                    ),
                  ),
                  if (status.isNotEmpty)
                    Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: highlighted
                            ? accent
                            : theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            if (progress?.isWatched ?? false)
              Icon(
                Icons.check_circle,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
          ],
        ),
      ),
    );
  }
}

enum _Tab { episodes, seasons, moreLikeThis }

/// Edits your AniList entry: status, progress, score and dates.
class _TrackingSheet extends StatefulWidget {
  final LibraryTitle title;
  final AniListEntry? entry;
  final int? totalEpisodes;

  const _TrackingSheet({
    required this.title,
    required this.entry,
    required this.totalEpisodes,
  });

  @override
  State<_TrackingSheet> createState() => _TrackingSheetState();
}

class _TrackingSheetState extends State<_TrackingSheet> {
  late String _status = widget.entry?.status ?? 'PLANNING';
  late int _progress = widget.entry?.progress ?? 0;
  late double _score = widget.entry?.score ?? 0;
  late DateTime? _startedAt = widget.entry?.startedAt;
  late DateTime? _completedAt = widget.entry?.completedAt;
  bool _saving = false;
  String? _error;

  int? get _total => widget.totalEpisodes;

  /// Fill in what the status implies, like AniList's own editor does.
  void _setStatus(String status) {
    final today = DateUtils.dateOnly(DateTime.now());
    setState(() {
      _status = status;
      if (status == 'CURRENT' || status == 'REPEATING') {
        _startedAt ??= today;
      }
      if (status == 'COMPLETED') {
        _startedAt ??= today;
        _completedAt ??= today;
        if (_total != null) _progress = _total!;
      }
    });
  }

  void _setProgress(int value) {
    final total = _total;
    setState(() {
      _progress = value.clamp(0, total ?? 9999);
      if (_progress > 0 && _status == 'PLANNING') _setStatus('CURRENT');
      if (total != null && _progress == total && _status != 'COMPLETED') {
        _setStatus('COMPLETED');
      }
    });
  }

  Future<void> _pickDate(bool started) async {
    final today = DateUtils.dateOnly(DateTime.now());
    final firstDate = DateTime(1940);
    final lastDate = DateUtils.addDaysToDate(today, 365);
    var initialDate = (started ? _startedAt : _completedAt) ?? today;
    if (initialDate.isBefore(firstDate)) initialDate = firstDate;
    if (initialDate.isAfter(lastDate)) initialDate = lastDate;
    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: firstDate,
      lastDate: lastDate,
    );
    if (!mounted || picked == null) return;
    setState(() => started ? _startedAt = picked : _completedAt = picked);
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    final account = AniListAccount.instance;
    final ok = await account.saveEntry(
      widget.title,
      status: _status,
      progress: _progress,
      score: _score,
      startedAt: _startedAt,
      completedAt: _completedAt,
    );
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _error = account.error ?? 'couldn\'t save to anilist';
      });
    }
  }

  Future<void> _remove() async {
    final entry = widget.entry;
    if (entry == null) return;
    final confirmed = await confirmAniListRemoval(context, entry);
    if (!mounted || !confirmed || _saving) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final account = AniListAccount.instance;
    final ok = await account.deleteEntry(widget.title);
    if (!mounted) return;
    if (ok) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _saving = false;
        _error = account.error ?? 'couldn\'t remove it';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final total = _total;
    final label = theme.textTheme.labelMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );

    Widget dateField(String name, DateTime? value, bool started) => Expanded(
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: name,
          border: const OutlineInputBorder(),
          contentPadding: const EdgeInsets.fromLTRB(12, 4, 0, 4),
          suffixIcon: value == null
              ? null
              : IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  tooltip: 'clear',
                  onPressed: () => setState(
                    () => started ? _startedAt = null : _completedAt = null,
                  ),
                ),
        ),
        child: InkWell(
          onTap: () => _pickDate(started),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10),
            child: Text(_formatDate(value) ?? 'not set'),
          ),
        ),
      ),
    );

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              widget.title.title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 16),
            Text('status', style: label),
            const SizedBox(height: 6),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final status in AniListEntry.statuses)
                  ChoiceChip(
                    label: Text(AniListEntry.labelFor(status)),
                    selected: _status == status,
                    onSelected: (_) => _setStatus(status),
                  ),
              ],
            ),
            const SizedBox(height: 16),
            Text('progress', style: label),
            Row(
              children: [
                IconButton.outlined(
                  icon: const Icon(Icons.remove),
                  onPressed: _progress > 0
                      ? () => _setProgress(_progress - 1)
                      : null,
                ),
                Expanded(
                  child: Text(
                    '$_progress${total != null ? ' / $total' : ''} eps',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.titleMedium,
                  ),
                ),
                IconButton.outlined(
                  icon: const Icon(Icons.add),
                  onPressed: total == null || _progress < total
                      ? () => _setProgress(_progress + 1)
                      : null,
                ),
              ],
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Text('score', style: label),
                const Spacer(),
                Text(
                  _score > 0 ? '★ ${_formatScore(_score)} / 10' : 'no score',
                  style: theme.textTheme.labelLarge,
                ),
              ],
            ),
            Slider(
              value: _score,
              max: 10,
              divisions: 20,
              label: _score > 0 ? _formatScore(_score) : 'none',
              onChanged: (value) => setState(() => _score = value),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                dateField('started', _startedAt, true),
                const SizedBox(width: 12),
                dateField('finished', _completedAt, false),
              ],
            ),
            if (_error case final error?) ...[
              const SizedBox(height: 12),
              Text(
                error,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.error,
                ),
              ),
            ],
            const SizedBox(height: 20),
            Row(
              children: [
                if (widget.entry != null)
                  TextButton.icon(
                    onPressed: _saving ? null : _remove,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('remove'),
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.error,
                    ),
                  ),
                const Spacer(),
                FilledButton(
                  onPressed: _saving ? null : _save,
                  child: _saving
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('save'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String _formatScore(double score) => score == score.roundToDouble()
    ? '${score.round()}'
    : score.toStringAsFixed(1);

const _months = [
  'jan',
  'feb',
  'mar',
  'apr',
  'may',
  'jun',
  'jul',
  'aug',
  'sep',
  'oct',
  'nov',
  'dec',
];

String? _formatDate(DateTime? date) =>
    date == null ? null : '${date.day} ${_months[date.month - 1]} ${date.year}';

/// One title in the show's prequel and sequel chain.
class _SeasonTile extends StatelessWidget {
  final AniListMedia media;
  final bool isCurrent;
  final VoidCallback? onTap;

  const _SeasonTile({
    required this.media,
    required this.isCurrent,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final details = [
      if (media.format != null)
        media.format!.toLowerCase().replaceAll('_', ' '),
      if (media.seasonYear != null) '${media.seasonYear}',
      if (media.episodes != null) '${media.episodes} eps',
      if (media.isAiring) 'airing',
      if (media.status == 'NOT_YET_RELEASED') 'upcoming',
    ];
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        color: isCurrent
            ? theme.colorScheme.primary.withValues(alpha: 0.12)
            : null,
        child: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 56,
                height: 84,
                child: NetImage(media.image),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    media.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: isCurrent ? theme.colorScheme.primary : null,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    isCurrent
                        ? ['current', ...details].join(' · ')
                        : details.join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (!isCurrent)
              Icon(
                Icons.chevron_right,
                color: theme.colorScheme.onSurfaceVariant,
              ),
          ],
        ),
      ),
    );
  }
}

class _Badge extends StatelessWidget {
  final String text;

  const _Badge(this.text);

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(
        border: Border.all(
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
        borderRadius: BorderRadius.circular(3),
      ),
      child: Text(text),
    );
  }
}

class _LabeledLine extends StatelessWidget {
  final String label;
  final String value;

  const _LabeledLine(this.label, this.value);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: '$label: ',
              style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
            ),
            TextSpan(text: value.toLowerCase()),
          ],
        ),
        style: theme.textTheme.bodySmall,
      ),
    );
  }
}

class _TabLabel extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  const _TabLabel({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return InkWell(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
        margin: const EdgeInsets.only(right: 20),
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(
              color: selected ? theme.colorScheme.primary : Colors.transparent,
              width: 3,
            ),
          ),
        ),
        child: Text(
          label,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
            color: selected
                ? theme.colorScheme.onSurface
                : theme.colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    );
  }
}

/// Lets the user pick which hianime entry plays for this show.
class _SourcePicker extends StatefulWidget {
  final TitleSession session;

  const _SourcePicker({required this.session});

  @override
  State<_SourcePicker> createState() => _SourcePickerState();
}

class _SourcePickerState extends State<_SourcePicker> {
  late final _controller = TextEditingController(
    text: widget.session.title.title,
  );
  List<Anime>? _results;
  String? _error;
  int _searchId = 0;

  @override
  void initState() {
    super.initState();
    _search();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _search() async {
    final id = ++_searchId;
    setState(() {
      _results = null;
      _error = null;
    });
    try {
      final results = await widget.session.searchSources(_controller.text);
      if (mounted && id == _searchId) setState(() => _results = results);
    } catch (e) {
      if (mounted && id == _searchId) setState(() => _error = e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    final results = _results;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.7,
      maxChildSize: 0.95,
      builder: (context, scrollController) => Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: TextField(
              controller: _controller,
              textInputAction: TextInputAction.search,
              onSubmitted: (_) => _search(),
              decoration: const InputDecoration(
                hintText: 'search source...',
                prefixIcon: Icon(Icons.search),
              ),
            ),
          ),
          Expanded(
            child: _error != null
                ? Center(child: Text(_error!))
                : results == null
                ? const Center(child: CircularProgressIndicator())
                : ListView.builder(
                    controller: scrollController,
                    itemCount: results.length,
                    itemBuilder: (context, index) {
                      final anime = results[index];
                      return ListTile(
                        tileColor: Colors.transparent,
                        leading: SizedBox(
                          width: 40,
                          child: NetImage(anime.thumbnail),
                        ),
                        title: Text(anime.title),
                        subtitle: anime.type == null && anime.episodes == null
                            ? null
                            : Text(
                                [
                                  ?anime.type,
                                  if (anime.episodes != null)
                                    '${anime.episodes} '
                                        '${anime.episodes == 1 ? 'episode' : 'Episodes'}',
                                ].join(' · '),
                              ),
                        onTap: () => Navigator.pop(context, anime),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
