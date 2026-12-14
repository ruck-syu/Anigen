import '../models/anime.dart';
import 'js_scraper_engine.dart';
import 'memo_cache.dart';
import 'scraper_store.dart';

class AnimeProvider {
  /// Search results and episode lists, shared by every instance. Keys carry
  /// the active scraper id and version, so an updated scraper never reuses a
  /// broken answer. Stream links are never cached: they expire, and a retry
  /// must get a fresh one.
  static final cache = MemoCache(maxEntries: 200);

  static const searchTtl = Duration(hours: 1);

  static Duration episodesTtlFor(String? status) => status == 'FINISHED'
      ? const Duration(days: 7)
      : const Duration(minutes: 30);

  static bool _hookRegistered = false;

  static void _ensureCacheHook() {
    if (_hookRegistered) return;
    _hookRegistered = true;
    ScraperStore.onBundleChanged = clearCache;
  }

  static void clearCache() => cache.clear();

  /// Runs [action] with the active JS scraper bundle. If it fails, pulls the
  /// latest scraper from the configured repo and, if that changed anything,
  /// tries once more.
  Future<T> _withScraper<T>(
    Future<T> Function(JsScraperEngine scraper) action, {
    bool Function(T result)? isFailure,
  }) async {
    _ensureCacheHook();
    late T result;
    Object? error;
    try {
      result = await action(JsScraperEngine(await ScraperStore.get()));
      if (isFailure == null || !isFailure(result)) return result;
    } catch (e) {
      error = e;
    }

    final refresh = await ScraperStore.refresh();
    if (refresh.updated) {
      return action(JsScraperEngine(await ScraperStore.get()));
    }
    if (error != null) throw error;
    return result;
  }

  Future<List<Anime>> search(String query) {
    return _withScraper(
      (scraper) => cache.run(
        'search|${scraper.bundle.cacheNamespace}|${query.trim()}',
        searchTtl,
        () => scraper.search(query),
        // Nothing found may be a site hiccup; ask again next time
        shouldCache: (results) => results.isNotEmpty,
      ),
    );
  }

  Future<List<Episode>> getEpisodes(String animeId, {String? status}) {
    final ttl = episodesTtlFor(status);
    return _withScraper((scraper) {
      if (!scraper.isSupportedId(animeId)) {
        throw Exception(
          'This entry is from an older version or another scraper, search for it again',
        );
      }
      return cache.run(
        'episodes|${scraper.bundle.cacheNamespace}|${ttl.inMinutes}|$animeId',
        ttl,
        () => scraper.getEpisodes(animeId),
        shouldCache: (episodes) => episodes.isNotEmpty,
      );
    }, isFailure: (episodes) => episodes.isEmpty);
  }

  Future<Map<String, String>?> getStreamLink(
    String animeId,
    String episodeNumber, {
    String? episodeId,
    String? audio,
  }) {
    return _withScraper(
      (scraper) => scraper.getStreamLink(
        animeId,
        episodeNumber,
        episodeId: episodeId,
        audio: audio,
      ),
      isFailure: (result) => result == null,
    );
  }
}
