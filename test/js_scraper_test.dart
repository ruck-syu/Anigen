import 'dart:convert';

import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/providers/js_scraper_engine.dart';
import 'package:anigen/providers/scraper_manifest.dart';
import 'package:anigen/providers/scraper_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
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
    test(
      'parses and compares X.Y versions numerically and accepts legacy ints',
      () {
        final v31 = ScraperVersion.parse('3.1');
        final v310 = ScraperVersion.parse('3.10');
        final v40 = ScraperVersion.parse('4.0');
        final legacy3 = ScraperVersion.parse(3);

        expect(v31.toString(), '3.1');
        expect(v310 > v31, isTrue);
        expect(v40 > v310, isTrue);
        expect(v31 > legacy3, isTrue);
        expect(legacy3.toString(), '3');
        expect(() => ScraperVersion.parse('1.2.3'), throwsFormatException);
        expect(() => ScraperVersion.parse('abc'), throwsFormatException);
        expect(() => ScraperVersion.parse(0), throwsFormatException);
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

    setUp(() {
      final manifest = ScraperManifest.tryParse(_fixtureManifestJson)!;
      bundle = ScraperBundle(
        manifest: manifest,
        entry: manifest.select(),
        scriptSource: _fixtureScript,
        manifestUrl: ScraperStore.defaultManifestUrl,
        manifestJson: _fixtureManifestJson,
      );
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
      'fetches on first launch, caches locally, and upgrades to v1.2',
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

        // Cold first launch downloads v1.1 automatically
        final first = await ScraperStore.get();
        expect(first.entry.version, ScraperVersion.parse('1.1'));
        expect(first.entry.host, 'v1.1.example');
        expect(
          (await AnimeProvider().search('Frieren')).single.title,
          'v1.1 Frieren',
        );

        // Remote ships v1.2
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
