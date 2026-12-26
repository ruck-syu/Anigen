// Offline checks for the caches that survive restarts (artwork and skip
// times), the HTTP rules they follow, and stale-while-revalidate in memory.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:anigen/providers/anilist_client.dart';
import 'package:anigen/providers/anilist_provider.dart';
import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/providers/memo_cache.dart';
import 'package:anigen/services/disk_cache.dart';
import 'package:anigen/services/http_cache.dart';
import 'package:anigen/services/playback_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Uint8List _bytes(int length, [int fill = 7]) =>
    Uint8List.fromList(List.filled(length, fill));

/// A fake server: counts requests and answers from [respond], which can
/// throw to act offline.
class _Server {
  _Server(this.respond);

  http.Response Function(http.Request request) respond;
  final requests = <http.Request>[];
  Completer<void>? gate;

  late final client = MockClient((request) async {
    requests.add(request);
    if (gate != null) await gate!.future;
    return respond(request);
  });
}

void main() {
  late Directory root;
  var made = 0;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('anigen_cache_test');
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  /// A cache in its own folder; a second call with the same [name] is the
  /// same folder after a restart.
  DiskCache disk({
    String? name,
    int maxBytes = 1 << 20,
    DateTime Function()? clock,
  }) {
    final dir = Directory('${root.path}/${name ?? 'c${made++}'}');
    return DiskCache(
      directory: () async => dir,
      maxBytes: maxBytes,
      clock: clock,
    );
  }

  group('CachePolicy', () {
    test('no-store, private, cookies and Vary: * are never stored', () {
      for (final headers in [
        {'cache-control': 'no-store, max-age=60'},
        {'cache-control': 'no-cache, private'},
        {'cache-control': 'max-age=60', 'set-cookie': 'session=1'},
        {'cache-control': 'max-age=60', 'vary': '*'},
      ]) {
        expect(
          CachePolicy.fromHeaders(headers).storable,
          isFalse,
          reason: '$headers',
        );
      }
    });

    test('freshness is max-age less the response age', () {
      final policy = CachePolicy.fromHeaders({
        'cache-control': 'public, max-age=2678400, s-maxage=2419200',
        'age': '1894584',
      });
      expect(policy.storable, isTrue);
      expect(policy.freshFor, const Duration(seconds: 2678400 - 1894584));
    });

    test('no-cache and silent servers may be stored but not trusted', () {
      expect(
        CachePolicy.fromHeaders({'cache-control': 'no-cache'}).freshFor,
        Duration.zero,
      );
      expect(CachePolicy.fromHeaders({}).freshFor, Duration.zero);
      expect(CachePolicy.fromHeaders({}).storable, isTrue);
    });

    test('Expires counts from Date when there is no max-age', () {
      final policy = CachePolicy.fromHeaders({
        'date': 'Sun, 13 Dec 2026 00:00:00 GMT',
        'expires': 'Sun, 13 Dec 2026 01:00:00 GMT',
      });
      expect(policy.freshFor, const Duration(hours: 1));
    });
  });

  group('DiskCache', () {
    test('entries survive a restart', () async {
      final fresh = DateTime.now().add(const Duration(hours: 1));
      await disk(
        name: 'a',
      ).write('k', _bytes(10), freshUntil: fresh, keepUntil: fresh, etag: 'e1');
      final entry = await disk(name: 'a').read('k');
      expect(entry?.bytes, _bytes(10));
      expect(entry?.etag, 'e1');
      expect(entry?.isFresh(DateTime.now()), isTrue);
    });

    test(
      'missing metadata is a miss and missing data drops the metadata',
      () async {
        final cache = disk();
        final until = DateTime.now().add(const Duration(hours: 1));
        await cache.write(
          'first',
          _bytes(10),
          freshUntil: until,
          keepUntil: until,
        );
        var files = root.listSync(recursive: true).whereType<File>().toList();
        final orphan = files.singleWhere((file) => file.path.endsWith('.data'));
        files.singleWhere((file) => file.path.endsWith('.meta')).deleteSync();
        expect(await cache.read('first'), isNull);
        expect(orphan.existsSync(), isTrue);
        orphan.deleteSync();

        await cache.write(
          'second',
          _bytes(10),
          freshUntil: until,
          keepUntil: until,
        );
        files = root.listSync(recursive: true).whereType<File>().toList();
        files.singleWhere((file) => file.path.endsWith('.data')).deleteSync();
        final meta = files.singleWhere((file) => file.path.endsWith('.meta'));
        expect(await cache.read('second'), isNull);
        expect(meta.existsSync(), isFalse);
      },
    );

    test('corrupt or truncated entries are dropped as misses', () async {
      final cache = disk(name: 'a');
      final until = DateTime.now().add(const Duration(hours: 1));
      await cache.write('k', _bytes(10), freshUntil: until, keepUntil: until);
      await cache.write('j', _bytes(10), freshUntil: until, keepUntil: until);
      final files = root.listSync(recursive: true).whereType<File>().toList();
      // Garble one metadata file and truncate one data file
      files.firstWhere((f) => f.path.endsWith('.meta')).writeAsStringSync('{');
      expect(
        [await cache.read('k'), await cache.read('j')].whereType<DiskEntry>(),
        hasLength(1),
      );
      final data = root
          .listSync(recursive: true)
          .whereType<File>()
          .firstWhere((f) => f.path.endsWith('.data'));
      data.writeAsBytesSync(_bytes(3));
      expect(
        [await cache.read('k'), await cache.read('j')].whereType<DiskEntry>(),
        isEmpty,
      );
    });

    test('entries past their keep time are gone', () async {
      var now = DateTime.now();
      final cache = disk(clock: () => now);
      await cache.write(
        'k',
        _bytes(5),
        freshUntil: now.add(const Duration(minutes: 5)),
        keepUntil: now.add(const Duration(days: 30)),
      );
      now = now.add(const Duration(days: 31));
      expect(await cache.read('k'), isNull);
    });

    test('stays under its size, dropping the least recently used', () async {
      var now = DateTime.now();
      final cache = disk(maxBytes: 4000, clock: () => now);
      final until = now.add(const Duration(days: 1));
      for (final key in ['a', 'b', 'c']) {
        await cache.write(
          key,
          _bytes(950),
          freshUntil: until,
          keepUntil: until,
        );
        // Ensure distinct coarse filesystem mtimes (e.g. Linux ext4 jiffies).
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      now = now.add(const Duration(hours: 1));
      expect(await cache.read('a'), isNotNull); // a is now the most recent
      await Future<void>.delayed(const Duration(milliseconds: 50));
      await cache.write('d', _bytes(950), freshUntil: until, keepUntil: until);

      expect(await cache.sizeBytes(), lessThanOrEqualTo(4000));
      expect(await cache.read('b'), isNull);
      expect(await cache.read('a'), isNotNull);
      expect(await cache.read('d'), isNotNull);
    });

    test('refuses an entry too big for its share', () async {
      final cache = disk(maxBytes: 4000);
      final until = DateTime.now().add(const Duration(days: 1));
      expect(
        await cache.write(
          'k',
          _bytes(1500),
          freshUntil: until,
          keepUntil: until,
        ),
        isFalse,
      );
    });

    test('a write for a load from before clear is dropped', () async {
      final cache = disk();
      final until = DateTime.now().add(const Duration(days: 1));
      final generation = cache.generation;
      await cache.clear();
      expect(
        await cache.write(
          'k',
          _bytes(5),
          freshUntil: until,
          keepUntil: until,
          generation: generation,
        ),
        isFalse,
      );
      expect(await cache.read('k'), isNull);
      expect(await cache.sizeBytes(), 0);
    });

    test('without a directory it quietly caches nothing', () async {
      final cache = DiskCache(
        directory: () async => throw const FileSystemException('none'),
        maxBytes: 1000,
      );
      final until = DateTime.now().add(const Duration(days: 1));
      expect(
        await cache.write('k', _bytes(5), freshUntil: until, keepUntil: until),
        isFalse,
      );
      expect(await cache.read('k'), isNull);
      expect(await cache.sizeBytes(), 0);
    });

    test('drops same-size corrupted data whose hash does not match', () async {
      final cache = disk(name: 'corrupt_hash');
      final until = DateTime.now().add(const Duration(hours: 1));
      await cache.write(
        'k',
        _bytes(10, 7),
        freshUntil: until,
        keepUntil: until,
      );
      final data = root
          .listSync(recursive: true)
          .whereType<File>()
          .firstWhere((f) => f.path.endsWith('.data'));
      // Zero-fill with identical length (e.g. filesystem writeback power loss)
      data.writeAsBytesSync(_bytes(10, 0));
      expect(await cache.read('k'), isNull);
    });

    test('cleans up orphaned .tmp files when rename fails', () async {
      final dir = Directory('${root.path}/failed_write');
      final cache = DiskCache(directory: () async => dir, maxBytes: 1 << 20);
      final until = DateTime.now().add(const Duration(hours: 1));
      // Write once so we know the hashed filename, then replace `.meta` with
      // a non-empty directory so renaming `meta.tmp` -> `meta` fails.
      await cache.write('k', _bytes(10), freshUntil: until, keepUntil: until);
      final metaFile = dir.listSync().whereType<File>().firstWhere(
        (f) => f.path.endsWith('.meta'),
      );
      final metaPath = metaFile.path;
      await metaFile.delete();
      final blocker = await Directory(metaPath).create();
      await File('${blocker.path}/hold').writeAsBytes(_bytes(1));

      expect(
        await cache.write('k', _bytes(12), freshUntil: until, keepUntil: until),
        isFalse,
      );
      final remainingTmps = dir
          .listSync()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(remainingTmps, isEmpty);
    });

    test(
      'handles concurrent writes across keys and legacy MD5 metadata',
      () async {
        final cache = disk(name: 'parallel');
        final until = DateTime.now().add(const Duration(hours: 1));

        final results = await Future.wait([
          for (var i = 0; i < 20; i++)
            cache.write(
              'key-$i',
              _bytes(1024 + i, i),
              freshUntil: until,
              keepUntil: until,
            ),
        ]);
        expect(results, everyElement(isTrue));

        final reads = await Future.wait([
          for (var i = 0; i < 20; i++) cache.read('key-$i'),
        ]);
        for (var i = 0; i < 20; i++) {
          expect(reads[i]?.bytes, _bytes(1024 + i, i));
        }

        // Legacy entry using MD5 `hash` without `sum` still validates on read.
        final dir = Directory('${root.path}/parallel');
        final metaFile = dir.listSync().whereType<File>().firstWhere(
          (f) => f.path.endsWith('.meta'),
        );
        final metaJson =
            jsonDecode(metaFile.readAsStringSync()) as Map<String, dynamic>;
        final legacyKey = metaJson['key'] as String;
        final dataFile = File(metaFile.path.replaceAll('.meta', '.data'));
        metaJson.remove('sum');
        metaJson['hash'] = '00000000000000000000000000000000';
        metaFile.writeAsStringSync(jsonEncode(metaJson));
        expect(await cache.read(legacyKey), isNull);
        expect(dataFile.existsSync(), isFalse);
      },
    );
  });

  group('HttpCache', () {
    final url = Uri.parse('https://example.com/a.jpg');

    HttpCache httpCache(
      _Server server, {
      String name = 'h',
      DateTime Function()? clock,
    }) => HttpCache(
      disk(name: name, clock: clock),
      maxFresh: const Duration(days: 30),
      keepFor: const Duration(days: 30),
      client: server.client,
      clock: clock,
    );

    test('a fresh copy is used after a restart without a request', () async {
      final server = _Server(
        (_) => http.Response.bytes(
          _bytes(4),
          200,
          headers: {'cache-control': 'public, max-age=3600'},
        ),
      );
      expect(await httpCache(server).get(url), _bytes(4));
      expect(await httpCache(server).get(url), _bytes(4));
      expect(server.requests, hasLength(1));
    });

    test('a stale copy is revalidated and kept on 304', () async {
      var now = DateTime.now();
      final server = _Server((request) {
        if (request.headers['If-None-Match'] == 'v1') {
          return http.Response(
            '',
            304,
            headers: {'cache-control': 'max-age=300'},
          );
        }
        return http.Response.bytes(
          _bytes(4),
          200,
          headers: {'cache-control': 'max-age=300', 'etag': 'v1'},
        );
      });
      final cache = httpCache(server, clock: () => now);
      await cache.get(url);
      now = now.add(const Duration(minutes: 6));
      expect(await cache.get(url), _bytes(4));
      expect(server.requests, hasLength(2));
      expect(server.requests.last.headers['If-None-Match'], 'v1');
      // The 304 made it fresh again
      expect(await cache.get(url), _bytes(4));
      expect(server.requests, hasLength(2));
    });

    test('offline, a stale copy is shown instead of failing', () async {
      var now = DateTime.now();
      var offline = false;
      final server = _Server((_) {
        if (offline) throw const SocketException('offline');
        return http.Response.bytes(
          _bytes(4),
          200,
          headers: {'cache-control': 'max-age=60'},
        );
      });
      final cache = httpCache(server, clock: () => now);
      await cache.get(url);
      now = now.add(const Duration(hours: 1));
      offline = true;
      expect(await cache.get(url), _bytes(4));
    });

    test('private, no-store and cookie responses are not stored', () async {
      for (final headers in [
        {'cache-control': 'no-cache, private'},
        {'cache-control': 'no-store'},
        {'cache-control': 'max-age=60', 'set-cookie': 'a=b'},
      ]) {
        final server = _Server(
          (_) => http.Response.bytes(_bytes(4), 200, headers: headers),
        );
        final cache = httpCache(server, name: 'p${made++}');
        await cache.get(url);
        await cache.get(url);
        expect(server.requests, hasLength(2), reason: '$headers');
        expect(await cache.sizeBytes(), 0, reason: '$headers');
      }
    });

    test('failures are thrown and never stored', () async {
      var status = 503;
      final server = _Server(
        (_) => http.Response.bytes(
          _bytes(4),
          status,
          headers: {'cache-control': 'max-age=3600'},
        ),
      );
      final cache = httpCache(server);
      await expectLater(cache.get(url), throwsA(isA<HttpStatusException>()));
      status = 200;
      expect(await cache.get(url), _bytes(4));
      expect(server.requests, hasLength(2));
    });

    test('identical downloads in flight are shared', () async {
      final server = _Server(
        (_) => http.Response.bytes(
          _bytes(4),
          200,
          headers: {'cache-control': 'max-age=3600'},
        ),
      )..gate = Completer<void>();
      final cache = httpCache(server);
      final a = cache.get(url);
      final b = cache.get(url);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      server.gate!.complete();
      await Future.wait([a, b]);
      expect(server.requests, hasLength(1));
    });

    test('a download finishing after clear is not written', () async {
      final server = _Server(
        (_) => http.Response.bytes(
          _bytes(4),
          200,
          headers: {'cache-control': 'max-age=3600'},
        ),
      )..gate = Completer<void>();
      final cache = httpCache(server);
      final pending = cache.get(url);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await cache.clear();
      server.gate!.complete();
      expect(await pending, _bytes(4));
      expect(await cache.sizeBytes(), 0);
    });

    test('requests carrying credentials bypass the cache', () async {
      final server = _Server(
        (_) => http.Response.bytes(
          _bytes(4),
          200,
          headers: {'cache-control': 'public, max-age=3600'},
        ),
      );
      final cache = httpCache(server);
      await cache.get(url, headers: {'Authorization': 'Bearer secret'});
      expect(await cache.sizeBytes(), 0);
      await cache.get(url, headers: {'Authorization': 'Bearer secret'});
      expect(server.requests, hasLength(2));
    });

    test('refresh asks the server even while fresh', () async {
      final server = _Server(
        (_) => http.Response.bytes(
          _bytes(4),
          200,
          headers: {'cache-control': 'max-age=3600'},
        ),
      );
      final cache = httpCache(server);
      await cache.get(url);
      await cache.get(url, refresh: true);
      expect(server.requests, hasLength(2));
    });
  });

  group('skip times', () {
    test('are parsed, and a 404 means none without being stored', () async {
      var timed = false;
      final server = _Server((_) {
        if (!timed) return http.Response('{"found":false}', 404);
        return http.Response(
          jsonEncode({
            'results': [
              {
                'skipType': 'op',
                'interval': {'startTime': 10.5, 'endTime': 100},
              },
            ],
          }),
          200,
          headers: {'cache-control': 'max-age=300', 'etag': 'x'},
        );
      });
      final cache = HttpCache(
        disk(),
        maxFresh: const Duration(days: 30),
        keepFor: const Duration(days: 30),
        client: server.client,
      );
      expect(
        await PlaybackController.fetchSkipTimes(21, 1, cache: cache),
        isEmpty,
      );
      expect(await cache.sizeBytes(), 0);
      timed = true;
      final skips = await PlaybackController.fetchSkipTimes(
        21,
        1,
        cache: cache,
      );
      expect(skips.single.type, 'op');
      expect(skips.single.start, const Duration(milliseconds: 10500));
      // Cached now: no third request
      await PlaybackController.fetchSkipTimes(21, 1, cache: cache);
      expect(server.requests, hasLength(2));
    });
  });

  group('stale-while-revalidate', () {
    late DateTime now;
    late MemoCache cache;

    setUp(() {
      now = DateTime(2026, 1, 1);
      cache = MemoCache(clock: () => now);
    });

    test(
      'shows the stale value and refreshes once in the background',
      () async {
        var loads = 0;
        final refreshed = <int>[];
        final gate = Completer<void>();
        Future<int> load() async {
          loads++;
          if (loads > 1) await gate.future;
          return loads;
        }

        const ttl = Duration(hours: 1);
        await cache.run('k', ttl, load, stale: ttl);
        now = now.add(const Duration(minutes: 90));
        expect(
          await cache.run('k', ttl, load, stale: ttl, onRefresh: refreshed.add),
          1,
        );
        expect(
          await cache.run('k', ttl, load, stale: ttl, onRefresh: refreshed.add),
          1,
        );
        gate.complete();
        await Future<void>.delayed(Duration.zero);
        expect(loads, 2);
        expect(refreshed, [2, 2]);
        expect(await cache.run('k', ttl, load, stale: ttl), 2);
      },
    );

    test('a failed background refresh keeps the stale value', () async {
      var fail = false;
      Future<int> load() async {
        if (fail) throw Exception('offline');
        return 1;
      }

      const ttl = Duration(hours: 1);
      await cache.run('k', ttl, load, stale: ttl);
      now = now.add(const Duration(minutes: 90));
      fail = true;
      expect(await cache.run('k', ttl, load, stale: ttl), 1);
      await Future<void>.delayed(Duration.zero);
      expect(await cache.run('k', ttl, load, stale: ttl), 1);
    });

    test('past the stale window it waits for the network', () async {
      var loads = 0;
      Future<int> load() async => ++loads;

      const ttl = Duration(hours: 1);
      await cache.run('k', ttl, load, stale: ttl);
      now = now.add(const Duration(hours: 3));
      expect(await cache.run('k', ttl, load, stale: ttl), 2);
    });

    test('a refresh finishing after clear is not reported', () async {
      final refreshed = <int>[];
      final gate = Completer<void>();
      var loads = 0;
      Future<int> load() async {
        if (++loads > 1) await gate.future;
        return loads;
      }

      const ttl = Duration(hours: 1);
      await cache.run('k', ttl, load, stale: ttl);
      now = now.add(const Duration(minutes: 90));
      await cache.run('k', ttl, load, stale: ttl, onRefresh: refreshed.add);
      cache.clear();
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(refreshed, isEmpty);
      expect(cache.length, 0);
    });

    test('the home feed updates itself after showing a stale copy', () async {
      var version = 0;
      final requests = <String>[];
      final client = AniListClient.forTesting(
        MockClient((request) async {
          requests.add(request.body);
          version++;
          Map<String, dynamic> page() => {
            'media': [
              {
                'id': version,
                'title': {'english': 'v$version'},
              },
            ],
          };
          return http.Response(
            jsonEncode({
              'data': {
                for (final row in [
                  'top',
                  'airing',
                  'season',
                  'popular',
                  'movies',
                  'upcoming',
                ])
                  row: page(),
                'genres': ['Action'],
              },
            }),
            200,
          );
        }),
        clock: () => now,
      );
      final provider = AniListProvider(client: client);
      final updates = <AniListHomeFeed>[];

      expect((await provider.getHomeFeed()).top.single.title, 'v1');
      now = now.add(AniListProvider.homeTtl + const Duration(minutes: 1));
      final shown = await provider.getHomeFeed(onUpdate: updates.add);
      expect(shown.top.single.title, 'v1');
      await Future<void>.delayed(Duration.zero);
      expect(updates.single.top.single.title, 'v2');
      expect(requests, hasLength(2));
    });
  });

  test('episode lists of unknown status are kept as if airing', () {
    expect(AnimeProvider.episodesTtlFor('FINISHED'), const Duration(days: 7));
    for (final status in [null, 'RELEASING', 'HIATUS', 'NOT_YET_RELEASED']) {
      expect(AnimeProvider.episodesTtlFor(status), const Duration(minutes: 30));
    }
  });
}
