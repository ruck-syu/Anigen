import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/screens/title_screen.dart';
import 'package:anigen/services/anilist_account.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/widgets/cached_artwork.dart';

export 'package:anigen/widgets/wordmark.dart';

/// From here tablets get the navigation rail instead of the bottom bar.
const mediumWidth = 600.0;

/// From here pages use their large-screen layouts.
const wideWidth = 900.0;

LibraryTitle titleFromAnilist(AniListMedia media) => LibraryTitle(
  title: media.title,
  image: media.image,
  anilistId: media.id,
  malId: media.malId,
);

/// Opens the title page in the current tab.
void openTitle(
  BuildContext context,
  LibraryTitle title, {
  bool autoplay = false,
}) {
  Navigator.of(context).push(
    MaterialPageRoute(
      builder: (context) => TitleScreen(title: title, autoplay: autoplay),
    ),
  );
}

/// Asks before deleting an AniList entry, unless it's only "plan to watch"
/// and has nothing to lose.
Future<bool> confirmAniListRemoval(
  BuildContext context,
  AniListEntry entry,
) async {
  if (entry.status == 'PLANNING' && entry.progress == 0 && entry.score == 0) {
    return true;
  }
  final progress = entry.progress > 0
      ? ' and your progress (${entry.progress} eps)'
      : '';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('remove from anilist?'),
      content: Text(
        '${entry.title.title} is on your anilist as "${entry.label}". '
        'Removing it deletes that entry$progress.',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, false),
          child: const Text('cancel'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, true),
          child: const Text('remove'),
        ),
      ],
    ),
  );
  return confirmed == true;
}

/// Space the floating nav bar and mini player take up at the bottom.
double bottomInset(BuildContext context) =>
    MediaQuery.paddingOf(context).bottom;

class NetImage extends StatelessWidget {
  final String? url;
  final BoxFit fit;
  final Alignment alignment;
  final Widget? fallback;

  const NetImage(
    this.url, {
    super.key,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.fallback,
  });

  @override
  Widget build(BuildContext context) {
    final placeholder =
        fallback ??
        Container(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          alignment: Alignment.center,
          child: Icon(
            Icons.movie_outlined,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        );
    if (url == null || url!.isEmpty) return placeholder;
    // Decode at the size it's drawn at, not the source size, so scrolling
    // rows of posters don't hold and sample full-resolution bitmaps.
    return LayoutBuilder(
      builder: (context, constraints) {
        final dpr = MediaQuery.devicePixelRatioOf(context);
        final width = constraints.hasBoundedWidth
            ? _decodeBucket(constraints.maxWidth * dpr)
            : null;
        final height = constraints.hasBoundedHeight
            ? _decodeBucket(constraints.maxHeight * dpr)
            : null;
        ImageProvider image = CachedArtwork(url!);
        if (width != null || height != null) {
          image = _BoxResizeImage(
            image,
            width: width,
            height: height,
            cover: fit == BoxFit.cover,
          );
        }
        return Image(
          image: image,
          fit: fit,
          alignment: alignment,
          filterQuality: FilterQuality.low,
          errorBuilder: (context, error, stackTrace) => placeholder,
        );
      },
    );
  }
}

/// Rounds a decode size up to a 64px step, so the same artwork drawn at
/// slightly different sizes (rows, grids, window resizes) shares one cache
/// entry instead of being fetched from the cache miss path and decoded again.
int? _decodeBucket(double pixels) {
  if (!pixels.isFinite || pixels <= 0) return null;
  return (pixels / 64).ceil() * 64;
}

/// Decodes an image just large enough for the box it's drawn in. Unlike
/// `cacheWidth`, it knows the source's aspect ratio, so a wide banner cropped
/// into a tall box (BoxFit.cover) is decoded tall enough to stay sharp rather
/// than being sized by width alone. It never upscales.
class _BoxResizeImage extends ImageProvider<_BoxResizeKey> {
  final ImageProvider provider;
  final int? width;
  final int? height;
  final bool cover;

  const _BoxResizeImage(
    this.provider, {
    this.width,
    this.height,
    required this.cover,
  });

