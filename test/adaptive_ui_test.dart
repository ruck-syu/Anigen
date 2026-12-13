import 'dart:convert';
import 'dart:ui' as ui;

import 'package:anigen/widgets/cached_artwork.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/screens/home_screen.dart';
import 'package:anigen/screens/title_screen.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/widgets/app_intro.dart';
import 'package:anigen/widgets/hero_artwork.dart';
import 'package:anigen/widgets/player_swipe.dart';
import 'package:anigen/widgets/title_cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() {
    SharedPreferences.setMockInitialValues({});
    const row = {
      'media': [
        {
          'id': 1,
          'idMal': 2,
          'title': {
            'english': 'A very long title that needs to wrap gracefully',
          },
          'description': 'An adventure in space.',
          'averageScore': 87,
          'episodes': 24,
          'seasonYear': 2026,
          'genres': ['Adventure'],
        },
      ],
    };
    http.runWithClient(
      () => AniListClient.instance,
      () => MockClient((request) async {
        return http.Response(
          jsonEncode({
            'data': {'top': row, 'season': row, 'popular': row},
          }),
          200,
        );
      }),
    );
  });

  testWidgets('intro contains only the A and clears after launch', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        home: const AppIntro(child: SizedBox()),
      ),
    );
    expect(find.byType(AnigenLogo), findsOneWidget);
    expect(find.byType(Text), findsNothing);
    await tester.pump(const Duration(milliseconds: 1150));
    expect(find.byType(AnigenLogo), findsOneWidget);
    await tester.pumpAndSettle();
    expect(find.byType(AnigenLogo), findsNothing);
  });

  for (final (name, size, platform) in [
    ('phone', const Size(320, 640), TargetPlatform.android),
    ('portrait tablet', const Size(820, 1180), TargetPlatform.iOS),
    ('landscape tablet', const Size(1180, 820), TargetPlatform.iOS),
    ('macOS', const Size(1440, 900), TargetPlatform.macOS),
    ('Windows', const Size(1440, 900), TargetPlatform.windows),
  ]) {
    testWidgets(
      '$name shows one mark and keeps discovery and history reachable',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = size;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            theme: appTheme().copyWith(platform: platform),
            home: const HomeScreen(),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(AnigenLogo), findsOneWidget);
        expect(find.text('Play'), findsOneWidget);
        expect(find.byTooltip('Settings'), findsNothing);
        if (name == 'phone') {
          final glass = tester.getRect(find.byType(BackdropFilter));
          expect(glass.width, closeTo((size.width - 32) * 0.95, 0.01));
          expect(glass.height, closeTo(68 * 0.95, 0.01));
          expect(glass.bottom, closeTo(size.height - 10, 0.01));
          bool blurEnabled() => tester
              .widget<BackdropFilter>(find.byType(BackdropFilter))
              .enabled;
          expect(blurEnabled(), isTrue);
          final drag = await tester.startGesture(const Offset(160, 285));
          await drag.moveBy(const Offset(0, -80));
          await tester.pump();
          expect(blurEnabled(), isFalse);
          await drag.up();
          await tester.pumpAndSettle();
          expect(blurEnabled(), isTrue);
        }
        expect(find.text('Anigen'), findsNothing);
        final home = tester.getCenter(find.text('Home'));
        if (platform == TargetPlatform.macOS) {
          final glass = tester.getRect(find.byType(BackdropFilter));
          expect(glass.center.dy, closeTo(size.height / 2, 1));
          expect(glass.left, greaterThan(0));
          expect(glass.right, lessThan(88));
          expect(
            tester.getRect(find.byType(AnigenLogo)).bottom,
            lessThan(glass.top),
          );
          expect(glass.contains(home), isTrue);
        }
        if (platform == TargetPlatform.windows) {
          expect(home.dy, lessThan(68));
        } else if (name == 'phone') {
          expect(home.dy, greaterThan(size.height - 68));
        } else {
          expect(home.dx, lessThan(88));
        }
        await tester.tap(find.text('Search'));
        await tester.pumpAndSettle();
        expect(find.text('Popular now'), findsOneWidget);
        Rect headerRect(String title) => tester.getRect(
          find.descendant(of: find.byType(AppBar), matching: find.text(title)),
        );
        final searchHeader = headerRect('Search');
        await tester.tap(find.text('My list'));
        await tester.pumpAndSettle();
        final listHeader = headerRect('My list');
        expect(listHeader.topLeft, searchHeader.topLeft);
        expect(listHeader.height, searchHeader.height);
        expect(find.text('History'), findsOneWidget);
        expect(find.byTooltip('Settings'), findsOneWidget);
        await tester.tap(find.text('Favourites'));
        await tester.pumpAndSettle();
        tester.view.physicalSize = const Size(710, 420);
        await tester.pumpAndSettle();
        expect(
          find.text('Tap the heart on a show to save it here.'),
          findsOneWidget,
        );
        await tester.tap(find.text('Home'));
        await tester.pumpAndSettle();
        expect(find.text('Play'), findsOneWidget);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets('resume and history stay in sync across layouts', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final library = LibraryStore.instance;
    addTearDown(library.clearHistory);
    library.updateProgress(
      const LibraryTitle(title: 'A voyage', animeId: 'show', malId: 2),
      '5',
      const Duration(minutes: 16),
      const Duration(minutes: 24),
    );
    await tester.pumpWidget(
      MaterialApp(theme: appTheme(), home: const HomeScreen()),
    );
    await tester.pumpAndSettle();
    expect(find.text('Resume'), findsOneWidget);
    expect(find.text('Continue watching'), findsOneWidget);
    await tester.tap(find.text('My list'));
    await tester.pumpAndSettle();
    expect(find.text('Episode 5 · 8 min left'), findsOneWidget);
    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    expect(find.byType(ContinueCard), findsOneWidget);
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from history'));
    await tester.pumpAndSettle();
    expect(find.text('Shows you watch will appear here.'), findsOneWidget);
    await tester.tap(find.text('Home'));
    await tester.pumpAndSettle();
    expect(find.text('Play'), findsOneWidget);
    expect(find.text('Continue watching'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('hero uses uncapped cover on phone and banner on wide screens', (
    tester,
  ) async {
    const cover = CachedArtwork('https://example.com/extraLarge.jpg');
    const banner = CachedArtwork('https://example.com/banner.jpg');
    for (final key in [cover, banner]) {
      final recorder = ui.PictureRecorder();
      ui.Canvas(recorder);
      final picture = recorder.endRecording();
      final image = picture.toImageSync(2, 2);
      picture.dispose();
      imageCache.putIfAbsent(
        key,
        () =>
            OneFrameImageStreamCompleter(Future.value(ImageInfo(image: image))),
      );
      addTearDown(() => imageCache.evict(key));
    }
    for (final (size, expected) in [
      (const Size(390, 400), cover),
      (const Size(780, 320), banner),
    ]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: Center(
            child: SizedBox.fromSize(
              size: size,
              child: HeroArtwork(
                banner: banner.url,
                cover: cover.url,
                wide: size.width > 600,
              ),
            ),
          ),
        ),
      );
      expect(tester.widget<Image>(find.byType(Image)).image, expected);
    }
  });

  testWidgets(
    'video swipe wins vertical drags but preserves taps and seeking',
    (tester) async {
      final decisions = <bool?>[];
      var movement = 0.0;
      var taps = 0;
      var seeks = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PlayerSwipe(
            onUpdate: (delta) => movement += delta,
            onSettle: (expand, velocity) => decisions.add(expand),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              onHorizontalDragUpdate: (_) => seeks++,
              onVerticalDragUpdate: (_) =>
                  fail('The media control intercepted the swipe'),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      final surface = find.byType(PlayerSwipe);
      await tester.tap(surface);
      await tester.drag(surface, const Offset(100, 0));
      expect(taps, 1);
      expect(seeks, greaterThan(0));
      expect(decisions, isEmpty);
      await tester.drag(surface, const Offset(0, 100));
      expect(movement, closeTo(100, 1));
      await tester.drag(surface, const Offset(0, -100));
      await tester.drag(surface, const Offset(0, 32));
      await tester.fling(surface, const Offset(0, 60), 1000);
      final gesture = await tester.startGesture(tester.getCenter(surface));
      await gesture.moveBy(const Offset(0, 90));
      await gesture.cancel();
      expect(decisions, [false, true, null, false, null]);
    },
  );

  testWidgets('playing episode accommodates larger text', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 640),
              textScaler: TextScaler.linear(2),
            ),
            child: SizedBox(
              width: 320,
              child: EpisodeTile(
                episode: Episode(number: '10', url: 'episode'),
                image: null,
                progress: null,
                isPlaying: true,
                onTap: () {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Now playing'), findsOneWidget);
  });

  test('history distinguishes remaining time from completed episodes', () {
    String summary(EpisodeProgress progress) => episodeSummary(
      HistoryEntry(
        title: const LibraryTitle(title: 'Test'),
        lastEpisode: '3',
        updatedAt: 0,
        episodes: {'3': progress},
      ),
    );
    expect(summary(const EpisodeProgress(0, 0)), 'Episode 3');
    expect(
      summary(const EpisodeProgress(31000, 300000)),
      'Episode 3 · 5 min left',
    );
    expect(
      summary(const EpisodeProgress(299000, 300000)),
      'Episode 3 · Watched',
    );
  });
}
