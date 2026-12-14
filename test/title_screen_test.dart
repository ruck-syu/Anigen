import 'dart:convert';

import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/providers/scraper_store.dart';
import 'package:anigen/screens/title_screen.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

const _short = LibraryTitle(title: 'Short show', animeId: 'short-show');
const _long = LibraryTitle(title: 'Long show', animeId: 'long-show');
const _marathon = LibraryTitle(
  title: 'Marathon show',
  animeId: 'marathon-show',
);

void main() {
  final library = LibraryStore.instance;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    ScraperStore.resetForTest();
    AnimeProvider.clearCache();
    final numbers = {
      'short-show': ['1', '2', '3'],
      'alternate-show': ['9'],
      'long-show': [for (var i = 1; i <= 125; i++) '$i'],
      'marathon-show': [for (var i = 0; i <= 200; i++) '${i + 10}'],
    };
    final episodes = {
      for (final entry in numbers.entries)
        entry.key: [
          for (final number in entry.value)
            {'number': number, 'url': '${entry.key}-$number'},
        ],
    };
    ScraperStore.fetchOverride = (uri, {headers}) async {
      if (uri.path.endsWith('/manifest.json')) {
        return http.Response('''
          {"runtimeVersion": 1, "version": "1.0", "defaultScraper": "test",
           "scrapers": [{"id": "test", "name": "Test", "host": "test.example",
                         "version": "1.0", "script": "scrapers/test.js"}]}
        ''', 200);
      }
      return http.Response('''
        const episodes = ${jsonEncode(episodes)};
        globalThis.scraper = {
          async search() { return [{title: 'Alternate source', url: 'alternate-show'}]; },
          async getEpisodes(id) { return episodes[id]; },
          async getStreamLink() { return null; },
        };
      ''', 200);
    };
    await library.load();
    final provider = AnimeProvider();
    // Populate the real provider cache before the widgets run in fake async.
    for (final id in numbers.keys) {
      await provider.getEpisodes(id);
    }
    await provider.search(_short.title);
  });

  setUp(library.clearHistory);

  tearDownAll(() {
    library.clearHistory();
    ScraperStore.resetForTest();
    AnimeProvider.clearCache();
  });

  testWidgets('the app bar can change source after episodes load', (
    tester,
  ) async {
    await _pumpTitle(tester, _short);
    expect(_firstEpisode(tester), '1');

    final changeSource = find.descendant(
      of: find.byType(AppBar),
      matching: find.byTooltip('Change source'),
    );
    expect(changeSource, findsOneWidget);
    await tester.tap(changeSource);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Alternate source'));
    await tester.pumpAndSettle();
    expect(_firstEpisode(tester), '9');
    expect(changeSource, findsOneWidget);
  });

  testWidgets(
    'ranges start at the resume episode and support sorting and jumping',
    (tester) async {
      library.setEpisodeWatched(_long, '50', watched: true);
      await _pumpTitle(tester, _long);

      final firstRange = find.widgetWithText(ChoiceChip, '1–50');
      final resumeRange = find.widgetWithText(ChoiceChip, '51–100');
      expect(tester.widget<ChoiceChip>(resumeRange).selected, isTrue);
      expect(_firstEpisode(tester), '51');

      await tester.tap(firstRange);
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(firstRange).selected, isTrue);
      expect(_firstEpisode(tester), '1');

      await tester.tap(find.text('Oldest'));
      await tester.pumpAndSettle();
      expect(find.text('Newest'), findsOneWidget);
      expect(_firstEpisode(tester), '50');

      final filter = find.byType(TextField);
      await tester.enterText(filter, '120');
      await tester.pumpAndSettle();
      expect(find.byType(ChoiceChip), findsNothing);
      expect(find.text('Episode 120'), findsOneWidget);
      expect(find.byType(EpisodeTile), findsOneWidget);

      await tester.enterText(filter, '999');
      await tester.pumpAndSettle();
      expect(find.text('No matching episodes'), findsOneWidget);
      await tester.tap(find.byTooltip('Clear episode filter'));
      await tester.pumpAndSettle();
      expect(tester.widget<ChoiceChip>(firstRange).selected, isTrue);
      expect(_firstEpisode(tester), '50');
    },
  );

  testWidgets('shows over 200 episodes use actual numbers in 100-item ranges', (
    tester,
  ) async {
    await _pumpTitle(tester, _marathon);
    expect(find.widgetWithText(ChoiceChip, '10–109'), findsOneWidget);
    expect(find.widgetWithText(ChoiceChip, '110–209'), findsOneWidget);
    await tester.tap(find.widgetWithText(ChoiceChip, '210–210'));
    await tester.pumpAndSettle();
    expect(_firstEpisode(tester), '210');
  });

  testWidgets('long press marks an episode watched and unwatched', (
    tester,
  ) async {
    await _pumpTitle(tester, _short);
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(ChoiceChip), findsNothing);
    final firstEpisode = find.text('Episode 1');

    await tester.longPress(firstEpisode);
    await tester.pumpAndSettle();
    expect(find.text('Mark up to episode 1 watched'), findsNothing);
    await tester.tap(find.text('Mark as watched'));
    await tester.pumpAndSettle();
    expect(
      library.historyFor(_short.animeId)?.episodes['1']?.isWatched,
      isTrue,
    );
    expect(find.text('Watched'), findsOneWidget);

    await tester.longPress(firstEpisode);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Mark as unwatched'));
    await tester.pumpAndSettle();
    expect(library.historyFor(_short.animeId)?.episodes['1'], isNull);
    expect(find.text('Watched'), findsNothing);
  });

  testWidgets('bulk marking uses the full source order from a filtered list', (
    tester,
  ) async {
    await _pumpTitle(tester, _long);
    await tester.tap(find.text('Oldest'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '52');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final episode = find.text('Episode 52');
    final markThrough = find.text('Mark up to episode 52 watched');

    await tester.longPress(episode);
    await tester.pumpAndSettle();
    await tester.tap(markThrough);
    await tester.pumpAndSettle();

    final history = library.historyFor(_long.animeId)!;
    expect(history.lastEpisode, '52');
    expect(
      history.episodes.keys,
      orderedEquals([for (var i = 1; i <= 52; i++) '$i']),
    );
    expect(
      history.episodes.values.every((progress) => progress.isWatched),
      isTrue,
    );

    await tester.longPress(episode);
    await tester.pumpAndSettle();
    expect(find.text('Mark as unwatched'), findsOneWidget);
    expect(markThrough, findsNothing);
  });
}

Future<void> _pumpTitle(WidgetTester tester, LibraryTitle title) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(480, 800);
  addTearDown(tester.view.resetDevicePixelRatio);
  addTearDown(tester.view.resetPhysicalSize);
  await tester.pumpWidget(
    MaterialApp(
      theme: appTheme(),
      home: TitleScreen(title: title),
    ),
  );
  await tester.pumpAndSettle();
}

String _firstEpisode(WidgetTester tester) => tester
    .widgetList<EpisodeTile>(find.byType(EpisodeTile))
    .first
    .episode
    .number;
