import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/tv/tv_app.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/services/app_update.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/tv/screens/tv_settings_screen.dart';
import 'package:anigen/tv/screens/tv_shell.dart';
import 'package:anigen/tv/screens/tv_title_screen.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_billboard.dart';
import 'package:anigen/tv/widgets/tv_poster_card.dart';

const _right = LogicalKeyboardKey.arrowRight;
const _left = LogicalKeyboardKey.arrowLeft;
const _down = LogicalKeyboardKey.arrowDown;
const _up = LogicalKeyboardKey.arrowUp;
const _ok = LogicalKeyboardKey.select;
const _back = LogicalKeyboardKey.escape;
const _title = LibraryTitle(title: 'The Long Voyage', animeId: 'voyage');

class _Catalogue extends AniListProvider {
  final gate = Completer<void>();
  bool fail = false;
  final queries = <String>[];

  static List<AniListMedia> _items(String name) => [
    for (var i = 0; i < 12; i++)
      AniListMedia(
        id: i + 1,
        title: '$name $i',
        score: 84,
        genres: const ['Drama', 'Adventure'],
        description: 'Across the sea. ' * 14,
      ),
  ];

  @override
  Future<AniListHomeFeed> getHomeFeed({
    bool refresh = false,
    void Function(AniListHomeFeed)? onUpdate,
  }) async {
    await gate.future;
    if (fail) throw Exception('Offline');
    return AniListHomeFeed(
      airing: _items('Airing'),
      top: _items('Top'),
      season: _items('Season'),
      popular: _items('Popular'),
      movies: _items('Movie'),
      upcoming: _items('Upcoming'),
      genres: const [],
    );
  }

  @override
  Future<List<AniListMedia>> search(
    String query, {
    SearchFilter filter = const SearchFilter(),
    bool refresh = false,
  }) async {
    queries.add(query);
    return _items(query);
  }
}

class _Episodes extends AnimeProvider {
  @override
  Future<List<Episode>> getEpisodes(String animeId, {String? status}) async => [
    for (var n = 1; n <= (animeId == 'voyage' ? 126 : 3); n++)
      Episode(number: '$n', url: 'episode-$n'),
  ];

  @override
  Future<List<Anime>> search(String query) async => [
    Anime(title: 'First source', url: 'voyage'),
    Anime(title: 'Alternate source', url: 'alt'),
  ];
}

String? get _focused => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

