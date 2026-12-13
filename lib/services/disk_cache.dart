import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

/// One stored response.
class DiskEntry {
  DiskEntry({
    required this.key,
    required this.bytes,
    required this.freshUntil,
    required this.keepUntil,
    this.etag,
    this.lastModified,
  });

  final String key;
  final Uint8List bytes;

  /// Usable without asking the server again until then.
  final DateTime freshUntil;

  /// Kept until then, to revalidate cheaply or to show while offline.
  final DateTime keepUntil;

  final String? etag;
  final String? lastModified;

  bool isFresh(DateTime now) => now.isBefore(freshUntil);
}

/// A size-bounded folder of cached responses that survives restarts.
///
/// Only public data goes in here: callers never store credentials, account
/// data, errors or playback links. Each entry is a data file plus a small
/// metadata file, both written to a temporary name and renamed, so a crash
/// leaves either the old entry or none. Anything unreadable is deleted and
/// treated as a miss. Once [maxBytes] is passed, the least recently read
/// entries go first.
class DiskCache {
  DiskCache({
    required Future<Directory> Function() directory,
    required this.maxBytes,
    DateTime Function()? clock,
  }) : _directory = directory,
       _clock = clock ?? DateTime.now;

  /// A folder under the platform's cache directory, which the OS may also
  /// clear when space runs low.
  static Future<Directory> Function() appCache(String name) => () async {
    final base = await getApplicationCacheDirectory();
    final sep = Platform.pathSeparator;
    return Directory('${base.path}${sep}anigen_cache$sep$name');
  };

  final Future<Directory> Function() _directory;
  final DateTime Function() _clock;
  final int maxBytes;

  Future<Directory?>? _opened;
  Future<void> _queue = Future.value();
  int? _bytes;
  int _generation = 0;

  /// Bumped by [clear]. A write made for a load that started before the
  /// clear passes the old value and is dropped.
  int get generation => _generation;

  Future<Directory?> _dir() => _opened ??= () async {
    try {
      final dir = await _directory();
      await dir.create(recursive: true);
      return dir;
    } catch (e) {
      // No cache directory (tests, a locked down platform): run without one
      debugPrint('disk cache unavailable: $e');
      return null;
    }
  }();

  /// Runs writes, clears and evictions one at a time.
  Future<T> _serial<T>(Future<T> Function() op) {
    final next = _queue.then((_) => op());
    _queue = next.then((_) {}, onError: (_) {});
    return next;
  }

  static String _name(String key) =>
      sha256.convert(utf8.encode(key)).toString();

  File _data(Directory dir, String name) =>
      File('${dir.path}${Platform.pathSeparator}$name.data');
  File _meta(Directory dir, String name) =>
      File('${dir.path}${Platform.pathSeparator}$name.meta');

  Future<DiskEntry?> read(String key) async {
    final dir = await _dir();
    if (dir == null) return null;
    final name = _name(key);
    final meta = _meta(dir, name);
    final data = _data(dir, name);
    try {
      if (!await meta.exists()) return null;
      final json =
          jsonDecode(await meta.readAsString()) as Map<String, dynamic>;
      final keepUntil = DateTime.fromMillisecondsSinceEpoch(
        json['keep'] as int,
      );
      if (json['v'] != 1 ||
          json['key'] != key ||
          !_clock().isBefore(keepUntil)) {
        await _remove(dir, name);
        return null;
      }
      final bytes = await data.readAsBytes();
      if (bytes.length != json['size']) {
        await _remove(dir, name);
        return null;
      }
      // The data file's modified time is its last use, for eviction
      unawaited(data.setLastModified(_clock()).catchError((_) {}));
      return DiskEntry(
        key: key,
        bytes: bytes,
        freshUntil: DateTime.fromMillisecondsSinceEpoch(json['fresh'] as int),
        keepUntil: keepUntil,
        etag: json['etag'] as String?,
        lastModified: json['lastModified'] as String?,
      );
    } catch (e) {
      // Corrupt or half deleted: drop it and fetch again
      await _remove(dir, name);
      return null;
    }
  }

