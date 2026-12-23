import 'package:anigen/theme.dart';
import 'package:anigen/widgets/cached_artwork.dart';
import 'package:flutter/material.dart';

class HeroArtwork extends StatelessWidget {
  final String? banner;
  final String? cover;
  final bool wide;
  final bool resizeToWidth;

  /// The parent supplies its own scrims and repaint boundary.
  final bool artOnly;

  const HeroArtwork({
    super.key,
    required this.banner,
    required this.cover,
    required this.wide,
    this.resizeToWidth = false,
    this.artOnly = false,
  });

  Widget _image(String? url, int? width, {Widget? fallback}) {
    final placeholder = fallback ?? const ColoredBox(color: panel);
    if (url == null || url.isEmpty) return placeholder;
    return Image(
      image: ResizeImage.resizeIfNeeded(width, null, CachedArtwork(url)),
      fit: BoxFit.cover,
      alignment: url == cover ? const Alignment(0, -0.6) : Alignment.center,
      excludeFromSemantics: true,
      errorBuilder: (context, error, stack) => placeholder,
    );
  }

  @override
  Widget build(BuildContext context) {
    final image = LayoutBuilder(
      builder: (context, bounds) {
        final preferCover = bounds.maxWidth < bounds.maxHeight * 1.15;
        final width =
            resizeToWidth && bounds.maxWidth > 0 && bounds.hasBoundedWidth
            ? (bounds.maxWidth * MediaQuery.devicePixelRatioOf(context)).ceil()
            : null;
        return preferCover
            ? _image(cover, width, fallback: _image(banner, width))
            : _image(banner, width, fallback: _image(cover, width));
      },
    );
    if (artOnly) return image;
    return RepaintBoundary(
      child: Stack(
        fit: StackFit.expand,
        children: [
          image,
          if (wide)
            const DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [crust, Color(0xDE08080B), Color(0x0008080B)],
                  stops: [0, 0.23, 0.75],
                ),
              ),
            ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: const [
                  Colors.black54,
                  Colors.transparent,
                  Color(0xCC08080B),
                  crust,
                ],
                stops: wide
                    ? const [0, 0.28, 0.94, 1]
                    : const [0, 0.30, 0.71, 1],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