Future<void> _show(WidgetTester tester, Size size, Widget child) async {
  tester.view.devicePixelRatio = 2;
  tester.view.physicalSize = size * 2;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: tvTheme(),
      shortcuts: {
        ...WidgetsApp.defaultShortcuts,
        const SingleActivator(_ok): const ActivateIntent(),
      },
      home: child,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = LibraryStore.instance;
  setUpAll(() {
    http.runWithClient(
      () => AniListClient.instance,
      () => MockClient(
        (_) async => http.Response(
          jsonEncode({
            'data': {
              'airing': {
                'media': [
                  {
                    'id': 1,
                    'title': {'english': 'A voyage across the sea'},
                  },
                ],
              },
            },
          }),
          200,
        ),
      ),
    );
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({
      'recent_titles': [jsonEncode(_title.toJson())],
    });
    await library.load();
    library.clearHistory();
    for (final title in library.favourites) {
      library.toggleFavourite(title);
    }
  });

  for (final size in [const Size(960, 540), const Size(1280, 720)]) {
    testWidgets('row memory, billboard and scroll margins at $size', (
      tester,
    ) async {
      final provider = _Catalogue();
      await _show(tester, size, TvShell(provider: provider));
      expect(_focused, 'loading [0]');
      provider.gate.complete();
      await tester.pumpAndSettle();
      expect(_focused, 'Airing Now [0]');
      await _press(tester, _right);
      await _press(tester, _right);
      await _press(tester, _down);
      expect(_focused, 'Top Rated [2]');
      await _press(tester, _left);
      await _press(tester, _up);
      expect(_focused, 'Airing Now [2]');
      await _press(tester, _down);
      expect(_focused, 'Top Rated [1]');
      for (var i = 0; i < 9; i++) {
        await _press(tester, _right);
      }
      expect(_focused, 'Top Rated [10]');
      await tester.pump(const Duration(milliseconds: 250));
      expect(
        tester.widget<TvBillboard>(find.byType(TvBillboard)).title.title,
        'Top 10',
      );
      final card = find.ancestor(
        of: find.text('Top 10'),
        matching: find.byType(TvPosterCard),
      );
      final rect = tester.getRect(card);
      expect(rect.right, lessThan(size.width - 48));
      expect(rect.left, greaterThan(114));
      expect(rect.top, greaterThan(size.height * .4));
      expect(rect.bottom, lessThan(size.height - 27));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(_focused, 'Home');
      await _press(tester, _right);
      expect(_focused, 'Top Rated [10]');
    });

    testWidgets(
      'rail, keyboard, search grid, section memory and settings at $size',
      (tester) async {
        final provider = _Catalogue()..gate.complete();
        await _show(tester, size, TvShell(provider: provider));
        await _press(tester, _left);
        expect(_focused, 'Home');
        await _press(tester, _down);
        await _press(tester, _right);
        expect(_focused, 'search [0]');
        expect(tester.testTextInput.isVisible, isFalse);
        await _press(tester, _down);
        expect(_focused, 'recent [0]');
        await _press(tester, _up);
        await _press(tester, _ok);
        expect(tester.testTextInput.isVisible, isTrue);
        tester.testTextInput.enterText('vo');
        await tester.pump(const Duration(milliseconds: 200));
        tester.testTextInput.enterText('voyage');
        await tester.pump(const Duration(milliseconds: 410));
        expect(provider.queries, ['voyage']);
        await tester.testTextInput.receiveAction(TextInputAction.search);
        await tester.pumpAndSettle();
        await _press(tester, _down);
        expect(_focused, startsWith('results ['));
        await _press(tester, _down);
        final cell = _focused;
        await _press(tester, _back);
        expect(_focused, 'Search');
        await _press(tester, _down);
        await _press(tester, _ok);
        expect(_focused, 'browse [0]');
        await _press(tester, _left);
        expect(_focused, 'My List');
        await _press(tester, _down);
        await _press(tester, _right);
        expect(_focused, 'preferences [0]');
        final before = library.autoplay;
        await _press(tester, _ok);
        expect(library.autoplay, !before);
        for (var i = 0; i < 7; i++) {
          await _press(tester, _down);
        }
        expect(_focused, 'about [0]');
        expect(
          tester.getBottomLeft(find.text('Check for updates')).dy,
          lessThan(size.height - 27),
        );
        await _press(tester, _back);
        expect(_focused, 'Settings');
        await _press(tester, _up);
        await _press(tester, _up);
        await _press(tester, _ok);
        expect(_focused, cell);
      },
    );

    testWidgets(
      'history, saved titles, resume, ranges and source selection at $size',
      (tester) async {
        library.updateProgress(
          _title,
          '54',
          const Duration(minutes: 2),
          const Duration(minutes: 24),
        );
        library.toggleFavourite(_title);
        final provider = _Catalogue()..gate.complete();
        await _show(tester, size, TvShell(provider: provider));
        expect(_focused, 'history [0]');
        await _press(tester, _left);
        await _press(tester, _down);
        await _press(tester, _down);
        await _press(tester, _ok);
        expect(_focused, 'history [0]');
        await _press(tester, _down);
        expect(_focused, 'saved [0]');
        final navigator = tester.state<NavigatorState>(find.byType(Navigator));
        unawaited(
          navigator.push<void>(
            MaterialPageRoute(
              builder: (_) => TvTitleScreen(title: _title, anime: _Episodes()),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(_focused, 'actions [0]');
        expect(find.text('Episode 54 · 22:00 left'), findsOneWidget);
        await _press(tester, _down);
        expect(_focused, 'ranges [1]');
        await _press(tester, _down);
        expect(_focused, 'episodes-1 [3]');
        await _press(tester, _up);
        await _press(tester, _left);
        await _press(tester, _ok);
        expect(find.text('Episode 1'), findsOneWidget);
        await _press(tester, _up);
        await _press(tester, _right);
        await _press(tester, _right);
        await _press(tester, _ok);
        expect(_focused, 'sources [0]');
        await _press(tester, _down);
        await _press(tester, _ok);
        expect(_focused, 'actions [2]');
        expect(find.text('Episode 4'), findsNothing);
        await _press(tester, _back);
        expect(_focused, 'saved [0]');
      },
    );
  }

  testWidgets('Retry replaces the offline state with the first card', (
    tester,
  ) async {
    final provider = _Catalogue()
      ..fail = true
      ..gate.complete();
    await _show(tester, const Size(960, 540), TvShell(provider: provider));
    expect(_focused, 'retry [0]');
    provider.fail = false;
    await _press(tester, _ok);
    expect(_focused, 'Airing Now [0]');
  });

  testWidgets(
    'finishing a load leaves the rail focused and Right enters new content',
    (tester) async {
      final provider = _Catalogue();
      await _show(tester, const Size(960, 540), TvShell(provider: provider));
      await _press(tester, _left);
      provider.gate.complete();
      await tester.pumpAndSettle();
      expect(_focused, 'Home');
      await _press(tester, _right);
      expect(_focused, 'Airing Now [0]');
    },
  );

  testWidgets('removing the last saved card restores focus after route pop', (
    tester,
  ) async {
    library.toggleFavourite(_title);
    final provider = _Catalogue()..gate.complete();
    await _show(tester, const Size(960, 540), TvShell(provider: provider));
    expect(_focused, 'saved [0]');
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push<void>(
        MaterialPageRoute(
          builder: (_) => TvTitleScreen(title: _title, anime: _Episodes()),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _press(tester, _right);
    await _press(tester, _ok);
    expect(library.favourites, isEmpty);
    expect(_focused, 'actions [1]');
    await _press(tester, _back);
    expect(_focused, 'Airing Now [0]');
  });

  testWidgets(
    'Down leaves the active IME for the result grid without submission',
    (tester) async {
      final provider = _Catalogue()..gate.complete();
      await _show(tester, const Size(960, 540), TvShell(provider: provider));
      await _press(tester, _left);
      await _press(tester, _down);
      await _press(tester, _right);
      await _press(tester, _ok);
      tester.testTextInput.enterText('voyage');
      await tester.pump(const Duration(milliseconds: 410));
      await tester.pumpAndSettle();
      await _press(tester, _down);
      expect(_focused, startsWith('results ['));
      expect(tester.testTextInput.isVisible, isFalse);
    },
  );

  testWidgets(
    'update dialog focuses Close, offers Retry and restores the settings tile',
    (tester) async {
      var calls = 0;
      await _show(
        tester,
        const Size(960, 540),
        Scaffold(
          body: TvSettingsScreen(
            loadLatest: () async {
              if (++calls == 1) throw Exception('Offline');
              return const AppRelease(
                version: '99.0.0',
                name: 'Latest',
                notes: '',
                pageUrl: 'https://example.com',
              );
            },
          ),
        ),
      );
      for (var i = 0; i < 7; i++) {
        await _press(tester, _down);
      }
      await _press(tester, _ok);
      expect(_focused, 'update [0]');
      expect(find.text('Retry'), findsOneWidget);
      await _press(tester, _right);
      await _press(tester, _ok);
      expect(calls, 2);
      expect(find.text('View release'), findsOneWidget);
      await _press(tester, _back);
      expect(_focused, 'about [0]');
    },
  );

  testWidgets('Back on the rail lets the platform handle exit', (tester) async {
    final provider = _Catalogue()..gate.complete();
    await _show(tester, const Size(960, 540), TvShell(provider: provider));
    await tester.sendKeyEvent(
      LogicalKeyboardKey.goBack,
      physicalKey: PhysicalKeyboardKey.escape,
    );
    await tester.pumpAndSettle();
    expect(_focused, 'Home');
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    expect(await navigator.maybePop(), isFalse);
  });

  testWidgets(
    'TvApp binds the four remote activation keys to one action each',
    (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(1920, 1080);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(const TvApp());
      await tester.pumpAndSettle();
      expect(_focused, 'Airing Now [0]');
      await _press(tester, _left);
      for (var i = 0; i < 3; i++) {
        await _press(tester, _down);
      }
      await _press(tester, _ok);
      expect(_focused, 'preferences [0]');
      for (final key in [
        _ok,
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.gameButtonA,
      ]) {
        final previous = library.autoplay;
        await _press(tester, key);
        expect(library.autoplay, !previous, reason: key.keyLabel);
      }
      await _press(tester, LogicalKeyboardKey.gameButtonB);
      expect(_focused, 'Settings');
    },
  );
}
