import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'memo_cache.dart';

/// Thin GraphQL client for AniList.
///
/// AniList limits by request count rather than by time (90 a minute, 30 while
/// the API is degraded), so the provider asks for everything a screen needs in
/// one query instead of one request per row. A 429 is waited out rather than
/// thrown, since losing one row is much worse than waiting a few seconds.
class AniListClient {
  AniListClient._()
    : _http = http.Client(),
      cache = MemoCache(maxEntries: 1000);

  /// A client of its own, for tests.
  @visibleForTesting
  AniListClient.forTesting(this._http, {DateTime Function()? clock})
    : cache = MemoCache(maxEntries: 1000, clock: clock);

  static final AniListClient instance = AniListClient._();

  static const _endpoint = 'https://graphql.anilist.co';

  /// How long a response stays usable when the caller doesn't say.
  ///
  /// Kept in memory only, never on disk: AniList answers `no-cache,
  /// private`, and its terms forbid using the API as a data store or
  /// hoarding its data. Reusing an answer within a session just saves
  /// requests against the rate limit.
  static const defaultTtl = Duration(seconds: 90);

  /// Set once the user signs in. Empty for the public catalogue.
  String? accessToken;

  final http.Client _http;

  /// Responses, and anything the provider derives from them. Everything in
  /// here is catalogue data: requests about your own list are never cached.
  final MemoCache cache;

  /// Sends [document]. Cacheable requests are kept for [ttl], and identical
  /// ones already in flight are shared. [refresh] skips the cached copy, for
  /// pull to refresh. Within [stale] after expiry the old answer comes back
  /// at once and [onRefresh] gets the new one when it arrives.
  Future<Map<String, dynamic>> request(
    String document, {
    Map<String, dynamic>? variables,
    bool cacheable = true,
    Duration ttl = defaultTtl,
    bool refresh = false,
    Duration stale = Duration.zero,
    void Function(Map<String, dynamic> data)? onRefresh,
  }) {
    if (!cacheable) return _send(document, variables);
    // The account is part of the key, so nothing crosses between accounts
    final key = 'q|$_account|$document|${jsonEncode(variables ?? const {})}';
    return cache.run(
      key,
      ttl,
      () => _send(document, variables),
      refresh: refresh,
      stale: stale,
      onRefresh: onRefresh,
    );
  }

  String? _accountToken;
  String _accountHash = 'public';

  /// A digest of the token rather than the token itself, so no key holds a
  /// credential.
  String get _account {
    final token = accessToken;
    if (token != _accountToken) {
      _accountToken = token;
      _accountHash = token == null
          ? 'public'
          : sha256.convert(utf8.encode(token)).toString();
    }
    return _accountHash;
  }

  /// Drops everything cached, used when the signed in account changes.
  void clearCache() => cache.clear();

  Future<Map<String, dynamic>> _send(
    String document,
    Map<String, dynamic>? variables,
  ) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final http.Response response;
      try {
        response = await _http
            .post(
              Uri.parse(_endpoint),
              headers: {
                'Content-Type': 'application/json',
                'Accept': 'application/json',
                if (accessToken != null) 'Authorization': 'Bearer $accessToken',
              },
              body: jsonEncode({
                'query': document,
                if (variables != null) 'variables': variables,
              }),
            )
            .timeout(const Duration(seconds: 20));
      } on TimeoutException {
        throw Exception('anilist timed out');
      } catch (e) {
        throw Exception('could not reach anilist');
      }

      if (response.statusCode == 429) {
        await Future.delayed(_retryAfter(response));
        continue;
      }

      Map<String, dynamic> body;
      try {
        body = jsonDecode(response.body) as Map<String, dynamic>;
      } catch (e) {
        throw Exception('anilist returned ${response.statusCode}');
      }

      final errors = body['errors'];
      if (errors is List && errors.isNotEmpty) {
        final first = errors.first as Map<String, dynamic>;
        throw Exception(first['message'] ?? 'anilist request failed');
      }
      if (response.statusCode >= 400) {
        throw Exception('anilist returned ${response.statusCode}');
      }

      final data = body['data'];
      if (data is! Map<String, dynamic>) {
        throw Exception('anilist returned no data');
      }
      return data;
    }
    throw Exception('anilist is rate limiting us, try again shortly');
  }

  /// How long to wait before trying again after a 429.
  Duration _retryAfter(http.Response response) {
    final retryAfter = int.tryParse(response.headers['retry-after'] ?? '');
    if (retryAfter != null) return Duration(seconds: retryAfter.clamp(1, 60));

    final reset = int.tryParse(response.headers['x-ratelimit-reset'] ?? '');
    if (reset != null) {
      final seconds = reset - DateTime.now().millisecondsSinceEpoch ~/ 1000;
      return Duration(seconds: seconds.clamp(1, 60));
    }
    return const Duration(seconds: 30);
  }
}