  @override
  Future<_BoxResizeKey> obtainKey(ImageConfiguration configuration) {
    // CachedArtwork resolves its key synchronously; SynchronousFuture.then
    // stays synchronous, so cached images still paint on the first frame.
    return provider
        .obtainKey(configuration)
        .then((key) => _BoxResizeKey(key, width, height, cover));
  }

  @override
  ImageStreamCompleter loadImage(
    _BoxResizeKey key,
    ImageDecoderCallback decode,
  ) {
    Future<ui.Codec> decodeResized(
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) {
      return decode(
        buffer,
        getTargetSize: (intrinsicWidth, intrinsicHeight) {
          final scales = [
            if (width != null) width! / intrinsicWidth,
            if (height != null) height! / intrinsicHeight,
          ];
          if (scales.isEmpty) return const ui.TargetImageSize();
          final scale = cover
              ? scales.reduce(math.max)
              : scales.reduce(math.min);
          if (scale >= 1) return const ui.TargetImageSize();
          return ui.TargetImageSize(
            width: (intrinsicWidth * scale).ceil(),
            height: (intrinsicHeight * scale).ceil(),
          );
        },
      );
    }

    final completer = provider.loadImage(key.providerKey, decodeResized);
    completer.addEphemeralErrorListener((error, stackTrace) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });
    return completer;
  }
}

@immutable
class _BoxResizeKey {
  final Object providerKey;
  final int? width;
  final int? height;
  final bool cover;

  const _BoxResizeKey(this.providerKey, this.width, this.height, this.cover);

  @override
  bool operator ==(Object other) =>
      other is _BoxResizeKey &&
      other.providerKey == providerKey &&
      other.width == width &&
      other.height == height &&
      other.cover == cover;

  @override
  int get hashCode => Object.hash(providerKey, width, height, cover);
}

class ScoreLabel extends StatelessWidget {
  final double score;
  const ScoreLabel(this.score, {super.key});

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      const Icon(Icons.star_rounded, color: gold, size: 16),
      const SizedBox(width: 3),
      Text(
        score.toStringAsFixed(1),
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w700,
        ),
      ),
    ],
  );
}

class WatchProgressBar extends StatelessWidget {
  final double value;

  const WatchProgressBar(this.value, {super.key});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: 3,
      child: LinearProgressIndicator(
        value: value,
        backgroundColor: Colors.white24,
        color: accent,
        borderRadius: cardRadius,
      ),
    );
  }
}

class SectionHeader extends StatelessWidget {
  final String title;
  final Widget? trailing;
  final double padding;

  const SectionHeader(
    this.title, {
    super.key,
    this.trailing,
    this.padding = 16,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.fromLTRB(padding, 24, padding, 14),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontSize: MediaQuery.sizeOf(context).width >= mediumWidth
                    ? 23
                    : 19,
              ),
            ),
          ),
          ?trailing,
        ],
      ),
    );
  }
}

/// A titled, horizontally scrolling row of cards. With a mouse, hovering
/// shows arrows at the ends to page through it.
class CardRow extends StatefulWidget {
  final String title;
  final double height;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final double padding;
  final Widget? trailing;

  const CardRow({
    super.key,
    required this.title,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.padding = 16,
    this.trailing,
  });

  @override
  State<CardRow> createState() => _CardRowState();
}

class _CardRowState extends State<CardRow> {
  final _scroll = ScrollController();
  // Hover only shows or hides the arrows, so it shouldn't rebuild the list.
  final _hovering = ValueNotifier(false);

  @override
  void dispose() {
    _scroll.dispose();
    _hovering.dispose();
    super.dispose();
  }

