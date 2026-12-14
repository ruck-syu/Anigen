// Checks AniList media parsing and the provider's live API queries.
//
// Run with: flutter test test/anilist_provider_test.dart
//
import 'dart:convert';

import 'package:anigen/models/anilist_media.dart';
import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('live AniList API', _liveApiTests);

  test('a media model parses a missing score, studios and airing time', () {
    final media = AniListMedia.fromJson({
      'id': 1,
      'title': {'romaji': 'Test'},
      'genres': ['Action'],
    });
    expect(media.title, 'Test');
    expect(media.scoreOutOfTen, isNull);
    expect(media.studios, isEmpty);
    expect(media.malId, isNull);
    expect(media.nextAiringEpisode, isNull);
    expect(media.nextAiringAt, isNull);
    expect(media.nextAiringCountdown(), isNull);
  });

  test('the media query fetches and parses the next airing episode', () async {
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Map<String, dynamic>;
      expect(body['query'], contains('nextAiringEpisode { episode airingAt }'));
      return http.Response(
        jsonEncode({
          'data': {
            'Media': {
              'id': 1,
              'status': 'RELEASING',
              'nextAiringEpisode': {'episode': 12, 'airingAt': 1797206400},
            },
          },
        }),
        200,
      );
    });
    addTearDown(client.close);
    final provider = AniListProvider(client: AniListClient.forTesting(client));
    final media = (await provider.getMedia(id: 1))!;
    expect(media.nextAiringEpisode, 12);
    expect(media.nextAiringAt, 1797206400);
  });

  test('the countdown formats the time remaining until an episode airs', () {
    final airing = DateTime.utc(2026, 12, 14);
    final media = AniListMedia(
      id: 1,
      title: 'Test',
      status: 'RELEASING',
      nextAiringEpisode: 12,
      nextAiringAt: airing.millisecondsSinceEpoch ~/ 1000,
    );

    for (final (remaining, expected) in [
      (const Duration(days: 2, hours: 4), 'Ep 12 in 2d 4h'),
      (const Duration(hours: 5, minutes: 12), 'Ep 12 in 5h 12m'),
      (const Duration(minutes: 18), 'Ep 12 in 18m'),
      (const Duration(seconds: 15), 'Ep 12 soon'),
      (Duration.zero, null),
      (const Duration(seconds: -1), null),
    ]) {
      expect(
        media.nextAiringCountdown(now: airing.subtract(remaining)),
        expected,
      );
    }

    final finished = AniListMedia(
      id: 2,
      title: 'Finished',
      status: 'FINISHED',
      nextAiringEpisode: 12,
      nextAiringAt: media.nextAiringAt,
    );
    expect(
      finished.nextAiringCountdown(
        now: airing.subtract(const Duration(days: 1)),
      ),
      isNull,
    );
    const missingTime = AniListMedia(
      id: 3,
      title: 'Airing without a schedule',
      status: 'RELEASING',
      nextAiringEpisode: 12,
    );
    expect(missingTime.nextAiringCountdown(now: airing), isNull);
  });
}

void _liveApiTests() {
  final provider = AniListProvider();
  void liveTest(String description, Future<void> Function() body) =>
      test(description, body, tags: 'live');

  liveTest('home feed fills every row in one request', () async {
    final feed = await provider.getHomeFeed();

    expect(feed.top, isNotEmpty, reason: 'top row is empty');
    expect(feed.airing, isNotEmpty, reason: 'airing row is empty');
    expect(feed.season, isNotEmpty, reason: 'season row is empty');
    expect(feed.popular, isNotEmpty, reason: 'popular row is empty');
    expect(feed.movies, isNotEmpty, reason: 'movies row is empty');
    expect(feed.upcoming, isNotEmpty, reason: 'upcoming row is empty');
    expect(feed.genres, isNotEmpty, reason: 'no genres');

    // The season row must match the season we asked for.
    final now = DateTime.now();
    expect(feed.season.first.seasonYear, now.year);
  });

  liveTest('every media carries an id, a title and a MyAnimeList id', () async {
    final feed = await provider.getHomeFeed();
    for (final media in [...feed.top, ...feed.season, ...feed.movies]) {
      expect(media.id, greaterThan(0));
      expect(media.title, isNotEmpty);
      expect(media.malId, isNotNull, reason: '${media.title} has no MAL id');
      expect(media.image, isNotNull, reason: '${media.title} has no image');
    }
  });

  liveTest('the top row is scored and the popular row is not', () async {
    final feed = await provider.getHomeFeed();
    expect(feed.top.first.score, isNotNull);
    expect(feed.top.first.scoreOutOfTen, inInclusiveRange(0, 10));
    expect(feed.popular.first.popularity, isNotNull);
  });

  liveTest('a title can be fetched by MyAnimeList id', () async {
    final media = await provider.getMedia(malId: 21);
    expect(media, isNotNull);
    expect(media!.id, 21);
    expect(media.malId, 21);
    expect(media.title, 'ONE PIECE');
    expect(media.description, isNotNull);
    expect(media.studios, contains('Toei Animation'));
  });

  liveTest('a title can be fetched by AniList id', () async {
    final media = await provider.getMedia(id: 21);
    expect(media, isNotNull);
    expect(media!.malId, 21);
  });

  liveTest('recommendations come back with their own ids', () async {
    final recommendations = await provider.getRecommendations(malId: 21);
    expect(recommendations, isNotEmpty);
    expect(recommendations.first.id, greaterThan(0));
    expect(recommendations.first.title, isNotEmpty);
  });

  liveTest('a genre returns titles', () async {
    final anime = await provider.getAnimeByGenre('Action');
    expect(anime, isNotEmpty);
    expect(anime.length, lessThanOrEqualTo(50));
    expect(anime.first.score, isNotNull);
  });

  liveTest('genres exclude the ones the app hides', () async {
    final genres = await provider.getGenres();
    expect(genres, contains('Action'));
    expect(genres, isNot(contains('Hentai')));
    expect(genres, isNot(contains('Ecchi')));
  });

  liveTest('an unknown genre returns nothing rather than failing', () async {
    final anime = await provider.getAnimeByGenre('Not A Real Genre');
    expect(anime, isEmpty);
  });
}
