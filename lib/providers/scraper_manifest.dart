import 'dart:convert';

/// Version of a scraper manifest or entry, with support for legacy integers.
class ScraperVersion implements Comparable<ScraperVersion> {
  // Canonical X.Y (no leading zeros, bounded digits so int.parse cannot
  // overflow and Dart/JS validators stay in lockstep).
  static final _xyPattern = RegExp(r'^(0|[1-9]\d{0,5})\.(0|[1-9]\d{0,5})$');

  final int major;
  final int minor;
  final String label;

  const ScraperVersion._(this.major, this.minor, this.label);

  /// Canonical `major.minor` key for caches and comparisons.
  String get canonical => '$major.$minor';

  /// Parses a canonical `X.Y` string or a legacy positive integer.
  factory ScraperVersion.parse(Object? value) {
    if (value is int && value >= 1) {
      return ScraperVersion._(value, 0, '$value');
    }
    if (value is String) {
      final match = _xyPattern.firstMatch(value);
      if (match != null) {
        final major = int.parse(match.group(1)!);
        final minor = int.parse(match.group(2)!);
        if (major > 0 || minor > 0) {
          return ScraperVersion._(major, minor, '$major.$minor');
        }
      }
    }
    throw FormatException('Invalid scraper version "$value", expected X.Y');
  }

  /// Parses `versionName` (canonical `X.Y`) when present, falling back to
  /// `version` (either `X.Y` or legacy integer). Keeps integer `version`
  /// compatible with older Anigen builds while letting newer builds use `X.Y`.
  static ScraperVersion parseManifestField(Map<String, dynamic> json) {
    final base = ScraperVersion.parse(json['version']);
    final named = json['versionName'];
    if (named == null) return base;
    if (named is! String) {
      throw FormatException(
        'Invalid scraper versionName "$named", expected X.Y',
      );
    }
    return ScraperVersion.parse(named);
  }

  @override
  int compareTo(ScraperVersion other) {
    final majorComparison = major.compareTo(other.major);
    if (majorComparison != 0) return majorComparison;
    return minor.compareTo(other.minor);
  }

  bool operator >(ScraperVersion other) => compareTo(other) > 0;
  bool operator >=(ScraperVersion other) => compareTo(other) >= 0;
  bool operator <(ScraperVersion other) => compareTo(other) < 0;
  bool operator <=(ScraperVersion other) => compareTo(other) <= 0;

  @override
  bool operator ==(Object other) =>
      other is ScraperVersion && major == other.major && minor == other.minor;

  @override
  int get hashCode => Object.hash(major, minor);

  @override
  String toString() => label;
}

/// Metadata for one executable JS scraper declared in a repo's `manifest.json`.
class ScraperEntry {
  final String id;
  final String name;
  final String host;
  final ScraperVersion version;

  /// Relative to the manifest URL (e.g. `scrapers/hianime.js`) or an absolute
  /// HTTP(S) URL.
  final String script;

  /// Optional regex that valid anime ids for this scraper must match.
  final String? idPattern;

  final String? notes;

  const ScraperEntry({
    required this.id,
    required this.name,
    required this.host,
    required this.version,
    required this.script,
    this.idPattern,
    this.notes,
  });

  factory ScraperEntry.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as String).trim();
    final name = (json['name'] as String).trim();
    final host = (json['host'] as String).trim();
    final version = ScraperVersion.parseManifestField(json);
    final script = (json['script'] as String).trim();
    final idPattern = (json['idPattern'] as String?)?.trim();
    final notes = (json['notes'] as String?)?.trim();
    if (id.isEmpty || name.isEmpty || script.isEmpty) {
      throw const FormatException('Scraper entry missing required fields');
    }
    if (idPattern != null && idPattern.isNotEmpty) {
      RegExp(idPattern); // throws FormatException if invalid
    }
    return ScraperEntry(
      id: id,
      name: name,
      host: host,
      version: version,
      script: script,
      idPattern: idPattern == null || idPattern.isEmpty ? null : idPattern,
      notes: notes == null || notes.isEmpty ? null : notes,
    );
  }

  /// Resolves [script] against the manifest's own URL.
  Uri resolveScriptUri(String manifestUrl) =>
      Uri.parse(manifestUrl).resolve(script);

  bool isSupportedId(String animeId) {
    if (animeId.trim().isEmpty) return false;
    final pattern = idPattern;
    if (pattern == null) return true;
    return RegExp(pattern).hasMatch(animeId);
  }
}

/// Top-level `manifest.json` served by a scraper repository.
class ScraperManifest {
  /// Bump when the app introduces breaking changes to the JS host bridge, so
  /// older builds ignore manifests targeting a newer runtime.
  static const int supportedRuntimeVersion = 1;

  final int runtimeVersion;
  final ScraperVersion version;
  final String defaultScraper;
  final List<ScraperEntry> scrapers;

  const ScraperManifest({
    required this.runtimeVersion,
    required this.version,
    required this.defaultScraper,
    required this.scrapers,
  });

