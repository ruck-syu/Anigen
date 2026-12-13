import 'dart:async';
import 'dart:io' show HttpDate;

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'disk_cache.dart';

/// What a response's headers allow a cache on this device to do with it.
@immutable
class CachePolicy {
  const CachePolicy({required this.storable, required this.freshFor});

  /// False for `no-store`, `private`, `Vary: *` or a response that sets a
  /// cookie: those are never written to disk.
  final bool storable;

  /// How long it may be reused without asking the server, already reduced
  /// by its `Age`. Zero for `no-cache` or when the server says nothing.
  final Duration freshFor;

  /// Reads `Cache-Control`, `Age`, `Expires` and `Date`. Header names are
  /// lower case, as package:http gives them.
  static CachePolicy fromHeaders(Map<String, String> headers) {
    final directives = {
      for (final part in (headers['cache-control'] ?? '').split(','))
        if (part.trim().isNotEmpty) part.trim().toLowerCase(),
    };
    final storable =
        !directives.contains('no-store') &&
        !directives.any((d) => d == 'private' || d.startsWith('private=')) &&
        headers['set-cookie'] == null &&
        headers['vary']?.trim() != '*';
    if (!storable) {
      return const CachePolicy(storable: false, freshFor: Duration.zero);
    }
    if (directives.contains('no-cache')) {
      return const CachePolicy(storable: true, freshFor: Duration.zero);
    }

    Duration? lifetime;
    for (final d in directives) {
      if (d.startsWith('max-age=')) {
        final seconds = int.tryParse(d.substring(8).replaceAll('"', ''));
        if (seconds != null) lifetime = Duration(seconds: seconds);
      }
    }
    if (lifetime == null) {
      final expires = _parseDate(headers['expires']);
      final date = _parseDate(headers['date']);
      if (expires != null && date != null) lifetime = expires.difference(date);
    }
    if (lifetime == null || lifetime.isNegative) {
      return const CachePolicy(storable: true, freshFor: Duration.zero);
    }
    final age = Duration(seconds: int.tryParse(headers['age'] ?? '') ?? 0);
    final remaining = lifetime - age;
    return CachePolicy(
      storable: true,
      freshFor: remaining.isNegative ? Duration.zero : remaining,
    );
  }

  static DateTime? _parseDate(String? value) {
    if (value == null) return null;
    try {
      return HttpDate.parse(value);
    } catch (_) {
      return null;
    }
  }
}

/// A response the server answered with something other than success. Never
/// cached.
class HttpStatusException implements Exception {
  HttpStatusException(this.statusCode, this.url);

  final int statusCode;
  final Uri url;

  @override
  String toString() => 'HTTP $statusCode from ${url.host}';
}

/// GETs public resources through a [DiskCache], following HTTP caching
/// rules.
///
/// A fresh copy is used as is. A stale one is revalidated with its ETag or
/// Last-Modified, which costs no body when nothing changed, and is shown
/// instead if the network is unreachable. Freshness is the server's
/// `max-age`, capped at [maxFresh]; responses the server marks private or
/// no-store are passed through without being stored. Requests that carry
/// credentials skip the cache entirely, and identical requests in flight
/// share one download.
class HttpCache {
  HttpCache(
    this.disk, {
    required this.maxFresh,
    required this.keepFor,
    http.Client? client,
    DateTime Function()? clock,
    this.timeout = const Duration(seconds: 20),
  }) : _client = client ?? http.Client(),
       _clock = clock ?? DateTime.now;

  final DiskCache disk;

  /// The longest a response is trusted without asking, whatever the server
  /// allows.
  final Duration maxFresh;

  /// How long a stored response is kept for revalidation and offline use.
  final Duration keepFor;

  final Duration timeout;
  final http.Client _client;
  final DateTime Function() _clock;
  final _inFlight = <String, Future<Uint8List>>{};

  /// The body at [url]. [refresh] asks the server even if the stored copy
  /// is still fresh.
  Future<Uint8List> get(
    Uri url, {
    Map<String, String> headers = const {},
    bool refresh = false,
  }) {
    final names = headers.keys.map((k) => k.toLowerCase());
    if (names.contains('authorization') || names.contains('cookie')) {
      return _fetch(url, headers, null, null);
    }
    final key = url.toString();
    final running = _inFlight[key];
    if (running != null) return running;
    final future = _get(url, headers, refresh);
    _inFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[key], future)) _inFlight.remove(key);
    });
  }

  Future<Uint8List> _get(
    Uri url,
    Map<String, String> headers,
    bool refresh,
  ) async {
    final key = url.toString();
    final generation = disk.generation;
    final stored = await disk.read(key);
    if (!refresh && stored != null && stored.isFresh(_clock())) {
      return stored.bytes;
    }
    return _fetch(url, headers, stored, generation);
  }

  Future<Uint8List> _fetch(
    Uri url,
    Map<String, String> headers,
    DiskEntry? stored,
    int? generation,
  ) async {
    final http.Response response;
    try {
      response = await _client
          .get(
            url,
            headers: {
              ...headers,
              if (stored?.etag != null) 'If-None-Match': stored!.etag!,
              if (stored?.lastModified != null)
                'If-Modified-Since': stored!.lastModified!,
            },
          )
          .timeout(timeout);
    } catch (e) {
      // Offline or timed out: a kept copy beats nothing
      if (stored != null) return stored.bytes;
      rethrow;
    }

    if (response.statusCode == 304 && stored != null) {
      if (generation != null) {
        await _store(url, stored.bytes, response.headers, generation, stored);
      }
      return stored.bytes;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw HttpStatusException(response.statusCode, url);
    }
    final body = response.bodyBytes;
    if (generation != null) {
      await _store(url, body, response.headers, generation, null);
    }
    return body;
  }

  Future<void> _store(
    Uri url,
    Uint8List body,
    Map<String, String> headers,
    int generation,
    DiskEntry? revalidated,
  ) async {
    final policy = CachePolicy.fromHeaders(headers);
    if (!policy.storable) {
      // The server no longer allows a stored copy
      if (revalidated != null) await disk.remove(url.toString());
      return;
    }
    final now = _clock();
    final fresh = policy.freshFor > maxFresh ? maxFresh : policy.freshFor;
    final keep = keepFor > fresh ? keepFor : fresh;
    await disk.write(
      url.toString(),
      body,
      freshUntil: now.add(fresh),
      keepUntil: now.add(keep),
      etag: headers['etag'] ?? revalidated?.etag,
      lastModified: headers['last-modified'] ?? revalidated?.lastModified,
      generation: generation,
    );
  }

  Future<void> clear() => disk.clear();

  Future<int> sizeBytes() => disk.sizeBytes();
}
