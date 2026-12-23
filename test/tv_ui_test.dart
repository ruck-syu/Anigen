import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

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
import 'package:anigen/tv/widgets/tv_nav_rail.dart';
import 'package:anigen/tv/widgets/tv_poster_card.dart';
import 'package:anigen/tv/widgets/tv_row.dart';
import 'package:anigen/widgets/cached_artwork.dart';
import 'package:anigen/widgets/wordmark.dart';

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
      expect(rect.left, greaterThan(TvStyle.railWidth));
      expect(rect.top, greaterThan(size.height * TvStyle.billboardFraction));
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

  testWidgets('rail snaps over a stationary page inside the TV safe area', (
    tester,
  ) async {
    final provider = _Catalogue()..gate.complete();
    await _show(tester, const Size(960, 540), TvShell(provider: provider));
    final rail = find.byType(TvNavRail);
    final home = find.byIcon(Icons.home_rounded);
    final first = find.byType(TvPosterCard).first;
    final card = tester.getRect(first);
    final icon = tester.getRect(home);
    expect(tester.getSize(rail).width, 88);
    expect(icon.left, greaterThanOrEqualTo(TvStyle.horizontal));
    expect(tester.getCenter(find.byType(AnigenLogo)).dx, icon.center.dx);
    expect(card.left, TvStyle.railWidth + TvStyle.gutter);
    expect(tester.getTopLeft(find.text('Airing Now')).dx, card.left);
    await tester.sendKeyEvent(_left);
    await tester.pump();
    expect(tester.getSize(rail).width, 208);
    expect(tester.getRect(home), icon);
    expect(tester.getRect(first), card);
    expect(find.text('Settings'), findsOneWidget);
    await _press(tester, _right);
    expect(tester.getSize(rail).width, 88);
    expect(tester.getRect(first), card);
  });

  testWidgets('two-line billboard title leaves room for three synopsis lines', (
    tester,
  ) async {
    final description = 'Across the sea. ' * 24;
    await _show(
      tester,
      const Size(960, 540),
      Scaffold(
        body: Padding(
          padding: const EdgeInsets.only(left: TvStyle.railWidth),
          child: SizedBox(
            height: 540 * TvStyle.billboardFraction,
            child: TvBillboard(
              title: _title,
              info: AniListMedia(
                id: 1,
                title: 'The Long Voyage Across the Sea and Back Again',
                score: 84,
                genres: const ['Drama', 'Adventure', 'Romance'],
                description: description,
              ),
            ),
          ),
        ),
      ),
    );
    final synopsis = tester.getRect(find.text(description));
    expect(synopsis.left, TvStyle.railWidth + TvStyle.gutter);
    expect(synopsis.height, greaterThanOrEqualTo(60));
    expect(synopsis.bottom, lessThan(540 * TvStyle.billboardFraction));
    expect(
      find.descendant(
        of: find.byType(TvBillboard),
        matching: find.byType(RepaintBoundary),
      ),
      findsOneWidget,
    );
  });

  testWidgets('shrinking the focused row clamps memory before Down and Up', (
    tester,
  ) async {
    for (var i = 0; i < 4; i++) {
      library.toggleFavourite(LibraryTitle(title: 'Saved $i', animeId: 's$i'));
    }
    final provider = _Catalogue()..gate.complete();
    await _show(tester, const Size(960, 540), TvShell(provider: provider));
    for (var i = 0; i < 3; i++) {
      await _press(tester, _right);
    }
    expect(_focused, 'saved [3]');
    library.toggleFavourite(library.favourites.last);
    await tester.pump();
    await _press(tester, _down);
    expect(_focused, 'Airing Now [2]');
    await _press(tester, _up);
    expect(_focused, 'saved [2]');
  });

  testWidgets(
    'hidden Home skips progress saves and restores a moved title by key',
    (tester) async {
      void watch(LibraryTitle title, String number) => library.updateProgress(
        title,
        number,
        const Duration(minutes: 2),
        const Duration(minutes: 24),
      );
      for (var i = 0; i < 12; i++) {
        watch(LibraryTitle(title: 'Show $i', animeId: 's$i'), '1');
      }
      final provider = _Catalogue()..gate.complete();
      await _show(tester, const Size(960, 540), TvShell(provider: provider));
      for (var i = 0; i < 10; i++) {
        await _press(tester, _right);
      }
      expect(_focused, 'history [10]');
      final selected = library.continueWatching[10].title;
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
      final rows = find.byType(TvRows, skipOffstage: false);
      final before = tester.widget<TvRows>(rows);
      watch(selected, '2');
      await tester.pump();
      expect(tester.widget<TvRows>(rows), same(before));
      expect(library.continueWatching.first.title.key, selected.key);
      navigator.pop();
      await tester.pumpAndSettle();
      expect(_focused, 'history [0]');
      final focused = tester
          .widgetList<TvPosterCard>(find.byType(TvPosterCard))
          .singleWhere((card) => card.focusNode.hasFocus);
      expect(focused.title.key, selected.key);
      expect(focused.history!.lastEpisode, '2');
      expect(
        tester.getRect(find.byWidget(focused)).left,
        greaterThan(TvStyle.railWidth),
      );
      await _press(tester, _down);
      await _press(tester, _up);
      expect(_focused, 'history [0]');
    },
  );

  testWidgets('Home builds a window of cards and only focused cards glow', (
    tester,
  ) async {
    final provider = _Catalogue()..gate.complete();
    await _show(tester, const Size(960, 540), TvShell(provider: provider));
    final cards = find.byType(TvPosterCard, skipOffstage: false);
    expect(cards.evaluate().length, lessThanOrEqualTo(14));
    expect(find.text('Airing 11'), findsNothing);
    await tester.sendKeyEvent(_right);
    await tester.pump();
    expect(_focused, 'Airing Now [1]');
    expect(tester.binding.transientCallbackCount, 0);
    for (final card in tester.widgetList<TvPosterCard>(cards)) {
      final hasGlow = find
          .descendant(
            of: find.byWidget(card),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is DecoratedBox &&
                  widget.decoration is BoxDecoration &&
                  (widget.decoration as BoxDecoration).border != null,
            ),
          )
          .evaluate()
          .isNotEmpty;
      expect(hasGlow, card.focusNode.hasFocus);
    }
  });

  testWidgets(
    'Home releases distant shelves and restores their selected poster',
    (tester) async {
      final provider = _Catalogue()..gate.complete();
      await _show(tester, const Size(960, 540), TvShell(provider: provider));
      for (var i = 0; i < 10; i++) {
        await _press(tester, _right);
      }
      expect(_focused, 'Airing Now [10]');
      for (var i = 0; i < 5; i++) {
        await _press(tester, _down);
      }
      expect(_focused, startsWith('Coming Soon ['));
      expect(find.text('Airing 10', skipOffstage: false), findsNothing);
      for (var i = 0; i < 5; i++) {
        await _press(tester, _up);
      }
      expect(_focused, 'Airing Now [10]');
      final focused = tester
          .widgetList<TvPosterCard>(find.byType(TvPosterCard))
          .singleWhere((card) => card.focusNode.hasFocus);
      final rect = tester.getRect(find.byWidget(focused));
      expect(rect.left, greaterThan(TvStyle.railWidth));
      expect(rect.right, lessThan(960 - TvStyle.horizontal));
      expect(rect.bottom, lessThan(540 - TvStyle.vertical));
    },
  );

  testWidgets(
    'rapid Down reaches an unmounted shelf and its requested column',
    (tester) async {
      final provider = _Catalogue()..gate.complete();
      await _show(tester, const Size(960, 540), TvShell(provider: provider));
      for (final key in [_down, _down, _down, _right, _right]) {
        await tester.sendKeyEvent(key);
      }
      await tester.pumpAndSettle();
      expect(_focused, 'Popular [2]');
      expect(
        tester.getBottomLeft(find.text('Popular 2').last).dy,
        lessThan(540 - TvStyle.vertical),
      );
    },
  );

  testWidgets('reversing a rapid vertical jump keeps the final shelf visible', (
    tester,
  ) async {
    final provider = _Catalogue()..gate.complete();
    await _show(tester, const Size(960, 540), TvShell(provider: provider));
    for (final key in [_down, _down, _down, _up, _up, _up]) {
      await tester.sendKeyEvent(key);
    }
    await tester.pumpAndSettle();
    expect(_focused, 'Airing Now [0]');
    expect(
      tester.getBottomLeft(find.text('Airing 0').last).dy,
      lessThan(540 - TvStyle.vertical),
    );
    expect(
      tester.getTopLeft(find.text('Airing Now')).dy,
      greaterThanOrEqualTo(540 * TvStyle.billboardFraction),
    );
  });

  testWidgets(
    'an offscreen episode stays selected across a playback range boundary',
    (tester) async {
      library.updateProgress(
        _title,
        '50',
        const Duration(minutes: 2),
        const Duration(minutes: 24),
      );
      await _show(
        tester,
        const Size(960, 540),
        TvTitleScreen(title: _title, anime: _Episodes()),
      );
      expect(find.text('Episode 50'), findsNothing);
      await _press(tester, _down);
      await _press(tester, _down);
      expect(_focused, 'episodes-0 [49]');
      expect(tester.getBottomLeft(find.text('Episode 50')).dy, lessThan(513));
      final navigator = tester.state<NavigatorState>(find.byType(Navigator));
      unawaited(
        navigator.push<void>(
          MaterialPageRoute(builder: (_) => const Scaffold()),
        ),
      );
      await tester.pumpAndSettle();
      library.updateProgress(
        _title,
        '51',
        const Duration(minutes: 2),
        const Duration(minutes: 24),
      );
      await tester.pump();
      navigator.pop();
      await tester.pumpAndSettle();
      expect(_focused, 'episodes-0 [49]');
      expect(find.text('Episode 50'), findsOneWidget);
      expect(
        find.text('Episode 51 · 22:00 left', skipOffstage: false),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'search arrows edit text and only leave the editor at its edges',
    (tester) async {
      final provider = _Catalogue()..gate.complete();
      await _show(tester, const Size(960, 540), TvShell(provider: provider));
      for (final key in [_left, _down, _right, _ok]) {
        await _press(tester, key);
      }
      tester.testTextInput.enterText('a🌊b');
      await tester.pump();
      final field = tester.widget<TextField>(find.byType(TextField));
      final controller = field.controller!;
      await _press(tester, _left);
      expect(controller.selection.extentOffset, 3);
      await _press(tester, _left);
      expect(controller.selection.extentOffset, 1);
      await _press(tester, _right);
      expect(controller.selection.extentOffset, 3);
      expect(field.focusNode!.hasFocus, isTrue);
      await _press(tester, _right);
      await _press(tester, _right);
      expect(_focused, 'search [0]');
      await _press(tester, _ok);
      controller.selection = const TextSelection.collapsed(offset: 0);
      await _press(tester, _left);
      expect(_focused, 'Search');
      await _press(tester, _right);
      expect(_focused, 'search [0]');
      expect(field.focusNode!.hasFocus, isFalse);
      await _press(tester, _ok);
      await _press(tester, _back);
      await _press(tester, _right);
      expect(_focused, 'search [0]');
      expect(field.focusNode!.hasFocus, isFalse);
    },
  );

  testWidgets('rapid navigation supersedes a pending lazy grid focus', (
    tester,
  ) async {
    Widget item(BuildContext context, int i, FocusNode node) =>
        Focus(focusNode: node, child: Text('Item $i'));
    await _show(
      tester,
      const Size(960, 540),
      Scaffold(
        body: TvRows(
          rows: [
            TvRow(id: 'ranges', count: 1, columns: 1, itemBuilder: item),
            TvRow(
              id: 'episodes',
              count: 100,
              columns: 5,
              itemHeight: 100,
              initialIndex: 48,
              itemBuilder: item,
            ),
          ],
        ),
      ),
    );
    expect(_focused, 'ranges [0]');
    expect(find.text('Item 48'), findsNothing);
    await tester.sendKeyEvent(_down);
    await tester.sendKeyEvent(_right);
    await tester.pumpAndSettle();
    expect(_focused, 'episodes [49]');
  });

  testWidgets('returning to the previous row abandons a pending strip jump', (
    tester,
  ) async {
    Widget item(BuildContext context, int i, FocusNode node) =>
        Focus(focusNode: node, child: Text('Card $i'));
    await _show(
      tester,
      const Size(960, 540),
      Scaffold(
        body: TvRows(
          rows: [
            TvRow(id: 'controls', count: 1, columns: 1, itemBuilder: item),
            TvRow(
              id: 'strip',
              count: 100,
              itemWidth: (_) => 150,
              itemAspectRatio: 1,
              initialIndex: 48,
              itemBuilder: item,
            ),
          ],
        ),
      ),
    );
    expect(find.text('Card 48'), findsNothing);
    await tester.sendKeyEvent(_down);
    await tester.sendKeyEvent(_up);
    await tester.pumpAndSettle();
    expect(find.text('Card 48'), findsOneWidget);
    expect(_focused, 'controls [0]');
  });

  testWidgets(
    'disposing a TV update cancels the transfer and prevents installation',
    (tester) async {
      final pending = Completer<File>();
      late UpdateCancelToken token;
      var installed = false;
      await _show(
        tester,
        const Size(960, 540),
        TvUpdateDialog(
          loadLatest: () async => const AppRelease(
            version: '99.0.0',
            name: 'Latest',
            notes: '',
            pageUrl: 'https://example.com',
            downloadUrl: 'https://example.com/update.apk',
          ),
          canInstall: () async => true,
          download: (_, {onStatus, cancelToken}) {
            token = cancelToken!;
            return pending.future;
          },
          install: (_) async {
            installed = true;
          },
        ),
      );
      await _press(tester, _right);
      await _press(tester, _ok);
      expect(token.isCancelled, isFalse);
      await tester.pumpWidget(const SizedBox());
      expect(token.isCancelled, isTrue);
      pending.complete(File('test.apk'));
      await tester.pump();
      expect(installed, isFalse);
    },
  );

  testWidgets(
    'the update cannot be dismissed during download or installation',
    (tester) async {
      final download = Completer<File>();
      var attempts = 0;
      final install = Completer<void>();
      var installs = 0;
      await _show(tester, const Size(960, 540), const Scaffold());
      final context = tester.element(find.byType(Scaffold));
      unawaited(
        showDialog<void>(
          context: context,
          builder: (_) => TvUpdateDialog(
            loadLatest: () async => const AppRelease(
              version: '99.0.0',
              name: 'Latest',
              notes: '',
              pageUrl: 'https://example.com',
              downloadUrl: 'https://example.com/update.apk',
            ),
            canInstall: () async => true,
            download: (_, {onStatus, cancelToken}) {
              if (++attempts == 1) {
                final pending = Completer<File>();
                cancelToken!.addListener(
                  () => pending.completeError(const UpdateCancelledException()),
                );
                return pending.future;
              }
              onStatus!(
                const UpdateDownloadProgress(
                  stage: UpdateDownloadStage.downloading,
                  receivedBytes: 1,
                  totalBytes: 2,
                ),
              );
              return download.future;
            },
            install: (_) {
              installs++;
              return install.future;
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      await _press(tester, _right);
      await _press(tester, _ok);
      expect(find.text('Cancel'), findsOneWidget);
      await _press(tester, _ok);
      expect(find.text('Download cancelled.'), findsOneWidget);
      expect(installs, 0);
      expect(_focused, 'update [1]');
      await _press(tester, _ok);
      expect(find.text('Downloading 50%'), findsOneWidget);
      expect(find.text('Close'), findsNothing);
      for (final key in [_left, _right, _back]) {
        await _press(tester, key);
        expect(_focused, 'update [0]');
      }
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('Cancel'), findsOneWidget);
      download.complete(File('test.apk'));
      await tester.pumpAndSettle();
      expect(installs, 1);
      expect(find.text('Installing update…'), findsOneWidget);
      expect(find.text('Cancel'), findsNothing);
      await _press(tester, _ok);
      await _press(tester, _back);
      expect(_focused, 'update [0]');
      install.complete();
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
    },
  );

  testWidgets(
    'billboard and scrolling posters decode at their display widths',
    (tester) async {
      const url = 'https://example.com/cover.jpg';
      const title = LibraryTitle(title: 'Voyage', image: url);
      const banner = ResizeImage(CachedArtwork(url), width: 1920);
      const poster = ResizeImage(CachedArtwork(url), width: 212);
      for (final provider in [banner, poster]) {
        final key = await provider.obtainKey(ImageConfiguration.empty);
        final recorder = ui.PictureRecorder();
        ui.Canvas(recorder);
        final picture = recorder.endRecording();
        final image = picture.toImageSync(2, 2);
        picture.dispose();
        imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            Future.value(ImageInfo(image: image)),
          ),
        );
        addTearDown(() => imageCache.evict(key));
      }
      final controller = ScrollController();
      final node = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(node.dispose);
      await _show(
        tester,
        const Size(960, 540),
        Scaffold(
          body: Column(
            children: [
              const SizedBox(height: 216, child: TvBillboard(title: title)),
              SizedBox(
                height: 150,
                child: ListView.builder(
                  controller: controller,
                  scrollDirection: Axis.horizontal,
                  itemExtent: 100,
                  itemCount: 30,
                  itemBuilder: (_, index) => index == 15
                      ? Center(
                          child: TvPosterCard(
                            title: title,
                            focusNode: node,
                            onSelect: () {},
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ],
          ),
        ),
      );
      expect(tester.widget<Image>(find.byType(Image)).image, banner);
      unawaited(
        controller.animateTo(
          1400,
          duration: const Duration(seconds: 1),
          curve: Curves.linear,
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(controller.position.isScrollingNotifier.value, isTrue);
      final image = find.descendant(
        of: find.byType(TvPosterCard),
        matching: find.byType(Image),
      );
      expect(tester.widget<Image>(image).image, poster);
      await tester.pumpAndSettle();
    },
  );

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
      await tester.sendKeyDownEvent(_back);
      await tester.sendKeyRepeatEvent(_back);
      await tester.pumpAndSettle();
      expect(find.byType(TvUpdateDialog), findsOneWidget);
      await tester.sendKeyUpEvent(_back);
      await tester.pumpAndSettle();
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