  void _page(int direction) {
    final position = _scroll.position;
    _scroll.animateTo(
      (position.pixels + direction * position.viewportDimension * 0.8).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      ),
      duration: const Duration(milliseconds: 450),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.itemCount == 0) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SectionHeader(
          widget.title,
          padding: widget.padding,
          trailing: widget.trailing,
        ),
        SizedBox(
          height: widget.height,
          child: MouseRegion(
            onEnter: (_) => _hovering.value = true,
            onExit: (_) => _hovering.value = false,
            child: Stack(
              children: [
                ListView.separated(
                  controller: _scroll,
                  scrollDirection: Axis.horizontal,
                  padding: EdgeInsets.symmetric(horizontal: widget.padding),
                  itemCount: widget.itemCount,
                  separatorBuilder: (context, index) =>
                      const SizedBox(width: 10),
                  itemBuilder: widget.itemBuilder,
                ),
                ValueListenableBuilder(
                  valueListenable: _hovering,
                  builder: (context, hovering, arrows) =>
                      hovering ? arrows! : const SizedBox.shrink(),
                  child: Positioned.fill(
                    child: ListenableBuilder(
                      listenable: _scroll,
                      builder: (context, _) {
                        if (!_scroll.hasClients ||
                            !_scroll.position.hasContentDimensions) {
                          return const SizedBox.shrink();
                        }
                        final position = _scroll.position;
                        return Stack(
                          children: [
                            if (position.pixels > position.minScrollExtent)
                              Positioned(
                                left: 0,
                                top: 0,
                                bottom: 0,
                                child: ScrollArrow(
                                  forward: false,
                                  onTap: () => _page(-1),
                                ),
                              ),
                            if (position.pixels < position.maxScrollExtent)
                              Positioned(
                                right: 0,
                                top: 0,
                                bottom: 0,
                                child: ScrollArrow(
                                  forward: true,
                                  onTap: () => _page(1),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// A dark strip with a chevron at the end of a horizontal row, for mice.
class ScrollArrow extends StatelessWidget {
  final bool forward;
  final VoidCallback onTap;
  final double width;
  final bool showScrim;

  const ScrollArrow({
    super.key,
    required this.forward,
    required this.onTap,
    this.width = 48,
    this.showScrim = true,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          hoverColor: showScrim ? null : Colors.transparent,
          child: DecoratedBox(
            decoration: BoxDecoration(
              gradient: !showScrim
                  ? null
                  : LinearGradient(
                      begin: forward
                          ? Alignment.centerRight
                          : Alignment.centerLeft,
                      end: forward
                          ? Alignment.centerLeft
                          : Alignment.centerRight,
                      colors: [
                        Colors.black.withValues(alpha: 0.85),
                        Colors.black.withValues(alpha: 0),
                      ],
                    ),
            ),
            child: Icon(
              forward ? Icons.chevron_right : Icons.chevron_left,
              size: 36,
              color: Colors.white,
              shadows: showScrim
                  ? null
                  : const [Shadow(color: Colors.black87, blurRadius: 6)],
            ),
          ),
        ),
      ),
    );
  }
}

/// Rings a poster while the mouse is over it; the ink highlight would sit
/// under the image and never show.
class HoverRing extends StatefulWidget {
  final Widget child;
  final double radius;

  const HoverRing({super.key, required this.child, this.radius = 12});

  @override
  State<HoverRing> createState() => _HoverRingState();
}

class _HoverRingState extends State<HoverRing> {
  bool _hovering = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onEnter: (_) => setState(() => _hovering = true),
      onExit: (_) => setState(() => _hovering = false),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(widget.radius),
          border: Border.all(
            color: _hovering ? Colors.white : Colors.transparent,
            width: 2,
          ),
        ),
        child: widget.child,
      ),
    );
  }
}

SliverGridDelegate posterGrid(
  BuildContext context,
  double width,
  double padding,
) {
  final columns = (width / 168).round().clamp(width < 350 ? 2 : 3, 12);
  final poster = (width - 2 * padding - (columns - 1) * 12) / columns;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: 12,
    mainAxisSpacing: 16,
    mainAxisExtent:
        poster * 1.5 + 8 + MediaQuery.textScalerOf(context).scale(13) * 2.7,
  );
}

class PosterCard extends StatelessWidget {
  final String title;
  final String? image;
  final double width;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final bool showTitle;
  final double? score;

  const PosterCard({
    super.key,
    required this.title,
    required this.image,
    required this.width,
    required this.onTap,
    this.onLongPress,
    this.showTitle = true,
    this.score,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: width,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: cardRadius,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 2 / 3,
              child: HoverRing(
                child: ClipRRect(
                  borderRadius: cardRadius,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      NetImage(image),
                      if (score != null && score! > 0)
                        Positioned(
                          top: 7,
                          right: 7,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.black87,
                              borderRadius: BorderRadius.circular(7),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 3,
                              ),
                              child: DefaultTextStyle(
                                style: Theme.of(context).textTheme.labelSmall!,
                                child: ScoreLabel(score!),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (showTitle) ...[
              const SizedBox(height: 6),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// Netflix-style "Top 10" card: a huge outlined rank next to the poster.
class RankedCard extends StatelessWidget {
  final int rank;
  final String title;
  final String? image;
  final double posterWidth;
  final VoidCallback onTap;

  const RankedCard({
    super.key,
    required this.rank,
    required this.title,
    required this.image,
    required this.posterWidth,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final height = posterWidth * 3 / 2;
    final digitStyle = TextStyle(
      fontFamily: 'JetBrainsMono',
      fontSize: height * 0.75,
      height: 1,
      fontWeight: FontWeight.w900,
      letterSpacing: -height * 0.08,
    );
    return GestureDetector(
      onTap: onTap,
      child: SizedBox(
        width: posterWidth * (rank >= 10 ? 1.95 : 1.55),
        height: height,
        child: Stack(
          children: [
            Positioned(
              left: 0,
              bottom: -height * 0.06,
              child: Stack(
                children: [
                  Text(
                    '$rank',
                    style: digitStyle.copyWith(
                      foreground: Paint()
                        ..style = PaintingStyle.stroke
                        ..strokeWidth = 3
                        ..color = Theme.of(
                          context,
                        ).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    '$rank',
                    style: digitStyle.copyWith(
                      color: Theme.of(context).scaffoldBackgroundColor,
                    ),
                  ),
                ],
              ),
            ),
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: posterWidth,
              child: Tooltip(
                message: title,
                child: ClipRRect(
                  borderRadius: cardRadius,
                  child: NetImage(image),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Landscape "Continue Watching" card with a progress bar.
class ContinueCard extends StatelessWidget {
  final HistoryEntry entry;
  final double width;
  final VoidCallback onTap;
  final VoidCallback onRemove;
  final VoidCallback onInfo;

  const ContinueCard({
    super.key,
    required this.entry,
    required this.width,
    required this.onTap,
    required this.onRemove,
    required this.onInfo,
  });

  static double heightFor(BuildContext context, double width) =>
      width * 9 / 16 + 14 + MediaQuery.textScalerOf(context).scale(16) * 3;

  @override
  Widget build(BuildContext context) {
    final progress = entry.lastProgress;
    final theme = Theme.of(context);
    return SizedBox(
      width: width,
      child: InkWell(
        borderRadius: cardRadius,
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: HoverRing(
                child: ClipRRect(
                  borderRadius: cardRadius,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      NetImage(
                        entry.title.image,
                        alignment: const Alignment(0, -0.4),
                      ),
                      const DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [Colors.transparent, Colors.black54],
                          ),
                        ),
                      ),
                      Center(
                        child: Container(
                          padding: const EdgeInsets.all(6),
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: Colors.black45,
                            border: Border.all(color: Colors.white60),
                          ),
                          child: const Icon(
                            Icons.play_arrow_rounded,
                            color: Colors.white,
                          ),
                        ),
                      ),
                      if (progress != null)
                        Positioned(
                          left: 10,
                          right: 10,
                          bottom: 8,
                          child: WatchProgressBar(progress.fraction),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        entry.title.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        episodeSummary(entry),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: muted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  icon: const Icon(
                    Icons.more_horiz_rounded,
                    size: 20,
                    color: muted,
                  ),
                  padding: EdgeInsets.zero,
                  onSelected: (value) =>
                      value == 'info' ? onInfo() : onRemove(),
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: 'info',
                      child: Text('Episodes & info'),
                    ),
                    PopupMenuItem(
                      value: 'remove',
                      child: Text('Remove from history'),
                    ),
                  ],
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

String episodeSummary(HistoryEntry entry) {
  final progress = entry.lastProgress;
  final episode = 'Episode ${entry.lastEpisode}';
  if (progress == null || progress.durationMs <= 0) return episode;
  if (progress.isWatched) return '$episode · Watched';
  return '$episode · ${((progress.durationMs - progress.positionMs) / 60000).ceil()} min left';
}
