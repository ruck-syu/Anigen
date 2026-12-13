// Offline checks for the request caches: expiry, sharing loads in flight,
// refresh, account isolation, and the provider answering from what earlier
// requests already returned.

import 'dart:async';
import 'dart:convert';

import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/providers/memo_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> _media(int id, {int? malId}) => {
  'id': id,
  'idMal': malId ?? id + 1000,
  'title': {'english': 'show $id', 'romaji': null},
  'coverImage': {'extraLarge': null},
  'genres': <String>[],
  'format': 'TV',
  'status': 'FINISHED',
  'episodes': 12,
};

/// A fake AniList that counts requests and answers from [respond].
class _FakeAniList {
  _FakeAniList(this.respond);

  final Object? Function(String query, Map<String, dynamic> variables) respond;
  final requests = <String>[];
  final tokens = <String?>[];
  Completer<void>? gate;

  late final client = MockClient((request) async {
    final body = jsonDecode(request.body) as Map<String, dynamic>;
    final query = body['query'] as String;
    requests.add(query);
    tokens.add(request.headers['Authorization']);
    if (gate != null) await gate!.future;
    final data = respond(
      query,
      (body['variables'] as Map<String, dynamic>?) ?? const {},
    );
    if (data == null) {
      return http.Response(
        jsonEncode({
          'errors': [
            {'message': 'boom'},
          ],
        }),
        500,
      );
    }
    return http.Response(jsonEncode({'data': data}), 200);
  });
}

