import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
  Future<void> _exclusive = Future.value();
  final _keyQueues = <String, Future<void>>{};
  int _activeWrites = 0;
  Completer<void>? _writesIdle;
  int _exclusiveWaiters = 0;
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

  /// Runs exclusive operations (clear, size scan, eviction) after all active
  /// writes finish, blocking new writes until complete.
  Future<T> _runExclusive<T>(Future<T> Function() op) {
    final prev = _exclusive;
    final completer = Completer<void>();
    _exclusive = completer.future;
    _exclusiveWaiters++;
    return () async {
      try {
        await prev;
        while (_activeWrites > 0) {
          await (_writesIdle ??= Completer<void>()).future;
        }
        return await op();
      } finally {
        _exclusiveWaiters--;
        completer.complete();
      }
    }();
  }

  /// Runs per-key mutations sequentially while allowing distinct keys to write
  /// concurrently.
  Future<T> _serialKey<T>(String name, Future<T> Function() op) {
    final prev = _keyQueues[name] ?? Future<void>.value();
    final next = prev.then((_) => op());
    final done = next.then((_) {}, onError: (_) {});
    _keyQueues[name] = done;
    done.whenComplete(() {
      if (identical(_keyQueues[name], done)) _keyQueues.remove(name);
    });
    return next;
  }

  Future<void> _enterWrite() async {
    while (_exclusiveWaiters > 0) {
      await _exclusive;
    }
    _activeWrites++;
  }

  void _exitWrite() {
    _activeWrites--;
    if (_activeWrites == 0) {
      final idle = _writesIdle;
      _writesIdle = null;
      idle?.complete();
    }
  }

  /// Fast 64-bit word-wise checksum for detecting torn or zeroed writes
  /// without paying cryptographic hash costs on the UI isolate.
  static int _checksum(Uint8List bytes) {
    var h1 = 0x811c9dc5;
    var h2 = 0x01000193;
    final len = bytes.length;
    final wordCount = (bytes.offsetInBytes & 3) == 0 ? len >> 2 : 0;
    if (wordCount > 0) {
      final words = Uint32List.view(
        bytes.buffer,
        bytes.offsetInBytes,
        wordCount,
      );
      for (var i = 0; i < wordCount; i++) {
        final w = words[i];
        h1 = ((h1 ^ w) * 0x01000193) & 0xffffffff;
        h2 = (((h2 + w) & 0xffffffff) * 0x9e3779b1) & 0xffffffff;
      }
    }
    for (var i = wordCount << 2; i < len; i++) {
      final b = bytes[i];
      h1 = ((h1 ^ b) * 0x01000193) & 0xffffffff;
      h2 = (((h2 + b) & 0xffffffff) * 0x9e3779b1) & 0xffffffff;
    }
    h1 = ((h1 ^ len) * 0x85ebca6b) & 0xffffffff;
    h2 = ((h2 ^ len) * 0xc2b2ae35) & 0xffffffff;
    return (h1 << 32) | h2;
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
      final String metadata;
      try {
        metadata = await meta.readAsString();
      } on PathNotFoundException {
        return null;
      }
      final json = jsonDecode(metadata) as Map<String, dynamic>;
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
      final sum = json['sum'];
      final hash = json['hash'] as String?;
      if (bytes.length != json['size'] ||
          (sum is int && _checksum(bytes) != sum) ||
          (sum == null &&
              hash != null &&
              md5.convert(bytes).toString() != hash)) {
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
  }) async {
    // One entry may not crowd out the rest
    if (bytes.length > maxBytes ~/ 4) return false;
    final name = _name(key);
    final dir = await _serialKey(name, () async {
      await _enterWrite();
      try {
        if (generation != null && generation != _generation) return null;
        final dir = await _dir();
        if (dir == null) return null;
        final data = _data(dir, name);
        final meta = _meta(dir, name);
        final dataTmp = File('${data.path}.tmp');
        final metaTmp = File('${meta.path}.tmp');
        late final Uint8List metaBytes;
        try {
          metaBytes = utf8.encode(
            jsonEncode({
              'v': 1,
              'key': key,
              'size': bytes.length,
              'sum': _checksum(bytes),
              'fresh': freshUntil.millisecondsSinceEpoch,
              'keep': keepUntil.millisecondsSinceEpoch,
              'etag': ?etag,
              'lastModified': ?lastModified,
            }),
          );
          await Future.wait([
            dataTmp.writeAsBytes(bytes),
            metaTmp.writeAsBytes(metaBytes),
          ]);
          await dataTmp.rename(data.path);
          await metaTmp.rename(meta.path);
        } catch (e) {
          for (final tmp in [dataTmp, metaTmp]) {
            try {
              if (await tmp.exists()) await tmp.delete();
            } catch (_) {}
          }
          await _remove(dir, name);
          return null;
        }
        if (_bytes != null) _bytes = _bytes! + bytes.length + metaBytes.length;
        return dir;
      } finally {
        _exitWrite();
      }
    });
    if (dir == null) return false;
    if (_bytes == null || _bytes! > maxBytes) {
      await _runExclusive(() async {
        _bytes ??= await _scan(dir);
        if (_bytes! > maxBytes) await _evict(dir);
      });
    }
    return true;
  }

  Future<void> remove(String key) {
    final name = _name(key);
    return _serialKey(name, () async {
      await _enterWrite();
      try {
        final dir = await _dir();
        if (dir != null) await _remove(dir, name);
      } finally {
        _exitWrite();
      }
    });
  }

  /// Deletes every entry. Loads already running won't write back.
  Future<void> clear() {
    _generation++;
    return _runExclusive(() async {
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
    return _runExclusive(() async => _bytes = await _scan(dir));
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
        if (entity.path.endsWith('.tmp')) {
          await entity.delete().catchError((_) => entity);
          continue;
        }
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
