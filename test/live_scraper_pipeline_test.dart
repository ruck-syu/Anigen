// Checks cold first-launch scraper download and live scraping against the
// remote GitHub scraper repository and upstream site.
//
// Run with: fvm flutter test test/live_scraper_pipeline_test.dart
//
// Needs a network connection; not part of the offline CI check.
@Tags(['live'])
library;

import 'package:anigen/providers/anime_provider.dart';
import 'package:anigen/providers/scraper_manifest.dart';
import 'package:anigen/providers/scraper_store.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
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
    'downloads scraper from GitHub on first launch and scrapes live',
    () async {
      expect(await ScraperStore.getCached(), isNull);

      // 1. Cold first launch fetches and caches from ruck-syu/anigen-scrapers
      final bundle = await ScraperStore.get();
      expect(bundle.entry.id, 'hianime');
      expect(bundle.entry.host, 'hianime.fm');
      expect(
        bundle.entry.version >= ScraperVersion.parse('3.0'),
        isTrue,
        reason: 'got version ${bundle.entry.version}',
      );

      // 2. Subsequent refresh reports up to date
      final secondRefresh = await ScraperStore.refresh(force: true);
      expect(secondRefresh.status, ScraperRefreshStatus.upToDate);

      // 3. Execute live search -> episodes -> stream link via the fetched JS
      final provider = AnimeProvider();
      final results = await provider.search('Naruto');
      expect(results, isNotEmpty, reason: 'live search returned no results');

      final show = results.first;
      final episodes = await provider.getEpisodes(show.url);
      expect(
        episodes,
        isNotEmpty,
        reason: 'live getEpisodes returned empty for ${show.url}',
      );

      final stream = await provider.getStreamLink(
        show.url,
        episodes.first.number,
        episodeId: episodes.first.url,
      );
      expect(stream, isNotNull, reason: 'live getStreamLink returned null');
      expect(stream!['url'], contains('.m3u8'));
      expect(stream['referer'], isNotEmpty);
      expect(stream['userAgent'], isNotEmpty);
    },
  );
}
