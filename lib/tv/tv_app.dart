import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:anigen/tv/screens/tv_shell.dart';
import 'package:anigen/tv/tv_theme.dart';

/// The remote-driven interface for Android TV and TV development builds.
class TvApp extends StatelessWidget {
  const TvApp({super.key, this.scaffoldMessengerKey});

  final GlobalKey<ScaffoldMessengerState>? scaffoldMessengerKey;

  static const _activationKeys = [
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.select,
    LogicalKeyboardKey.gameButtonA,
    LogicalKeyboardKey.numpadEnter,
  ];

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Anigen',
    debugShowCheckedModeBanner: false,
    scaffoldMessengerKey: scaffoldMessengerKey,
    theme: tvTheme(),
    shortcuts: {
      for (final MapEntry(:key, :value) in WidgetsApp.defaultShortcuts.entries)
        if (key is! SingleActivator ||
            !_activationKeys.contains(key.trigger) ||
            value is! ActivateIntent)
          key: value,
      for (final key in _activationKeys)
        SingleActivator(key, includeRepeats: false): const ActivateIntent(),
    },
    home: const TvShell(),
  );
}