void main() {
  group('MemoCache', () {
    late DateTime now;
    late MemoCache cache;

    setUp(() {
      now = DateTime(2026, 1, 1);
      cache = MemoCache(maxEntries: 3, clock: () => now);
    });

    test('reuses a value until it expires', () async {
      var loads = 0;
      Future<String> load() async => 'v${++loads}';

      expect(await cache.run('k', const Duration(minutes: 1), load), 'v1');
      now = now.add(const Duration(seconds: 59));
      expect(await cache.run('k', const Duration(minutes: 1), load), 'v1');
      now = now.add(const Duration(seconds: 1));
      expect(await cache.run('k', const Duration(minutes: 1), load), 'v2');
    });

    test('callers share a load already in flight', () async {
      var loads = 0;
      final gate = Completer<String>();
      Future<String> load() {
        loads++;
        return gate.future;
      }

      final a = cache.run('k', const Duration(minutes: 1), load);
      final b = cache.run('k', const Duration(minutes: 1), load);
      // A refresh joins it too, since it started no earlier
      final c = cache.run('k', const Duration(minutes: 1), load, refresh: true);
      gate.complete('v');
      expect(await Future.wait([a, b, c]), ['v', 'v', 'v']);
      expect(loads, 1);
    });

    test('refresh skips a stored value', () async {
      var loads = 0;
      Future<int> load() async => ++loads;

      await cache.run('k', const Duration(minutes: 1), load);
      expect(
        await cache.run('k', const Duration(minutes: 1), load, refresh: true),
        2,
      );
      expect(await cache.run('k', const Duration(minutes: 1), load), 2);
    });

    test('failures are not stored', () async {
      var loads = 0;
      Future<int> load() async {
        loads++;
        if (loads == 1) throw Exception('offline');
        return loads;
      }

      await expectLater(
        cache.run('k', const Duration(minutes: 1), load),
        throwsException,
      );
      expect(await cache.run('k', const Duration(minutes: 1), load), 2);
    });

    test('results shouldCache rejects are returned but not stored', () async {
      var loads = 0;
      Future<List<int>> load() async => [if (++loads > 1) loads];

      final first = await cache.run(
        'k',
        const Duration(minutes: 1),
        load,
        shouldCache: (v) => v.isNotEmpty,
      );
      expect(first, isEmpty);
      final second = await cache.run(
        'k',
        const Duration(minutes: 1),
        load,
        shouldCache: (v) => v.isNotEmpty,
      );
      expect(second, [2]);
    });

    test('drops the least recently used entry when full', () {
      const ttl = Duration(minutes: 1);
      cache
        ..put('a', 1, ttl)
        ..put('b', 2, ttl)
        ..put('c', 3, ttl);
      expect(cache.get<int>('a'), 1); // a is now the most recent
      cache.put('d', 4, ttl);
      expect(cache.get<int>('b'), isNull);
      expect(cache.get<int>('a'), 1);
      expect(cache.get<int>('d'), 4);
    });

    test('a load started before clear does not write back', () async {
      final gate = Completer<int>();
      final pending = cache.run(
        'k',
        const Duration(minutes: 1),
        () => gate.future,
      );
      cache.clear();
      gate.complete(1);
      expect(await pending, 1);
      expect(cache.get<int>('k'), isNull);
    });
  });

  group('AniListClient', () {
    test('caches by query, variables and account', () async {
      final fake = _FakeAniList((query, variables) => {'ok': true});
      final client = AniListClient.forTesting(fake.client);

      await client.request('query A', variables: {'x': 1});
      await client.request('query A', variables: {'x': 1});
      expect(fake.requests, hasLength(1));

      await client.request('query A', variables: {'x': 2});
      expect(fake.requests, hasLength(2));

      // Another account never sees the first one's answers
      client.accessToken = 'token';
      await client.request('query A', variables: {'x': 1});
      expect(fake.requests, hasLength(3));
      expect(fake.tokens.last, 'Bearer token');
    });

    test('shares identical requests in flight', () async {
      final fake = _FakeAniList((query, variables) => {'ok': true})
        ..gate = Completer<void>();
      final client = AniListClient.forTesting(fake.client);

      final a = client.request('query A');
      final b = client.request('query A');
      await Future<void>.delayed(Duration.zero);
      fake.gate!.complete();
      await Future.wait([a, b]);
      expect(fake.requests, hasLength(1));
    });

    test('never caches requests marked uncacheable', () async {
      final fake = _FakeAniList((query, variables) => {'ok': true});
      final client = AniListClient.forTesting(fake.client);

      await client.request('mutation M', cacheable: false);
      await client.request('mutation M', cacheable: false);
      expect(fake.requests, hasLength(2));
    });

    test('refresh goes back to the network', () async {
      final fake = _FakeAniList((query, variables) => {'ok': true});
      final client = AniListClient.forTesting(fake.client);

      await client.request('query A');
      await client.request('query A', refresh: true);
      expect(fake.requests, hasLength(2));
    });

    test('errors are not cached', () async {
      var fail = true;
      final fake = _FakeAniList((query, variables) => fail ? null : {'ok': 1});
      final client = AniListClient.forTesting(fake.client);

      await expectLater(client.request('query A'), throwsException);
      fail = false;
      expect(await client.request('query A'), {'ok': 1});
      expect(fake.requests, hasLength(2));
    });

    test('respects each request\'s time to live', () async {
      var now = DateTime(2026, 1, 1);
      final fake = _FakeAniList((query, variables) => {'ok': true});
      final client = AniListClient.forTesting(fake.client, clock: () => now);

      await client.request('query A', ttl: const Duration(minutes: 10));
      now = now.add(const Duration(minutes: 9));
      await client.request('query A', ttl: const Duration(minutes: 10));
      expect(fake.requests, hasLength(1));
      now = now.add(const Duration(minutes: 2));
      await client.request('query A', ttl: const Duration(minutes: 10));
      expect(fake.requests, hasLength(2));
    });
  });

  group('AniListProvider', () {
    Object? respond(String query, Map<String, dynamic> variables) {
      if (query.contains('query Search')) {
        return {
          'Page': {
            'media': [_media(1), _media(2)],
          },
        };
      }
      if (query.contains('query HomeFeed')) {
        Map<String, dynamic> page() => {
          'media': [_media(3)],
        };
        return {
          'top': page(),
          'airing': page(),
          'season': page(),
          'popular': page(),
          'movies': page(),
          'upcoming': page(),
          'genres': ['Action', 'Hentai', 'Drama'],
        };
      }
      if (query.contains('query MediaDetails')) {
        return {
          'Media': {
            ..._media(10),
            'recommendations': {
              'nodes': [
                {'mediaRecommendation': _media(11)},
              ],
            },
          },
        };
      }
      if (query.contains('query Seasons')) {
        final ids = (variables['ids'] as List).cast<int>();
        Map<String, dynamic> season(int id, List<int> links) => {
          ..._media(id),
          'type': 'ANIME',
          'startDate': {'year': 2000 + id},
          'relations': {
            'edges': [
              for (final link in links)
                {
                  'relationType': link > id ? 'SEQUEL' : 'PREQUEL',
                  'node': {'id': link, 'type': 'ANIME'},
                },
            ],
          },
        };
        // 20 <-> 21 <-> 22, returned without nested fields, so the walk
        // needs several rounds.
        final links = {
          20: [21],
          21: [20, 22],
          22: [21],
        };
        return {
          'Page': {
            'media': [for (final id in ids) season(id, links[id]!)],
          },
        };
      }
      return null;
    }

    test('opening a title from a list needs no request', () async {
      final fake = _FakeAniList(respond);
      final provider = AniListProvider(
        client: AniListClient.forTesting(fake.client),
      );

      await provider.search('show');
      final media = await provider.getMedia(id: 2);
      final byMal = await provider.getMedia(malId: 1001);
      expect(media?.title, 'show 2');
      expect(byMal?.id, 1);
      expect(fake.requests, hasLength(1));
    });

    test('details bring their recommendations along', () async {
      final fake = _FakeAniList(respond);
      final provider = AniListProvider(
        client: AniListClient.forTesting(fake.client),
      );

      final media = await provider.getMedia(id: 10);
      final recommendations = await provider.getRecommendations(id: 10);
      final byMal = await provider.getRecommendations(malId: media!.malId);
      // And a recommended title opens from memory
      await provider.getMedia(id: 11);
      expect(recommendations.single.id, 11);
      expect(byMal.single.id, 11);
      expect(fake.requests, hasLength(1));
    });

    test('genres come with the home feed', () async {
      final fake = _FakeAniList(respond);
      final provider = AniListProvider(
        client: AniListClient.forTesting(fake.client),
      );

      await provider.getHomeFeed();
      expect(await provider.getGenres(), ['Action', 'Drama']);
      expect(fake.requests, hasLength(1));
    });

    test('pull to refresh fetches the home feed again', () async {
      final fake = _FakeAniList(respond);
      final provider = AniListProvider(
        client: AniListClient.forTesting(fake.client),
      );

      await provider.getHomeFeed();
      await provider.getHomeFeed();
      expect(fake.requests, hasLength(1));
      await provider.getHomeFeed(refresh: true);
      expect(fake.requests, hasLength(2));
    });

    test('every season of a show shares one walk', () async {
      final fake = _FakeAniList(respond);
      final provider = AniListProvider(
        client: AniListClient.forTesting(fake.client),
      );

      final seasons = await provider.getSeasons(20);
      expect([for (final s in seasons) s.id], [20, 21, 22]);
      final walked = fake.requests.length;
      expect(walked, greaterThan(1));

      final fromSequel = await provider.getSeasons(22);
      expect([for (final s in fromSequel) s.id], [20, 21, 22]);
      expect(fake.requests, hasLength(walked));
    });

    test('signing in or out starts from an empty cache', () async {
      final fake = _FakeAniList(respond);
      final client = AniListClient.forTesting(fake.client);
      final provider = AniListProvider(client: client);

      await provider.search('show');
      client
        ..accessToken = 'token'
        ..clearCache();
      await provider.getMedia(id: 2);
      expect(fake.requests, hasLength(2));
    });
  });
}
