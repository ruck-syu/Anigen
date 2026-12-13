import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'js_scraper_engine.dart';
import 'scraper_manifest.dart';

enum ScraperRefreshStatus { updated, upToDate, failed }

class ScraperRefreshResult {
  final ScraperRefreshStatus status;
  final ScraperBundle? bundle;
  final String? error;

  const ScraperRefreshResult({required this.status, this.bundle, this.error});

  bool get updated => status == ScraperRefreshStatus.updated;
}

typedef ScraperFetchFn =
    Future<http.Response> Function(Uri uri, {Map<String, String>? headers});

/// Manages the active JS scraper bundle fetched from the configured scraper
/// repository and cached locally in [SharedPreferences]. No site-specific
/// scraper code is bundled in the app binary.
class ScraperStore {
  static const String defaultManifestUrl =
      'https://raw.githubusercontent.com/ruck-syu/anigen-scrapers/main/manifest.json';

  static const String _repoUrlKey = 'scraper_repo_url';
  static const String _selectedScraperKey = 'scraper_selected_id';
  static const String _cachedManifestKey = 'scraper_cached_manifest';
  static const String _cachedScriptKey = 'scraper_cached_script';
  static const String _cachedSourceUrlKey = 'scraper_cached_source_url';
  static const String _cachedScraperIdKey = 'scraper_cached_scraper_id';

  static ScraperBundle? _current;
  static String? _repoUrl;
  static Future<ScraperRefreshResult>? _refreshing;
  static DateTime? _lastChecked;

  /// Callback invoked whenever the active scraper changes so callers (such as
  /// [AnimeProvider]) can clear cached responses.
  static VoidCallback? onBundleChanged;

  /// Every failed scrape asks for a newer scraper. Without a pause, being
  /// offline or blocked would fetch it again on each attempt.
  static const refreshCooldown = Duration(minutes: 5);

  /// Override in unit tests to stub network fetches.
  @visibleForTesting
  static ScraperFetchFn? fetchOverride;

  @visibleForTesting
  static void resetForTest() {
    _current = null;
    _repoUrl = null;
    _refreshing = null;
    _lastChecked = null;
    fetchOverride = null;
    onBundleChanged = null;
  }

  static Future<http.Response> _httpGet(
    Uri uri, {
    Map<String, String>? headers,
    bool bypassCdnCache = false,
  }) async {
    if (fetchOverride != null) return fetchOverride!(uri, headers: headers);
    if (bypassCdnCache) {
      final apiUri = _githubContentsApiUri(uri);
      if (apiUri != null) {
        try {
          final apiRes = await http
              .get(
                apiUri,
                headers: {
                  ...?headers,
                  'Accept': 'application/vnd.github.raw+json',
                },
              )
              .timeout(const Duration(seconds: 12));
          if (apiRes.statusCode == 200) return apiRes;
        } catch (_) {
          // Fall back to raw.githubusercontent.com (e.g. if rate-limited)
        }
      }
    }
    return http.get(uri, headers: headers).timeout(const Duration(seconds: 12));
  }

  /// Maps `raw.githubusercontent.com/<owner>/<repo>/<ref>/<path>` to the
  /// GitHub Contents API so manual refreshes see pushes immediately instead of
  /// waiting up to 5 minutes for Fastly's `max-age=300` cache to expire.
  static Uri? _githubContentsApiUri(Uri uri) {
    if (uri.host != 'raw.githubusercontent.com') return null;
    final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
    if (segs.length < 4) return null;
    final owner = segs[0];
    final repo = segs[1];
    final ref = segs[2];
    final path = segs.sublist(3).join('/');
    return Uri.https(
      'api.github.com',
      '/repos/$owner/$repo/contents/$path',
      {'ref': ref},
    );
  }

