import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:anigen/widgets/cached_artwork.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/screens/browse_screen.dart';
import 'package:anigen/screens/home_screen.dart';
import 'package:anigen/screens/schedule_screen.dart';
import 'package:anigen/screens/search_screen.dart';
import 'package:anigen/screens/title_screen.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/widgets/app_intro.dart';
import 'package:anigen/widgets/hero_artwork.dart';
import 'package:anigen/widgets/player_swipe.dart';
import 'package:anigen/widgets/title_cards.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  Completer<void>? homeFeedGate;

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
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        if ((body['query'] as String).contains('query AiringSchedule')) {
          return http.Response(
            jsonEncode({
              'data': {
                'p1': {
                  'pageInfo': {'hasNextPage': false},
                  'airingSchedules': [],
                },
              },
            }),
            200,
          );
        }
        await homeFeedGate?.future;
        return http.Response(
          jsonEncode({
            'data': {'top': row, 'season': row, 'popular': row, 'airing': row},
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
    ('Android tablet', const Size(600, 960), TargetPlatform.android),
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
        if (platform == TargetPlatform.macOS || name.endsWith('tablet')) {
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
        final tabs = tester.widget<TabBar>(find.byType(TabBar)).tabs;
        expect(tabs.cast<Tab>().map((tab) => tab.text), [
          'Account',
          'History',
          'Favourites',
        ]);
        final appBar = find.byType(AppBar);
        final gutter = pageGutter(tester.getSize(appBar).width);
        expect(
          tester.widget<AppBar>(appBar).actionsPadding,
          EdgeInsetsDirectional.only(end: gutter),
        );
        final settings = tester.getRect(find.byTooltip('Settings'));
        expect(
          tester.getRect(appBar).right - settings.right,
          greaterThanOrEqualTo(gutter),
        );
        await tester.tap(find.text('Account'));
        await tester.pumpAndSettle();
        expect(find.text('Connect'), findsOneWidget);
        await tester.ensureVisible(find.text('Favourites'));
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

  testWidgets('continue watching is reachable on the first loading frame', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 680);
    tester.view.padding = const FakeViewPadding(top: 28);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetPadding);
    final library = LibraryStore.instance;
    const title = LibraryTitle(title: 'Cold start show', animeId: 'cold-start');
    library.updateProgress(
      title,
      '3',
      const Duration(minutes: 4),
      const Duration(minutes: 20),
    );
    addTearDown(() => library.removeFromHistory(title.animeId!));
    AniListClient.instance.clearCache();
    final gate = homeFeedGate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
      homeFeedGate = null;
    });

    await tester.pumpWidget(
      MaterialApp(theme: appTheme(), home: const BrowseScreen()),
    );
    final skeleton = find.bySemanticsLabel('Loading shows');
    final resume = find.byType(ContinueCard);
    expect(skeleton, findsOneWidget);
    expect(resume.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('Continue watching')).dy,
      greaterThanOrEqualTo(28 + kToolbarHeight),
    );
    expect(
      tester.getBottomLeft(resume).dy,
      lessThanOrEqualTo(tester.getTopLeft(skeleton).dy),
    );

    gate.complete();
    await tester.pumpAndSettle();
    expect(skeleton, findsNothing);
    expect(find.text('Continue watching'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.text('Schedule'),
      250,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Schedule'));
    await tester.pumpAndSettle();
    expect(find.byType(ScheduleScreen), findsOneWidget);
    expect(
      tester
          .widget<SegmentedButton<bool>>(find.byType(SegmentedButton<bool>))
          .selected,
      {false},
    );
  });

  testWidgets(
    'recent searches keep ten titles and persist individual deletes',
    (tester) async {
      final recents = [
        for (var id = 1; id <= 12; id++)
          jsonEncode(LibraryTitle(title: 'Show $id', anilistId: id).toJson()),
      ];
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList('recent_titles', recents);
      addTearDown(() => prefs.remove('recent_titles'));
      final feed = ValueNotifier<AniListHomeFeed?>(null);
      addTearDown(feed.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme(),
          home: SearchScreen(feed: feed),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(InputChip), findsNWidgets(10));
      expect(find.text('Show 10'), findsOneWidget);
      expect(find.text('Show 11'), findsNothing);
      await tester.tap(find.byTooltip('Remove Show 2 from recent searches'));
      await tester.pumpAndSettle();
      expect(find.text('Show 2'), findsNothing);
      expect(find.text('Show 1'), findsOneWidget);
      expect(find.byType(InputChip), findsNWidgets(9));
      expect(prefs.getStringList('recent_titles'), [
        recents.first,
        ...recents.skip(2).take(8),
      ]);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final (platform, modifier, label) in [
    (TargetPlatform.windows, LogicalKeyboardKey.controlLeft, 'Ctrl'),
    (TargetPlatform.macOS, LogicalKeyboardKey.metaLeft, '⌘'),
  ]) {
    testWidgets('${label}K focuses Search and ${label}1–3 switch tabs', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpWidget(
        MaterialApp(
          theme: appTheme().copyWith(platform: platform),
          home: const HomeScreen(),
        ),
      );
      await tester.pumpAndSettle();
      final search = find.byType(TextField);
      expect(search, findsNothing);

      Future<void> press(LogicalKeyboardKey key) async {
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(key);
        await tester.sendKeyUpEvent(modifier);
        await tester.pumpAndSettle();
      }

      await press(LogicalKeyboardKey.keyK);
      final input = tester.widget<TextField>(search);
      expect(input.focusNode!.hasPrimaryFocus, isTrue);
      await tester.enterText(search, 'A');
      await press(LogicalKeyboardKey.keyK);
      expect(
        input.controller!.selection,
        const TextSelection(baseOffset: 0, extentOffset: 1),
      );
      await press(LogicalKeyboardKey.digit3);
      expect(find.text('History'), findsOneWidget);
      expect(input.focusNode!.hasFocus, isFalse);
      await press(LogicalKeyboardKey.digit2);
      expect(search, findsOneWidget);
      await press(LogicalKeyboardKey.digit1);
      expect(find.byType(BrowseScreen), findsOneWidget);
      expect(search, findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('airing schedule groups local days and filters followed titles', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 680);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    const favourite = LibraryTitle(title: 'Followed show', anilistId: 101);
    final library = LibraryStore.instance;
    library.toggleFavourite(favourite);
    addTearDown(() => library.toggleFavourite(favourite));

    final batches = <int>[];
    final client = AniListClient.forTesting(
      MockClient((request) async {
        final body = jsonDecode(request.body) as Map<String, dynamic>;
        final variables = body['variables'] as Map<String, dynamic>;
        final firstPage = variables['p1'] as int;
        batches.add(firstPage);
        if (batches.length == 1) return http.Response('{}', 503);
        final start = DateTime.fromMillisecondsSinceEpoch(
          ((variables['from'] as int) + 1) * 1000,
        );
        final tomorrow = DateTime(
          start.year,
          start.month,
          start.day + 1,
          19,
          30,
        );
        Map<String, Object> episode(
          int id,
          String title,
          DateTime time, {
          bool adult = false,
          List<String> genres = const [],
        }) => {
          'airingAt': time.millisecondsSinceEpoch ~/ 1000,
          'episode': 4,
          'media': {
            'id': id,
            'title': {'english': title},
            'isAdult': adult,
            'genres': genres,
          },
        };

        return http.Response(
          jsonEncode({
            'data': {
              'p1': {
                'pageInfo': {'hasNextPage': true},
                'airingSchedules': [
                  episode(101, 'Followed show', start),
                  episode(102, 'Other show', start),
                  episode(103, 'Adult show', start, adult: true),
                  episode(104, 'Hidden genre', start, genres: ['Ecchi']),
                  episode(
                    105,
                    'Another hidden genre',
                    start,
                    genres: ['Hentai'],
                  ),
                ],
              },
              'p2': {
                'pageInfo': {'hasNextPage': false},
                'airingSchedules': [episode(106, 'Tomorrow show', tomorrow)],
              },
              'p3': {
                'pageInfo': {'hasNextPage': false},
                'airingSchedules': [],
              },
              'p4': {
                'pageInfo': {'hasNextPage': false},
                'airingSchedules': [],
              },
            },
          }),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: appTheme(),
        home: ScheduleScreen(client: client),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Couldn’t load the airing schedule'), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(find.byType(Tab), findsNWidgets(7));
    expect(find.text('Followed show'), findsOneWidget);
    expect(find.text('Aired'), findsOneWidget);
    expect(find.text('Other show'), findsNothing);

    await tester.tap(find.text('Tomorrow'));
    await tester.pumpAndSettle();
    expect(find.text('No episodes airing this day'), findsOneWidget);
    await tester.tap(find.text('All'));
    await tester.pumpAndSettle();
    expect(find.text('Tomorrow show'), findsOneWidget);
    expect(find.text('Episode 4 · 7:30 PM'), findsOneWidget);
    expect(find.text('Aired'), findsNothing);
    await tester.tap(find.text('Today'));
    await tester.pumpAndSettle();
    expect(find.text('Other show'), findsOneWidget);
    expect(find.text('Adult show'), findsNothing);
    expect(find.text('Hidden genre'), findsNothing);
    expect(find.text('Another hidden genre'), findsNothing);
    expect(batches, [1, 1]);

    await tester.drag(
      find.byType(CustomScrollView).first,
      const Offset(0, 350),
    );
    await tester.pumpAndSettle();
    expect(batches, [1, 1, 1]);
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
