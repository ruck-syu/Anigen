import 'package:flutter/material.dart';
import 'package:anigen/theme.dart';

/// Sizes in logical pixels at the 960 × 540 design size.
abstract final class TvStyle {
  static const horizontal = 48.0;
  static const vertical = 27.0;
  static const gutter = 16.0;
  static const gap = 12.0;
  static const radius = cardRadius;
  // Only the tile padding extends into overscan. The 24px icon starts at 48.
  static const railInset = horizontal - 8;
  static const railTile = 40.0;
  static const railEnd = 8.0;
  static const railWidth = railInset + railTile + railEnd;
  static const railExpandedWidth = 208.0;
  static const rowInset = horizontal - gutter;
  static const billboardFraction = .42;
  static const ring = Color(0xFFFAFAFC);
  static const glow = Color(0x99FF3044);
  static const label = TextStyle(fontSize: 18, fontWeight: FontWeight.w700);
  static const detail = TextStyle(fontSize: 16, color: muted, height: 1.3);
}

class TvSafeArea extends StatelessWidget {
  const TvSafeArea({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => SafeArea(
    minimum: const EdgeInsets.symmetric(
      horizontal: TvStyle.horizontal,
      vertical: TvStyle.vertical,
    ),
    child: child,
  );
}

ThemeData tvTheme() {
  final base = appTheme();
  final type = base.textTheme;
  return base.copyWith(
    splashFactory: NoSplash.splashFactory,
    hoverColor: Colors.transparent,
    textTheme: type.copyWith(
      displaySmall: type.displaySmall?.copyWith(
        fontFamily: 'BebasNeue',
        fontSize: 40,
        height: 1.05,
      ),
      headlineLarge: type.headlineMedium?.copyWith(fontSize: 36, height: 1.1),
      headlineMedium: type.headlineMedium?.copyWith(fontSize: 28, height: 1.15),
      titleLarge: type.titleMedium?.copyWith(fontSize: 23, height: 1.2),
      titleMedium: type.titleMedium?.copyWith(fontSize: 18),
      bodyLarge: type.bodyLarge?.copyWith(fontSize: 18, height: 1.4),
      bodyMedium: type.bodyMedium?.copyWith(fontSize: 16, height: 1.35),
      bodySmall: type.bodySmall?.copyWith(fontSize: 16),
      labelLarge: type.labelLarge?.merge(TvStyle.label),
    ),
  );
}