  /// The configured manifest URL (defaults to [defaultManifestUrl]).
  static Future<String> getRepoUrl() async {
    if (_repoUrl != null) return _repoUrl!;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_repoUrlKey)?.trim();
      _repoUrl = (saved != null && saved.isNotEmpty)
          ? saved
          : defaultManifestUrl;
    } catch (_) {
      _repoUrl = defaultManifestUrl;
    }
    return _repoUrl!;
  }

  static Future<bool> isUsingDefaultRepo() async =>
      await getRepoUrl() == defaultManifestUrl;

  /// Returns the cached [ScraperBundle] for the configured repo without
  /// touching the network, or null if none has been downloaded yet.
  static Future<ScraperBundle?> getCached() async {
    if (_current != null) return _current;

    final repoUrl = await getRepoUrl();
    try {
      final prefs = await SharedPreferences.getInstance();
      final manifestJson = prefs.getString(_cachedManifestKey);
      final scriptSource = prefs.getString(_cachedScriptKey);
      final sourceUrl = prefs.getString(_cachedSourceUrlKey);
      final cachedId =
          prefs.getString(_cachedScraperIdKey) ??
          prefs.getString(_selectedScraperKey);

      if (manifestJson != null &&
          scriptSource != null &&
          sourceUrl == repoUrl) {
        final manifest = ScraperManifest.tryParse(manifestJson);
        if (manifest != null) {
          final entry = manifest.select(cachedId);
          JsScraperEngine.validateScript(scriptSource);
          _current = ScraperBundle(
            manifest: manifest,
            entry: entry,
            scriptSource: scriptSource,
            manifestUrl: sourceUrl!,
            manifestJson: manifestJson,
          );
          return _current;
        }
      }
    } catch (_) {
      // Ignore corrupt cache; caller can download a fresh copy.
    }
    return null;
  }

  /// Returns the active [ScraperBundle]. If none is cached yet (first launch),
  /// downloads and caches it from the configured scraper repository.
  static Future<ScraperBundle> get() async {
    final cached = await getCached();
    if (cached != null) return cached;

    final result = await refresh(force: true);
    if (result.bundle != null) return result.bundle!;
    throw Exception(
      'couldn\'t download scraper: ${result.error ?? 'check your internet connection'}',
    );
  }

  /// Downloads the latest manifest and scraper script from the configured repo.
  /// Concurrent callers share one request, and checks within [refreshCooldown]
  /// are skipped unless [force] is true (or no scraper is cached yet).
  static Future<ScraperRefreshResult> refresh({bool force = false}) {
    final running = _refreshing;
    if (running != null) return running;
    final last = _lastChecked;
    if (!force &&
        _current != null &&
        last != null &&
        DateTime.now().difference(last) < refreshCooldown) {
      return Future.value(
        ScraperRefreshResult(
          status: ScraperRefreshStatus.upToDate,
          bundle: _current,
        ),
      );
    }
    return _refreshing = _refresh(force: force).whenComplete(() {
      _lastChecked = DateTime.now();
      _refreshing = null;
    });
  }

  static Future<ScraperRefreshResult> _refresh({required bool force}) async {
    final current = await getCached();
    final repoUrl = await getRepoUrl();
    String? selectedId;
    try {
      final prefs = await SharedPreferences.getInstance();
      selectedId = prefs.getString(_selectedScraperKey);
    } catch (_) {}

    return _fetchAndApply(
      manifestUrl: repoUrl,
      current: current,
      selectedScraperId: selectedId,
      forceScriptCheck: force,
      persistRepoUrl: false,
    );
  }

  /// Switches the scraper repository URL (or resets to [defaultManifestUrl]
  /// when [rawInput] is null/empty). Validates and fetches from the new repo
  /// before persisting it so a bad URL never breaks a working setup.
  static Future<ScraperRefreshResult> setRepoUrl(String? rawInput) async {
    final trimmed = rawInput?.trim() ?? '';
    final resetting = trimmed.isEmpty;
    final normalized = resetting
        ? defaultManifestUrl
        : ScraperBundle.normalizeManifestUrl(trimmed);
    if (normalized == null) {
      return const ScraperRefreshResult(
        status: ScraperRefreshStatus.failed,
        error: 'enter a valid github repo or manifest url',
      );
    }

    final current = await getCached();
    final result = await _fetchAndApply(
      manifestUrl: normalized,
      current: current,
      selectedScraperId: null,
      forceScriptCheck: true,
      persistRepoUrl: true,
      clearSelectedScraper: true,
    );

    if (result.status != ScraperRefreshStatus.failed) {
      _lastChecked = DateTime.now();
      return result;
    }

    // Resetting to default clears any broken custom repo URL even when offline.
    if (resetting) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_repoUrlKey);
      await prefs.remove(_selectedScraperKey);
      await prefs.remove(_cachedManifestKey);
      await prefs.remove(_cachedScriptKey);
      await prefs.remove(_cachedSourceUrlKey);
      await prefs.remove(_cachedScraperIdKey);
      _repoUrl = defaultManifestUrl;
      _current = null;
      _lastChecked = null;
      onBundleChanged?.call();
    }

    return result;
  }

  /// Switches to another scraper listed in the current repo's manifest.
  static Future<ScraperRefreshResult> selectScraper(String scraperId) async {
    final current = await getCached();
    final repoUrl = await getRepoUrl();
    final result = await _fetchAndApply(
      manifestUrl: repoUrl,
      current: current,
      selectedScraperId: scraperId,
      forceScriptCheck: true,
      persistRepoUrl: false,
      persistSelectedScraper: scraperId,
    );
    if (result.status != ScraperRefreshStatus.failed) {
      _lastChecked = DateTime.now();
    }
    return result;
  }

  static Future<ScraperRefreshResult> _fetchAndApply({
    required String manifestUrl,
    required ScraperBundle? current,
    required String? selectedScraperId,
    required bool forceScriptCheck,
    required bool persistRepoUrl,
    bool clearSelectedScraper = false,
    String? persistSelectedScraper,
  }) async {
    try {
      final manifestResponse = await _httpGet(
        Uri.parse(manifestUrl),
        headers: const {'Cache-Control': 'no-cache'},
        bypassCdnCache: forceScriptCheck,
      );
      if (manifestResponse.statusCode != 200) {
        return ScraperRefreshResult(
          status: ScraperRefreshStatus.failed,
          error: 'manifest returned HTTP ${manifestResponse.statusCode}',
        );
      }

      final manifestJson = manifestResponse.body;
      final remoteManifest = ScraperManifest.tryParse(manifestJson);
      if (remoteManifest == null) {
        return const ScraperRefreshResult(
          status: ScraperRefreshStatus.failed,
          error: 'invalid or incompatible manifest.json',
        );
      }

      final entry = remoteManifest.select(selectedScraperId);
      final switchingRepo =
          current == null || current.manifestUrl != manifestUrl;
      final switchingScraper =
          current == null || current.entry.id != entry.id;
      final newerVersion =
          current == null ||
          remoteManifest.version > current.manifest.version ||
          entry.version > current.entry.version;

      if (!forceScriptCheck &&
          !switchingRepo &&
          !switchingScraper &&
          !newerVersion) {
        return ScraperRefreshResult(
          status: ScraperRefreshStatus.upToDate,
          bundle: current,
        );
      }

      final scriptUri = entry.resolveScriptUri(manifestUrl);
      final scriptResponse = await _httpGet(
        scriptUri,
        headers: const {'Cache-Control': 'no-cache'},
        bypassCdnCache: forceScriptCheck,
      );
      if (scriptResponse.statusCode != 200) {
        return ScraperRefreshResult(
          status: ScraperRefreshStatus.failed,
          error: 'scraper script returned HTTP ${scriptResponse.statusCode}',
        );
      }

      final scriptSource = scriptResponse.body;
      JsScraperEngine.validateScript(scriptSource);

      final scriptChanged =
          current == null || scriptSource != current.scriptSource;
      if (!switchingRepo &&
          !switchingScraper &&
          !newerVersion &&
          !scriptChanged) {
        return ScraperRefreshResult(
          status: ScraperRefreshStatus.upToDate,
          bundle: current,
        );
      }

      final bundle = ScraperBundle(
        manifest: remoteManifest,
        entry: entry,
        scriptSource: scriptSource,
        manifestUrl: manifestUrl,
        manifestJson: manifestJson,
      );

      final prefs = await SharedPreferences.getInstance();
      if (persistRepoUrl) {
        if (manifestUrl == defaultManifestUrl) {
          await prefs.remove(_repoUrlKey);
        } else {
          await prefs.setString(_repoUrlKey, manifestUrl);
        }
        _repoUrl = manifestUrl;
      }
      if (clearSelectedScraper) {
        await prefs.remove(_selectedScraperKey);
      } else if (persistSelectedScraper != null) {
        await prefs.setString(_selectedScraperKey, persistSelectedScraper);
      }
      await prefs.setString(_cachedManifestKey, manifestJson);
      await prefs.setString(_cachedScriptKey, scriptSource);
      await prefs.setString(_cachedSourceUrlKey, manifestUrl);
      await prefs.setString(_cachedScraperIdKey, entry.id);

      _current = bundle;
      onBundleChanged?.call();
      return ScraperRefreshResult(
        status: ScraperRefreshStatus.updated,
        bundle: bundle,
      );
    } catch (e) {
      return ScraperRefreshResult(
        status: ScraperRefreshStatus.failed,
        error: e
            .toString()
            .replaceFirst('Exception: ', '')
            .replaceFirst('FormatException: ', ''),
      );
    }
  }
}