  /// Stores [bytes] under [key]. Returns false if it wasn't stored: too
  /// large, no cache directory, or [generation] is from before a [clear].
  Future<bool> write(
    String key,
    Uint8List bytes, {
    required DateTime freshUntil,
    required DateTime keepUntil,
    String? etag,
    String? lastModified,
    int? generation,
  }) {
    return _serial(() async {
      if (generation != null && generation != _generation) return false;
      // One entry may not crowd out the rest
      if (bytes.length > maxBytes ~/ 4) return false;
      final dir = await _dir();
      if (dir == null) return false;
      final name = _name(key);
      final data = _data(dir, name);
      final meta = _meta(dir, name);
      try {
        final dataTmp = File('${data.path}.tmp');
        await dataTmp.writeAsBytes(bytes, flush: true);
        await dataTmp.rename(data.path);
        final metaTmp = File('${meta.path}.tmp');
        await metaTmp.writeAsString(
          jsonEncode({
            'v': 1,
            'key': key,
            'size': bytes.length,
            'fresh': freshUntil.millisecondsSinceEpoch,
            'keep': keepUntil.millisecondsSinceEpoch,
            'etag': ?etag,
            'lastModified': ?lastModified,
          }),
          flush: true,
        );
        await metaTmp.rename(meta.path);
      } catch (e) {
        await _remove(dir, name);
        return false;
      }
      _bytes = (_bytes ?? await _scan(dir)) + bytes.length;
      if (_bytes! > maxBytes) await _evict(dir);
      return true;
    });
  }

  Future<void> remove(String key) => _serial(() async {
    final dir = await _dir();
    if (dir != null) await _remove(dir, _name(key));
  });

  /// Deletes every entry. Loads already running won't write back.
  Future<void> clear() {
    _generation++;
    return _serial(() async {
      final dir = await _dir();
      if (dir == null) return;
      try {
        if (await dir.exists()) await dir.delete(recursive: true);
        await dir.create(recursive: true);
      } catch (e) {
        debugPrint('could not clear the disk cache: $e');
      }
      _bytes = 0;
    });
  }

  /// Bytes used on disk.
  Future<int> sizeBytes() async {
    final dir = await _dir();
    if (dir == null) return 0;
    return _serial(() async => _bytes = await _scan(dir));
  }

  Future<int> _scan(Directory dir) async {
    var total = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (entity.path.endsWith('.tmp')) {
          // Left by a crash mid-write; nothing else writes outside _serial
          await entity.delete().catchError((_) => entity);
          continue;
        }
        total += await entity.length();
      }
    } catch (_) {
      // Files can vanish mid-walk; whatever was counted will do
    }
    return total;
  }

  Future<void> _evict(Directory dir) async {
    final entries = <({File file, DateTime used, int size})>[];
    var total = 0;
    try {
      await for (final entity in dir.list(followLinks: false)) {
        if (entity is! File) continue;
        final stat = await entity.stat();
        total += stat.size;
        if (entity.path.endsWith('.data')) {
          entries.add((file: entity, used: stat.modified, size: stat.size));
        }
      }
    } catch (_) {}
    entries.sort((a, b) => a.used.compareTo(b.used));
    final target = maxBytes * 9 ~/ 10;
    for (final entry in entries) {
      if (total <= target) break;
      final path = entry.file.path;
      final name = path
          .substring(path.lastIndexOf(Platform.pathSeparator) + 1)
          .replaceAll('.data', '');
      final metaSize = await _meta(dir, name).length().catchError((_) => 0);
      await _remove(dir, name);
      total -= entry.size + metaSize;
    }
    _bytes = total;
  }

  Future<void> _remove(Directory dir, String name) async {
    for (final file in [_meta(dir, name), _data(dir, name)]) {
      try {
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }
}
