import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/models/anime.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/services/title_session.dart';

class _AnimeProvider extends AnimeProvider {
  _AnimeProvider(this.fetch, {this.results = const []});

  final Future<List<Episode>> Function(String) fetch;
  final List<Anime> results;

  @override
  Future<List<Episode>> getEpisodes(String animeId, {String? status}) =>
      fetch(animeId);

  @override
  Future<List<Anime>> search(String query) async => results;
}

class _AniListProvider extends AniListProvider {
  @override
  Future<AniListMedia?> getMedia({int? id, int? malId}) async =>
      const AniListMedia(id: 17001, malId: 57001, title: 'Matched title');

  @override
  Future<List<AniListMedia>> getSeasons(int id) async => const [];

  @override
  Future<List<AniListMedia>> getRecommendations({int? id, int? malId}) async =>
      const [];
}

Episode _episode(int number) => Episode(number: '$number', url: 'ep-$number');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final library = LibraryStore.instance;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await library.load();
    library.clearHistory();
  });

  test('sorts episodes and resumes across range boundaries', () async {
    const title = LibraryTitle(title: 'Range test', animeId: 'ranges');
    final session = TitleSession(
      title: title,
      anime: _AnimeProvider(
        (_) async => [for (var n = 201; n > 0; n--) _episode(n)],
      ),
    );
    addTearDown(session.dispose);
    expect(session.isLoading, isTrue);

    await session.load();
    expect(session.currentSource?.animeId, title.animeId);
    expect(session.isLoading, isFalse);
    expect(session.resumeEpisode?.number, '1');
    expect(session.episodeRangeSize, 100);
    final episode = session.episodes![99];
    expect(episode.number, '100');

    library.updateProgress(
      title,
      episode.number,
      const Duration(minutes: 3),
      const Duration(minutes: 24),
    );
    expect(session.resumeEpisode, same(episode));
    expect(session.progressFor(episode)?.isWatched, isFalse);
    expect(session.resumeRangeIndex, 0);

    session.markWatchedThrough(episode);
    expect(session.progressFor(session.episodes!.first)?.isWatched, isTrue);
    expect(session.resumeEpisode?.number, '101');
    expect(session.resumeRangeIndex, 1);
    session.setWatched(episode, watched: false);
    expect(session.progressFor(episode), isNull);
    expect(session.resumeEpisode?.number, '100');
  });

  test('matches metadata and saves a manually selected source', () async {
    final matched = Anime(title: 'Matched title', url: 'match');
    final alternative = Anime(title: 'Alternate source', url: 'picked');
    final session = TitleSession(
      title: const LibraryTitle(title: 'Original title', anilistId: 17001),
      anilist: _AniListProvider(),
      anime: _AnimeProvider(
        (id) async => [_episode(id == 'match' ? 1 : 2)],
        results: [matched, alternative],
      ),
    );
    addTearDown(session.dispose);

    await session.load();
    expect(session.info?.title, 'Matched title');
    expect(session.title.animeId, 'match');
    expect(session.episodes!.single.number, '1');
    expect(await session.searchSources(), [matched, alternative]);
    expect(session.sources, [matched, alternative]);

    await session.setSource(alternative);
    expect(session.currentSource?.animeId, 'picked');
    expect(session.episodes!.single.number, '2');
    expect(library.sourceFor(57001)?.animeId, 'picked');
    expect(session.toggleFavourite(), isTrue);
    expect(session.isFavourite, isTrue);
    expect(session.toggleFavourite(), isFalse);
    expect(session.isFavourite, isFalse);
  });

  test('ignores episodes and errors from superseded source requests', () async {
    final lateEpisodes = Completer<List<Episode>>();
    final session = TitleSession(
      title: const LibraryTitle(title: 'Race test', animeId: 'initial'),
      anime: _AnimeProvider(
        (id) =>
            id == 'initial' ? lateEpisodes.future : Future.value([_episode(2)]),
      ),
    );
    addTearDown(session.dispose);

    final initial = session.load();
    await session.setSource(Anime(title: 'New source', url: 'new'));
    lateEpisodes.completeError(Exception('old request failed'));
    await initial;

    expect(session.currentSource?.animeId, 'new');
    expect(session.episodes!.single.number, '2');
    expect(session.sourceError, isNull);
  });
}
