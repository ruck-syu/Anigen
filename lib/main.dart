import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:anigen/screens/home_screen.dart';
import 'package:anigen/providers/scraper_store.dart';
import 'package:anigen/services/anilist_account.dart';
import 'package:anigen/services/app_update.dart';
import 'package:anigen/services/episode_alerts.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/tv/tv_app.dart';
import 'package:anigen/tv/tv_platform.dart';
import 'package:anigen/widgets/app_intro.dart';
import 'package:anigen/theme.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();

  // Pick up scraper updates published in the scraper repo without a new build
  ScraperStore.refresh();

  // Watch history and My List, needed by the first screen
  await LibraryStore.instance.load();

  // AniList sign-in, if any; syncs in the background
  AniListAccount.instance.load();

  // New episode alerts, if turned on
  EpisodeAlerts.start();

  // The bundled fonts' licences, for the licences page in settings
  LicenseRegistry.addLicense(() async* {
    for (final (font, file) in [
      ('JetBrains Mono', 'OFL-JetBrainsMono.txt'),
      ('Bebas Neue', 'OFL-BebasNeue.txt'),
      ('Plus Jakarta Sans', 'OFL-PlusJakartaSans.txt'),
    ]) {
      yield LicenseEntryWithLineBreaks([
        font,
      ], await rootBundle.loadString('assets/fonts/$file'));
    }
  });

  // Set system navigation bar color
  SystemChrome.setSystemUIOverlayStyle(
    const SystemUiOverlayStyle(
      systemNavigationBarColor: Colors.transparent,
      systemNavigationBarIconBrightness: Brightness.light,
    ),
  );

  await TvPlatform.detect();
  if (TvPlatform.isTv) {
    // Low-RAM TVs leave swap nearly full once decoded artwork crosses 100 MB.
    PaintingBinding.instance.imageCache
      ..maximumSize = 150
      ..maximumSizeBytes = 40 << 20;
  }
  final messenger = AnigenApp._messengerKey;
  runApp(
    TvPlatform.isTv
        ? TvApp(scaffoldMessengerKey: messenger)
        : const AnigenApp(),
  );
  if (AppUpdate.isSupported) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      AppUpdate.onInstallFailed = (message) {
        messenger.currentState?.showSnackBar(
          SnackBar(content: Text('update failed: $message')),
        );
      };
      AppUpdate.listenForInstallStatus();
    });
  }
}

class AnigenApp extends StatelessWidget {
  const AnigenApp({super.key});

  static final _messengerKey = GlobalKey<ScaffoldMessengerState>();

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Anigen',
      scaffoldMessengerKey: _messengerKey,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const _AppScrollBehavior(),
      builder: (context, child) => AppIntro(child: child!),
      theme: appTheme(),
      home: const HomeScreen(),
    );
  }
}

/// Lets a mouse drag rows and carousels too, as on touch screens.
class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices => {
    ...super.dragDevices,
    PointerDeviceKind.mouse,
  };
}
