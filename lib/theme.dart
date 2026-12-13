import 'package:flutter/material.dart';

const crust = Color(0xFF08080B);
const mantle = Color(0xFF101014);
const panel = Color(0xFF19191F);
const accent = Color(0xFFFF3044);
const muted = Color(0xFFA3A3AF);
const gold = Color(0xFFFFCC67);
const cardRadius = BorderRadius.all(Radius.circular(12));
const mono = 'JetBrainsMono';

double pageGutter(double width) => width >= 1200
    ? 48
    : width >= 900
    ? 30
    : width >= 600
    ? 26
    : 18;

ThemeData appTheme() {
  const colors = ColorScheme.dark(
    surface: crust,
    surfaceContainer: mantle,
    surfaceContainerHigh: panel,
    surfaceContainerHighest: panel,
    onSurface: Color(0xFFFAFAFC),
    onSurfaceVariant: muted,
    primary: accent,
    onPrimary: Colors.white,
    secondary: accent,
    secondaryContainer: panel,
    onSecondaryContainer: Colors.white,
    error: Color(0xFFFF7582),
    outlineVariant: Color(0x19FFFFFF),
  );
  final base = ThemeData(
    useMaterial3: true,
    colorScheme: colors,
    fontFamily: 'PlusJakartaSans',
  );
  final type = base.textTheme;
  const shape = RoundedRectangleBorder(borderRadius: cardRadius);
  return base.copyWith(
    scaffoldBackgroundColor: crust,
    textTheme: type.copyWith(
      headlineMedium: type.headlineMedium?.copyWith(
        fontSize: 30,
        fontWeight: FontWeight.w800,
        letterSpacing: -1,
      ),
      titleMedium: type.titleMedium?.copyWith(
        fontSize: 19,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.6,
      ),
      bodySmall: type.bodySmall?.copyWith(
        fontSize: 13,
        height: 1.3,
        letterSpacing: 0,
      ),
      bodyMedium: type.bodyMedium?.copyWith(height: 1.5, letterSpacing: 0),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: crust,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      centerTitle: false,
      titleTextStyle: type.titleLarge?.copyWith(
        fontWeight: FontWeight.w800,
        letterSpacing: -0.6,
      ),
    ),
    cardTheme: const CardThemeData(color: panel, elevation: 0, shape: shape),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: panel,
      border: OutlineInputBorder(
        borderRadius: cardRadius,
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: cardRadius,
        borderSide: BorderSide(color: accent, width: 1.5),
      ),
      hintStyle: TextStyle(color: muted),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        shape: shape,
        minimumSize: const Size(48, 48),
        textStyle: type.labelLarge?.copyWith(fontWeight: FontWeight.w800),
      ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: ElevatedButton.styleFrom(
        shape: shape,
        backgroundColor: accent,
        foregroundColor: Colors.white,
      ),
    ),
    listTileTheme: const ListTileThemeData(
      shape: shape,
      iconColor: Colors.white,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected) ? Colors.white : null,
      ),
    ),
    dividerTheme: DividerThemeData(color: colors.outlineVariant),
    progressIndicatorTheme: const ProgressIndicatorThemeData(color: accent),
  );
}