  factory ScraperManifest.fromJson(Map<String, dynamic> json) {
    final runtimeVersion = json['runtimeVersion'] as int;
    final version = ScraperVersion.parseManifestField(json);
    final rawScrapers = json['scrapers'] as List;
    final scrapers = [
      for (final item in rawScrapers)
        ScraperEntry.fromJson(item as Map<String, dynamic>),
    ];
    if (scrapers.isEmpty) {
      throw const FormatException('Manifest lists no scrapers');
    }
    final defaultScraper =
        (json['defaultScraper'] as String?)?.trim() ?? scrapers.first.id;
    return ScraperManifest(
      runtimeVersion: runtimeVersion,
      version: version,
      defaultScraper: defaultScraper,
      scrapers: List.unmodifiable(scrapers),
    );
  }

  /// Parses and validates a manifest. Returns null if malformed or targeting an
  /// unsupported runtime version.
  static ScraperManifest? tryParse(String source) {
    try {
      final manifest = ScraperManifest.fromJson(
        jsonDecode(source) as Map<String, dynamic>,
      );
      if (manifest.runtimeVersion != supportedRuntimeVersion) return null;
      return manifest;
    } catch (_) {
      return null;
    }
  }

  ScraperEntry select([String? scraperId]) {
    if (scraperId != null) {
      final match = scrapers.where((s) => s.id == scraperId).firstOrNull;
      if (match != null) return match;
    }
    return scrapers.where((s) => s.id == defaultScraper).firstOrNull ??
        scrapers.first;
  }
}

/// A validated manifest paired with the loaded JavaScript source for its active
/// scraper.
class ScraperBundle {
  final ScraperManifest manifest;
  final ScraperEntry entry;
  final String scriptSource;
  final String manifestUrl;
  final String manifestJson;

  const ScraperBundle({
    required this.manifest,
    required this.entry,
    required this.scriptSource,
    required this.manifestUrl,
    required this.manifestJson,
  });

  /// Cache namespace key so switching scrapers or upgrading versions never
  /// reuses stale cached answers.
  String get cacheNamespace =>
      '${entry.id}:${manifest.version.canonical}:${entry.version.canonical}';

  /// Turns user-friendly repo inputs into a raw `manifest.json` URL.
  ///
  /// Accepts:
  /// - `owner/repo`
  /// - `https://github.com/owner/repo`
  /// - `https://github.com/owner/repo/tree/<branch>`
  /// - `https://github.com/owner/repo/blob/<branch>/manifest.json`
  /// - `https://raw.githubusercontent.com/owner/repo/main`
  /// - Any direct HTTP(S) URL to a `manifest.json` (or directory containing it)
  static String? normalizeManifestUrl(String rawInput) {
    var input = rawInput.trim();
    if (input.isEmpty) return null;

    // Shorthand: `owner/repo` or `owner/repo@branch`
    final shorthand = RegExp(
      r'^([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?(?:@([^\s/]+))?$',
    ).firstMatch(input);
    if (shorthand != null) {
      final owner = shorthand.group(1)!;
      final repo = shorthand.group(2)!;
      final branch = shorthand.group(3) ?? 'main';
      return 'https://raw.githubusercontent.com/$owner/$repo/$branch/manifest.json';
    }

    if (!input.startsWith('http://') && !input.startsWith('https://')) {
      input = 'https://$input';
    }

    final uri = Uri.tryParse(input);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      return null;
    }

    // GitHub web URLs -> raw.githubusercontent.com
    if (uri.host == 'github.com' || uri.host == 'www.github.com') {
      final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segs.length >= 2) {
        final owner = segs[0];
        final repo = segs[1].replaceFirst(RegExp(r'\.git$'), '');
        if (segs.length == 2) {
          return 'https://raw.githubusercontent.com/$owner/$repo/main/manifest.json';
        }
        if ((segs[2] == 'tree' || segs[2] == 'blob') && segs.length >= 4) {
          final branch = segs[3];
          final rest = segs.sublist(4);
          if (rest.isEmpty) {
            return 'https://raw.githubusercontent.com/$owner/$repo/$branch/manifest.json';
          }
          final tail = rest.join('/');
          final path = tail.endsWith('.json') ? tail : '$tail/manifest.json';
          return 'https://raw.githubusercontent.com/$owner/$repo/$branch/$path';
        }
      }
    }

    if (uri.path.endsWith('.json')) {
      return uri.toString();
    }

    final clean = uri.toString().replaceFirst(RegExp(r'/+$'), '');
    return '$clean/manifest.json';
  }

  /// Short label for Settings, e.g. `ruck-syu/anigen-scrapers` for GitHub raw
  /// URLs or the host + path for custom URLs.
  static String displayRepoLabel(String manifestUrl) {
    final uri = Uri.tryParse(manifestUrl);
    if (uri == null) return manifestUrl;
    if (uri.host == 'raw.githubusercontent.com' &&
        uri.pathSegments.length >= 2) {
      return '${uri.pathSegments[0]}/${uri.pathSegments[1]}';
    }
    return '${uri.host}${uri.path == '/manifest.json' ? '' : uri.path}';
  }
}
