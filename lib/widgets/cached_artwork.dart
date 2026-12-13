import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

import 'package:anigen/services/http_cache.dart';
import 'package:anigen/services/persistent_caches.dart';

/// Like [NetworkImage], but the bytes go through the artwork disk cache, so
/// posters and banners seen before load without the network on the next
/// launch. For public artwork only: avatars and anything signed stay on
/// [NetworkImage].
@immutable
class CachedArtwork extends ImageProvider<CachedArtwork> {
  const CachedArtwork(this.url, {this.scale = 1.0, HttpCache? cache})
    : _cache = cache;

  final String url;
  final double scale;
  final HttpCache? _cache;

  HttpCache get cache => _cache ?? PersistentCaches.artwork;

  @override
  Future<CachedArtwork> obtainKey(ImageConfiguration configuration) {
    // Synchronous like NetworkImage's, so images already in memory paint on
    // the first frame
    return SynchronousFuture<CachedArtwork>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    CachedArtwork key,
    ImageDecoderCallback decode,
  ) {
    return MultiFrameImageStreamCompleter(
      codec: _load(key, decode),
      scale: key.scale,
      debugLabel: key.url,
      informationCollector: () => [
        DiagnosticsProperty<ImageProvider>('Image provider', this),
        DiagnosticsProperty<CachedArtwork>('Image key', key),
      ],
    );
  }

  Future<ui.Codec> _load(CachedArtwork key, ImageDecoderCallback decode) async {
    try {
      final bytes = await cache.get(Uri.parse(key.url));
      if (bytes.lengthInBytes == 0) {
        throw StateError('empty image: ${key.url}');
      }
      try {
        return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
      } catch (e) {
        // A stored copy that won't decode is dropped, not shown again
        unawaited(cache.disk.remove(key.url));
        rethrow;
      }
    } catch (e) {
      // Let the next build try again rather than keep the failure
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is CachedArtwork && other.url == url && other.scale == scale;

  @override
  int get hashCode => Object.hash(url, scale);

  @override
  String toString() =>
      '${objectRuntimeType(this, 'CachedArtwork')}("$url", scale: $scale)';
}
