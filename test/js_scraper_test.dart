import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/providers/js_scraper_engine.dart';
import 'package:anigen/providers/scraper_manifest.dart';
import 'package:anigen/providers/scraper_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:js_interpreter/js_interpreter.dart' show JSError;
import 'package:shared_preferences/shared_preferences.dart';

String _xorEncode(String plain, String key) {
  final p = utf8.encode(plain);
  final k = utf8.encode(key);
  final out = [for (var i = 0; i < p.length; i++) p[i] ^ k[i % k.length]];
  return base64.encode(out);
}

const _fixtureManifestJson = '''
{
  "runtimeVersion": 1,
  "version": "1.0",
  "defaultScraper": "mock",
  "scrapers": [
    {
      "id": "mock",
      "name": "MockSource",
      "host": "mock.example",
      "version": "1.0",
      "script": "scrapers/mock.js",
      "idPattern": "-\\\\d+\$"
    }
  ]
}
''';

/// Self-contained fixture script exercising every host bridge helper without
/// bundling any real site scraper inside the app repo.
const _fixtureScript = r'''
const BASE = 'https://mock.example';
const XOR_KEY = 'fixture-key';

async function getText(url) {
  const res = await host.httpGet(url, { 'User-Agent': 'AnigenTest/1.0' });
  if (/<title>\s*just a moment/i.test(res.body || '')) {
    throw new Error('Blocked by Cloudflare');
  }
  if (res.status < 200 || res.status >= 300) {
    throw new Error('HTTP ' + res.status);
  }
  return res.body;
}

function xorDecode(blob) {
  const bytes = host.base64DecodeBytes(blob);
  const key = host.utf8Encode(XOR_KEY);
  const out = new Array(bytes.length);
  for (let i = 0; i < bytes.length; i++) out[i] = bytes[i] ^ key[i % key.length];
  return host.utf8Decode(out);
}

globalThis.scraper = {
  async search(query) {
    const html = await getText(BASE + '/search?q=' + host.urlEncode(query));
    const cards = host.htmlSelect(html, '.card');
    return cards.map((card) => {
      const link = host.htmlSelectOne(card.html, 'a.title');
      const img = host.htmlSelectOne(card.html, 'img');
      const segs = host.parseUrl(link.attrs.href).pathSegments.filter((s) => s.length > 0);
      const eps = host.htmlSelect(card.html, '.eps')
        .map((e) => parseInt(e.text.trim(), 10))
        .filter((n) => !isNaN(n));
      return {
        title: link.attrs.title || link.text.trim(),
        url: segs[segs.length - 1],
        thumbnail: img ? img.attrs['data-src'] || img.attrs.src : null,
        japaneseTitle: link.attrs['data-jname'] || null,
        episodes: eps.length ? Math.max(...eps) : null,
        type: (host.htmlSelectOne(card.html, '.type') || {}).text || null,
      };
    });
  },
  async getEpisodes(animeId) {
    const data = JSON.parse(await getText(BASE + '/eps/' + animeId.split('-').pop()));
    const list = host.htmlSelect(data.html, '.ep')
      .filter((el) => (el.attrs.href || '').indexOf('/watch/' + animeId + '?') !== -1)
      .map((el) => ({ number: el.attrs['data-number'], url: el.attrs['data-id'] }));
    list.sort((a, b) => parseFloat(a.number) - parseFloat(b.number));
    return list;
  },
  async getStreamLink(animeId, episodeNumber, episodeId) {
    const serverHtml = JSON.parse(await getText(BASE + '/servers/' + episodeId)).html;
    const server = host.htmlSelectOne(serverHtml, '.server[data-type="sub"]');
    if (!server) return null;
    const embedUrl = host.base64Decode(server.attrs['data-hash']);
    const embed = host.parseUrl(embedUrl);
    const page = await getText(embedUrl);
    const match = /window\.__P="([^"]*)"/.exec(page);
    if (!match) return null;
    const player = JSON.parse(xorDecode(match[1]));
    const mal = /\/mal\/(\d+)\//.exec(embed.path || '');
    return {
      url: player.src,
      referer: embed.origin + '/',
      origin: embed.origin,
      userAgent: 'AnigenTest/1.0',
      malId: mal ? mal[1] : null,
      subtitle: player.subtitles[0].src,
      subtitles: JSON.stringify(player.subtitles),
    };
  },
};
''';

