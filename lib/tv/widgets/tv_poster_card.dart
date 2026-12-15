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

  static const portraitRatio = .69;
  static const landscapeRatio = 1.65;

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
          aspectRatio: landscape ? landscapeRatio : portraitRatio,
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

/// The list cache builds the next posters before they enter the viewport.
/// Image resolves the resized provider immediately and reuses equal keys.
class _PosterImage extends StatelessWidget {
  const _PosterImage({required this.url});
  final String url;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, size) => Image(
        image: ResizeImage.resizeIfNeeded(
          (size.maxWidth * MediaQuery.devicePixelRatioOf(context) * 1.06)
              .ceil(),
          null,
          CachedArtwork(url),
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
