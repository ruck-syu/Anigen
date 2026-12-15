import 'package:flutter/material.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_focusable.dart';
import 'package:anigen/widgets/cached_artwork.dart';

class TvPosterCard extends StatelessWidget {
  const TvPosterCard({
    super.key,
    required this.title,
    required this.focusNode,
    required this.onSelect,
    this.history,
    this.banner,
  });

  final LibraryTitle title;
  final FocusNode focusNode;
  final VoidCallback onSelect;
  final HistoryEntry? history;
  final String? banner;

  @override
  Widget build(BuildContext context) {
    final entry = history;
    final landscape = entry != null;
    final url = banner ?? title.image;
    return TvFocusable(
      focusNode: focusNode,
      onSelect: onSelect,
      child: ClipRRect(
        borderRadius: TvStyle.radius,
        child: AspectRatio(
          aspectRatio: landscape ? 1.65 : .69,
          child: Stack(
            fit: StackFit.expand,
            children: [
              const ColoredBox(color: panel),
              if (url != null && url.isNotEmpty) _PosterImage(url: url),
              const DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Colors.transparent, Color(0xF208080B)],
                    stops: [.4, 1],
                  ),
                ),
              ),
              if (landscape)
                const Positioned(
                  left: 10,
                  top: 10,
                  child: Icon(
                    Icons.play_circle_fill_rounded,
                    size: 30,
                    shadows: [Shadow(blurRadius: 8)],
                  ),
                ),
              Positioned(
                left: 10,
                right: 10,
                bottom: 12,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title.title,
                      maxLines: landscape ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                      style: TvStyle.label.copyWith(
                        height: 1.18,
                        shadows: const [Shadow(blurRadius: 6)],
                      ),
                    ),
                    if (landscape)
                      Text(
                        'Episode ${entry.lastEpisode}',
                        maxLines: 1,
                        style: TvStyle.detail.copyWith(color: Colors.white),
                      ),
                  ],
                ),
              ),
              if (landscape)
                Align(
                  alignment: Alignment.bottomCenter,
                  child: LinearProgressIndicator(
                    minHeight: 5,
                    backgroundColor: Colors.white24,
                    value: entry.lastProgress?.fraction ?? 0,
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Rows keep all their focus stops mounted. Only subscribe to artwork near
/// the viewport, so a full catalogue doesn't pin every decoded poster in RAM.
class _PosterImage extends StatefulWidget {
  const _PosterImage({required this.url});
  final String url;

  @override
  State<_PosterImage> createState() => _PosterImageState();
}

class _PosterImageState extends State<_PosterImage> {
  final _positions = <ScrollPosition>[];
  bool _visible = false;
  bool _scheduled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _detach();
    for (final axis in Axis.values) {
      final position = Scrollable.maybeOf(context, axis: axis)?.position;
      if (position != null) {
        _positions.add(position);
        position.isScrollingNotifier.addListener(_check);
      }
    }
    _check();
  }

  @override
  void didUpdateWidget(_PosterImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    _check();
  }

  void _detach() {
    for (final position in _positions) {
      position.isScrollingNotifier.removeListener(_check);
    }
    _positions.clear();
  }

  @override
  void dispose() {
    _detach();
    super.dispose();
  }

  void _check() {
    // Check after a scroll settles, never on every animation frame.
    if (_scheduled || _positions.any((p) => p.isScrollingNotifier.value)) {
      return;
    }
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final box = context.findRenderObject()! as RenderBox;
      final bounds = MatrixUtils.transformRect(
        box.getTransformTo(null),
        box.paintBounds,
      );
      final visible = bounds.overlaps(
        (Offset.zero & MediaQuery.sizeOf(context)).inflate(160),
      );
      if (_visible != visible) setState(() => _visible = visible);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!_visible) return const SizedBox.expand();
    return LayoutBuilder(
      builder: (context, size) => Image(
        image: ResizeImage.resizeIfNeeded(
          (size.maxWidth * MediaQuery.devicePixelRatioOf(context) * 1.06)
              .ceil(),
          null,
          CachedArtwork(widget.url),
        ),
        fit: BoxFit.cover,
        alignment: const Alignment(0, -.55),
        excludeFromSemantics: true,
        errorBuilder: (_, _, _) =>
            const Center(child: Icon(Icons.movie_outlined, color: muted)),
      ),
    );
  }
}
