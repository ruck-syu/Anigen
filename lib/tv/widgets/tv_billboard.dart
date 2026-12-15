import 'package:flutter/material.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/widgets/hero_artwork.dart';

/// The title and metadata stay in the safe area. Art bleeds to the edges.
class TvBillboard extends StatelessWidget {
  const TvBillboard({super.key, required this.title, this.info, this.caption});
  final LibraryTitle title;
  final AniListMedia? info;
  final String? caption;

  @override
  Widget build(BuildContext context) {
    final details = info;
    final score = details?.scoreOutOfTen;
    final meta = [
      if (details?.seasonYear != null) '${details!.seasonYear}',
      if (details?.format != null) details!.format!,
      ...?details?.genres.take(3),
    ];
    final description = details?.description ?? caption;
    return Stack(
      fit: StackFit.expand,
      children: [
        HeroArtwork(
          banner: details?.banner,
          cover: details?.image ?? title.image,
          wide: true,
          resizeToWidth: true,
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Color(0xa008080b),
                Color(0x8f08080b),
                Colors.transparent,
              ],
              stops: [0, .48, .86],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            TvStyle.gutter,
            TvStyle.vertical,
            TvStyle.horizontal,
            0,
          ),
          child: FractionallySizedBox(
            widthFactor: .71,
            alignment: Alignment.centerLeft,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisAlignment: MainAxisAlignment.center,
              spacing: 9,
              children: [
                Text(
                  details?.title ?? title.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Theme.of(context).textTheme.headlineLarge,
                ),
                if (meta.isNotEmpty || score != null)
                  Row(
                    children: [
                      if (score != null) ...[
                        const Icon(Icons.star_rounded, color: gold, size: 22),
                        Text(
                          ' ${score.toStringAsFixed(1)}   ',
                          style: const TextStyle(
                            fontFamily: mono,
                            color: gold,
                            fontSize: 16,
                          ),
                        ),
                      ],
                      Expanded(
                        child: Text(
                          meta.join('  ·  '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                if (description != null)
                  Flexible(
                    child: Text(
                      description.replaceAll(RegExp(r'\s+'), ' '),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: TvStyle.detail.copyWith(color: Colors.white70),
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
