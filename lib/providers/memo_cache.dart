import 'dart:async';

/// A small in-memory cache for network results.
///
/// Entries expire after their own time to live, the least recently used one
/// goes first once [maxEntries] is reached, and callers asking for a key that
/// is already being loaded share that load instead of starting another.
/// Failures are never stored, so a retry always goes back to the network.
///
/// An entry may also have a stale window after it expires: within it, [run]
/// answers with the old value at once and refreshes it in the background,
/// reporting the new value through `onRefresh`.
class MemoCache {
  MemoCache({this.maxEntries = 500, DateTime Function()? clock})
    : _clock = clock ?? DateTime.now;

  final int maxEntries;
  final DateTime Function() _clock;

  /// Map literals keep insertion order, which is the recency order here.
  final _entries = <String, _Entry>{};
  final _inFlight = <String, Future<Object?>>{};

  /// Bumped by [clear], so loads started before it don't write back after.
  int _generation = 0;

  int get length => _entries.length;

  /// The entry under [key] while it is fresh or stale, moved to the most
  /// recently used end. Entries past their stale window are dropped.
  _Entry? _use(String key) {
    final entry = _entries.remove(key);
    if (entry == null) return null;
    if (!_clock().isBefore(entry.staleUntil)) return null;
    _entries[key] = entry;
    return entry;
  }

  /// The value stored under [key], if it is still fresh.
  T? get<T>(String key) {
    final entry = _use(key);
    if (entry == null || !_clock().isBefore(entry.expires)) return null;
    final value = entry.value;
    return value is T ? value as T : null;
  }

  /// Stores [value] for [ttl], then for [stale] more as a stale copy.
  void put(
    String key,
    Object value,
    Duration ttl, {
    Duration stale = Duration.zero,
  }) {
    _entries.remove(key);
    final expires = _clock().add(ttl);
    _entries[key] = _Entry(value, expires, expires.add(stale));
    _evict();
  }

  void remove(String key) => _entries.remove(key);

  /// Drops everything, including loads still in flight.
  void clear() {
    _entries.clear();
    _inFlight.clear();
    _generation++;
  }

  /// The cached value for [key], or the result of [load], stored for [ttl].
  ///
  /// [refresh] skips the stored value, but still joins a load that is
  /// already running, since that one is at least as fresh. Results that
  /// [shouldCache] rejects (an empty list, say) are returned but not stored.
  ///
  /// With a [stale] window, an expired value within it is returned at once
  /// while one shared background load replaces it; [onRefresh] gets the new
  /// value if that load succeeds and nothing was cleared meanwhile. A
  /// failed background load keeps the stale value.
  Future<T> run<T extends Object>(
    String key,
    Duration ttl,
    Future<T> Function() load, {
    bool refresh = false,
    bool Function(T value)? shouldCache,
    Duration stale = Duration.zero,
    void Function(T value)? onRefresh,
  }) {
    if (!refresh) {
      final entry = _use(key);
      final value = entry?.value;
      if (entry != null && value is T) {
        if (_clock().isBefore(entry.expires)) return Future.value(value);
        final generation = _generation;
        _load(key, ttl, load, shouldCache, stale).then((fresh) {
          if (generation == _generation) onRefresh?.call(fresh);
        }, onError: (_) {});
        return Future.value(value);
      }
    }
    return _load(key, ttl, load, shouldCache, stale);
  }

  Future<T> _load<T extends Object>(
    String key,
    Duration ttl,
    Future<T> Function() load,
    bool Function(T value)? shouldCache,
    Duration stale,
  ) {
    final running = _inFlight[key];
    if (running != null) return running.then((value) => value as T);

    final generation = _generation;
    final future = Future.sync(load);
    _inFlight[key] = future;
    return future
        .then((value) {
          if (generation == _generation &&
              (shouldCache == null || shouldCache(value))) {
            put(key, value, ttl, stale: stale);
          }
          return value;
        })
        .whenComplete(() {
          if (identical(_inFlight[key], future)) _inFlight.remove(key);
        });
  }

  void _evict() {
    if (_entries.length <= maxEntries) return;
    final now = _clock();
    _entries.removeWhere((_, entry) => !now.isBefore(entry.staleUntil));
    while (_entries.length > maxEntries) {
      _entries.remove(_entries.keys.first);
    }
  }
}

class _Entry {
  _Entry(this.value, this.expires, this.staleUntil);

  final Object value;
  final DateTime expires;
  final DateTime staleUntil;
}