void main() {
  group('ScraperVersion', () {
    test('compares major and minor components numerically', () {
      final v31 = ScraperVersion.parse('3.1');
      final v310 = ScraperVersion.parse('3.10');
      final legacy4 = ScraperVersion.parse(4);
      final v40 = ScraperVersion.parse('4.0');
      final v41 = ScraperVersion.parse('4.1');

      expect(v310 > v31, isTrue);
      expect(v40 > v310, isTrue);
      expect(v41 > legacy4, isTrue);
      expect(v310 < v40, isTrue);
      expect(v40 >= legacy4, isTrue);
      expect(legacy4 <= v40, isTrue);
      expect(v40, legacy4);
      expect(v40.hashCode, legacy4.hashCode);
    });

    test('formats X.Y and legacy versions for display', () {
      final version = ScraperVersion.parse('4.1');
      expect((version.major, version.minor, version.label), (4, 1, '4.1'));
      expect('v$version', 'v4.1');

      final legacy = ScraperVersion.parse(4);
      expect((legacy.major, legacy.minor, legacy.label), (4, 0, '4'));
      expect('v$legacy', 'v4');
      expect(ScraperVersion.parse('0.1').toString(), '0.1');
    });

    test('rejects invalid and non-canonical versions', () {
      for (final value in [
        '1.2.3',
        'abc',
        '',
        '0.0',
        '01.02',
        '4.01',
        ' 4.1 ',
        '99999999999999999999.1',
        0,
        -1,
        1.0,
        1.5,
        null,
      ]) {
        expect(
          () => ScraperVersion.parse(value),
          throwsFormatException,
          reason: 'version $value should be invalid',
        );
      }
    });

    test(
      'prefers versionName when present alongside legacy integer version',
      () {
        final manifest = ScraperManifest.tryParse('''
        {
          "runtimeVersion": 1,
          "version": 4,
          "versionName": "4.1",
          "defaultScraper": "hianime",
          "scrapers": [
            {
              "id": "hianime",
              "name": "HiAnime",
              "host": "hianime.fm",
              "version": 4,
              "versionName": "4.1",
              "script": "scrapers/hianime.js"
            }
          ]
        }
      ''');
        expect(manifest, isNotNull);
        expect(manifest!.version, ScraperVersion.parse('4.1'));
        expect(manifest.version.toString(), '4.1');
        expect(manifest.select().version, ScraperVersion.parse('4.1'));
        expect(manifest.version > ScraperVersion.parse(4), isTrue);

        // Equal versions (4 vs "4.0") yield the same canonical cache namespace.
        final legacyManifest = ScraperManifest.tryParse('''
        {
          "runtimeVersion": 1,
          "version": 4,
          "defaultScraper": "hianime",
          "scrapers": [
            {
              "id": "hianime",
              "name": "HiAnime",
              "host": "hianime.fm",
              "version": 4,
              "script": "scrapers/hianime.js"
            }
          ]
        }
      ''')!;
        final xyManifest = ScraperManifest.tryParse('''
        {
          "runtimeVersion": 1,
          "version": "4.0",
          "defaultScraper": "hianime",
          "scrapers": [
            {
              "id": "hianime",
              "name": "HiAnime",
              "host": "hianime.fm",
              "version": "4.0",
              "script": "scrapers/hianime.js"
            }
          ]
        }
      ''')!;
        final legacyBundle = ScraperBundle(
          manifest: legacyManifest,
          entry: legacyManifest.select(),
          scriptSource: '',
          manifestUrl: ScraperStore.defaultManifestUrl,
          manifestJson: '',
        );
        final xyBundle = ScraperBundle(
          manifest: xyManifest,
          entry: xyManifest.select(),
          scriptSource: '',
          manifestUrl: ScraperStore.defaultManifestUrl,
          manifestJson: '',
        );
        expect(legacyBundle.cacheNamespace, xyBundle.cacheNamespace);
      },
    );
  });

  group('ScraperBundle URL normalization', () {
    test('normalizes GitHub shorthands, web URLs, and raw URLs', () {
      expect(
        ScraperBundle.normalizeManifestUrl('ruck-syu/anigen-scrapers'),
        'https://raw.githubusercontent.com/ruck-syu/anigen-scrapers/main/manifest.json',
      );
      expect(
        ScraperBundle.normalizeManifestUrl('ruck-syu/anigen-scrapers@dev'),
        'https://raw.githubusercontent.com/ruck-syu/anigen-scrapers/dev/manifest.json',
      );
      expect(
        ScraperBundle.normalizeManifestUrl(
          'https://github.com/ruck-syu/anigen-scrapers',
        ),
        'https://raw.githubusercontent.com/ruck-syu/anigen-scrapers/main/manifest.json',
      );
      expect(
        ScraperBundle.normalizeManifestUrl(
          'https://github.com/ruck-syu/anigen-scrapers/tree/v2',
        ),
        'https://raw.githubusercontent.com/ruck-syu/anigen-scrapers/v2/manifest.json',
      );
      expect(
        ScraperBundle.normalizeManifestUrl(
          'https://example.com/scrapers/custom.json',
        ),
        'https://example.com/scrapers/custom.json',
      );
      expect(
        ScraperBundle.normalizeManifestUrl('https://example.com/scrapers/'),
        'https://example.com/scrapers/manifest.json',
      );
      expect(ScraperBundle.normalizeManifestUrl('   '), isNull);
    });

    test('formats compact display labels', () {
      expect(
        ScraperBundle.displayRepoLabel(ScraperStore.defaultManifestUrl),
        'ruck-syu/anigen-scrapers',
      );
      expect(
        ScraperBundle.displayRepoLabel('https://example.com/manifest.json'),
        'example.com',
      );
    });
  });

  group('JsScraperEngine', () {
    late ScraperBundle bundle;

    ScraperBundle withScript(String source) {
      final manifest = ScraperManifest.tryParse(_fixtureManifestJson)!;
      return ScraperBundle(
        manifest: manifest,
        entry: manifest.select(),
        scriptSource: source,
        manifestUrl: ScraperStore.defaultManifestUrl,
        manifestJson: _fixtureManifestJson,
      );
    }

    setUp(() {
      bundle = withScript(_fixtureScript);
    });

    test('validates well-formed scripts and rejects broken scripts', () {
      expect(
        () => JsScraperEngine.validateScript(_fixtureScript),
        returnsNormally,
      );
      expect(
        () => JsScraperEngine.validateScript('globalThis.scraper = {};'),
        throwsFormatException,
      );
      expect(
        () => JsScraperEngine.validateScript('function broken( {'),
        throwsFormatException,
      );
    });

    test(
      'executes search, getEpisodes, and getStreamLink via host bridge',
      () async {
        const embedUrl = 'https://embed.example.net/mal/52991/ep/1';
        final encodedHash = base64.encode(utf8.encode(embedUrl));
        final blob = _xorEncode(
          jsonEncode({
            'src': 'https://cdn.example.net/hls/master.m3u8',
            'subtitles': [
              {
                'src': 'https://cdn.example.net/en.vtt',
                'label': 'English',
                'default': true,
              },
            ],
          }),
          'fixture-key',
        );

        final engine = JsScraperEngine(
          bundle,
          httpHandler: (method, url, headers, body) async {
            if (url.contains('/search?q=')) {
              return ScraperHttpResponse(
                status: 200,
                headers: const {},
                url: url,
                body: '''
                <div class="card">
                  <img data-src="https://img.test/frieren.jpg" />
                  <a class="title" href="/frieren-481" title="Frieren" data-jname="Sousou no Frieren">Frieren</a>
                  <span class="eps">28</span>
                  <span class="eps">24</span>
                  <span class="type">TV</span>
                </div>
              ''',
              );
            }
            if (url.endsWith('/eps/481')) {
              return ScraperHttpResponse(
                status: 200,
                headers: const {},
                url: url,
                body: jsonEncode({
                  'html': '''
                  <a class="ep" data-number="10" data-id="ep-10" href="/watch/frieren-481?ep=10"></a>
                  <a class="ep" data-number="1" data-id="ep-1" href="/watch/frieren-481?ep=1"></a>
                  <a class="ep" data-number="99" data-id="wrong" href="/watch/other-481?ep=99"></a>
                ''',
                }),
              );
            }
            if (url.endsWith('/servers/ep-1')) {
              return ScraperHttpResponse(
                status: 200,
                headers: const {},
                url: url,
                body: jsonEncode({
                  'html':
                      '<div class="server" data-type="sub" data-hash="$encodedHash"></div>',
                }),
              );
            }
            if (url == embedUrl) {
              return ScraperHttpResponse(
                status: 200,
                headers: const {},
                url: url,
                body: '<script>window.__P="$blob";</script>',
              );
            }
            fail('Unexpected URL: $url');
          },
        );

        final results = await engine.search('Frieren');
        expect(results.single.title, 'Frieren');
        expect(results.single.url, 'frieren-481');
        expect(results.single.episodes, 28);
        expect(results.single.japaneseTitle, 'Sousou no Frieren');

        final episodes = await engine.getEpisodes('frieren-481');
        expect(episodes.map((e) => e.number).toList(), ['1', '10']);

        final stream = await engine.getStreamLink(
          'frieren-481',
          '1',
          episodeId: 'ep-1',
        );
        expect(stream, isNotNull);
        expect(stream!['url'], 'https://cdn.example.net/hls/master.m3u8');
        expect(stream['referer'], 'https://embed.example.net/');
        expect(stream['origin'], 'https://embed.example.net');
        expect(stream['malId'], '52991');
        expect(stream['subtitle'], 'https://cdn.example.net/en.vtt');
      },
    );

    test('passes optional audio and encodes stream metadata lists', () async {
      final engine = JsScraperEngine(
        withScript(r'''
        globalThis.scraper = {
          search() { return []; },
          getEpisodes() { return []; },
          getStreamLink(id, number, episodeId, audio) {
            return {
              url: 'https://cdn.test/' + id + '/' + number + '/' + episodeId,
              argc: arguments.length,
              audio: audio,
              subtitles: [{ label: 'English', src: 'https://cdn.test/en.vtt' }],
              availableAudio: ['sub', 'dub'],
              skips: [{ type: 'op', start: 4.5, end: 90 }]
            };
          }
        };
      '''),
      );
      final legacy = await engine.getStreamLink('show', '2', episodeId: 'ep-2');
      expect(legacy!['argc'], '3');
      expect(legacy['audio'], isNull);

      final stream = (await engine.getStreamLink(
        'show',
        '2',
        episodeId: 'ep-2',
        audio: 'dub',
      ))!;
      expect(stream['url'], 'https://cdn.test/show/2/ep-2');
      expect(stream['argc'], '4');
      expect(stream['audio'], 'dub');
      expect(jsonDecode(stream['availableAudio']!), ['sub', 'dub']);
      expect(jsonDecode(stream['skips']!), [
        {'type': 'op', 'start': 4.5, 'end': 90},
      ]);
      expect(jsonDecode(stream['subtitles']!), [
        {'label': 'English', 'src': 'https://cdn.test/en.vtt'},
      ]);
    });

    test('propagates JS errors cleanly', () async {
      final engine = JsScraperEngine(
        bundle,
        httpHandler: (method, url, headers, body) async => ScraperHttpResponse(
          status: 403,
          headers: const {},
          url: url,
          body: '<html><head><title>Just a moment...</title></head></html>',
        ),
      );

      await expectLater(
        engine.search('test'),
        throwsA(
          predicate((e) => e.toString().contains('Blocked by Cloudflare')),
        ),
      );
    });

    test('selects repeated fragments and full documents', () async {
      final engine = JsScraperEngine(
        withScript('''
        globalThis.scraper = {
          async search(query) {
            const document = '<!DOCTYPE html><HTML><HEAD><TITLE>Page</TITLE>' +
              '</HEAD><BODY><a href="page">Document</a></BODY></HTML>';
            const fragment = '<a href="first">' + query + '</a><a href="second">Next</a>';
            const first = host.htmlSelectOne(fragment, 'a');
            const links = host.htmlSelect(fragment, 'a');
            const wrapped = host.htmlSelectOne(fragment, 'body > a');
            const rows = [
              { title: first.text, url: first.attrs.href },
              { title: links[1].text, url: links[1].attrs.href },
              { title: wrapped.text, url: wrapped.attrs.href },
              { title: host.htmlSelectOne(document, 'head > title').text,
                url: host.htmlSelectOne(document, 'body > a').attrs.href },
            ];
            for (let i = 0; i < 10; i++) {
              host.htmlSelectOne('<span>' + i + '</span>', 'span');
            }
            rows.push({ title: host.htmlSelectOne(fragment, 'a').text, url: 'again' });
            return rows;
          },
        };
      '''),
      );

      for (final query in ['First', 'Different fragment']) {
        final results = await engine.search(query);
        expect(results.map((item) => (item.title, item.url)), [
          (query, 'first'),
          ('Next', 'second'),
          (query, 'first'),
          ('Page', 'page'),
          (query, 'again'),
        ]);
      }
    });

    test('runs JS timers in the worker and HTTP in the caller zone', () async {
      const timerDelay = Duration(milliseconds: 23);
      final callerTimers = <Duration>[];
      final results = await runZoned(
        () {
          final callerZone = Zone.current;
          final pending = <Completer<ScraperHttpResponse>>[];
          final engine = JsScraperEngine(
            withScript('''
            module.exports = {
              async search(query) {
                await new Promise(resolve => setTimeout(resolve, ${timerDelay.inMilliseconds}));
                const replies = await Promise.all([
                  host.httpGet('https://fixture.example/one', { 'X-Query': query }),
                  host.httpPost('https://fixture.example/two', query),
                ]);
                return replies.map(reply => ({ title: reply.body, url: reply.url }));
              },
            };
          '''),
            httpHandler: (method, url, headers, body) {
              expect(Zone.current, same(callerZone));
              if (method == 'GET') {
                expect(headers, {'X-Query': 'test'});
                expect(body, isNull);
              } else {
                expect(method, 'POST');
                expect(body, 'test');
              }
              final reply = Completer<ScraperHttpResponse>();
              pending.add(reply);
              if (pending.length == 2) {
                for (final (index, completer) in pending.indexed) {
                  completer.complete(
                    ScraperHttpResponse(
                      status: 200,
                      body: 'reply $index',
                      headers: const {},
                      url: 'url-$index',
                    ),
                  );
                }
              }
              return reply.future;
            },
          );
          return engine.search('test');
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, duration, callback) {
            callerTimers.add(duration);
            return parent.createTimer(zone, duration, callback);
          },
        ),
      );

      expect(results.map((item) => item.title), ['reply 0', 'reply 1']);
      expect(callerTimers, isNot(contains(timerDelay)));
    });

    test('preserves caller HTTP errors and default zone overrides', () async {
      final engine = JsScraperEngine(
        bundle,
        httpHandler: (_, _, _, _) => throw StateError('fixture offline'),
      );
      await expectLater(
        engine.search('test'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('Bad state: fixture offline'),
          ),
        ),
      );

      final results = await http.runWithClient(
        () => JsScraperEngine(bundle).search('test'),
        () => MockClient((request) async {
          expect(request.headers['User-Agent'], 'AnigenTest/1.0');
          return http.Response(
            '''
            <div class="card"><a class="title" href="/zoned-1">Zoned</a></div>
          ''',
            200,
            request: request,
          );
        }),
      );
      expect(results.single.title, 'Zoned');
    });

    test('reuses a connection for GET and POST across invocations', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final requests = <(int, String, String)>[];
      server.listen((request) async {
        requests.add((
          request.connectionInfo!.remotePort,
          request.method,
          await utf8.decoder.bind(request).join(),
        ));
        request.response.write('response');
        await request.response.close();
      });
      final engine = JsScraperEngine(
        withScript('''
        globalThis.scraper = {
          async search(query) {
            const url = 'http://127.0.0.1:${server.port}/';
            const get = await host.httpGet(url);
            const post = await host.httpPost(url, query);
            return [{ title: get.body + post.body, url }];
          },
        };
      '''),
      );

      final first = await Zone.root.run(() => engine.search('first'));
      final second = await Zone.root.run(() => engine.search('second'));
      expect(first.single.title, 'responseresponse');
      expect(second.single.title, first.single.title);
      expect(requests.map((item) => item.$1).toSet(), hasLength(1));
      expect(requests.map((item) => (item.$2, item.$3)), [
        ('GET', ''),
        ('POST', 'first'),
        ('GET', ''),
        ('POST', 'second'),
      ]);
    });

    test('kills a hung worker isolate when invokeTimeout expires', () async {
      final engine = JsScraperEngine(
        withScript('''
          globalThis.scraper = {
            async search() {
              while (true) {}
            },
            async getEpisodes() { return []; },
            async getStreamLink() { return null; },
          };
        '''),
        invokeTimeout: const Duration(milliseconds: 200),
      );

      await expectLater(
        engine.search('hang'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            contains('Scraper timed out'),
          ),
        ),
      );
    });

    test(
      'isolates concurrent invocations when HTTP replies finish out of order',
      () async {
        final slowGate = Completer<void>();
        final fastStarted = Completer<void>();
        final engine = JsScraperEngine(
          withScript('''
            globalThis.scraper = {
              async search(query) {
                const res = await host.httpGet('https://mock.example/' + query);
                return [{ title: res.body, url: query }];
              },
              async getEpisodes() { return []; },
              async getStreamLink() { return null; },
            };
          '''),
          httpHandler: (method, url, headers, body) async {
            if (url.endsWith('/slow')) {
              await slowGate.future;
              return ScraperHttpResponse(
                status: 200,
                headers: const {},
                url: url,
                body: 'Slow Result',
              );
            }
            if (!fastStarted.isCompleted) fastStarted.complete();
            return ScraperHttpResponse(
              status: 200,
              headers: const {},
              url: url,
              body: 'Fast Result',
            );
          },
        );

        final slowFuture = engine.search('slow');
        final fastFuture = engine.search('fast');
        await fastStarted.future;
        final fast = await fastFuture;
        slowGate.complete();
        final slow = await slowFuture;

        expect(fast.single.title, 'Fast Result');
        expect(fast.single.url, 'fast');
        expect(slow.single.title, 'Slow Result');
        expect(slow.single.url, 'slow');
      },
    );

    test('preserves JSError messages thrown by custom httpHandler', () async {
      final engine = JsScraperEngine(
        bundle,
        httpHandler: (_, _, _, _) async =>
            throw JSError('custom bridge failure'),
      );

      await expectLater(
        engine.search('test'),
        throwsA(
          isA<Exception>().having(
            (e) => e.toString(),
            'message',
            'Exception: custom bridge failure',
          ),
        ),
      );
    });

    test(
      'preserves full-document HTML parity for table quirks and <command>',
      () async {
        const cases = [
          ('<p><table><tr><td>A</td></tr></table>', 'p table'),
          ('<td>orphan</td>', 'td'),
          ('<command><a href="/x">ok</a>', 'command + a'),
        ];
        final expected = [
          for (final (markup, selector) in cases)
            html_parser.parse(markup).querySelectorAll(selector).length,
        ].join(':');

        final engine = JsScraperEngine(
          withScript(r'''
            globalThis.scraper = {
              async search() {
                const quirks = host.htmlSelect('<p><table><tr><td>A</td></tr></table>', 'p table').length;
                const strayTd = host.htmlSelect('<td>orphan</td>', 'td').length;
                const cmdAdj = host.htmlSelect('<command><a href="/x">ok</a>', 'command + a').length;
                return [{
                  title: `${quirks}:${strayTd}:${cmdAdj}`,
                  url: 'parity-1',
                }];
              },
              async getEpisodes() { return []; },
              async getStreamLink() { return null; },
            };
          '''),
        );

        final results = await engine.search('parity');
        // In quirks-mode full-document parsing (`html_parser.parse`):
        // - `<p><table>` keeps `<table>` inside `<p>` -> 1 match (fragment gives 0)
        // - stray `<td>` outside `<table>` is dropped -> 0 matches
        // - `<command>` is parsed into `<head>` -> 0 matches for `command + a`
        expect(expected, '1:0:0');
        expect(results.single.title, expected);
      },
    );

    test(
      'host.xorBase64Utf8 decodes ASCII, multi-byte UTF-8, and large blobs',
      () async {
        final payload = jsonEncode({
          'title': '葬送のフリーレン — Frieren',
          'tracks': [
            for (var i = 0; i < 80; i++) 'https://cdn.test/sub_$i.vtt',
          ],
        });
        final encoded = _xorEncode(payload, 'otaku-embed-v1');
        // Insert whitespace to verify normalization.
        final spaced =
            '${encoded.substring(0, 20)}\n  ${encoded.substring(20)}';

        final engine = JsScraperEngine(
          withScript('''
            globalThis.scraper = {
              async search() {
                const decoded = host.xorBase64Utf8(${jsonEncode(spaced)}, 'otaku-embed-v1');
                const parsed = JSON.parse(decoded);
                return [{ title: parsed.title, url: 'tracks-' + parsed.tracks.length }];
              },
              async getEpisodes() { return []; },
              async getStreamLink() { return null; },
            };
          '''),
        );

        final results = await engine.search('xor');
        expect(results.single.title, '葬送のフリーレン — Frieren');
        expect(results.single.url, 'tracks-80');
      },
    );

    test(
      'host.htmlExtract extracts nested fields, filters, omits, and sorts numerically',
      () async {
        final engine = JsScraperEngine(
          withScript(r'''
            globalThis.scraper = {
              async search() {
                const html = `
                  <div class="card">
                    <a class="link" href="/show-1" title="Show One" data-jname=" Shou 1 ">Fallback</a>
                    <img data-src="https://img.test/1.jpg" src="https://img.test/old.jpg" />
                    <span class="tick">12</span><span class="tick">24</span>
                  </div>
                  <div class="card">
                    <a class="link" href="/show-2"> Show Two </a>
                    <img src="https://img.test/2.jpg" />
                    <span class="tick">6</span>
                  </div>
                `;
                const rows = host.htmlExtract(html, '.card', {
                  titleAttr: { selector: '.link', attr: 'title' },
                  titleText: { selector: '.link', text: true, trim: true },
                  href: { selector: '.link', attr: 'href' },
                  jname: { selector: '.link', attr: 'data-jname', trim: true },
                  thumb: { selector: 'img', firstAttr: ['data-src', 'src'] },
                  ticks: { selector: '.tick', all: true, text: true, trim: true },
                });
                return rows.map((r) => ({
                  title: r.titleAttr || r.titleText,
                  url: r.href,
                  thumbnail: r.thumb,
                  japaneseTitle: r.jname,
                  episodes: Math.max(...r.ticks.map((t) => parseInt(t, 10))),
                }));
              },
              async getEpisodes(animeId) {
                const html = `
                  <a class="ep" data-number="10" data-id="id-10" href="/watch/frieren-1?ep=10"></a>
                  <a class="ep" data-number="2" data-id="id-2" href="/watch/frieren-1?ep=2"></a>
                  <a class="ep" data-number="2.5" data-id="id-2-5" href="/watch/frieren-1?ep=25"></a>
                  <a class="ep" data-number="99" data-id="wrong" href="/watch/other-1?ep=99"></a>
                  <a class="ep" data-number="" data-id="empty" href="/watch/frieren-1?ep=0"></a>
                `;
                return host.htmlExtract(
                  html,
                  '.ep',
                  {
                    number: { attr: 'data-number', trim: true },
                    url: { attr: 'data-id', trim: true },
                    href: { attr: 'href' },
                  },
                  {
                    requireNonEmpty: ['number', 'url'],
                    filterContains: { field: 'href', value: '/watch/' + animeId + '?' },
                    sortNumeric: 'number',
                    omit: ['href'],
                  },
                );
              },
              async getStreamLink() { return null; },
            };
          '''),
        );

        final results = await engine.search('extract');
        expect(results, hasLength(2));
        expect(results[0].title, 'Show One');
        expect(results[0].thumbnail, 'https://img.test/1.jpg');
        expect(results[0].japaneseTitle, 'Shou 1');
        expect(results[0].episodes, 24);
        expect(results[1].title, 'Show Two');
        expect(results[1].thumbnail, 'https://img.test/2.jpg');
        expect(results[1].japaneseTitle, isNull);
        expect(results[1].episodes, 6);

        final episodes = await engine.getEpisodes('frieren-1');
        expect(episodes.map((e) => (e.number, e.url)).toList(), [
          ('2', 'id-2'),
          ('2.5', 'id-2-5'),
          ('10', 'id-10'),
        ]);
      },
    );
  });

  group('ScraperStore and AnimeProvider', () {
    setUp(() {
      SharedPreferences.setMockInitialValues({});
      ScraperStore.resetForTest();
      AnimeProvider.clearCache();
    });

    tearDown(() {
      ScraperStore.resetForTest();
      AnimeProvider.clearCache();
    });

    test(
      'fetches on first launch and runs scraper versions v1.1 and v1.2',
      () async {
        expect(await ScraperStore.getCached(), isNull);

        var remoteVersion = '1.1';
        ScraperStore.fetchOverride = (uri, {headers}) async {
          if (uri.toString().endsWith('/manifest.json')) {
            return http.Response('''
            {
              "runtimeVersion": 1,
              "version": "$remoteVersion",
              "defaultScraper": "mock",
              "scrapers": [
                {
                  "id": "mock",
                  "name": "Mock",
                  "host": "v$remoteVersion.example",
                  "version": "$remoteVersion",
                  "script": "scrapers/mock.js",
                  "idPattern": "-\\\\d+\$"
                }
              ]
            }
          ''', 200);
          }
          if (uri.toString().endsWith('/scrapers/mock.js')) {
            return http.Response('''
            globalThis.scraper = {
              async search(q) { return [{ title: 'v$remoteVersion ' + q, url: 'show-1' }]; },
              async getEpisodes() { return [{ number: '1', url: 'ep-1' }]; },
              async getStreamLink() { return { url: 'https://cdn.test/v$remoteVersion.m3u8' }; },
            };
          ''', 200);
          }
          return http.Response('not found', 404);
        };

        final first = await ScraperStore.get();
        expect(first.entry.version, ScraperVersion.parse('1.1'));
        expect(first.entry.host, 'v1.1.example');
        expect(
          (await AnimeProvider().search('Frieren')).single.title,
          'v1.1 Frieren',
        );

        remoteVersion = '1.2';
        final refreshed = await ScraperStore.refresh(force: true);
        expect(refreshed.status, ScraperRefreshStatus.updated);
        expect(refreshed.bundle!.entry.version, ScraperVersion.parse('1.2'));
        expect(
          (await AnimeProvider().search('Frieren')).single.title,
          'v1.2 Frieren',
        );
      },
    );

    test('upgrades a cached legacy version with an unchanged script', () async {
      final manifest = jsonDecode(_fixtureManifestJson) as Map<String, dynamic>;
      final entry =
          (manifest['scrapers'] as List).single as Map<String, dynamic>;
      manifest['version'] = 4;
      entry['version'] = 4;

      Future<http.Response> fetch(
        Uri uri, {
        Map<String, String>? headers,
      }) async {
        if (uri.path.endsWith('/manifest.json')) {
          return http.Response(jsonEncode(manifest), 200);
        }
        if (uri.path.endsWith('/scrapers/mock.js')) {
          return http.Response(_fixtureScript, 200);
        }
        return http.Response('not found', 404);
      }

      ScraperStore.fetchOverride = fetch;
      await ScraperStore.get();
      ScraperStore.resetForTest();
      final cached = await ScraperStore.getCached();
      expect(cached?.cacheNamespace, 'mock:4.0:4.0');

      ScraperStore.fetchOverride = fetch;
      manifest['version'] = '4.0';
      entry['version'] = '4.0';
      final equivalent = await ScraperStore.refresh(force: true);
      expect(equivalent.status, ScraperRefreshStatus.upToDate);

      entry['version'] = '4.1';
      final entryUpgrade = await ScraperStore.refresh(force: true);
      expect(entryUpgrade.status, ScraperRefreshStatus.updated);
      expect(entryUpgrade.bundle?.cacheNamespace, 'mock:4.0:4.1');

      manifest['version'] = '4.1';
      final manifestUpgrade = await ScraperStore.refresh(force: true);
      expect(manifestUpgrade.status, ScraperRefreshStatus.updated);
      expect(manifestUpgrade.bundle?.cacheNamespace, 'mock:4.1:4.1');
    });

    test('throws a clear error when offline on first launch', () async {
      ScraperStore.fetchOverride = (uri, {headers}) async =>
          http.Response('offline', 503);

      await expectLater(
        ScraperStore.get(),
        throwsA(
          predicate((e) => e.toString().contains("couldn't download scraper")),
        ),
      );
    });

    test(
      'setRepoUrl validates before persisting and keeps working repo on failure',
      () async {
        const customManifest = '''
      {
        "runtimeVersion": 1,
        "version": "1.0",
        "defaultScraper": "alt",
        "scrapers": [
          {
            "id": "alt",
            "name": "AltSource",
            "host": "alt.example",
            "version": "1.0",
            "script": "alt.js"
          }
        ]
      }
      ''';
        const customScript = '''
        globalThis.scraper = {
          async search(q) { return [{ title: 'Alt ' + q, url: 'alt-id' }]; },
          async getEpisodes() { return [{ number: '1', url: 'e1' }]; },
          async getStreamLink() { return { url: 'https://alt.example/1.m3u8' }; },
        };
      ''';

        ScraperStore.fetchOverride = (uri, {headers}) async =>
            http.Response('not found', 404);

        final failed = await ScraperStore.setRepoUrl('someone/broken-repo');
        expect(failed.status, ScraperRefreshStatus.failed);
        expect(
          await ScraperStore.getRepoUrl(),
          ScraperStore.defaultManifestUrl,
        );

        ScraperStore.fetchOverride = (uri, {headers}) async {
          if (uri.toString() ==
              'https://raw.githubusercontent.com/someone/good-repo/main/manifest.json') {
            return http.Response(customManifest, 200);
          }
          if (uri.toString() ==
              'https://raw.githubusercontent.com/someone/good-repo/main/alt.js') {
            return http.Response(customScript, 200);
          }
          return http.Response('not found', 404);
        };

        final switched = await ScraperStore.setRepoUrl('someone/good-repo');
        expect(switched.status, ScraperRefreshStatus.updated);
        expect(switched.bundle!.entry.id, 'alt');
        expect(
          await ScraperStore.getRepoUrl(),
          'https://raw.githubusercontent.com/someone/good-repo/main/manifest.json',
        );
      },
    );
  });
}
