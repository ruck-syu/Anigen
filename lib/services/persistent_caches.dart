import 'disk_cache.dart';
import 'http_cache.dart';

/// The caches kept on disk across launches, and what is allowed in them.
///
/// Only public responses whose servers allow storing them qualify:
///
/// * Posters and banners. AniList's image CDN answers
///   `public, max-age=2678400`.
/// * Intro and outro times. aniskip answers `max-age=300` with an ETag, so
///   a stored copy is revalidated (a bodiless 304) once it is five minutes
///   old, and shown as is while offline.
///
/// AniList API responses stay in memory: they come back `no-cache, private`
/// and AniList's terms rule out using the API as a data store. hianime's
/// episode and search pages are also `private`, and stream links are signed
/// and expire, so none of those are written here.
class PersistentCaches {
  PersistentCaches._();

  static final artwork = HttpCache(
    DiskCache(
      directory: DiskCache.appCache('artwork'),
      maxBytes: 200 * 1024 * 1024,
    ),
    maxFresh: const Duration(days: 30),
    keepFor: const Duration(days: 60),
  );

  static final skipTimes = HttpCache(
    DiskCache(
      directory: DiskCache.appCache('skip_times'),
      maxBytes: 5 * 1024 * 1024,
    ),
    maxFresh: const Duration(days: 30),
    keepFor: const Duration(days: 30),
    timeout: const Duration(seconds: 10),
  );

  static Future<int> sizeBytes() async =>
      await artwork.sizeBytes() + await skipTimes.sizeBytes();

  static Future<void> clear() async {
    await Future.wait([artwork.clear(), skipTimes.clear()]);
  }
}
